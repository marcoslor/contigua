// The host's end of WindowHostWire v1 (docs/PROTOCOL.md §"Local: window host"):
// one listener per profile, one `WindowHostServerMachine` and GOP buffer per
// `(deviceId, pkg)` shim, and the bounded writer each connection owns.
//
// A remote app window's stream is allocated by `WindowManager` exactly as an
// in-process one: the phone's `window.open` goes out immediately and the shim
// is built and launched in parallel. The phone's first GOP waits in
// `WindowHostGopBuffer` until the shim attaches, so the window starts from a
// decodable point (docs/design/window-host.md §"Host GOP buffer").
//
// Video is forwarded from the session's queue without a main-thread hop; the
// control path (hello, attach, ping) runs on main because it reads the
// profile's settings and the window set.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import Foundation

/// One phone app's shim: its machine, its connection and its streams.
final class WindowHostServer {
    struct Key: Hashable {
        var deviceId: String
        var pkg: String
    }

    private struct Stream {
        var key: Key
        var title: String
        var label: String
        var keyWindow: Bool
        var agent: Bool
    }

    let path: String
    private unowned let manager: WindowManager
    private let dockApps: DockApps
    private let profile: Profile
    private let hostPath: String

    private var listener: WindowHostSocketListener?
    private var connections: [WindowHostSocketConnection] = []
    private var machines: [Key: WindowHostServerMachine] = [:]
    private var buffers: [UInt32: WindowHostGopBuffer] = [:]
    private var streams: [UInt32: Stream] = [:]
    private var attachedStreams: [Key: Set<UInt32>] = [:]
    private var pingTimer: Timer?
    private var pingSeq: UInt64 = 0
    private var shuttingDown = false

    /// Guards the video path (session queue) against the main-thread control
    /// path: the buffers and the stream set.
    private let lock = NSLock()
    private var pendingKeys: [UInt32: Key] = [:]

    init(
        manager: WindowManager, dockApps: DockApps, profile: Profile, hostPath: String,
        profileSupportDir: String
    ) {
        self.manager = manager
        self.dockApps = dockApps
        self.profile = profile
        self.hostPath = hostPath
        path = WindowHostSocketPath.path(profileSupportDir: profileSupportDir)
    }

    // MARK: Lifecycle

