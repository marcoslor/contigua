// The shim's window-host client (docs/design/window-host.md §"The split"):
// connect to `<profileSupportDir>/windowhost.sock`, say `hello`, host the
// windows the host attaches, and answer every action of
// `WindowHostShimMachine` — a 1 s retry, the host launched after 2 s, the 30 s
// self-quit, the calm desktop (WIN-88/A2) and DOCK-19's EOF rule included.
//
// Video never touches the main actor: `0x02`/`0x03`/`0x04` go from the socket's
// I/O queue straight to the window's `VideoLayerView`, which already owns its
// own serial queue, stamped with the host's `seq` and `receivedAtUs`; only the
// stream's first frame hops to main, to lift the opening cover. Control
// messages hop to main, so a UI hang stops `pong` and the host's 5 s hang rule
// sees it. The process never exits with messages still queued: `exit` flushes
// the socket first, within a bound.

import AppKit
import ContiguaCore
import ImageIO
import os

private let shimLog = Logger(subsystem: "app.contigua.mac", category: "windowhost")

/// The shim's one socket, safe to write from the input path and from the
/// socket queue.
final class RemoteChannel: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: WindowHostSocketConnection?

    init() {}

    func attach(_ connection: WindowHostSocketConnection?) {
        lock.lock()
        self.connection = connection
        lock.unlock()
    }

    func send(_ frame: WindowHostFrame) {
        lock.lock()
        let current = connection
        let frameTap = self.frameTap
        lock.unlock()
        frameTap?(frame)
        current?.send(frame)
    }

    func send(_ control: WindowHostControl) {
        lock.lock()
        let current = connection
        let tap = self.tap
        lock.unlock()
        tap?(control)
        current?.send(control)
    }

    /// K2's view of every control message the shim sends.
    private var tap: (@Sendable (WindowHostControl) -> Void)?
    /// K2's view of every raw frame (including `0x05` input) the shim sends.
    private var frameTap: (@Sendable (WindowHostFrame) -> Void)?

    func setTap(_ tap: (@Sendable (WindowHostControl) -> Void)?) {
        lock.lock()
        self.tap = tap
        lock.unlock()
    }

    func setFrameTap(_ tap: (@Sendable (WindowHostFrame) -> Void)?) {
        lock.lock()
        self.frameTap = tap
        lock.unlock()
    }
}

/// The shim's video router: stream → window, off the main actor, so a
/// decoded frame never waits for a UI turn. Each frame keeps the host's wire
/// `seq` and `receivedAtUs` as the window's MCP-20 stamp, counts in the
/// window's stats, and the stream's first frame lifts the opening cover on
/// main, once.
final class RemoteVideoRouter: @unchecked Sendable {
    /// What the router needs of one window, captured on main when it opens.
    struct Target: @unchecked Sendable {
        let view: VideoLayerView
        let clock: FrameClockStore
        let stats: StreamStatsRecorder
        /// Main-thread work for the stream's first frame (the cover's end).
        let firstFrame: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var targets: [UInt32: Target] = [:]
    private var firstFrameSeen: Set<UInt32> = []

    func set(_ target: Target?, stream: UInt32) {
        lock.lock()
        if let target {
            targets[stream] = target
        } else {
            targets.removeValue(forKey: stream)
        }
        firstFrameSeen.remove(stream)
        lock.unlock()
    }

    func file(_ frame: WindowHostFrame) {
        switch frame {
        case .videoConfig(let stream, let picture, let config):
            guard let target = target(stream) else { return }
            target.stats.noteConfig(now: ProcessInfo.processInfo.systemUptime)
            target.view.configure(config, picture: picture)
        case .videoData(let stream, let seq, let receivedAtUs, let data):
            lock.lock()
            let target = targets[stream]
            let first = target != nil && firstFrameSeen.insert(stream).inserted
            lock.unlock()
            guard let target else { return }
            let now = ProcessInfo.processInfo.systemUptime
            target.stats.noteReceived(now: now, bytes: data.annexB.count)
            // The host's stamp, one clock for both processes (systemUptime).
            let at = receivedAtUs > 0 ? Double(receivedAtUs) / 1_000_000 : now
            let stamp = target.clock.note(seq: Int(clamping: seq), at: at)
            target.view.enqueue(data, stamp: stamp)
            if first {
                DispatchQueue.main.async(execute: target.firstFrame)  // gcd: one hop from the socket queue, once per stream
            }
        case .videoChunkIncomplete(let stream):
            target(stream)?.view.incompleteChunkedUnit()
        case .control, .inputEvent:
            break
        }
    }

    private func target(_ stream: UInt32) -> Target? {
        lock.lock()
        defer { lock.unlock() }
        return targets[stream]
    }
}

@MainActor
public final class WindowHostShimDriver: NSObject, NSApplicationDelegate {
    // MARK: Launch decision

