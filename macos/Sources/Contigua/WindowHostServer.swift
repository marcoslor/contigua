// The host's end of WindowHostWire v1 (docs/PROTOCOL.md §"Local: window host"):
// one listener per profile, one `WindowHostServerMachine` per `(deviceId, pkg)`
// shim, one GOP buffer per opening stream, and the bounded writer each
// connection owns.
//
// A remote app window's stream is allocated by `WindowManager` exactly as an
// in-process one: the phone's `window.open` goes out at once and the shim is
// built and launched in parallel. The phone's first GOP waits in
// `WindowHostGopBuffer` until the shim's `window.openedAck`; then, in one step
// under the lock, the buffer is drained onto the connection and the stream goes
// live, so no live frame can overtake the GOP (docs/design/window-host.md
// §"Host GOP buffer").
//
// Video runs on the session's queue and reads only `routes` and `buffers`,
// under `lock`; everything else (the handshake, the machines, the stream set)
// is main-thread state.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import Foundation
import UniformTypeIdentifiers

/// The shims of one profile: their machines, connections and streams.
final class WindowHostServer {
    struct Key: Hashable {
        var deviceId: String
        var pkg: String
    }

    private struct Stream {
        var key: Key
        var title: String
        var label: String
        var activity: String?
        var keyWindow: Bool
        var agent: Bool
    }

    /// Where a stream's video goes, read on the session's queue: buffered
    /// until the shim acknowledged its window, then written to its connection.
    private struct Route {
        var key: Key
        var connection: WindowHostSocketConnection?
        var live: Bool
    }

    let path: String
    private unowned let manager: WindowManager
    private let dockApps: DockApps
    private let profile: Profile
    private let hostPath: String

    // MARK: Seams (K2 replaces them; production uses the defaults)

    /// Layers 1 and 2 at accept time.
    var authorize: @Sendable (WindowHostPeerIdentity) -> Bool
    /// What the profile stored for a shim: its token and its launcher.
    var bundle: (Key) -> WindowHostHelloCheck.Bundle?
    /// Builds and launches a shim; the pid (nil when it failed) arrives on main.
    var launch: (Key, @escaping (Int?) -> Void) -> Void = { _, _ in }
    /// One IDR for a stream, on main.
    var requestKeyframe: (UInt32) -> Void = { _ in }
    /// The host-owned values a shim's bar shows (`menu.state`). The controller
    /// installs the full one (the Phone menu's panel mapping); this default
    /// carries the manager's own values.
    var menuState: (Key) -> WindowHostMenuState
    /// A shim's forwarded menu item (`menu.pick`): the controller runs the same
    /// action its own bar runs.
    var onMenuPick: (WindowHostMenuPick, Key) -> Void = { _, _ in }
    /// ⌘V's pasteboard for a shim's window: the host's own (SHARE-2).
    var pasteboard: PasteboardReader = SystemPasteboardReader()
    /// Whether the profile already holds the app's 1296 px Dock icon (A4).
    var hasDockIcon: (Key) -> Bool
    /// Whether the shim bundle on disk already carries the 1296 px Dock icon.
    var bundleHasDockIcon: (Key) -> Bool
    /// The app's 1024 px Dock icon as PNG, for `icon.update`.
    var dockIconPNG: (Key) -> Data?
    /// Rebuilds an idle shim's bundle with the Dock icon (`.icns`), reporting
    /// whether the bundle on disk now carries it.
    var rebuildIcon: (Key, @escaping (Bool) -> Void) -> Void

    // MARK: Main-thread state

    private var listener: WindowHostSocketListener?
    /// Every accepted connection, before and after its `hello`.
    private var connections: [WindowHostSocketConnection] = []
    /// The connection each bound shim key owns.
    private var connected: [Key: WindowHostSocketConnection] = [:]
    private var machines: [Key: WindowHostServerMachine] = [:]
    private var streams: [UInt32: Stream] = [:]
    /// The launch each key waits for; a callback for any other is stale.
    private var launches: [Key: Int] = [:]
    private var launchSerial = 0
    private var lastSessionState: [Key: WindowHostSessionState] = [:]
    private var lastSettings: [Key: WindowHostSettingsSync] = [:]
    private var pingTimer: Timer?
    private var menuTimer: Timer?
    private var pingSeq: UInt64 = 0
    private(set) var shuttingDown = false
    /// The last `menu.state` each shim holds.
    private var lastMenuState: [Key: WindowHostMenuState] = [:]
    /// `page.front` requests out for shims' windows: the host's seq → stream.
    private var pageFrontRequests: [Int: UInt32] = [:]
    /// ⌘V images out for shims' windows: the wire id → stream.
    private var pastes: [UInt32: UInt32] = [:]
    /// A4: shims launched with a lower-tier icon; true once the Dock icon came.
    private(set) var pendingIconRebuild: [Key: Bool] = [:]
    private var rebuildingIcons: Set<Key> = []

    // MARK: The video path's state (under `lock`)

    private let lock = NSLock()
    private var routes: [UInt32: Route] = [:]
    private var buffers: [UInt32: WindowHostGopBuffer] = [:]

