// The shim's window-host client (docs/design/window-host.md §"The split"):
// connect to `<profileSupportDir>/windowhost.sock`, say `hello`, host the
// windows the host attaches, and answer every action of
// `WindowHostShimMachine` — a 1 s retry, the host launched after 2 s, the 30 s
// self-quit, the calm desktop (WIN-88/A2) and DOCK-19's EOF rule included.
//
// Video never touches the main actor: `0x02`/`0x03`/`0x04` go from the socket's
// I/O queue straight to the window's `VideoLayerView`, which already owns its
// own serial queue. Control messages hop to main, so a UI hang stops `pong`
// and the host's 5 s hang rule sees it.

import AppKit
import ContiguaCore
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
        lock.unlock()
        current?.send(frame)
    }

    func send(_ control: WindowHostControl) {
        lock.lock()
        let current = connection
        lock.unlock()
        current?.send(control)
    }
}

/// The shim's video router: stream → view, off the main actor, so a decoded
/// frame never waits for a UI turn.
final class RemoteVideoRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var views: [UInt32: VideoLayerView] = [:]

    func set(_ view: VideoLayerView?, stream: UInt32) {
        lock.lock()
        if let view { views[stream] = view } else { views.removeValue(forKey: stream) }
        lock.unlock()
    }

    func file(_ frame: WindowHostFrame) {
        switch frame {
        case .videoConfig(let stream, let picture, let config):
            lock.lock()
            let view = views[stream]
            lock.unlock()
            view?.configure(config, picture: picture)
        case .videoData(let stream, _, _, let data):
            lock.lock()
            let view = views[stream]
            lock.unlock()
            view?.enqueue(data)
        case .videoChunkIncomplete(let stream):
            lock.lock()
            let view = views[stream]
            lock.unlock()
            view?.incompleteChunkedUnit()
        case .control, .inputEvent:
            break
        }
    }
}

@MainActor
public final class WindowHostShimDriver: NSObject, NSApplicationDelegate {
    // MARK: Launch decision

    /// Whether this shim runs the remote window host: the flag, the bundle's
    /// own `PDRemoteWindowHost`, or a socket already on disk (a host that is
    /// running in remote mode).
    public nonisolated static func wantsRemoteHost(arguments: [String], socketPath: String) -> Bool {
        if arguments.contains("--remote-window-host") { return true }
        if Bundle.main.object(forInfoDictionaryKey: "PDRemoteWindowHost") as? Bool == true { return true }
        return FileManager.default.fileExists(atPath: socketPath)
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
    private let channel = RemoteChannel()
    private let video = RemoteVideoRouter()
    let chromeDefaults: UserDefaults = .standard

    private var machine = WindowHostShimMachine()
    private var connection: WindowHostSocketConnection?
    private var windows: [UInt32: AppWindowController] = [:]
    private var attaches: [UInt32: WindowHostAttach] = [:]
    private var remoteClosing: Set<UInt32> = []
    private var retryTimer: Timer?
    private var hostWatch: DispatchSourceProcess?
    private var occlusionObservers: [NSObjectProtocol] = []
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

    private init(info: [String: Any], arguments: [String]) {
        deviceId = info[DockMessage.plistDeviceId] as? String ?? ""
        pkg = info[DockMessage.plistPackage] as? String ?? ""
        profileName = info[DockMessage.plistProfile] as? String ?? Profile.defaultName
        token = info[DockMessage.plistToken] as? String ?? ""
        label = info[DockMessage.plistLabel] as? String ?? ""
        automatic = arguments.contains("--no-open")
        hostURL = (info[DockMessage.plistHostPath] as? String).map { URL(fileURLWithPath: $0) }
        socketPath = Self.socketPath(profileName: profileName)
        super.init()
        Profile.active = Profile(name: profileName) ?? .default
        if !deviceId.isEmpty, !pkg.isEmpty {
            sessionState.phoneName = ""
        }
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
        apply(.start(automatic: automatic, hostSeen: hostSeen, now: Date().timeIntervalSince1970))
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { return true }
        apply(.reopen)
        return false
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
        switch control {
        case .welcome(let welcome):
            sessionState.phoneName = welcome.phoneName
            sessionState.online = welcome.online
            sessionState.linkPhase = welcome.linkPhase
            sessionState.maxWindows = welcome.maxWindows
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
            closeWindowFromHost(stream: close.stream)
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
            sessionState = state
            for window in windows.values { window.retitle() }
        case .settingsSync(let sync):
            settings = sync
        case .ping(let ping):
            // On main: a hung shim stops answering, which is the host's signal.
            channel.send(.pong(WindowHostPong(n: ping.n)))
        case .shutdown:
            isShuttingDown = true
            apply(.quitRequested)
        case .openedAck, .windowClosed, .streamControl, .occluded, .resize, .frameDiscarded,
            .chromeState, .appControl, .pong, .hello:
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
        let controller = AppWindowController(
            stream: stream, pkg: attach.pkg, activity: attach.activity, label: attach.label,
            deviceId: attach.deviceId, host: host)
        windows[stream] = controller
        video.set(controller.videoView, stream: stream)
        controller.videoView.onRequestKeyframe = { [channel, stream] in
            channel.send(.oneStream(.windowKeyframe, stream: stream))
        }
        controller.videoView.onFrameDiscarded = { [weak self] _ in
            DispatchQueue.main.async {  // gcd: counters are main-thread state
                MainActor.assumeIsolated { self?.noteDiscard(stream: stream) }
            }
        }
        observeOcclusion(controller, stream: stream)
        if attach.key {
            controller.present(activate: true)
        } else {
            controller.present(activate: false)
            controller.window?.orderFrontRegardless()
        }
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
        occlusionObservers.append(observer)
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
        attaches.removeValue(forKey: stream)
        video.set(nil, stream: stream)
        discardCounts[stream] = nil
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