    /// Whether this shim runs the remote window host: the host's own launch
    /// flag, the bundle's `PDRemoteWindowHost`, or a host that is listening
    /// on the socket right now. A socket file alone is not a host: one a
    /// crashed or flag-off host left behind refuses the connect, and the shim
    /// stays the legacy one.
    public nonisolated static func wantsRemoteHost(
        arguments: [String], socketPath: String,
        bundleFlag: Bool = Bundle.main.object(forInfoDictionaryKey: "PDRemoteWindowHost") as? Bool == true
    ) -> Bool {
        if arguments.contains("--remote-window-host") { return true }
        if bundleFlag { return true }
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        return WindowHostSocketClient.hostIsListening(path: socketPath)
    }

    public nonisolated static func socketPath(profileName: String) -> String {
        let profile = Profile(name: profileName) ?? .default
        return WindowHostSocketPath.path(profileSupportDir: profile.supportDirectoryUrl.path)
    }

    // MARK: State

    private let profileName: String
    private let deviceId: String
    private let pkg: String
    private let token: String
    private let label: String
    private let hostURL: URL?
    private let automatic: Bool
    private let socketPath: String
    let channel = RemoteChannel()
    private let video = RemoteVideoRouter()
    /// The shim's own defaults domain (its bundle's); the profile's are the
    /// host's, reached through `window.chromeState`.
    let chromeDefaults: UserDefaults

    // MARK: The menu bar and the Dock menu (MENU-17, WIN-26)

    /// The shim's key stream window, the same machine the host's bar reads.
    private(set) var menuKey = StreamMenuKeyMachine()
    /// The host's `menu.state` for this app.
    private(set) var menuState = WindowHostMenuState()
    private(set) var menuBar: ShimMenuBar?
    private var menuTimer: Timer?
    /// One of this shim's menus is open: a transient menu never pauses a stream.
    private(set) var menuTracking = false
    /// A4: the icon `icon.update` delivered, shown live.
    private(set) var liveIcon: NSImage?
    /// The cooperative activation a host-window item asks for (DOCK-10); K2
    /// replaces it.
    var yieldToHost: () -> Void = {}
    /// Whether this process's `NSApp.applicationIconImage` follows `icon.update`
    /// (K2 keeps the test runner's own icon).
    var appliesIcon = true

    private var machine = WindowHostShimMachine()
    private var connection: WindowHostSocketConnection?
    private var windows: [UInt32: AppWindowController] = [:]
    private var hosts: [UInt32: RemoteWindowHost] = [:]
    /// When the link dropped, on the uptime clock both processes share.
    private(set) var linkDownAt: TimeInterval?
    private var showTouchesValue: Bool?
    private var dockRows: [AppWindowMenuRow] = []
    private var attaches: [UInt32: WindowHostAttach] = [:]
    private var remoteClosing: Set<UInt32> = []
    private var retryTimer: Timer?
    private var hostWatch: DispatchSourceProcess?
    private var windowObservers: [UInt32: [NSObjectProtocol]] = [:]
    var windowObserverCount: Int { windowObservers.values.reduce(0) { $0 + $1.count } }
    private var discardCounts: [UInt32: Int] = [:]
    private var hostSeen = false

    private(set) var settings = WindowHostSettingsSync(
        defaultDensity: 1, pkgDensity: nil, showTouches: true, revealDelay: "short",
        hover: true, secondaryClick: "longPress", streamStrategy: MacStreamStrategy().wireValue)
    private(set) var sessionState = WindowHostSessionState(
        linkPhase: "up", phoneName: "", maxWindows: 4, online: true)
    private(set) var isShuttingDown = false

    var linkPhase: PhoneLinkPhase {
        switch sessionState.linkPhase {
        case "reconnecting": return .reconnecting
        case "offline": return .offline
        default: return .up
        }
    }

    // MARK: Entry

    /// Starts the driver and runs the app. Never returns.
    public static func run(arguments: [String]) {
        let info = Bundle.main.infoDictionary ?? [:]
        let driver = WindowHostShimDriver(info: info, arguments: arguments)
        NSApplication.shared.delegate = driver
        if Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.run()
    }

    private convenience init(info: [String: Any], arguments: [String]) {
        let profileName = info[DockMessage.plistProfile] as? String ?? Profile.defaultName
        self.init(
            deviceId: info[DockMessage.plistDeviceId] as? String ?? "",
            pkg: info[DockMessage.plistPackage] as? String ?? "",
            label: info[DockMessage.plistLabel] as? String ?? "",
            token: info[DockMessage.plistToken] as? String ?? "",
            profileName: profileName,
            hostURL: (info[DockMessage.plistHostPath] as? String).map { URL(fileURLWithPath: $0) },
            automatic: arguments.contains("--no-open"),
            socketPath: Self.socketPath(profileName: profileName),
            defaults: .standard)
        Profile.active = Profile(name: profileName) ?? .default
        yieldToHost = { [weak self] in
            guard let host = self?.runningHost() else { return }
            NSApp.yieldActivation(to: host)
        }
    }

