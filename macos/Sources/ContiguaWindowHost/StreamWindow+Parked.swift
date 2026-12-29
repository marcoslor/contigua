// A window with no stream that waits for the person (docs/specs/app-windows.md
// WIN-32, WIN-93): the phone has no room for one more app window, or the
// window's app went to another Mac. The state is OpeningCover's; this file is
// what the window does about it. Its one button asks the phone again.

import AppKit
import ContiguaCore

extension StreamWindowController {
    /// The window waits under "No room for <App> yet" or "Moved to <Mac name>".
    public var isParked: Bool { wearsCover && opening.isParked }

    /// The Mac that has this window's app now; nil unless it moved (WIN-93).
    public var movedTo: String? { wearsCover ? opening.movedTo : nil }

    /// The phone gave the app to another Mac, or kept it there (WIN-93, WIN-94).
    public func appMoved(to mac: String) { park(.moved(mac: mac)) }

    /// The phone runs as many app windows as it can: `line` says where (WIN-32).
    public func refuseForRoom(line: String) { park(.noRoom(line: line)) }

    /// Try Again, Bring It Here, Return, or a request for the app: the phone
    /// opens it here, at this window's size. False when the window is not
    /// parked or the phone is away; nothing is sent then.
    @discardableResult
    public func askAgain() -> Bool {
        guard isParked, !parkedOffline else { return false }
        return reopenParked()
    }

    /// The button waits for the phone (CONV-PD-09).
    var parkedOffline: Bool { host.linkIsDown || isLinkDown }
}

/// What a parked window has instead of the phone: every send goes nowhere, so
/// no resize, pause or close can name a stream the phone does not have.
final class SilentSessionSink: StreamSessionSink, Sendable {
    static let shared = SilentSessionSink()

    func openApp(stream: UInt32, pkg: String, activity: String?, width: Int, height: Int, dpi: Double,
                 newInstance: Bool, take: Bool) {}
    func adoptTask(stream: UInt32, taskId: Int, pkg: String, width: Int, height: Int, dpi: Double) {}
    func openLink(stream: UInt32, url: String, width: Int, height: Int, dpi: Double, take: Bool) {}
    func openPhone(stream: UInt32, width: Int, height: Int, dpi: Double) {}
    func continueTask(stream: UInt32, width: Int, height: Int, dpi: Double) {}
    func releaseTask(stream: UInt32) {}
    func closeWindow(stream: UInt32) {}
    func resizeWindow(stream: UInt32, width: Int, height: Int, dpi: Double) {}
    func pauseWindow(stream: UInt32) {}
    func resumeWindow(stream: UInt32) {}
    func requestKeyframe(stream: UInt32) {}
    func requestFrontPage(stream: UInt32, seq: Int) {}
    func touch(_ event: TouchEvent, stream: UInt32) {}
    func scroll(_ event: ScrollEvent, stream: UInt32) {}
    func hover(_ event: HoverEvent, stream: UInt32) {}
    func key(_ event: KeyEvent, stream: UInt32) {}
    func text(stream: UInt32, text: String) {}
    func nav(stream: UInt32, action: String) {}
    func wakePhone() {}
    func setPhonePanel(off: Bool, ignorePower: Bool) {}
    func clipImageStart(id: UInt32, mime: String, size: Int, paste: Bool) {}
    func sendClipData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void) { sent(false) }
    func clipImageEnd(id: UInt32, size: Int, sha256: String) {}
    func clipImageAbort(id: UInt32) {}
}
