// The seam between a stream window and whatever hosts it (docs/design/window-host.md
// §"The split"): a window talks to a `StreamWindowHosting`, never to `WindowManager`
// or `Session` directly. `InProcessWindowHost` (InProcessWindowHost.swift) is
// today's behaviour; a remote host speaks WindowHostWire from a Dock shim instead.

import AppKit
import ContiguaCore

/// Everything a stream window sends to the phone: window lifecycle, input and the
/// paste flow's clipboard images. `Session` is the in-process sink; a window reaches
/// it only through `StreamWindowHosting.session`, never as a concrete `Session`.
public protocol StreamSessionSink: ClipImageSink {
    func openApp(
        stream: UInt32, pkg: String, activity: String?, width: Int, height: Int, dpi: Double,
        newInstance: Bool, take: Bool)
    func adoptTask(stream: UInt32, taskId: Int, pkg: String, width: Int, height: Int, dpi: Double)
    func openLink(stream: UInt32, url: String, width: Int, height: Int, dpi: Double, take: Bool)
    func openPhone(stream: UInt32, width: Int, height: Int, dpi: Double)
    func continueTask(stream: UInt32, width: Int, height: Int, dpi: Double)
    func releaseTask(stream: UInt32)
    func closeWindow(stream: UInt32)
    func resizeWindow(stream: UInt32, width: Int, height: Int, dpi: Double)
    func pauseWindow(stream: UInt32)
    func resumeWindow(stream: UInt32)
    func requestKeyframe(stream: UInt32)
    func requestFrontPage(stream: UInt32, seq: Int)
    func touch(_ event: TouchEvent, stream: UInt32)
    func scroll(_ event: ScrollEvent, stream: UInt32)
    func hover(_ event: HoverEvent, stream: UInt32)
    func key(_ event: KeyEvent, stream: UInt32)
    func text(stream: UInt32, text: String)
    func nav(stream: UInt32, action: String)
    func wakePhone()
    func setPhonePanel(off: Bool, ignorePower: Bool)
    func clipImageAbort(id: UInt32)
}

extension StreamSessionSink {
    /// `window.open` for the app's existing task, asked for by a person (the
    /// defaults: `newInstance` false, `take` true).
    public func openApp(stream: UInt32, pkg: String, activity: String?, width: Int, height: Int, dpi: Double) {
        openApp(
            stream: stream, pkg: pkg, activity: activity, width: width, height: height, dpi: dpi,
            newInstance: false, take: true)
    }
}

/// The host side of a stream window: the profile's settings and stores, the app
/// list, placement, focus bookkeeping and the callbacks a window raises. Main
/// actor only, like the windows that call it.
@MainActor
public protocol StreamWindowHosting: AnyObject {
    // MARK: The phone

    /// Where the window's sends go (`window.open`, input, resize, close…).
    var session: any StreamSessionSink { get }
    /// The connected phone (its id, name and encoder limits), nil before `welcome`.
    var phone: PhoneInfo? { get }
    /// The name the person sees for the phone (titles, the cover, the bar).
    var phoneName: String { get }
    /// The phone's clock offset for the frame-age stats, nil before it is known.
    var clockOffsetUs: Double? { get }
    /// X0: the current path's socket readings for the stats line.
    func currentTCPInfo() -> TCPConnectionInfo?
    /// The link is down: drag targets and the drop pill stand back.
    var linkIsDown: Bool { get }
    /// The app is quitting: occlusion stops pausing and resuming streams.
    var shuttingDown: Bool { get }

    // MARK: The app list

    /// The label the phone's app list gives `pkg`, nil when it is not listed.
    func listedAppLabel(_ pkg: String) -> String?
    /// Whether the app list marks `pkg` as a browser (WIN-84).
    func isBrowser(_ pkg: String) -> Bool
    /// The app's cached icon, for the opening cover.
    func appIcon(_ pkg: String) -> NSImage?
    /// "<subject> (<phone>)": a window title with the phone appended.
    func titled(_ subject: String) -> String
    /// The File item that opens one more window of `pkg` (WIN-27).
    func newWindowItem(for pkg: String?, deviceId: String?) -> NewWindowItem
    /// The "+": one more window of `pkg` on `deviceId`, through the item's rule.
    func openAdditional(pkg: String, deviceId: String)
    /// How many windows `pkg` has open on `deviceId` (the title's task label).
    func appWindowCount(pkg: String, deviceId: String) -> Int
    /// A link or handoff window learned the package its display shows.
    func noteAdoptedPackage(_ pkg: String, stream: UInt32)
    /// A window's "+" state may have changed (its first frame arrived).
    func refreshNewWindowActions()
    /// Open Page on Mac (WIN-84): the page opens in the Mac's browser.
    func openPhonePage(_ url: URL)
    /// The next `page.front` sequence number, shared by every window.
    func nextPageFrontSeq() -> Int