    /// The driver's state without a launch (K2 builds one this way).
    init(
        deviceId: String, pkg: String, label: String, token: String, profileName: String,
        hostURL: URL?, automatic: Bool, socketPath: String, defaults: UserDefaults
    ) {
        self.deviceId = deviceId
        self.pkg = pkg
        self.label = label
        self.token = token
        self.profileName = profileName
        self.hostURL = hostURL
        self.automatic = automatic
        self.socketPath = socketPath
        chromeDefaults = defaults
        super.init()
    }

    // MARK: AppKit lifecycle

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !deviceId.isEmpty, !pkg.isEmpty else {
            NSApp.terminate(nil)
            return
        }
        hostSeen = runningHost() != nil
        if let host = runningHost() { watchHost(pid: host.processIdentifier) }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(hostTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        startRetry()
        startMenuBar(installs: true)
        apply(.start(automatic: automatic, hostSeen: hostSeen, now: Date().timeIntervalSince1970))
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { return true }
        apply(.reopen)
        return false
    }

    /// Files dropped on this app's Dock icon (SHARE-35).
    public func application(_ application: NSApplication, open urls: [URL]) {
        ShimFileDrop.send(urls, socket: ShimFileDrop.socket(profile: profileName))
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        apply(.appBecameActive)
    }

    public func applicationDidResignActive(_ notification: Notification) {
        apply(.appResignedActive)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        apply(.quitRequested)
        return .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        isShuttingDown = true
        apply(.quitRequested)
    }

    // MARK: Machine

    private func apply(_ event: WindowHostShimMachine.Event) {
        let before = machine.state
        let actions = machine.handle(event)
        if machine.state != before {
            shimLog.notice(
                "window host shim: \(String(describing: before), privacy: .public) -> \(String(describing: self.machine.state), privacy: .public)"
            )  // log-ok: state names only
        }
        for action in actions { perform(action) }
    }

    private func perform(_ action: WindowHostShimMachine.Action) {
        switch action {
        case .connect, .retryConnect:
            connectIfNeeded()
        case .launchHost:
            launchHost()
        case .sendHello:
            sendHello()
        case .openWindow(let stream):
            openWindow(stream: stream)
        case .sendOpenedAck(let stream):
            channel.send(.openedAck(WindowHostOpenedAck(stream: stream)))
        case .notifyHostWindowClosed(let stream):
            channel.send(.windowClosed(WindowHostWindowClosed(stream: stream, cause: .person)))
        case .closeWindow(let stream):
            closeWindowFromHost(stream: stream)
        case .notifyHostReopen:
            channel.send(.appControl(WindowHostAppControl(.appReopen)))
        case .sendQuit:
            channel.send(.appControl(WindowHostAppControl(.appQuit)))
        case .closeAllWindows:
            for window in windows.values { window.closeFromRemote(cause: .bulk) }
        case .exit(let code):
            // `app.quit` and a last `window.closed` reach the host before
            // the process goes: one bounded flush, then the exit.
            connection?.flushAndClose()
            exit(code)
        }
    }

    // MARK: Connecting

    private func startRetry() {
        retryTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply(.tick(now: Date().timeIntervalSince1970)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func connectIfNeeded() {
        guard connection == nil, machine.state.isConnectingOrAwaiting else { return }
        // The socket's callbacks run on its own queue; video goes straight to
        // the views and everything else hops to main.
        let router = video
        let connected = WindowHostSocketClient.connect(
            path: socketPath,
            onFrame: { [weak self] _, frame in
                switch frame {
                case .control:
                    DispatchQueue.main.async {  // gcd: the one hop control messages take
                        MainActor.assumeIsolated { self?.receive(frame) }
                    }
                case .inputEvent:
                    break
                case .videoConfig, .videoData, .videoChunkIncomplete:
                    router.file(frame)
                }
            },
            onClosed: { [weak self] _ in
                DispatchQueue.main.async {  // gcd: the machine runs on main
                    MainActor.assumeIsolated { self?.socketClosed() }
                }
            },
            onRequestKeyframe: { _ in })
        guard let connected else { return }
        connection = connected
        channel.attach(connected)
        apply(.socketConnected(now: Date().timeIntervalSince1970))
    }

    private func sendHello() {
        channel.send(
            .hello(
                WindowHostHello(
                    deviceId: deviceId, pkg: pkg, pid: Int32(ProcessInfo.processInfo.processIdentifier),
                    token: token, automatic: automatic, agent: false)))
    }

    private func socketClosed() {
        channel.attach(nil)
        connection = nil
        if case .exiting = machine.state { return }
        apply(.socketEOF)
    }

    // MARK: Host launch and watch (DOCK-19)

    private func launchHost() {
        guard let hostURL else { return }
        hostSeen = true
        if let running = runningHost() {
            watchHost(pid: running.processIdentifier)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--profile", profileName]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: hostURL, configuration: configuration) { [weak self] app, _ in
            guard let self, let app else { return }
            DispatchQueue.main.async {  // gcd: one main hop from the open callback
                MainActor.assumeIsolated { self.watchHost(pid: app.processIdentifier) }
            }
        }
    }

    private func runningHost() -> NSRunningApplication? {
        guard let hostURL else { return nil }
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL == hostURL.standardizedFileURL
        }
    }

    private func watchHost(pid: pid_t) {
        guard pid > 0 else { return }
        hostWatch?.cancel()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.hostWatch = nil
                self?.apply(.hostExited)
            }
        }
        hostWatch = source
        source.resume()
        if kill(pid, 0) != 0, errno == ESRCH { apply(.hostExited) }
    }