    init(
        manager: WindowManager, dockApps: DockApps, profile: Profile, hostPath: String,
        profileSupportDir: String
    ) {
        self.manager = manager
        self.dockApps = dockApps
        self.profile = profile
        self.hostPath = hostPath
        path = WindowHostSocketPath.path(profileSupportDir: profileSupportDir)
        authorize = WindowHostSocketListener.shimAuthorizer(folder: dockApps.folder.path)
        bundle = { [dockApps] key in
            dockApps.records()
                .first { $0.deviceId == key.deviceId && $0.pkg == key.pkg }
                .map { WindowHostHelloCheck.Bundle(token: $0.token, bundleURL: $0.url) }
        }
        menuState = { [weak manager] key in
            guard let manager else { return WindowHostMenuState() }
            let item = manager.newWindowItem(for: key.pkg, deviceId: key.deviceId)
            return WindowHostMenuState(
                online: !manager.linkIsDown, newWindowTitle: item.title, newWindowEnabled: item.enabled,
                newWindowHelp: item.help, isBrowser: manager.appsByPkg[key.pkg]?.browser == true)
        }
        hasDockIcon = { key in DockApps.hasDockIcon(deviceId: key.deviceId, pkg: key.pkg) }
        bundleHasDockIcon = { [dockApps] key in
            dockApps.records().first { $0.deviceId == key.deviceId && $0.pkg == key.pkg }?.iconDock ?? false
        }
        dockIconPNG = { key in DockApps.dockIconPNG(deviceId: key.deviceId, pkg: key.pkg) }
        rebuildIcon = { [weak manager, dockApps] key, done in
            dockApps.rebuildIcon(
                deviceId: key.deviceId, pkg: key.pkg, label: manager?.appLabel(for: key.pkg) ?? key.pkg,
                phoneName: manager?.phoneName ?? "", done: done)
        }
        launch = { [weak self] key, launched in self?.launchShim(key: key, launched: launched) }
        requestKeyframe = { [weak manager] stream in manager?.session.requestKeyframe(stream: stream) }
    }

    // MARK: Lifecycle

    func start() throws {
        guard listener == nil else { return }
        let listener = WindowHostSocketListener(
            path: path,
            authorize: authorize,
            onConnection: { [weak self] connection in
                DispatchQueue.main.async {  // gcd: the handshake reads the profile and the window set
                    MainActor.assumeIsolated { self?.adopt(connection) }
                }
            },
            onFrame: { [weak self] connection, frame in
                switch frame {
                case .control(let data):
                    DispatchQueue.main.async {  // gcd: control messages run on main
                        MainActor.assumeIsolated { self?.receive(data, from: connection) }
                    }
                case .inputEvent(let stream, let event):
                    DispatchQueue.main.async {  // gcd: a person's input reaches the session on main
                        MainActor.assumeIsolated { self?.input(stream: stream, event: event, from: connection) }
                    }
                case .videoConfig, .videoData, .videoChunkIncomplete:
                    // The host's end never admits a video kind.
                    break
                }
            },
            onClosed: { [weak self] connection in
                DispatchQueue.main.async {  // gcd: the machine runs on main
                    MainActor.assumeIsolated { self?.connectionClosed(connection) }
                }
            },
            onRequestKeyframe: { [weak self] stream in
                DispatchQueue.main.async {  // gcd: the phone send is the session's
                    MainActor.assumeIsolated { self?.requestKeyframe(stream) }
                }
            })
        try listener.start()
        self.listener = listener
        let timer = Timer(timeInterval: WindowHostServerMachine.pingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pingTimer = timer
        // The shims' bars follow the host's menu values at the bar's own
        // cadence (MENU-17); an unchanged value is never resent.
        let menus = Timer(timeInterval: ShimMenuBar.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncMenuState() }
        }
        RunLoop.main.add(menus, forMode: .common)
        menuTimer = menus
    }