    // MARK: Placement

    func savedFrame(forKey key: String) -> NSRect?
    func saveFrame(_ frame: NSRect, forKey key: String)
    func clampedToScreen(_ frame: NSRect) -> NSRect
    func nextCascadeOrigin(for window: NSWindow) -> NSPoint
    /// Windows float above other apps (the e2e's `--float-windows`).
    var floatWindows: Bool { get }

    // MARK: The profile's settings and stores

    var styleStore: WindowStyleStore { get }
    var keepOnTopStore: KeepOnTopStore { get }
    var densityStore: WindowDensityStore { get }
    var defaultDensity: Double { get }
    func setDensity(_ value: Double?, forPackage pkg: String)
    /// The profile's own defaults (the Phone Mirror's panel intent and settings).
    var profileDefaults: UserDefaults { get }
    var showTouches: Bool { get set }
    var hoverEnabled: Bool { get set }
    var secondaryClick: SecondaryClick { get }
    var revealDelay: RevealDelay { get }
    var streamStrategy: MacStreamStrategy { get }
    /// View ▸ Hide Controls' pick, stored for every window.
    func pickHideControls(_ item: FullScreenMenuItem)
    /// The e2e's chrome-state file, nil outside a check.
    var chromeStateFile: URL? { get }

    // MARK: Front, key and close (WIN-2, WIN-88, MCP-125)

    var frontAsker: WindowFront.Asker { get }
    /// MCP-127: the window opens hidden for its agent.
    var openHidden: Bool { get }
    func bringFront(_ controller: StreamWindowController, steps: [WindowFront.Step])
    func noteFront(_ stream: UInt32)
    func noteKey(_ stream: UInt32)
    func noteKeyLost(_ stream: UInt32)
    func closeFocusWillClose(_ controller: StreamWindowController)
    func closeFocusDidClose(_ stream: UInt32)
    /// MCP-52: why the window closed.
    func recordClose(_ stream: UInt32, cause: MCPWindowLedger.Cause)
    /// MCP-83: the Mac closed the window; a call on it answers `closed`.
    func macClosed(_ stream: UInt32, by client: MCPClientID?)
    /// A parked window asks for its stream again (WIN-32, WIN-93): its first
    /// frame and `window.opened` are news once more.
    func streamReopens(_ stream: UInt32)
    /// The window is gone: forget its stream.
    func remove(stream: UInt32)

    // MARK: Person and agent (MCP-84, MCP-126, WIN-90)

    /// MCP-84: the person's input reached this window.
    func notePersonInput(_ stream: UInt32)
    func handOverReason(_ stream: UInt32) -> String?
    func handOverDone(_ stream: UInt32)
    func canKeep(_ stream: UInt32) -> Bool
    func keep(_ stream: UInt32)

    // MARK: The menu bar (MENU-4, MENU-6, MENU-9)

    /// One key-window event for the menus' machine; the host corrects the
    /// menu's checkmarks when the machine asks it to.
    func performMenuKey(_ event: StreamMenuKeyMachine.Event)
    /// One of the app's menus is open: a transient menu never pauses a stream.
    var menuTracking: Bool { get }

    // MARK: Drops (SHARE-11, SHARE-17)

    func filesDropped(_ urls: [URL], targetPackage: String?)
    func dropDragged(_ drag: DropDrag, targetPackage: String?)

    // MARK: Paste (SHARE-2, SHARE-16, SHARE-17)

    /// True when ⌘V's pasteboard is another process's (a Dock shim: the
    /// pasteboard and its grants stay in `Contigua.app`). The window then never
    /// reads `NSPasteboard.general` and asks `requestPaste` instead.
    var handlesPasteRemotely: Bool { get }
    /// ⌘V (⇧⌘V with `share`) in `stream`'s window, for a host that reads the
    /// pasteboard itself (`window.pasteIntent`).
    func requestPaste(stream: UInt32, share: Bool)
}

extension StreamWindowHosting {
    func newWindowItem(for pkg: String?) -> NewWindowItem { newWindowItem(for: pkg, deviceId: nil) }

    /// In process the window reads the pasteboard itself, as it always has.
    public var handlesPasteRemotely: Bool { false }
    public func requestPaste(stream: UInt32, share: Bool) {}
}