    @objc private func hostTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            let hostURL,
            app.bundleURL?.standardizedFileURL == hostURL.standardizedFileURL
        else { return }
        apply(.hostExited)
    }

    // MARK: Control frames

    private func receive(_ frame: WindowHostFrame) {
        guard case .control(let data) = frame else { return }
        guard let control = try? WindowHostControl.decode(data) else {
            shimLog.error("window host shim: a control frame did not decode")
            return
        }
        receiveControl(control)
    }

    /// One decoded host message, on main.
    func receiveControl(_ control: WindowHostControl) {
        switch control {
        case .welcome(let welcome):
            var state = sessionState
            state.phoneName = welcome.phoneName
            state.online = welcome.online
            state.linkPhase = welcome.linkPhase
            state.maxWindows = welcome.maxWindows
            applySessionState(state)
            watchHost(pid: welcome.hostPid)
            apply(.welcome(now: Date().timeIntervalSince1970))
        case .reject(let reject):
            shimLog.notice("window host shim: rejected \(reject.reason.rawValue, privacy: .public)")  // log-ok: a closed token
            apply(.rejected(reason: reject.reason))
        case .attach(let attach):
            attaches[attach.stream] = attach
            apply(.attach(stream: attach.stream))
        case .detach(let detach):
            apply(.detach(stream: detach.stream))
        case .raise(let raise):
            raiseWindow(stream: raise.stream, key: raise.key)
        case .close(let close):
            // As the person's close: the window goes and the host hears
            // `window.closed` (unlike `window.detach`, which is silent).
            windows[close.stream]?.window?.close()
        case .retitle(let message):
            retitle(stream: message.stream, title: message.title, label: message.label)
        case .still(let still):
            windows[still.stream]?.noteStill()
        case .resizeAck(let value):
            // The value that waited behind the phone's answer may go out now.
            windows[value.stream]?.resizeSettled()
        case .setContentSize(let value):
            windows[value.stream]?.setContentSize(NSSize(width: value.w, height: value.h))
        case .sessionState(let state):
            applySessionState(state)
        case .settingsSync(let sync):
            applySettings(sync)
        case .menuState(let state):
            menuState = state
            refreshMenuBar()
        case .pageFrontReply(let reply):
            // The window's own request seq: the host's never leaves the host.
            guard let controller = windows[reply.stream],
                case .requesting(let seq) = controller.pageFront.state
            else { return }
            controller.pageFrontReplied(reply.reply(seq: seq))
        case .continueOnPhoneRefused(let refused):
            windows[refused.stream]?.continueOnPhoneRefused()
        case .dropPill(let pill):
            windows[pill.stream]?.setDropPill(dropPillState(pill))
        case .dropFailure(let failure):
            windows[failure.stream]?.setDropFailure(failure.code)
        case .clipImageDone(let message):
            windows[message.stream]?.remoteClipImage(id: message.id, phase: message.phase, ok: message.ok)
        case .iconUpdate(let update):
            applyIcon(update)
        case .ping(let ping):
            // On main: a hung shim stops answering, which is the host's signal.
            channel.send(.pong(WindowHostPong(n: ping.n)))
        case .shutdown:
            isShuttingDown = true
            apply(.quitRequested)
        case .openedAck, .windowClosed, .streamControl, .occluded, .resize, .frameDiscarded,
            .chromeState, .appControl, .pong, .hello, .menuPick, .pasteIntent, .dropFiles, .dropDrag:
            // Shim → host messages: a host never sends them.
            break
        }
    }

    // MARK: Windows

    private func openWindow(stream: UInt32) {
        guard windows[stream] == nil, let attach = attaches[stream] else { return }
        seedChrome(attach)
        let sink = RemoteStreamSessionSink(
            send: { [channel] frame in channel.send(frame) },
            control: { [channel] control in channel.send(control) })
        let host = RemoteWindowHost(driver: self, attach: attach, sink: sink)
        hosts[stream] = host
        let controller = AppWindowController(
            stream: stream, pkg: attach.pkg, activity: attach.activity, label: attach.label,
            deviceId: attach.deviceId, host: host)
        windows[stream] = controller
        // The view's callbacks are set before any frame can reach it.
        controller.videoView.onRequestKeyframe = { [channel, stream] in
            channel.send(.oneStream(.windowKeyframe, stream: stream))
        }
        controller.videoView.onFrameDiscarded = { [weak self] _ in
            DispatchQueue.main.async {  // gcd: counters are main-thread state
                MainActor.assumeIsolated { self?.noteDiscard(stream: stream) }
            }
        }
        video.set(Self.routerTarget(for: controller), stream: stream)
        observeOcclusion(controller, stream: stream)
        observeFullScreen(controller, host: host)
        // A window opened mid-outage counts from the drop, as the others do
        // (WIN-16, WIN-34).
        if linkPhase != .up { controller.setLinkDown(true, at: linkDownAt ?? now()) }
        if attach.key {
            controller.present(activate: true)
        } else {
            controller.present(activate: false)
            controller.window?.orderFrontRegardless()
        }
    }

    /// The router's view of a window: its picture, clock and stats, and the
    /// opening cover's end on the stream's first frame (input unblocks with it).
    static func routerTarget(for controller: StreamWindowController) -> RemoteVideoRouter.Target {
        RemoteVideoRouter.Target(
            view: controller.videoView, clock: controller.frameClock, stats: controller.stats,
            firstFrame: { [weak controller] in
                MainActor.assumeIsolated { controller?.noteFirstFrame() }
            })
    }

    private func seedChrome(_ attach: WindowHostAttach) {
        if let style = WindowStyle(rawValue: attach.style) {
            chromeDefaults.set(style.rawValue, forKey: WindowStyleStore.key(forPackage: attach.pkg))
        }
        if let key = KeepOnTopStore.key(forPackage: attach.pkg) {
            chromeDefaults.set(attach.onTop, forKey: key)
        }
        if let key = WindowDensityStore.key(forPackage: attach.pkg) {
            chromeDefaults.set(attach.density, forKey: key)
        }
    }

    private func observeOcclusion(_ controller: AppWindowController, stream: UInt32) {
        guard let window = controller.window else { return }
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow else { return }
                let visible = window.occlusionState.contains(.visible)
                self.channel.send(.occluded(WindowHostOccluded(stream: stream, occluded: !visible)))
            }
        }
        windowObservers[stream, default: []].append(observer)
    }

    private func noteDiscard(stream: UInt32) {
        let count = (discardCounts[stream] ?? 0) + 1
        discardCounts[stream] = count
        channel.send(.frameDiscarded(WindowHostFrameDiscarded(stream: stream, count: count)))
    }

    private func raiseWindow(stream: UInt32, key: Bool) {
        guard let controller = windows[stream], let window = controller.window else { return }
        if key {
            window.makeKeyAndOrderFront(nil)
            BackgroundModeShim.activate()
        } else {
            window.orderFrontRegardless()
        }
    }

    private func closeWindowFromHost(stream: UInt32) {
        guard let controller = windows[stream] else { return }
        remoteClosing.insert(stream)
        controller.closeFromRemote()
    }

    private func retitle(stream: UInt32, title: String, label: String) {
        guard let controller = windows[stream] else { return }
        if !label.isEmpty { controller.setAppLabel(label) }
        _ = controller.setTaskLabel(title.isEmpty ? nil : title)
        controller.retitle()
    }

    /// `host.remove(stream:)` at the end of a window's life: the machine decides
    /// whether the person closed it (one `window.closed`) or the host detached
    /// it (none, never echoed back).
    func windowRemoved(stream: UInt32) {
        windows.removeValue(forKey: stream)
        hosts.removeValue(forKey: stream)
        attaches.removeValue(forKey: stream)
        video.set(nil, stream: stream)
        discardCounts[stream] = nil
        for observer in windowObservers.removeValue(forKey: stream) ?? [] {
            NotificationCenter.default.removeObserver(observer)
        }
        if remoteClosing.remove(stream) != nil {
            apply(.detach(stream: stream))
        } else {
            apply(.localWindowClosed(stream: stream))
        }
    }

    // MARK: Settings the window reports back

    func setRevealDelay(_ value: RevealDelay) {
        settings = WindowHostSettingsSync(
            defaultDensity: settings.defaultDensity, pkgDensity: settings.pkgDensity,
            showTouches: settings.showTouches, revealDelay: value.rawValue, hover: settings.hover,
            secondaryClick: settings.secondaryClick, streamStrategy: settings.streamStrategy)
        chromeDefaults.set(value.rawValue, forKey: RevealDelay.key)
        for window in windows.values { window.setRevealDelay(value) }
    }

    func sendToHost(_ control: WindowHostControl) {
        channel.send(control)
    }
}

