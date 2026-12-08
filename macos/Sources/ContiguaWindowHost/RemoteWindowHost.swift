// The shim's `StreamWindowHosting` (docs/design/window-host.md §"The split"):
// a stream window living in its app's ContiguaShim talks to the host over
// WindowHostWire instead of to `WindowManager`. Input, resize, key and close go
// out as `0x05` input frames or `0x01` control frames; video, titles and the
// session's state come in through the driver.
//
// `sendOpen` never reaches the phone from here: the host already sent
// `window.open` in parallel with launching this shim (PR 3's whole point).

import AppKit
import ContiguaCore

/// The shim's sink: every window send becomes one wire frame.
final class RemoteStreamSessionSink: StreamSessionSink, @unchecked Sendable {
    private let send: @Sendable (WindowHostFrame) -> Void
    private let control: @Sendable (WindowHostControl) -> Void

    init(
        send: @escaping @Sendable (WindowHostFrame) -> Void,
        control: @escaping @Sendable (WindowHostControl) -> Void
    ) {
        self.send = send
        self.control = control
    }

    /// `window.open` / `window.adopt` / link and phone opens are the host's:
    /// it already asked the phone, and a second request would open a second
    /// window.
    func openApp(
        stream: UInt32, pkg: String, activity: String?, width: Int, height: Int,
        dpi: Double, newInstance: Bool
    ) {}
    func adoptTask(stream: UInt32, taskId: Int, pkg: String, width: Int, height: Int, dpi: Double) {}
    func openLink(stream: UInt32, url: String, width: Int, height: Int, dpi: Double) {}
    func openPhone(stream: UInt32, width: Int, height: Int, dpi: Double) {}
    func continueTask(stream: UInt32, width: Int, height: Int, dpi: Double) {}

    /// The machine owns the person's close (`window.closed`); the window's own
    /// `sendClose` is not a second message.
    func closeWindow(stream: UInt32) {}

    func releaseTask(stream: UInt32) {
        control(.oneStream(.windowContinueOnPhone, stream: stream))
    }

    func resizeWindow(stream: UInt32, width: Int, height: Int, dpi: Double) {
        control(.resize(WindowHostResize(stream: stream, w: width, h: height, density: dpi)))
    }

    func pauseWindow(stream: UInt32) {
        control(.oneStream(.windowPause, stream: stream))
    }

    func resumeWindow(stream: UInt32) {
        control(.oneStream(.windowResume, stream: stream))
    }

    func requestKeyframe(stream: UInt32) {
        control(.oneStream(.windowKeyframe, stream: stream))
    }

    func requestFrontPage(stream: UInt32, seq: Int) {
        control(.oneStream(.windowPageFront, stream: stream))
    }

    func touch(_ event: TouchEvent, stream: UInt32) {
        send(.inputEvent(stream: stream, event: .touch(event)))
    }

    func scroll(_ event: ScrollEvent, stream: UInt32) {
        send(.inputEvent(stream: stream, event: .scroll(event)))
    }

    func hover(_ event: HoverEvent, stream: UInt32) {
        send(.inputEvent(stream: stream, event: .hover(event)))
    }

    func key(_ event: KeyEvent, stream: UInt32) {
        send(.inputEvent(stream: stream, event: .key(event)))
    }

    func text(stream: UInt32, text: String) {
        send(.inputEvent(stream: stream, event: .text(text)))
    }

    func nav(stream: UInt32, action: String) {
        send(.inputEvent(stream: stream, event: .nav(WindowHostNav.code(for: action))))
    }

    /// The phone stays the host's: no wake or panel request leaves a shim.
    func wakePhone() {}
    func setPhonePanel(off: Bool, ignorePower: Bool) {}

    // MARK: ClipImageSink (host-owned; the paste flow is PR 4)
    func clipImageStart(id: UInt32, mime: String, size: Int, paste: Bool) {}
    func sendClipData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void) {
        sent(false)
    }
    func clipImageEnd(id: UInt32, size: Int, sha256: String) {}
    func clipImageAbort(id: UInt32) {}
}

/// The nav codes the `0x05` frame carries; the host turns them back into the
/// phone wire's own action strings.
public enum WindowHostNav: Sendable {
    public static let back: UInt8 = 1
    public static let home: UInt8 = 2
    public static let recents: UInt8 = 3