    func start() throws {
        guard listener == nil else { return }
        let listener = WindowHostSocketListener(
            path: path,
            authorize: WindowHostSocketListener.shimAuthorizer(folder: dockApps.folder.path),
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
                        MainActor.assumeIsolated { self?.input(stream: stream, event: event) }
                    }
                case .videoConfig, .videoData, .videoChunkIncomplete:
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
                    MainActor.assumeIsolated { self?.manager.session.requestKeyframe(stream: stream) }
                }
            })
        try listener.start()
        self.listener = listener
        let timer = Timer(timeInterval: WindowHostServerMachine.pingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pingTimer = timer
    }

    func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        pingTimer?.invalidate()
        pingTimer = nil
        let now = ProcessInfo.processInfo.systemUptime
        for key in machines.keys {
            let actions = machines[key]?.handle(.hostShutdown(now: now)) ?? []
            perform(actions, key: key)
        }
        listener?.stop()
        listener = nil
        for connection in connections { connection.close() }
        connections.removeAll()
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        for key in machines.keys {
            let actions = machines[key]?.handle(.pingTick(now: now)) ?? []
            perform(actions, key: key)
        }
    }

    // MARK: Opening a stream

    /// A remote app window's stream: buffer its video, launch the shim (or
    /// attach to the running one) and tell the phone nothing else.
    func open(
        stream: UInt32, pkg: String, activity: String?, deviceId: String, label: String,
        title: String, key: Bool, agent: Bool
    ) {
        let shimKey = Key(deviceId: deviceId, pkg: pkg)
        streams[stream] = Stream(key: shimKey, title: title, label: label, keyWindow: key, agent: agent)
        lock.lock()
        pendingKeys[stream] = shimKey
        lock.unlock()
        var machine = machines[shimKey] ?? WindowHostServerMachine()
        let actions = machine.handle(.openStream(stream: stream, now: ProcessInfo.processInfo.systemUptime))
        machines[shimKey] = machine
        perform(actions, key: shimKey)
    }

    /// The phone's first GOP arrived for a stream whose shim may not exist yet:
    /// buffer it, and forward it once the shim is attached.
    func videoConfig(stream: UInt32, config: VideoConfig, picture: PictureRect) {
        lock.lock()
        var buffer = buffers[stream] ?? WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        buffers[stream] = buffer
        lock.unlock()
        if let connection = connection(for: stream) {
            connection.send(.videoConfig(stream: stream, picture: picture, config: config))
        }
    }

    func videoFrame(stream: UInt32, frame: VideoFrameData, seq: UInt64, receivedAtUs: UInt64) {
        lock.lock()
        var buffer = buffers[stream] ?? WindowHostGopBuffer()
        let outcome = buffer.append(frame, seq: seq, receivedAtUs: receivedAtUs)
        buffers[stream] = buffer
        let key = pendingKeys[stream]
        lock.unlock()
        let wire = WindowHostFrame.videoData(
            stream: stream, seq: seq, receivedAtUs: receivedAtUs, frame: frame)
        if let connection = connection(for: stream) {
            connection.send(wire)
            return
        }
        // Still pending: a buffer that overflowed needs one IDR.
        if outcome == .overflowed, key != nil {
            manager.session.requestKeyframe(stream: stream)
        }
    }

    func videoChunkIncomplete(stream: UInt32) {
        lock.lock()
        var buffer = buffers[stream] ?? WindowHostGopBuffer()
        buffer.noteChunkIncomplete()
        buffers[stream] = buffer
        lock.unlock()
        connection(for: stream)?.send(.videoChunkIncomplete(stream: stream))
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

    /// The phone ended the stream: the shim closes that window, no echo back.
    func detach(stream: UInt32) {
        let shimKey = streams[stream]?.key
        connection(for: stream)?.detach(stream: stream)
        connection(for: stream)?.send(.detach(WindowHostDetach(stream: stream, reason: "closed")))
        streams[stream] = nil
        lock.lock()
        buffers[stream] = nil
        pendingKeys[stream] = nil
        lock.unlock()
        guard let shimKey, var machine = machines[shimKey] else { return }
        let actions = machine.handle(.detachStream(stream: stream, now: ProcessInfo.processInfo.systemUptime))
        machines[shimKey] = machine
        perform(actions, key: shimKey)
    }

    /// Close every window of one shim as the person would (Close All, quit).
    func close(stream: UInt32) {
        connection(for: stream)?.send(.close(WindowHostClose(stream: stream)))
    }

    func closeAll() {
        for stream in streams.keys { close(stream: stream) }
    }

    func isRemote(stream: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingKeys[stream] != nil
    }

    // MARK: Connections and the handshake

    private func adopt(_ connection: WindowHostSocketConnection) {
        connections.append(connection)
    }

    private func receive(_ data: Data, from connection: WindowHostSocketConnection) {
        guard let control = try? WindowHostControl.decode(data) else {
            connection.close()
            return
        }
        switch control {
        case .hello(let hello):
            helloReceived(hello, on: connection)
        case .pong(let pong):
            pongReceived(pong, on: connection)
        case .openedAck(let ack):
            connection.attach(stream: ack.stream)
            drain(stream: ack.stream, to: connection)
        case .windowClosed(let closed):
            windowClosedByPerson(closed, on: connection)
        case .streamControl(let control):
            streamControl(control, on: connection)
        case .occluded(let occluded):
            // Occlusion is the shim's pause rule: pause or resume its stream.
            if occluded.occluded {
                manager.session.pauseWindow(stream: occluded.stream)
            } else {
                manager.session.resumeWindow(stream: occluded.stream)
            }
        case .resize(let resize):
            manager.session.resizeWindow(
                stream: resize.stream, width: resize.w, height: resize.h,
                dpi: resize.density)
        case .frameDiscarded(let discarded):
            Log.video.info(
                "window host: stream \(discarded.stream, privacy: .public) discarded \(discarded.count, privacy: .public)"
            )  // log-ok: ids and counts
        case .chromeState(let state):
            storeChrome(state)
        case .appControl(let app):
            appControl(app, on: connection)
        case .welcome, .reject, .attach, .detach, .raise, .close, .retitle, .still, .resizeAck,
            .setContentSize, .sessionState, .settingsSync, .ping, .shutdown:
            break
        }
    }

    private func helloReceived(_ hello: WindowHostHello, on connection: WindowHostSocketConnection) {
        let shimKey = Key(deviceId: hello.deviceId, pkg: hello.pkg)
        let token = dockApps.records()
            .first { $0.deviceId == hello.deviceId && $0.pkg == hello.pkg }?.token
        let reason: WindowHostRejectReason?
        if hello.v != WindowHostProtocol.version {
            reason = .badVersion
        } else if Int(hello.pid) != Int(connection.peerPid) {
            reason = .badToken
        } else if token == nil {
            reason = .unknownBundle
        } else if !DockToken.matches(message: hello.token, stored: token) {
            reason = .badToken
        } else if shuttingDown {
            reason = .shuttingDown
        } else {
            reason = nil
        }
        if let reason {
            Log.app.notice("window host: refused a shim (\(reason.rawValue, privacy: .public))")  // log-ok: a closed token
            connection.send(.reject(WindowHostReject(reason: reason)))
            var machine = machines[shimKey] ?? WindowHostServerMachine()
            let actions = machine.handle(.helloRejected(reason: reason))
            machines[shimKey] = machine
            perform(actions, key: shimKey)
            connection.close()
            return
        }
        connected[shimKey] = connection
        var machine = machines[shimKey] ?? WindowHostServerMachine()
        let actions = machine.handle(
            .hello(pid: Int32(connection.peerPid), now: ProcessInfo.processInfo.systemUptime))
        machines[shimKey] = machine
        perform(actions, key: shimKey)
    }

    /// The connection each connected shim key owns.
    private var connected: [Key: WindowHostSocketConnection] = [:]

    /// `0x05`: the shim already applied WIN-15's chord rules and the
    /// frozen-mode rule; the host re-stamps the stream and sends it on the
    /// session exactly as the in-process `InputMapper` would.
    private func input(stream: UInt32, event: WindowHostInputEvent) {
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

    private func pongReceived(_ pong: WindowHostPong, on connection: WindowHostSocketConnection) {
        guard let key = connected.first(where: { $0.value === connection })?.key,
            var machine = machines[key]
        else { return }
        let actions = machine.handle(.pong(now: ProcessInfo.processInfo.systemUptime))
        machines[key] = machine
        perform(actions, key: key)
    }

    private func windowClosedByPerson(
        _ closed: WindowHostWindowClosed,
        on connection: WindowHostSocketConnection
    ) {
        guard let key = connected.first(where: { $0.value === connection })?.key,
            var machine = machines[key]
        else { return }
        let actions = machine.handle(
            .shimWindowClosed(stream: closed.stream, now: ProcessInfo.processInfo.systemUptime))
        machines[key] = machine
        perform(actions, key: key)
    }

    private func streamControl(
        _ control: WindowHostStreamControl,
        on connection: WindowHostSocketConnection
    ) {
        switch control.controlType {
        case .windowKeyframe:
            manager.session.requestKeyframe(stream: control.stream)
        case .windowPause:
            manager.session.pauseWindow(stream: control.stream)
        case .windowResume:
            manager.session.resumeWindow(stream: control.stream)
        case .windowContinueOnPhone:
            manager.session.releaseTask(stream: control.stream)
        case .windowPageFront:
            manager.session.requestFrontPage(stream: control.stream, seq: manager.nextPageFrontSeq())
        case .windowOpenAdditional:
            if let stream = streams[control.stream] {
                manager.openAdditional(pkg: stream.key.pkg, deviceId: stream.key.deviceId)
            }
        case .windowFocused:
            manager.noteKey(control.stream)
            manager.noteFront(control.stream)
        case .windowResigned:
            manager.noteKeyLost(control.stream)
        default:
            break
        }
    }

    private func appControl(
        _ control: WindowHostAppControl,
        on connection: WindowHostSocketConnection
    ) {
        guard let key = connected.first(where: { $0.value === connection })?.key else { return }
        switch control.controlType {
        case .appReopen:
            manager.openOrRaise(pkg: key.pkg, deviceId: key.deviceId)
        case .appQuit:
            let keyStreams = streams.filter { $0.value.key == key }.keys
            for stream in keyStreams {
                manager.recordClose(stream, cause: .mac(.person))
                manager.session.closeWindow(stream: stream)
                manager.remove(stream: stream)
            }
        default:
            break
        }
    }

    /// The shim's own chrome choices go into the profile's defaults, because
    /// the shim's own domain is not the profile's.
    private func storeChrome(_ state: WindowHostChromeStateMessage) {
        guard let stream = streams[state.stream] else { return }
        let defaults = manager.profileDefaults
        defaults.set(state.style, forKey: WindowStyleStore.key(forPackage: stream.key.pkg))
        defaults.set(state.onTop, forKey: KeepOnTopStore.key(forPackage: stream.key.pkg) ?? "")
        defaults.set(state.density, forKey: WindowDensityStore.key(forPackage: stream.key.pkg) ?? "")
        defaults.set(state.hideDelay, forKey: RevealDelay.key)
    }

    private func connectionClosed(_ connection: WindowHostSocketConnection) {
        connections.removeAll { $0 === connection }
        guard let key = connected.first(where: { $0.value === connection })?.key else { return }
        connected[key] = nil
        var machine = machines[key] ?? WindowHostServerMachine()
        let actions = machine.handle(.shimExited)
        machines[key] = machine
        perform(actions, key: key)
    }

    // MARK: Actions

    private func perform(_ actions: [WindowHostServerMachine.Action], key: Key) {
        for action in actions {
            switch action {
            case .bufferStream(let stream):
                lock.lock()
                if buffers[stream] == nil { buffers[stream] = WindowHostGopBuffer() }
                pendingKeys[stream] = key
                lock.unlock()
            case .ensureShim:
                ensureShim(key: key)
            case .sendWelcome:
                sendWelcome(key: key)
            case .attach(let stream):
                sendAttach(stream: stream, key: key)
            case .sendReject(let reason):
                connected[key]?.send(.reject(WindowHostReject(reason: reason)))
            case .closeConnection:
                connected[key]?.close()
            case .hostInProcess(let streams):
                fallbackToInProcess(streams: streams, key: key)
            case .detach(let stream):
                connected[key]?.send(.detach(WindowHostDetach(stream: stream, reason: "closed")))
            case .closePhoneStream(let stream):
                manager.session.closeWindow(stream: stream)
                manager.remove(stream: stream)
            case .closePhoneStreams(let streams):
                for stream in streams {
                    manager.session.closeWindow(stream: stream)
                    manager.remove(stream: stream)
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
                break
            }
        }
    }

    private func ensureShim(key: Key) {
        let existing = dockApps.records().first { $0.deviceId == key.deviceId && $0.pkg == key.pkg }
        let spec = DockShimSpec(
            deviceId: key.deviceId, pkg: key.pkg, label: manager.appLabel(for: key.pkg),
            phoneName: manager.phoneName, profile: profile, hostPath: hostPath,
            origins: existing?.origins.union(.window) ?? .window)
        let now = ProcessInfo.processInfo.systemUptime
        let work: (@escaping (Int?) -> Void) -> Void = { [weak self] launched in
            guard let self else { return }
            if existing != nil {
                self.dockApps.relaunchRemote(
                    deviceId: key.deviceId, pkg: key.pkg, label: spec.label,
                    phoneName: self.manager.phoneName, launched: launched)
            } else {
                self.dockApps.launchRemote(spec, launched: launched)
            }
        }
        work { [weak self] pid in
            guard let self, let pid else { return }
            MainActor.assumeIsolated {
                guard var machine = self.machines[key] else { return }
                let actions = machine.handle(.launched(pid: Int32(pid), now: now))
                self.machines[key] = machine
                self.perform(actions, key: key)
            }
        }
    }

    private func sendWelcome(key: Key) {
        guard let connection = connected[key] else { return }
        let info = welcome(key: key)
        connection.send(.welcome(info))
        connection.send(.sessionState(sessionState(key: key)))
        connection.send(.settingsSync(settings(key: key)))
    }

    private func welcome(key: Key) -> WindowHostWelcome {
        WindowHostWelcome(
            hostPid: Int32(ProcessInfo.processInfo.processIdentifier),
            phoneName: manager.phoneName, online: !manager.linkIsDown,
            linkPhase: manager.linkPhase.token, maxWindows: manager.maxWindows)
    }

    private func sessionState(key: Key) -> WindowHostSessionState {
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

    private func sendAttach(stream: UInt32, key: Key) {
        guard let info = streams[stream], let connection = connected[key] else { return }
        let defaults = manager.profileDefaults
        let attach = WindowHostAttach(
            stream: stream, kind: .app, pkg: key.pkg, activity: nil, deviceId: key.deviceId,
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
        connection.send(.attach(attach))
        attachedStreams[key, default: []].insert(stream)
        connection.attach(stream: stream)
        lock.lock()
        pendingKeys[stream] = nil
        lock.unlock()
        drain(stream: stream, to: connection)
    }

    /// A newly attached shim gets the buffered GOP, and one IDR if the buffer
    /// had none.
    private func drain(stream: UInt32, to connection: WindowHostSocketConnection) {
        lock.lock()
        let snapshot = buffers[stream]?.snapshot
        let needsKeyframe = buffers[stream]?.needsKeyframe ?? false
        lock.unlock()
        guard let snapshot else {
            if needsKeyframe { manager.session.requestKeyframe(stream: stream) }
            return
        }
        connection.send(.videoConfig(stream: stream, picture: snapshot.picture, config: snapshot.config))
        for frame in snapshot.frames {
            connection.send(
                .videoData(
                    stream: stream, seq: frame.seq,
                    receivedAtUs: frame.receivedAtUs, frame: frame.frame))
        }
        if needsKeyframe || snapshot.frames.isEmpty { manager.session.requestKeyframe(stream: stream) }
    }

    /// The shim never came: the window opens in `Contigua.app` instead and the
    /// buffered GOP replays into it, so the picture is not lost.
    private func fallbackToInProcess(streams pending: [UInt32], key: Key) {
        var snapshots: [UInt32: WindowHostGopBuffer.Snapshot] = [:]
        lock.lock()
        for stream in pending {
            if let snapshot = buffers[stream]?.snapshot { snapshots[stream] = snapshot }
            pendingKeys[stream] = nil
            buffers[stream] = nil
        }
        lock.unlock()
        machines[key] = WindowHostServerMachine()
        Log.video.notice("window host: no hello in time; opening \(pending.count, privacy: .public) in process")  // log-ok: a count
        manager.hostRemoteStreamsInProcess(streams: pending, snapshots: snapshots)
    }

    private func connection(for stream: UInt32) -> WindowHostSocketConnection? {
        lock.lock()
        let key = pendingKeys[stream] ?? streams[stream]?.key
        lock.unlock()
        guard let key else { return nil }
        return connected[key]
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