extension WindowHostShimMachine.State {
    var isConnectingOrAwaiting: Bool {
        switch self {
        case .connecting, .awaitingWelcome: return true
        case .starting, .active, .draining, .exiting: return false
        }
    }
}

// MARK: - Parity (docs/design/window-host.md §Rollout PR 4A)

extension WindowHostShimDriver {
    func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The shim's window for `stream`, if it is open.
    func controller(for stream: UInt32) -> AppWindowController? { windows[stream] }

    /// How many windows this shim hosts.
    var windowCount: Int { windows.count }

    /// The shim's windows front to back (the Dock menu's order, WIN-26).
    func orderedControllers() -> [AppWindowController] {
        var ordered = NSApp.orderedWindows.compactMap { window in
            windows.values.first { $0.window === window }
        }
        let rest = windows.values.filter { controller in !ordered.contains { $0 === controller } }
        ordered += rest.sorted { $0.stream < $1.stream }
        return ordered
    }

    /// K2's open: the window for `attach` without the machine's handshake.
    func openWindowForTesting(_ attach: WindowHostAttach) {
        attaches[attach.stream] = attach
        openWindow(stream: attach.stream)
    }

    // MARK: The link (WIN-16, WIN-34)

    /// `session.state` (and `welcome`): the windows' covers follow the host's
    /// link phase, so an outage reads "Reaching…" then "Out of reach",
    /// never the stall.
    func applySessionState(_ state: WindowHostSessionState) {
        let before = linkPhase
        sessionState = state
        let after = linkPhase
        if before == .up, after != .up {
            // A phase that is already offline dropped at least 15 s ago.
            let at = now() - (after == .offline ? LinkPhaseClock.offlineAfter : 0)
            linkDownAt = at
            for window in windows.values { window.setLinkDown(true, at: at) }
        } else if before != .up, after == .up {
            linkDownAt = nil
            for window in windows.values { window.setLinkDown(false) }
        }
        for window in windows.values { window.retitle() }
    }