    public static func code(for action: String) -> UInt8 {
        switch action {
        case "home": return home
        case "recents": return recents
        default: return back
        }
    }

    public static func action(for code: UInt8) -> String {
        switch code {
        case home: return "home"
        case recents: return "recents"
        default: return "back"
        }
    }
}

/// One remote window's host: every answer a stream window asks for, answered
/// from the `window.attach` payload and the driver's session state. Nothing
/// here touches the phone.
@MainActor
final class RemoteWindowHost: StreamWindowHosting {
    unowned let driver: WindowHostShimDriver
    let attach: WindowHostAttach
    let session: any StreamSessionSink
    let styleStore: WindowStyleStore
    let keepOnTopStore: KeepOnTopStore
    let densityStore: WindowDensityStore

    private var pageFrontSeq = 0
    private var showTouchesValue: Bool
    private var hoverValue: Bool

    init(driver: WindowHostShimDriver, attach: WindowHostAttach, sink: any StreamSessionSink) {
        self.driver = driver
        self.attach = attach
        self.session = sink
        // A shim's own defaults hold the chrome the attach named, so the
        // window opens with the host's choices; `window.chromeState` reports
        // every change back to the profile's defaults (PR 4's storage).
        let defaults = driver.chromeDefaults
        styleStore = WindowStyleStore(defaults: defaults)
        keepOnTopStore = KeepOnTopStore(defaults: defaults)
        densityStore = WindowDensityStore(defaults: defaults)
        showTouchesValue = driver.settings.showTouches
        hoverValue = driver.settings.hover
    }

    // MARK: The phone

    var phone: PhoneInfo? { nil }
    var phoneName: String { driver.sessionState.phoneName }
    var clockOffsetUs: Double? { nil }
    func currentTCPInfo() -> TCPConnectionInfo? { nil }
    var linkIsDown: Bool { driver.linkPhase != .up }
    var shuttingDown: Bool { driver.isShuttingDown }

    // MARK: The app list

    func listedAppLabel(_ pkg: String) -> String? { attach.label.isEmpty ? nil : attach.label }
    func isBrowser(_ pkg: String) -> Bool { false }
    func appIcon(_ pkg: String) -> NSImage? { nil }
    func titled(_ subject: String) -> String {
        phoneName.isEmpty ? subject : "\(subject) (\(phoneName))"
    }

    func newWindowItem(for pkg: String?, deviceId: String?) -> NewWindowItem {
        NewWindowItem.make(
            app: attach.label, windowCount: 1, multi: true, opening: false,
            cap: driver.sessionState.maxWindows, link: driver.linkPhase)
    }

    func openAdditional(pkg: String, deviceId: String) {
        driver.sendToHost(.oneStream(.windowOpenAdditional, stream: attach.stream))
    }

    func appWindowCount(pkg: String, deviceId: String) -> Int { 1 }
    func noteAdoptedPackage(_ pkg: String, stream: UInt32) {}
    func refreshNewWindowActions() {}
    func openPhonePage(_ url: URL) {}
    func nextPageFrontSeq() -> Int {
        pageFrontSeq += 1
        return pageFrontSeq
    }

    // MARK: Placement

    func savedFrame(forKey key: String) -> NSRect? { nil }
    func saveFrame(_ frame: NSRect, forKey key: String) {}
    func clampedToScreen(_ frame: NSRect) -> NSRect {
        let screens = NSScreen.screens.map(\.visibleFrame)
        guard let area = screens.first(where: { $0.intersects(frame) }) ?? screens.first else { return frame }
        var result = frame
        result.size.width = min(result.width, area.width)
        result.size.height = min(result.height, area.height)
        result.origin.x = min(max(result.minX, area.minX), area.maxX - result.width)
        result.origin.y = min(max(result.minY, area.minY), area.maxY - result.height)
        return result
    }

