// The in-process `StreamWindowHosting`: a stream window inside Contigua.app talks
// to `WindowManager` and its `Session` through this adapter (docs/design/window-host.md
// §"The split"). It holds no state of its own: `WindowManager` stays the one
// source of truth, so this is today's behaviour, call for call.

import AppKit
import ContiguaCore
import ContiguaWindowHost

/// `Session` is the in-process sink: a window's sends go straight to it.
extension Session: StreamSessionSink {}

@MainActor
final class InProcessWindowHost: StreamWindowHosting {
    /// The manager owns the windows; a window's host never outlives it (the
    /// same lifetime the window's own `unowned` manager had).
    unowned let manager: WindowManager

    init(manager: WindowManager) {
        self.manager = manager
    }

    // MARK: The phone

    var session: any StreamSessionSink { manager.session }
    var phone: PhoneInfo? { manager.phone }
    var phoneName: String { manager.phoneName }
    var clockOffsetUs: Double? { manager.clockOffsetUs }
    func currentTCPInfo() -> TCPConnectionInfo? { manager.session.currentTCPInfo() }
    var linkIsDown: Bool { manager.linkIsDown }
    var shuttingDown: Bool { manager.shuttingDown }

    // MARK: The app list

    func listedAppLabel(_ pkg: String) -> String? { manager.appsByPkg[pkg]?.label }
    func isBrowser(_ pkg: String) -> Bool { manager.appsByPkg[pkg]?.browser == true }
    func appIcon(_ pkg: String) -> NSImage? { manager.icons[pkg] }
    func titled(_ subject: String) -> String { manager.titled(subject) }
    func newWindowItem(for pkg: String?, deviceId: String?) -> NewWindowItem {
        manager.newWindowItem(for: pkg, deviceId: deviceId)
    }
    func openAdditional(pkg: String, deviceId: String) { manager.openAdditional(pkg: pkg, deviceId: deviceId) }
    func appWindowCount(pkg: String, deviceId: String) -> Int {
        manager.appWindows(pkg: pkg, deviceId: deviceId).count
    }
    func noteAdoptedPackage(_ pkg: String, stream: UInt32) { manager.noteAdoptedPackage(pkg, stream: stream) }
    func refreshNewWindowActions() { manager.refreshNewWindowActions() }
    func openPhonePage(_ url: URL) { manager.openPhonePage(url) }
    func nextPageFrontSeq() -> Int { manager.nextPageFrontSeq() }

    // MARK: Placement

    func savedFrame(forKey key: String) -> NSRect? { manager.savedFrame(forKey: key) }
    func saveFrame(_ frame: NSRect, forKey key: String) { manager.saveFrame(frame, forKey: key) }
    func clampedToScreen(_ frame: NSRect) -> NSRect { manager.clampedToScreen(frame) }
    func nextCascadeOrigin(for window: NSWindow) -> NSPoint { manager.nextCascadeOrigin(for: window) }
    var floatWindows: Bool { manager.floatWindows }

    // MARK: The profile's settings and stores

    var styleStore: WindowStyleStore { manager.styleStore }
    var keepOnTopStore: KeepOnTopStore { manager.keepOnTopStore }
    var densityStore: WindowDensityStore { manager.densityStore }
    var defaultDensity: Double { manager.defaultDensity }
    func setDensity(_ value: Double?, forPackage pkg: String) { manager.setDensity(value, forPackage: pkg) }
    var profileDefaults: UserDefaults { manager.profileDefaults }
    var showTouches: Bool {
        get { manager.showTouches }
        set { manager.showTouches = newValue }
    }
    var hoverEnabled: Bool {
        get { manager.hoverEnabled }
        set { manager.hoverEnabled = newValue }
    }
    var secondaryClick: SecondaryClick { manager.secondaryClick }
    var revealDelay: RevealDelay { manager.revealDelay }
    var streamStrategy: MacStreamStrategy { manager.streamStrategy }
    func pickHideControls(_ item: FullScreenMenuItem) { manager.pickHideControls(item) }
    var chromeStateFile: URL? { manager.chromeStateFile }

    // MARK: Front, key and close

    var frontAsker: WindowFront.Asker { manager.frontAsker }
    var openHidden: Bool { manager.openHidden }
    func bringFront(_ controller: StreamWindowController, steps: [WindowFront.Step]) {
        manager.bringFront(controller, steps: steps)
    }
    func noteFront(_ stream: UInt32) { manager.noteFront(stream) }
    func noteKey(_ stream: UInt32) { manager.noteKey(stream) }
    func noteKeyLost(_ stream: UInt32) { manager.noteKeyLost(stream) }
    func closeFocusWillClose(_ controller: StreamWindowController) { manager.closeFocusWillClose(controller) }
    func closeFocusDidClose(_ stream: UInt32) { manager.closeFocusDidClose(stream) }
    func recordClose(_ stream: UInt32, cause: MCPWindowLedger.Cause) { manager.recordClose(stream, cause: cause) }
    func macClosed(_ stream: UInt32, by client: MCPClientID?) { manager.onMacClosed?(stream, client) }
    func streamReopens(_ stream: UInt32) { manager.streamReopens(stream) }
    func remove(stream: UInt32) { manager.remove(stream: stream) }

    // MARK: Person and agent

    func notePersonInput(_ stream: UInt32) { manager.onPersonInput?(stream) }
    func handOverReason(_ stream: UInt32) -> String? { manager.handOverReason(stream) }
    func handOverDone(_ stream: UInt32) { manager.handOverDone(stream) }
    func canKeep(_ stream: UInt32) -> Bool { manager.ledger.canKeep(stream) }
    func keep(_ stream: UInt32) { manager.keep(stream) }

    // MARK: The menu bar

    func performMenuKey(_ event: StreamMenuKeyMachine.Event) {
        let actions = StreamMenuState.shared.handle(event)
        if actions.contains(.correctMenu) { MenuMarks.apply(to: NSApp.mainMenu) }
    }

    var menuTracking: Bool { MenuTracking.isTracking }

    // MARK: Drops

    func filesDropped(_ urls: [URL], targetPackage: String?) { manager.onFilesDropped?(urls, targetPackage) }
    func dropDragged(_ drag: DropDrag, targetPackage: String?) { manager.onDropDrag?(drag, targetPackage) }
}

// MARK: Opening a window in process

// Each window kind's designated init takes a `StreamWindowHosting`; these open it
// on `WindowManager` through the in-process adapter (the manager's own opens and
// the tests that build a window against a manager).

extension AppWindowController {
    convenience init(
        stream: UInt32, pkg: String, activity: String?, label: String,
        deviceId: String = "", manager: WindowManager
    ) {
        self.init(
            stream: stream, pkg: pkg, activity: activity, label: label, deviceId: deviceId,
            host: InProcessWindowHost(manager: manager))
    }
}

extension PhoneWindowController {
    convenience init(stream: UInt32, phone: PhoneInfo?, manager: WindowManager) {
        self.init(stream: stream, phone: phone, host: InProcessWindowHost(manager: manager))
    }
}

extension LinkWindowController {
    convenience init(stream: UInt32, url: String, manager: WindowManager) {
        self.init(stream: stream, url: url, host: InProcessWindowHost(manager: manager))
    }
}

extension HandoffWindowController {
    convenience init(stream: UInt32, manager: WindowManager) {
        self.init(stream: stream, host: InProcessWindowHost(manager: manager))
    }
}