    // MARK: Settings (settings.sync)

    /// The profile's settings reach every open window at once: Show Touches,
    /// the reveal delay, the default density and this app's override. Hover
    /// and the secondary click are read live.
    func applySettings(_ sync: WindowHostSettingsSync) {
        let before = settings
        let hadShowTouches = showTouches
        settings = sync
        if hadShowTouches != sync.showTouches { applyShowTouches(sync.showTouches) }
        if before.revealDelay != sync.revealDelay, let delay = RevealDelay(rawValue: sync.revealDelay) {
            chromeDefaults.set(delay.rawValue, forKey: RevealDelay.key)
            for window in windows.values { window.setRevealDelay(delay) }
        }
        if before.pkgDensity != sync.pkgDensity {
            densityStore.set(sync.pkgDensity, forKey: WindowDensityStore.key(forPackage: pkg))
            for window in windows.values { window.applyStoredDensity() }
        }
        if before.defaultDensity != sync.defaultDensity {
            for window in windows.values { window.defaultDensityChanged() }
        }
    }

    private var densityStore: WindowDensityStore { WindowDensityStore(defaults: chromeDefaults) }

    /// View ▸ Show Touches in this shim: applies immediately and syncs with
    /// the host so all windows and menus agree (MENU-17).
    var showTouches: Bool { showTouchesValue ?? settings.showTouches }

    func setShowTouches(_ on: Bool) {
        guard on != showTouches else { return }
        applyShowTouches(on)
        channel.send(.menuPick(WindowHostMenuPick(item: .toggleShowTouches)))
    }

    private func applyShowTouches(_ on: Bool) {
        showTouchesValue = on
        chromeDefaults.set(on, forKey: "showTouches")
        for window in windows.values { window.videoView.showsTouches = on }
    }

    /// View ▸ Density for this app: every window of it takes the value, and
    /// each reports its chrome so the profile stores the override.
    func setDensity(_ value: Double?, forPackage pkg: String) {
        densityStore.set(value, forKey: WindowDensityStore.key(forPackage: pkg))
        for (stream, window) in windows where window.densityPackage == pkg {
            window.applyStoredDensity()
            hosts[stream]?.reportChrome()
        }
    }

    // MARK: The menu bar (MENU-17)