    /// The host is quitting: every shim hears `host.shutdown` before its
    /// connection closes, within one bounded flush, then the listener stops.
    func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        pingTimer?.invalidate()
        pingTimer = nil
        menuTimer?.invalidate()
        menuTimer = nil
        let now = ProcessInfo.processInfo.systemUptime
        for key in Array(machines.keys) { drive(key, .hostShutdown(now: now)) }
        let deadline = Date().addingTimeInterval(WindowHostSocketConnection.flushTimeout)
        let all = connections
        connections.removeAll()
        for connection in all {
            connection.flushAndClose(timeout: max(0, deadline.timeIntervalSinceNow))
        }
        listener?.stop()
        listener = nil
    }

    func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        for key in Array(machines.keys) { drive(key, .pingTick(now: now)) }
        syncSessionState()
    }

    // MARK: Opening a stream

    /// A remote app window's stream: buffer its video and launch the shim (or
    /// attach to the running one). The phone's `window.open` is the manager's.
    func open(
        stream: UInt32, pkg: String, activity: String?, deviceId: String, label: String,
        title: String, key: Bool, agent: Bool
    ) {
        let shimKey = Key(deviceId: deviceId, pkg: pkg)
        streams[stream] = Stream(
            key: shimKey, title: title, label: label, activity: activity, keyWindow: key, agent: agent)
        lock.lock()
        routes[stream] = Route(key: shimKey, connection: nil, live: false)
        buffers[stream] = WindowHostGopBuffer()
        lock.unlock()
        drive(shimKey, .openStream(stream: stream, now: ProcessInfo.processInfo.systemUptime))
    }

    // MARK: Video (the session's queue)

    /// A stream's config: to the shim once live, into its buffer before. A
    /// stream the server no longer knows is ignored, so a late frame never
    /// brings a buffer back.
    func videoConfig(stream: UInt32, config: VideoConfig, picture: PictureRect) {
        lock.lock()
        defer { lock.unlock() }
        guard let route = routes[stream] else { return }
        if route.live, let connection = route.connection {
            connection.send(.videoConfig(stream: stream, picture: picture, config: config))
            return
        }
        buffers[stream, default: WindowHostGopBuffer()].setConfig(config, picture: picture)
    }

    func videoFrame(stream: UInt32, frame: VideoFrameData, seq: UInt64, receivedAtUs: UInt64) {
        lock.lock()
        guard let route = routes[stream] else {
            lock.unlock()
            return
        }
        if route.live, let connection = route.connection {
            connection.send(.videoData(stream: stream, seq: seq, receivedAtUs: receivedAtUs, frame: frame))
            lock.unlock()
            return
        }
        let outcome = buffers[stream, default: WindowHostGopBuffer()]
            .append(frame, seq: seq, receivedAtUs: receivedAtUs)
        lock.unlock()
        // A buffer that overflowed needs one IDR.
        if outcome == .overflowed { askKeyframeOnMain(stream) }
    }

    func videoChunkIncomplete(stream: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        guard let route = routes[stream] else { return }
        if route.live, let connection = route.connection {
            connection.send(.videoChunkIncomplete(stream: stream))
            return
        }
        buffers[stream, default: WindowHostGopBuffer()].noteChunkIncomplete()
    }

    private func askKeyframeOnMain(_ stream: UInt32) {
        DispatchQueue.main.async { [weak self] in  // gcd: one hop from the video queue
            MainActor.assumeIsolated { self?.requestKeyframe(stream) }
        }
    }

    // MARK: Window operations the manager asks for

    func raise(stream: UInt32, key: Bool) {
        connection(for: stream)?.send(.raise(WindowHostRaise(stream: stream, key: key)))
    }

    func retitle(stream: UInt32, title: String, label: String) {
        streams[stream]?.title = title
        streams[stream]?.label = label
        connection(for: stream)?.send(.retitle(WindowHostRetitle(stream: stream, title: title, label: label)))
    }

    func still(stream: UInt32, still: Bool) {
        connection(for: stream)?.send(.still(WindowHostStill(stream: stream, still: still)))
    }

    func resizeAck(stream: UInt32, w: Int, h: Int) {
        connection(for: stream)?.send(.resizeAck(WindowHostResizeAck(stream: stream, w: w, h: h)))
    }

    func setContentSize(stream: UInt32, w: Double, h: Double) {
        connection(for: stream)?.send(.setContentSize(WindowHostSetContentSize(stream: stream, w: w, h: h)))
    }

    /// The one end of a stream on the host's side, whoever ended it: its
    /// buffer, route and record go, a late frame can no longer recreate them,
    /// the machine forgets it and — with `notifyShim` — the shim hears one
    /// `window.detach` (from the machine's action, never a second).
    func end(stream: UInt32, notifyShim: Bool) {
        guard let key = drop(stream: stream) else { return }
        drive(
            key, .detachStream(stream: stream, now: ProcessInfo.processInfo.systemUptime),
            notifyShim: notifyShim)
    }

    /// Everything the server holds of one stream goes; its connection stops
    /// admitting it and drops its queued video. The key it belonged to, if
    /// it was known.
    @discardableResult
    private func drop(stream: UInt32) -> Key? {
        let info = streams.removeValue(forKey: stream)
        pageFrontRequests = pageFrontRequests.filter { $0.value != stream }
        pastes = pastes.filter { $0.value != stream }
        lock.lock()
        let route = routes.removeValue(forKey: stream)
        buffers[stream] = nil
        lock.unlock()
        guard let key = info?.key ?? route?.key else { return nil }
        (route?.connection ?? connected[key])?.detach(stream: stream)
        return key
    }

    func isRemote(stream: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return routes[stream] != nil
    }

    /// Whether the stream's video goes to its shim now (test seam).
    func isLive(stream: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return routes[stream]?.live ?? false
    }

    /// Whether the server still holds anything of the stream (test seam).
    func holds(stream: UInt32) -> Bool {
        lock.lock()
        let locked = routes[stream] != nil || buffers[stream] != nil
        lock.unlock()
        return locked || streams[stream] != nil
    }

    func machineState(deviceId: String, pkg: String) -> WindowHostServerMachine.State? {
        machines[Key(deviceId: deviceId, pkg: pkg)]?.state
    }

    // MARK: Session state and settings

    /// Pushes `session.state` and `settings.sync` to every bound shim whose
    /// copy differs: the link's phase, the phone's name and the profile's
    /// settings follow a running shim, not only its `welcome`.
    func syncSessionState() {
        for (key, connection) in connected {
            let state = sessionState()
            if lastSessionState[key] != state {
                lastSessionState[key] = state
                connection.send(.sessionState(state))
            }
            let sync = settings(key: key)
            if lastSettings[key] != sync {
                lastSettings[key] = sync
                connection.send(.settingsSync(sync))
            }
        }
    }

    /// Pushes `menu.state` to every bound shim whose copy differs.
    func syncMenuState() {
        for (key, connection) in connected {
            let state = menuState(key)
            guard lastMenuState[key] != state else { continue }
            lastMenuState[key] = state
            connection.send(.menuState(state))
        }
    }

    // MARK: Replies and pills for shims' windows (WIN-83, WIN-84, SHARE-11)

    /// The phone's `page.front` answer: true when it answered a shim's window,
    /// which hears it as `window.pageFrontReply`.
    @discardableResult
    func pageFrontReplied(_ reply: PageFrontReply) -> Bool {
        guard let stream = pageFrontRequests.removeValue(forKey: reply.seq) else { return false }
        connection(for: stream)?.send(.pageFrontReply(WindowHostPageFrontReply(stream: stream, reply: reply)))
        return true
    }

    /// WIN-83: the phone kept the app; the shim's window says so.
    func continueOnPhoneRefused(stream: UInt32) {
        connection(for: stream)?.send(
            .continueOnPhoneRefused(WindowHostContinueOnPhoneRefused(stream: stream, reason: "cannot_return")))
    }

    /// The drop pill on every shim window, as on every in-process one.
    func setDropPill(_ state: DropPillState?) {
        let phase: WindowHostDropPillPhase = state == nil ? .hidden : (state?.isSending == true ? .sending : .outcome)
        for (stream, connection) in liveConnections() {
            connection.send(
                .dropPill(WindowHostDropPill(stream: stream, phase: phase, text: state?.caption ?? "")))
        }
    }

    /// SHARE-18: a source's refusal token on every shim window, nil clears it.
    func setDropFailure(_ token: String?) {
        for (stream, connection) in liveConnections() {
            connection.send(.dropFailure(WindowHostDropFailure(stream: stream, code: token)))
        }
    }

    /// The phone wrote ⌘V's image (`clip.image.done`): true when it was a
    /// shim window's, which then sends its one paste key.
    @discardableResult
    func clipImageDone(id: UInt32, ok: Bool) -> Bool {
        guard let stream = pastes.removeValue(forKey: id) else { return false }
        connection(for: stream)?.send(
            .clipImageDone(WindowHostClipImageDone(stream: stream, id: id, phase: .done, ok: ok)))
        return true
    }

    private func liveConnections() -> [(UInt32, WindowHostSocketConnection)] {
        lock.lock()
        defer { lock.unlock() }
        return routes.compactMap { stream, route in route.connection.map { (stream, $0) } }
            .sorted { $0.0 < $1.0 }
    }

    // MARK: A4's live icon (DOCK-11)

    /// The 1296 px Dock icon reached the profile: a running shim built with a
    /// lower tier shows it at once (`icon.update`); an idle one is rebuilt now.
    func dockIconArrived(deviceId: String, pkg: String) {
        let key = Key(deviceId: deviceId, pkg: pkg)
        guard pendingIconRebuild[key] != nil else { return }
        pendingIconRebuild[key] = true
        guard let connection = connected[key] else {
            // Not running: nothing holds the bundle.
            if machines[key] == nil { rebuildPendingIcon(key) }
            return
        }
        guard let png = dockIconPNG(key), let update = WindowHostIconUpdate(pngData: png) else { return }
        connection.send(.iconUpdate(update))
    }

    /// The shim is gone: its `.icns` is rebuilt while idle, never under a
    /// running process. `pendingIconRebuild[key]` stays armed if the rebuild is
    /// skipped (for example a fast reopen raced it) until a rebuild succeeds.
    private func rebuildPendingIcon(_ key: Key) {
        guard pendingIconRebuild[key] == true, !rebuildingIcons.contains(key) else { return }
        rebuildingIcons.insert(key)
        Log.app.notice("window host: rebuilding an idle shim's icon")  // log-ok: a state only
        rebuildIcon(key) { [weak self] rebuilt in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildingIcons.remove(key)
                if rebuilt { self.pendingIconRebuild[key] = nil }
            }
        }
    }

    // MARK: Connections and the handshake

    private func adopt(_ connection: WindowHostSocketConnection) {
        guard !shuttingDown else {
            connection.close()
            return
        }
        connections.append(connection)
    }

    private func boundKey(of connection: WindowHostSocketConnection) -> Key? {
        connected.first { $0.value === connection }?.key
    }

    private func receive(_ data: Data, from connection: WindowHostSocketConnection) {
        guard !connection.isClosed else { return }
        guard let control = try? WindowHostControl.decode(data) else {
            connection.close()
            return
        }
        if case .hello(let hello) = control {
            helloReceived(hello, on: connection)
            return
        }
        // Layer 3: nothing but `hello` before the shim is bound.
        guard let key = boundKey(of: connection) else {
            connection.close()
            return
        }
        switch control {
        case .hello:
            break
        case .pong:
            drive(key, .pong(now: ProcessInfo.processInfo.systemUptime))
        case .openedAck(let ack):
            openedAck(stream: ack.stream, key: key, on: connection)
        case .windowClosed(let closed):
            guard streams[closed.stream]?.key == key else { return }
            manager.recordClose(closed.stream, cause: .mac(.person))
            drive(key, .shimWindowClosed(stream: closed.stream, now: ProcessInfo.processInfo.systemUptime))
        case .streamControl(let control):
            guard streams[control.stream]?.key == key else { return }
            streamControl(control, key: key)
        case .occluded(let occluded):
            guard streams[occluded.stream]?.key == key else { return }
            // Occlusion is the shim's pause rule: pause or resume its stream.
            if occluded.occluded {
                manager.session.pauseWindow(stream: occluded.stream)
            } else {
                manager.session.resumeWindow(stream: occluded.stream)
            }
        case .resize(let resize):
            guard streams[resize.stream]?.key == key else { return }
            manager.session.resizeWindow(
                stream: resize.stream, width: resize.w, height: resize.h, dpi: resize.density)
        case .frameDiscarded(let discarded):
            Log.video.info(
                "window host: stream \(discarded.stream, privacy: .public) discarded \(discarded.count, privacy: .public)"
            )  // log-ok: ids and counts
        case .chromeState(let state):
            guard streams[state.stream]?.key == key else { return }
            storeChrome(state, key: key)
        case .appControl(let app):
            appControl(app, key: key)
        case .menuPick(let pick):
            if let stream = pick.stream, streams[stream]?.key != key { return }
            if pick.item.needsURL, pick.url == nil { return }
            onMenuPick(pick, key)
        case .pasteIntent(let intent):
            guard streams[intent.stream]?.key == key else { return }
            paste(intent, key: key, on: connection)
        case .dropFiles(let drop):
            guard streams[drop.stream]?.key == key else { return }
            let files = drop.fileURLs
            guard !files.isEmpty else { return }
            manager.onPersonInput?(drop.stream)
            manager.onFilesDropped?(files, key.pkg)
        case .dropDrag(let drag):
            guard streams[drag.stream]?.key == key else { return }
            dropDragged(drag, key: key)
        case .welcome, .reject, .attach, .detach, .raise, .close, .retitle, .still, .resizeAck,
            .setContentSize, .sessionState, .settingsSync, .ping, .shutdown, .menuState,
            .pageFrontReply, .continueOnPhoneRefused, .dropPill, .dropFailure, .clipImageDone,
            .iconUpdate:
            // Host → shim messages: a shim never sends them.
            break
        }
    }

    private func helloReceived(_ hello: WindowHostHello, on connection: WindowHostSocketConnection) {
        let key = Key(deviceId: hello.deviceId, pkg: hello.pkg)
        // One hello per connection.
        guard boundKey(of: connection) == nil else {
            connection.close()
            return
        }
        let existing = connected[key]
        let reason = WindowHostHelloCheck.reason(
            hello: hello, peerPid: connection.peerPid, peerExecutable: connection.peerExecutable,
            bundle: bundle(key), alreadyConnected: existing.map { !$0.isClosed } ?? false,
            shuttingDown: shuttingDown)
        if let reason {
            refuse(connection, reason: reason, key: key)
            return
        }
        connected[key] = connection
        lastSessionState[key] = nil
        lastSettings[key] = nil
        lastMenuState[key] = nil
        drive(key, .hello(pid: connection.peerPid, now: ProcessInfo.processInfo.systemUptime))
        // A shim other than the one this launch waits for (a person's launch
        // racing the host's) is not bound.
        guard case .connected(let pid, _, _, _) = machines[key]?.state, pid == connection.peerPid else {
            connected[key] = nil
            refuse(connection, reason: .badToken, key: nil)
            return
        }
    }

    /// `reject` on this connection, written before it closes. The machine
    /// hears the refusal when it waits for this key's hello.
    private func refuse(_ connection: WindowHostSocketConnection, reason: WindowHostRejectReason, key: Key?) {
        Log.app.notice("window host: refused a shim (\(reason.rawValue, privacy: .public))")  // log-ok: a closed token
        if let key, machines[key] != nil {
            drive(key, .helloRejected(reason: reason), subject: connection)
        }
        guard !connection.isClosed else { return }
        connection.send(.reject(WindowHostReject(reason: reason)))
        connection.flushAndClose()
    }

    /// `window.openedAck`: the shim's window exists. In one step under the
    /// lock the buffered GOP is written ahead of every live frame and the
    /// stream goes live; one IDR is asked for when the buffer had no
    /// decodable start.
    private func openedAck(stream: UInt32, key: Key, on connection: WindowHostSocketConnection) {
        guard streams[stream]?.key == key else { return }
        lock.lock()
        guard var route = routes[stream], route.connection === connection, !route.live else {
            lock.unlock()
            return
        }
        let buffer = buffers.removeValue(forKey: stream)
        route.live = true
        routes[stream] = route
        let snapshot = buffer?.snapshot
        if let snapshot {
            connection.send(.videoConfig(stream: stream, picture: snapshot.picture, config: snapshot.config))
            for frame in snapshot.frames {
                connection.send(
                    .videoData(
                        stream: stream, seq: frame.seq, receivedAtUs: frame.receivedAtUs, frame: frame.frame))
            }
        }
        lock.unlock()
        if snapshot == nil || snapshot?.frames.isEmpty == true || buffer?.needsKeyframe == true {
            requestKeyframe(stream)
        }
    }

    /// `0x05`: the shim already applied WIN-15's chord rules and the
    /// frozen-mode rule; the host re-stamps the stream and sends it on the
    /// session exactly as the in-process `InputMapper` would.
    private func input(stream: UInt32, event: WindowHostInputEvent, from connection: WindowHostSocketConnection) {
        guard let key = boundKey(of: connection), streams[stream]?.key == key else { return }
        manager.onPersonInput?(stream)
        switch event {
        case .touch(let value): manager.session.touch(value, stream: stream)
        case .scroll(let value): manager.session.scroll(value, stream: stream)
        case .hover(let value): manager.session.hover(value, stream: stream)
        case .key(let value): manager.session.key(value, stream: stream)
        case .text(let value): manager.session.text(stream: stream, text: value)
        case .nav(let code): manager.session.nav(stream: stream, action: WindowHostNav.action(for: code))
        }
    }

    private func streamControl(_ control: WindowHostStreamControl, key: Key) {
        switch control.controlType {
        case .windowKeyframe:
            requestKeyframe(control.stream)
        case .windowPause:
            manager.session.pauseWindow(stream: control.stream)
        case .windowResume:
            manager.session.resumeWindow(stream: control.stream)
        case .windowContinueOnPhone:
            manager.session.releaseTask(stream: control.stream)
        case .windowPageFront:
            // The reply finds this window by the host's seq (WIN-84).
            let seq = manager.nextPageFrontSeq()
            pageFrontRequests[seq] = control.stream
            manager.session.requestFrontPage(stream: control.stream, seq: seq)
        case .windowOpenAdditional:
            manager.openAdditional(pkg: key.pkg, deviceId: key.deviceId)
        case .windowFocused:
            manager.noteKey(control.stream)
            manager.noteFront(control.stream)
        case .windowResigned:
            manager.noteKeyLost(control.stream)
        default:
            break
        }
    }

    /// ⌘V in a shim's window: the host reads its own pasteboard, exactly as
    /// the in-process ⌘V does (`PasteIntentResolution`). Nothing read here is
    /// logged.
    private func paste(_ intent: WindowHostPasteIntent, key: Key, on connection: WindowHostSocketConnection) {
        let stream = intent.stream
        manager.onPersonInput?(stream)
        switch PasteIntentResolution.resolve(pasteboard, share: intent.share) {
        case .none:
            return
        case .text(let text):
            manager.session.text(stream: stream, text: text)
        case .files(let files):
            manager.onFilesDropped?(files, key.pkg)
        case .image(let data, let mime):
            let id = ClipImageSend.nextId()
            pastes[id] = stream
            connection.send(.clipImageDone(WindowHostClipImageDone(stream: stream, id: id, phase: .started)))
            if ClipImageSend.run(data, mime: mime, session: manager.session, id: id, paste: true) {
                connection.send(.clipImageDone(WindowHostClipImageDone(stream: stream, id: id, phase: .sent)))
            } else {
                pastes[id] = nil
                connection.send(
                    .clipImageDone(WindowHostClipImageDone(stream: stream, id: id, phase: .failed, ok: false)))
            }
        case .shareImage(let data, let mime):
            // ⇧⌘V: the image becomes a file on the drop path (SHARE-16/17).
            let ext = mime.lowercased() == "image/jpeg" ? "jpg" : "png"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("contigua-paste-\(UUID().uuidString).\(ext)")
            guard (try? data.write(to: url)) != nil else { return }
            manager.onFilesDropped?([url], key.pkg)
        }
    }

    /// A drag's phase over a shim's window. Enter, update and exit are the
    /// shim's to draw; a drop's sources go to the host's drop path (SHARE-18).
    private func dropDragged(_ drag: WindowHostDropDrag, key: Key) {
        guard drag.phase == .drop else { return }
        let image = drag.imageData.map { data in
            DropImage(data: data, type: drag.mime.flatMap { UTType(mimeType: $0) } ?? .png)
        }
        let remote = drag.remote.flatMap(URL.init(string:)).flatMap { url in
            url.scheme == "http" || url.scheme == "https" ? url : nil
        }
        let sources = DropDrag(image: image, remote: remote)
        guard DropSourceOrder.choose(sources) != .none else { return }
        manager.onPersonInput?(drag.stream)
        manager.onDropDrag?(sources, key.pkg)
    }

    private func appControl(_ control: WindowHostAppControl, key: Key) {
        switch control.controlType {
        case .appReopen:
            manager.openOrRaise(pkg: key.pkg, deviceId: key.deviceId)
        case .appQuit:
            // Quit ↔ close: each window of the shim closes as the person's
            // close would, once, before its EOF arrives.
            let now = ProcessInfo.processInfo.systemUptime
            for stream in streams.filter({ $0.value.key == key }).keys.sorted() {
                manager.recordClose(stream, cause: .mac(.person))
                drive(key, .shimWindowClosed(stream: stream, now: now))
            }
        default:
            break
        }
    }

    /// The shim's own chrome choices go into the profile's defaults, because
    /// the shim's own domain is not the profile's. Only values the host
    /// understands are stored; the default density is no per-app override.
    private func storeChrome(_ state: WindowHostChromeStateMessage, key: Key) {
        let defaults = manager.profileDefaults
        let styleKey = WindowStyleStore.key(forPackage: key.pkg)
        if !key.pkg.isEmpty, !styleKey.isEmpty, WindowStyle(rawValue: state.style) != nil {
            defaults.set(state.style, forKey: styleKey)
        }
        if let onTopKey = KeepOnTopStore.key(forPackage: key.pkg), !onTopKey.isEmpty {
            defaults.set(state.onTop, forKey: onTopKey)
        }
        if let densityKey = WindowDensityStore.key(forPackage: key.pkg), !densityKey.isEmpty,
            state.density.isFinite, state.density > 0
        {
            if abs(state.density - manager.defaultDensity) < 0.0001 {
                defaults.removeObject(forKey: densityKey)
            } else {
                defaults.set(state.density, forKey: densityKey)
            }
        }
        if RevealDelay(rawValue: state.hideDelay) != nil {
            defaults.set(state.hideDelay, forKey: RevealDelay.key)
        }
    }

    private func connectionClosed(_ connection: WindowHostSocketConnection) {
        connections.removeAll { $0 === connection }
        guard let key = boundKey(of: connection) else { return }
        connected[key] = nil
        lastSessionState[key] = nil
        lastSettings[key] = nil
        lastMenuState[key] = nil
        lock.lock()
        for (stream, route) in routes where route.connection === connection {
            routes[stream] = Route(key: route.key, connection: nil, live: false)
        }
        lock.unlock()
        drive(key, .shimExited)
    }

    // MARK: The machine

    /// One event for one shim's machine, its actions run, and a `.gone`
    /// machine dropped so a later open starts again at `.idle` (B5).
    /// `subject` is the connection a refusal answers; `notifyShim: false`
    /// keeps the machine's `.detach` from reaching a shim that already knows.
    private func drive(
        _ key: Key, _ event: WindowHostServerMachine.Event, notifyShim: Bool = true,
        subject: WindowHostSocketConnection? = nil
    ) {
        var machine = machines[key] ?? WindowHostServerMachine()
        let actions = machine.handle(event)
        machines[key] = machine
        perform(actions, key: key, notifyShim: notifyShim, subject: subject)
        if machines[key]?.state == .gone { forget(key) }
    }

    /// A shim's lifecycle ended: its machine, launch and connection go, and
    /// nothing of its streams stays in the server.
    private func forget(_ key: Key) {
        machines[key] = nil
        launches[key] = nil
        lastSessionState[key] = nil
        lastSettings[key] = nil
        lastMenuState[key] = nil
        if let connection = connected.removeValue(forKey: key) { connection.close() }
        let ended = streams.filter { $0.value.key == key }.map(\.key)
        for stream in ended { streams[stream] = nil }
        pageFrontRequests = pageFrontRequests.filter { !ended.contains($0.value) }
        pastes = pastes.filter { !ended.contains($0.value) }
        // A4: the process is gone, so its bundle may be rebuilt now.
        rebuildPendingIcon(key)
        lock.lock()
        for (stream, route) in routes where route.key == key {
            routes[stream] = nil
            buffers[stream] = nil
        }
        lock.unlock()
    }

    private func perform(
        _ actions: [WindowHostServerMachine.Action], key: Key, notifyShim: Bool,
        subject: WindowHostSocketConnection?
    ) {
        for action in actions {
            switch action {
            case .bufferStream(let stream):
                lock.lock()
                if routes[stream] == nil { routes[stream] = Route(key: key, connection: nil, live: false) }
                if buffers[stream] == nil { buffers[stream] = WindowHostGopBuffer() }
                lock.unlock()
            case .ensureShim:
                ensureShim(key: key)
            case .sendWelcome:
                sendWelcome(key: key)
            case .attach(let stream):
                sendAttach(stream: stream, key: key)
            case .sendReject(let reason):
                (subject ?? connected[key])?.send(.reject(WindowHostReject(reason: reason)))
            case .closeConnection:
                (subject ?? connected[key])?.flushAndClose()
            case .hostInProcess(let streams):
                fallbackToInProcess(streams: streams, key: key)
            case .detach(let stream):
                guard notifyShim else { continue }
                connected[key]?.send(.detach(WindowHostDetach(stream: stream, reason: "closed")))
            case .closePhoneStream(let stream):
                closePhoneStream(stream)
            case .closePhoneStreams(let streams):
                for stream in streams {
                    manager.recordClose(stream, cause: .mac(.person))  // MCP-52: quit ↔ close
                    closePhoneStream(stream)
                }
            case .ping:
                pingSeq += 1
                connected[key]?.send(.ping(WindowHostPing(n: pingSeq)))
            case .pauseStreams(let streams):
                Log.video.notice(
                    "window host: a shim stopped answering; paused \(streams.count, privacy: .public) stream(s)")  // log-ok: a count
                for stream in streams { manager.session.pauseWindow(stream: stream) }
            case .resumeStreams(let streams):
                for stream in streams { manager.session.resumeWindow(stream: stream) }
            case .sendShutdown:
                connected[key]?.send(.shutdown(WindowHostShutdown()))
            case .stopLaunch:
                // The launch's callback is stale from now on.
                launches[key] = nil
            }
        }
    }

    /// The shim's window closed (or the shim went): the phone hears one
    /// `window.close`, and the manager forgets the stream without telling the
    /// shim again.
    private func closePhoneStream(_ stream: UInt32) {
        guard drop(stream: stream) != nil else { return }
        manager.session.closeWindow(stream: stream)
        manager.forgetRemoteWindow(stream: stream)
    }

    private func ensureShim(key: Key) {
        launchSerial += 1
        let serial = launchSerial
        launches[key] = serial
        noteLaunchIcon(key)
        launch(key) { [weak self] pid in
            MainActor.assumeIsolated {
                guard let self, self.launches[key] == serial else { return }
                self.launches[key] = nil
                if let pid {
                    self.drive(key, .launched(pid: Int32(pid), now: ProcessInfo.processInfo.systemUptime))
                } else {
                    Log.app.notice("window host: a shim did not launch")  // log-ok: a state only
                    self.drive(key, .launchFailed)
                }
            }
        }
    }

    /// Production's launch: build the bundle with the best cached icon (or
    /// rebuild a stale one) and open it in remote mode.
    private func launchShim(key: Key, launched: @escaping (Int?) -> Void) {
        let existing = dockApps.records().first { $0.deviceId == key.deviceId && $0.pkg == key.pkg }
        let label = manager.appLabel(for: key.pkg)
        if existing != nil {
            dockApps.relaunchRemote(
                deviceId: key.deviceId, pkg: key.pkg, label: label, phoneName: manager.phoneName,
                launched: launched)
        } else {
            let spec = DockShimSpec(
                deviceId: key.deviceId, pkg: key.pkg, label: label, phoneName: manager.phoneName,
                profile: profile, hostPath: hostPath, origins: .window)
            dockApps.launchRemote(spec, launched: launched)
        }
    }

    /// A4: a shim launched before the 1296 px icon was cached wears the Deck's
    /// icon or the plate; it upgrades when the icon arrives.
    func noteLaunchIcon(_ key: Key) {
        if !hasDockIcon(key), pendingIconRebuild[key] == nil {
            pendingIconRebuild[key] = false
        }
    }

    private func sendWelcome(key: Key) {
        guard let connection = connected[key] else { return }
        let state = sessionState()
        let sync = settings(key: key)
        connection.send(
            .welcome(
                WindowHostWelcome(
                    hostPid: Int32(ProcessInfo.processInfo.processIdentifier),
                    phoneName: manager.phoneName, online: !manager.linkIsDown,
                    linkPhase: manager.linkPhase.token, maxWindows: manager.maxWindows)))
        connection.send(.sessionState(state))
        connection.send(.settingsSync(sync))
        let menu = menuState(key)
        connection.send(.menuState(menu))
        lastSessionState[key] = state
        lastSettings[key] = sync
        lastMenuState[key] = menu
        // A4: reconcile the bundle on disk so a Dock icon that arrived while
        // the shim launched, a manual launch of an older bundle, or a previously
        // skipped rebuild shows live now and stays armed until rebuilt.
        if bundleHasDockIcon(key) {
            pendingIconRebuild[key] = nil
        } else if pendingIconRebuild[key] == nil {
            pendingIconRebuild[key] = hasDockIcon(key)
        } else if hasDockIcon(key) {
            pendingIconRebuild[key] = true
        }
        if pendingIconRebuild[key] == true, let png = dockIconPNG(key),
            let update = WindowHostIconUpdate(pngData: png)
        {
            connection.send(.iconUpdate(update))
        }
    }

    private func sessionState() -> WindowHostSessionState {
        WindowHostSessionState(
            linkPhase: manager.linkPhase.token, phoneName: manager.phoneName,
            maxWindows: manager.maxWindows, online: !manager.linkIsDown)
    }

    private func settings(key: Key) -> WindowHostSettingsSync {
        WindowHostSettingsSync(
            defaultDensity: manager.defaultDensity,
            pkgDensity: manager.densityStore.override(forKey: WindowDensityStore.key(forPackage: key.pkg)),
            showTouches: manager.showTouches, revealDelay: manager.revealDelay.rawValue,
            hover: manager.hoverEnabled, secondaryClick: manager.secondaryClick.rawValue,
            streamStrategy: manager.streamStrategy.wireValue)
    }

    /// `window.attach`: the shim makes the window. Its video keeps buffering
    /// until the shim's `window.openedAck`.
    private func sendAttach(stream: UInt32, key: Key) {
        guard let info = streams[stream], let connection = connected[key] else { return }
        let defaults = manager.profileDefaults
        let attach = WindowHostAttach(
            stream: stream, kind: .app, pkg: key.pkg, activity: info.activity, deviceId: key.deviceId,
            title: info.title, label: info.label,
            style: defaults.string(forKey: WindowStyleStore.key(forPackage: key.pkg)) ?? "",
            density: manager.densityStore.override(forKey: WindowDensityStore.key(forPackage: key.pkg))
                ?? manager.defaultDensity,
            onTop: manager.keepOnTopStore.isOn(forKey: KeepOnTopStore.key(forPackage: key.pkg)),
            key: info.keyWindow, agent: info.agent, phoneName: manager.phoneName,
            online: !manager.linkIsDown, linkPhase: manager.linkPhase.token,
            maxWindows: manager.maxWindows, phoneWidth: manager.phone?.screenWidth ?? 0,
            phoneHeight: manager.phone?.screenHeight ?? 0,
            phoneDpi: Double(manager.phone?.screenDpi ?? 0),
            streamStrategy: manager.streamStrategy.wireValue)
        connection.attach(stream: stream)
        lock.lock()
        routes[stream] = Route(key: key, connection: connection, live: false)
        lock.unlock()
        connection.send(.attach(attach))
    }

    /// The shim never came (or did not launch): the windows open in
    /// `Contigua.app` instead, from their buffered GOP. The phone already has
    /// the streams open, so nothing is sent to it but a keyframe request
    /// where the buffer has no decodable start.
    private func fallbackToInProcess(streams pending: [UInt32], key: Key) {
        var snapshots: [UInt32: WindowHostGopBuffer.Snapshot] = [:]
        var needsKeyframe: Set<UInt32> = []
        lock.lock()
        for stream in pending {
            let buffer = buffers.removeValue(forKey: stream)
            routes[stream] = nil
            if let snapshot = buffer?.snapshot { snapshots[stream] = snapshot }
            if buffer?.snapshot == nil || buffer?.hasKeyframe != true || buffer?.needsKeyframe == true {
                needsKeyframe.insert(stream)
            }
        }
        lock.unlock()
        for stream in pending { streams[stream] = nil }
        launches[key] = nil
        Log.video.notice("window host: no shim in time; opening \(pending.count, privacy: .public) in process")  // log-ok: a count
        manager.hostRemoteStreamsInProcess(streams: pending, snapshots: snapshots)
        for stream in pending.sorted() where needsKeyframe.contains(stream) { requestKeyframe(stream) }
    }

    private func connection(for stream: UInt32) -> WindowHostSocketConnection? {
        lock.lock()
        defer { lock.unlock() }
        return routes[stream]?.connection
    }
}

extension PhoneLinkPhase {
    var token: String {
        switch self {
        case .up: return "up"
        case .reconnecting: return "reconnecting"
        case .offline: return "offline"
        }
    }
}