    func nextCascadeOrigin(for window: NSWindow) -> NSPoint {
        let area = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: area.minX + 48, y: area.maxY - 48)
    }

    var floatWindows: Bool { false }

    // MARK: The profile's settings and stores

    var defaultDensity: Double { driver.settings.defaultDensity }
    func setDensity(_ value: Double?, forPackage pkg: String) {
        densityStore.set(value, forKey: WindowDensityStore.key(forPackage: pkg))
        reportChrome()
    }
    var profileDefaults: UserDefaults { driver.chromeDefaults }
    var showTouches: Bool {
        get { showTouchesValue }
        set {
            showTouchesValue = newValue
            driver.chromeDefaults.set(newValue, forKey: "showTouches")
            reportChrome()
        }
    }
    var hoverEnabled: Bool {
        get { hoverValue }
        set {
            hoverValue = newValue
            reportChrome()
        }
    }
    var secondaryClick: SecondaryClick {
        SecondaryClick(rawValue: driver.settings.secondaryClick) ?? .longPress
    }
    var revealDelay: RevealDelay { RevealDelay(rawValue: driver.settings.revealDelay) ?? .short }
    var streamStrategy: MacStreamStrategy { driver.settings.macStreamStrategy }
    func pickHideControls(_ item: FullScreenMenuItem) {
        if let pick = FullScreenMenuModel.pick(item) { driver.setRevealDelay(pick) }
    }
    var chromeStateFile: URL? { nil }

    // MARK: Front, key and close (WIN-2, WIN-88, MCP-125)

    var frontAsker: WindowFront.Asker { .person }
    var openHidden: Bool { false }

    func bringFront(_ controller: StreamWindowController, steps: [WindowFront.Step]) {
        guard let window = controller.window else { return }
        let previousKey = NSApp.keyWindow
        for step in steps {
            switch step {
            case .deminiaturize:
                window.deminiaturize(nil)
            case .makeKeyAndOrderFront:
                window.makeKeyAndOrderFront(nil)
            case .orderFrontRegardless:
                window.orderFrontRegardless()
            case .keepKey:
                if let previousKey, previousKey !== window, previousKey.isVisible,
                    NSApp.keyWindow !== previousKey
                {
                    previousKey.makeKey()
                }
            case .activateApp:
                BackgroundModeShim.activate()
            }
        }
    }

    func noteFront(_ stream: UInt32) {}
    func noteKey(_ stream: UInt32) {
        driver.sendToHost(.oneStream(.windowFocused, stream: stream))
    }
    func noteKeyLost(_ stream: UInt32) {
        driver.sendToHost(.oneStream(.windowResigned, stream: stream))
    }
    func closeFocusWillClose(_ controller: StreamWindowController) {}
    func closeFocusDidClose(_ stream: UInt32) {}
    func recordClose(_ stream: UInt32, cause: MCPWindowLedger.Cause) {}
    func macClosed(_ stream: UInt32, by client: MCPClientID?) {}
    func remove(stream: UInt32) { driver.windowRemoved(stream: stream) }

    // MARK: Person and agent (MCP-84, MCP-126, WIN-90)

    func notePersonInput(_ stream: UInt32) {}
    func handOverReason(_ stream: UInt32) -> String? { nil }
    func handOverDone(_ stream: UInt32) {}
    func canKeep(_ stream: UInt32) -> Bool { false }
    func keep(_ stream: UInt32) {}

    // MARK: The menu bar (MENU-4, MENU-6, MENU-9)

    func performMenuKey(_ event: StreamMenuKeyMachine.Event) {}
    var menuTracking: Bool { false }

    // MARK: Drops (SHARE-11, SHARE-17)

    func filesDropped(_ urls: [URL], targetPackage: String?) {}
    func dropDragged(_ drag: DropDrag, targetPackage: String?) {}

    // MARK: Reporting

    /// `window.chromeState` for the profile's defaults: values only.
    func reportChrome() {
        let state = WindowHostChromeState(
            style: (driver.chromeDefaults.string(forKey: styleKey) ?? attach.style),
            density: densityStore.override(forKey: WindowDensityStore.key(forPackage: attach.pkg))
                ?? driver.settings.defaultDensity,
            onTop: keepOnTopStore.isOn(forKey: KeepOnTopStore.key(forPackage: attach.pkg)),
            liveText: false,
            fullScreen: false,
            hideDelay: driver.settings.revealDelay)
        driver.sendToHost(.chromeState(WindowHostChromeStateMessage(stream: attach.stream, state: state)))
    }

    private var styleKey: String { WindowStyleStore.key(forPackage: attach.pkg) }
}

/// The shim's own activation, without the host's `BackgroundMode` (that is the
/// app's file).
enum BackgroundModeShim {
    static func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