    /// "<App> (Phone)".
    var appName: String {
        let name = label.isEmpty ? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "") : label
        let phone = sessionState.phoneName
        return phone.isEmpty || name.hasSuffix("(\(phone))") ? name : "\(name) (\(phone))"
    }

    func currentMenuSnapshot() -> ShimMenuSnapshot {
        ShimMenuSnapshot(
            appName: appName, key: menuKey.values, showTouches: showTouches,
            revealDelay: RevealDelay(rawValue: settings.revealDelay) ?? .short,
            settingsDensity: settings.defaultDensity,
            online: sessionState.online && linkPhase == .up, menu: menuState)
    }

    /// Builds the bar once and follows the state every 250 ms after.
    func startMenuBar(installs: Bool) {
        guard menuBar == nil else { return }
        let bar = ShimMenuBar(installs: installs) { [weak self] command in self?.runMenuCommand(command) }
        bar.onTracking = { [weak self] tracking in self?.menuTracking = tracking }
        bar.start(currentMenuSnapshot())
        menuBar = bar
        guard installs else { return }
        let timer = Timer(timeInterval: ShimMenuBar.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMenuBar() }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuTimer = timer
    }

    /// The bar's latest value; the gate holds it while a menu tracks.
    func refreshMenuBar() {
        menuBar?.update(currentMenuSnapshot())
    }

    /// One key-window event from a window: the bar follows on its next tick.
    func performMenuKey(_ event: StreamMenuKeyMachine.Event) {
        _ = menuKey.handle(event)
    }

    private var keyController: AppWindowController? {
        menuKey.values.flatMap { windows[$0.stream] }
    }

    /// What a pick of the shim's bar does.
    func runMenuCommand(_ command: ShimMenuCommand) {
        let key = keyController
        switch command {
        case .forward(let item, let url):
            if item.needsURL, url == nil { return }
            // A host window comes forward: the cooperative activation first
            // (DOCK-10). Items that show nothing on the Mac never yield.
            if item.bringsHostForward { yieldToHost() }
            channel.send(.menuPick(WindowHostMenuPick(item: item, url: url)))
        case .about:
            NSApp.orderFrontStandardAboutPanel(nil)
        case .newWindow:
            openAnotherWindow()
        case .closeAll:
            for window in orderedControllers() { window.window?.performClose(nil) }
        case .style(.next):
            key?.toggleStyleMenuAction(nil)
        case .style(.set(let style)):
            key?.setStyle(style)
        case .hideControls(let item):
            if let pick = FullScreenMenuModel.pick(item) { setRevealDelay(pick) }
        case .showTouches(let on):
            setShowTouches(on)
        case .liveText(let on):
            if on {
                _ = key?.enterLiveText()
            } else {
                key?.exitLiveText(.menu)
            }
        case .density(let value):
            guard let key, let pkg = key.densityPackage else { return }
            setDensity(value, forPackage: pkg)
            key.showDensityPill()
        case .adjustDensity(let delta):
            key?.adjustDensity(delta)
        case .resetDensity:
            key?.resetDensity()
        case .navigateBack:
            key?.navigateBack(nil)
        case .continueOnPhone:
            key?.requestContinueOnPhone()
        case .openPage:
            key?.openCurrentPageOnMac()
        case .keepOnTop:
            key?.toggleKeepOnTop()
        }
    }

    /// File ▸ New <App> Window and the Dock menu's first row: one more window
    /// of this app through the host's rule (WIN-25); with no window open, the
    /// app's reopen.
    func openAnotherWindow() {
        guard menuState.newWindowEnabled || windows.isEmpty else { return }
        if let stream = keyController?.stream ?? windows.keys.min() {
            channel.send(.oneStream(.windowOpenAdditional, stream: stream))
        } else {
            channel.send(.appControl(WindowHostAppControl(.appReopen)))
        }
    }

    // MARK: The Dock menu (WIN-26)

    /// New <App> Window, then this shim's windows front to back, the front one
    /// checked: the same `AppWindowMenu` rows the Deck cell shows.
    func dockMenuRows() -> [AppWindowMenuRow] {
        let app = label.isEmpty ? (attaches.values.first?.label ?? "") : label
        let ordered = orderedControllers()
        return AppWindowMenu.rows(
            app: app, windows: ordered.map { ($0.stream, $0.taskLabel) },
            newWindow: NewWindowItem(
                title: menuState.newWindowTitle, enabled: menuState.newWindowEnabled,
                help: menuState.newWindowHelp))
    }

    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        dockMenu()
    }

    func dockMenu() -> NSMenu {
        dockRows = dockMenuRows()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, row) in dockRows.enumerated() {
            if index == 1 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: row.title, action: #selector(dockPick(_:)), keyEquivalent: row.key ?? "")
            if let key = row.key, !key.isEmpty { item.keyEquivalentModifierMask = .command }
            item.target = self
            item.tag = index
            item.isEnabled = row.enabled
            item.state = row.checked ? .on : .off
            item.toolTip = row.help
            menu.addItem(item)
        }
        return menu
    }

    /// A Dock row: a window comes forward in this process; New asks the host.
    @objc func dockPick(_ sender: NSMenuItem) {
        guard dockRows.indices.contains(sender.tag) else { return }
        let row = dockRows[sender.tag]
        guard row.enabled else { return }
        switch row.action {
        case .newWindow:
            openAnotherWindow()
        case .raise(let stream):
            guard let window = windows[stream]?.window else { return }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            BackgroundModeShim.activate()
        }
    }

    // MARK: Drops (SHARE-11, SHARE-17, SHARE-18)

    /// Where the pointer is in `stream`'s picture, for the drop messages.
    private func dropPoint(_ stream: UInt32) -> (x: Double, y: Double) {
        guard let controller = windows[stream], let window = controller.window else { return (0, 0) }
        let point = controller.videoView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return (Double(point.x), Double(point.y))
    }

    /// Files for `stream`'s app: the URLs travel on the socket only.
    func sendDrop(files: [URL], stream: UInt32) {
        guard !files.isEmpty else { return }
        let point = dropPoint(stream)
        channel.send(
            .dropFiles(
                WindowHostDropFiles(stream: stream, urls: files.map(\.absoluteString), x: point.x, y: point.y)))
    }

    /// A drag's winning source (D1): files go as files, promises are received
    /// here into a drop folder the host's sweep owns, and image bytes or a link
    /// go as `window.dropDrag`.
    func sendDrop(_ drag: DropDrag, stream: UInt32) {
        let point = dropPoint(stream)
        switch DropSourceOrder.choose(drag) {
        case .files:
            sendDrop(files: drag.files, stream: stream)
        case .promises:
            receivePromises(drag.promises, stream: stream)
        case .image:
            guard let image = drag.image, image.data.count <= WindowHostDropDrag.maxImageBytes else {
                windows[stream]?.setDropFailure("too_large")
                return
            }
            channel.send(
                .dropDrag(
                    WindowHostDropDrag(
                        stream: stream, phase: .drop, x: point.x, y: point.y,
                        image: image.data.base64EncodedString(),
                        mime: image.type.preferredMIMEType ?? "image/png")))
        case .remote:
            guard let remote = drag.remote else { return }
            channel.send(
                .dropDrag(
                    WindowHostDropDrag(
                        stream: stream, phase: .drop, x: point.x, y: point.y, remote: remote.absoluteString)))
        case .none:
            break
        }
    }

    private func receivePromises(_ promises: [any DropPromiseSource], stream: UInt32) {
        guard let folder = try? DropScratch.makeFolder() else { return }
        var pending = promises.count
        var files: [URL] = []
        for promise in promises {
            promise.receive(into: folder) { [weak self] result in
                MainActor.assumeIsolated {
                    if case .success(let urls) = result { files += urls }
                    pending -= 1
                    guard pending == 0 else { return }
                    if files.isEmpty {
                        DropScratch.remove(folder)
                        self?.windows[stream]?.setDropFailure("promise")
                    } else {
                        self?.sendDrop(files: files, stream: stream)
                    }
                }
            }
        }
    }

    /// The host's drop pill for one window; its Cancel is the host's.
    func dropPillState(_ pill: WindowHostDropPill) -> DropPillState? {
        switch pill.phase {
        case .hidden:
            return nil
        case .sending:
            return .sending(pill.text) { [weak self] in
                MainActor.assumeIsolated {
                    self?.channel.send(.menuPick(WindowHostMenuPick(item: .cancelDrop, stream: pill.stream)))
                }
            }
        case .outcome:
            return .outcome(pill.text)
        }
    }

    // MARK: Chrome (window.chromeState)

    /// Full screen is chrome the profile remembers: report it as it changes.
    func observeFullScreen(_ controller: AppWindowController, host: RemoteWindowHost) {
        guard let window = controller.window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak host] _ in
                MainActor.assumeIsolated { host?.reportChrome() }
            }
            windowObservers[host.stream, default: []].append(observer)
        }
    }

    // MARK: A4's live icon (DOCK-11)

    static let maxIconDimension = 4096

    /// The 1296 px icon arrived while this shim runs: it shows at once; the
    /// bundle's `.icns` is the host's to rebuild after this process exits.
    func applyIcon(_ update: WindowHostIconUpdate) {
        guard let data = update.pngData,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= Self.maxIconDimension, height <= Self.maxIconDimension,
            let image = NSImage(data: data)
        else {
            shimLog.notice("window host shim: an icon update did not decode")
            return
        }
        liveIcon = image
        if appliesIcon { NSApp.applicationIconImage = image }
        shimLog.notice("window host shim: icon updated (\(data.count, privacy: .public) bytes)")  // log-ok: a size
    }
}
