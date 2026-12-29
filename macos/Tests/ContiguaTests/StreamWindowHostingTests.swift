// The stream-window seam (docs/design/window-host.md §"The split"): a window runs
// against any `StreamWindowHosting`, with no `WindowManager` and no `Session`
// behind it, and its glass pill is plain AppKit (no SwiftUI on the window path).

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// Every send a window makes, in order, as "kind:detail" lines.
private final class RecordingSink: StreamSessionSink {
    var sent: [String] = []

    func openApp(
        stream: UInt32, pkg: String, activity: String?, width: Int, height: Int, dpi: Double,
        newInstance: Bool, take: Bool
    ) {
        sent.append("openApp:\(stream):\(pkg):\(newInstance)\(take ? "" : ":no-take")")
    }
    func adoptTask(stream: UInt32, taskId: Int, pkg: String, width: Int, height: Int, dpi: Double) {
        sent.append("adoptTask:\(stream):\(taskId)")
    }
    func openLink(stream: UInt32, url: String, width: Int, height: Int, dpi: Double, take: Bool) {
        sent.append("openLink:\(stream)\(take ? "" : ":no-take")")
    }
    func openPhone(stream: UInt32, width: Int, height: Int, dpi: Double) { sent.append("openPhone:\(stream)") }
    func continueTask(stream: UInt32, width: Int, height: Int, dpi: Double) { sent.append("continueTask:\(stream)") }
    func releaseTask(stream: UInt32) { sent.append("releaseTask:\(stream)") }
    func closeWindow(stream: UInt32) { sent.append("closeWindow:\(stream)") }
    func resizeWindow(stream: UInt32, width: Int, height: Int, dpi: Double) {
        sent.append("resizeWindow:\(stream):\(width > 0 && height > 0 && dpi > 0)")
    }
    func pauseWindow(stream: UInt32) { sent.append("pauseWindow:\(stream)") }
    func resumeWindow(stream: UInt32) { sent.append("resumeWindow:\(stream)") }
    func requestKeyframe(stream: UInt32) { sent.append("requestKeyframe:\(stream)") }
    func requestFrontPage(stream: UInt32, seq: Int) { sent.append("requestFrontPage:\(stream)") }
    func touch(_ event: TouchEvent, stream: UInt32) { sent.append("touch:\(stream)") }
    func scroll(_ event: ScrollEvent, stream: UInt32) { sent.append("scroll:\(stream)") }
    func hover(_ event: HoverEvent, stream: UInt32) { sent.append("hover:\(stream)") }
    func key(_ event: KeyEvent, stream: UInt32) { sent.append("key:\(stream)") }
    func text(stream: UInt32, text: String) { sent.append("text:\(stream):\(text)") }
    func nav(stream: UInt32, action: String) { sent.append("nav:\(stream):\(action)") }
    func wakePhone() { sent.append("wakePhone") }
    func setPhonePanel(off: Bool, ignorePower: Bool) { sent.append("setPhonePanel:\(off)") }
    func clipImageAbort(id: UInt32) { sent.append("clipImageAbort:\(id)") }
    func clipImageStart(id: UInt32, mime: String, size: Int, paste: Bool) { sent.append("clipImageStart:\(id)") }
    func sendClipData(id: UInt32, bytes: [UInt8], sent done: @escaping @Sendable (Bool) -> Void) {
        sent.append("clipData:\(id)")
    }
    func clipImageEnd(id: UInt32, size: Int, sha256: String) { sent.append("clipImageEnd:\(id)") }
}

/// A host with nothing behind it: isolated defaults for the stores, and a
/// log of every callback the window raises.
@MainActor
private final class MockWindowHost: StreamWindowHosting {
    let sink = RecordingSink()
    let profileDefaults: UserDefaults
    var calls: [String] = []
    var densitySets: [(pkg: String, value: Double?)] = []

    init(defaults: UserDefaults) {
        profileDefaults = defaults
    }

    var session: any StreamSessionSink { sink }
    var phone: PhoneInfo? { nil }
    var phoneName: String { "Test Phone" }
    var clockOffsetUs: Double? { nil }
    func currentTCPInfo() -> TCPConnectionInfo? { nil }
    var linkIsDown: Bool { false }
    var shuttingDown: Bool { false }

    func listedAppLabel(_ pkg: String) -> String? { nil }
    func isBrowser(_ pkg: String) -> Bool { false }
    func appIcon(_ pkg: String) -> NSImage? { nil }
    func titled(_ subject: String) -> String { "\(subject) (\(phoneName))" }
    func newWindowItem(for pkg: String?, deviceId: String?) -> NewWindowItem {
        NewWindowItem(title: "New Window", enabled: false)
    }
    func openAdditional(pkg: String, deviceId: String) { calls.append("openAdditional") }
    func appWindowCount(pkg: String, deviceId: String) -> Int { 1 }
    func noteAdoptedPackage(_ pkg: String, stream: UInt32) { calls.append("noteAdoptedPackage") }
    func refreshNewWindowActions() { calls.append("refreshNewWindowActions") }
    func openPhonePage(_ url: URL) { calls.append("openPhonePage") }
    func nextPageFrontSeq() -> Int { 1 }

    func savedFrame(forKey key: String) -> NSRect? { nil }
    func saveFrame(_ frame: NSRect, forKey key: String) { calls.append("saveFrame") }
    func clampedToScreen(_ frame: NSRect) -> NSRect { frame }
    func nextCascadeOrigin(for window: NSWindow) -> NSPoint { NSPoint(x: 100, y: 700) }
    var floatWindows: Bool { false }

    var styleStore: WindowStyleStore { WindowStyleStore(defaults: profileDefaults) }
    var keepOnTopStore: KeepOnTopStore { KeepOnTopStore(defaults: profileDefaults) }
    var densityStore: WindowDensityStore { WindowDensityStore(defaults: profileDefaults) }
    var defaultDensity: Double { 1 }
    func setDensity(_ value: Double?, forPackage pkg: String) {
        densitySets.append((pkg, value))
        densityStore.set(value, forKey: pkg)
    }
    var showTouches = false
    var hoverEnabled = true
    var secondaryClick: SecondaryClick { .longPress }
    var revealDelay: RevealDelay { .short }
    var streamStrategy: MacStreamStrategy { MacStreamStrategy() }
    func pickHideControls(_ item: FullScreenMenuItem) { calls.append("pickHideControls") }
    var chromeStateFile: URL? { nil }

    var frontAsker: WindowFront.Asker { .person }
    var openHidden: Bool { false }
    func bringFront(_ controller: StreamWindowController, steps: [WindowFront.Step]) { calls.append("bringFront") }
    func noteFront(_ stream: UInt32) { calls.append("noteFront") }
    func noteKey(_ stream: UInt32) { calls.append("noteKey") }
    func noteKeyLost(_ stream: UInt32) { calls.append("noteKeyLost") }
    func closeFocusWillClose(_ controller: StreamWindowController) { calls.append("closeFocusWillClose") }
    func closeFocusDidClose(_ stream: UInt32) { calls.append("closeFocusDidClose") }
    func recordClose(_ stream: UInt32, cause: MCPWindowLedger.Cause) { calls.append("recordClose") }
    func macClosed(_ stream: UInt32, by client: MCPClientID?) { calls.append("macClosed") }
    func streamReopens(_ stream: UInt32) { calls.append("streamReopens:\(stream)") }
    func remove(stream: UInt32) { calls.append("remove:\(stream)") }

    func notePersonInput(_ stream: UInt32) { calls.append("personInput") }
    func handOverReason(_ stream: UInt32) -> String? { nil }
    func handOverDone(_ stream: UInt32) { calls.append("handOverDone") }
    func canKeep(_ stream: UInt32) -> Bool { false }
    func keep(_ stream: UInt32) { calls.append("keep") }

    func performMenuKey(_ event: StreamMenuKeyMachine.Event) {
        calls.append("menuKey:\(StreamMenuKeyMachine.name(of: event))")
    }
    var menuTracking = false

    func filesDropped(_ urls: [URL], targetPackage: String?) { calls.append("filesDropped:\(targetPackage ?? "")") }
    func dropDragged(_ drag: DropDrag, targetPackage: String?) { calls.append("dropDragged") }
}

@MainActor
final class StreamWindowHostingTests: XCTestCase {
    private static let pkg = "com.example.app"

    private func makeWindow() -> (AppWindowController, MockWindowHost) {
        let host = MockWindowHost(defaults: makeIsolatedDefaults("window-hosting"))
        let controller = AppWindowController(
            stream: 7, pkg: Self.pkg, activity: nil, label: "Example",
            host: host)
        return (controller, host)
    }

    // MARK: A window against the protocol alone

    func testAnAppWindowOpensAndSendsThroughItsHost() throws {
        let (controller, host) = makeWindow()
        defer { controller.window?.close() }
        XCTAssertEqual(controller.window?.title.isEmpty, false)
        controller.present(activate: false)
        XCTAssertTrue(host.calls.contains("bringFront"))
        controller.sendOpen()
        XCTAssertEqual(host.sink.sent, ["openApp:7:\(Self.pkg):false"])
        controller.sendOpen(newInstance: true)
        XCTAssertEqual(host.sink.sent.last, "openApp:7:\(Self.pkg):true")
        // WIN-94: nobody asked just now.
        controller.sendOpen(newInstance: false, take: false)
        XCTAssertEqual(host.sink.sent.last, "openApp:7:\(Self.pkg):false:no-take")
    }

    /// [WIN-93] A parked window has no stream: a resize, a pause, a Back and
    /// its close reach nobody, and the next open does.
    func testAParkedWindowSendsNothingUntilItIsAskedForAgain() {
        let (controller, host) = makeWindow()
        controller.present(activate: false)
        controller.appMoved(to: "Studio")
        host.sink.sent = []
        controller.sendResize()
        controller.setPaused(true)
        controller.session.nav(stream: 7, action: "back")
        XCTAssertEqual(host.sink.sent, [])
        XCTAssertTrue(controller.askAgain())
        XCTAssertTrue(host.calls.contains("streamReopens:7"))
        XCTAssertEqual(host.sink.sent.first, "openApp:7:\(Self.pkg):false")
        controller.appMoved(to: "Studio")
        host.sink.sent = []
        controller.window?.close()
        XCTAssertEqual(host.sink.sent, [], "⌘W on a moved window tells the phone nothing")
    }

    func testAResizeGoesToTheHostsSink() {
        let (controller, host) = makeWindow()
        defer { controller.window?.close() }
        controller.sendResize()
        XCTAssertEqual(host.sink.sent.filter { $0.hasPrefix("resizeWindow:") }, ["resizeWindow:7:true"])
    }

    func testThePersonsInputReachesTheSinkAndIsNoted() throws {
        let (controller, host) = makeWindow()
        defer { controller.window?.close() }
        let mapper = try XCTUnwrap(controller.videoView.inputMapper)
        // Drive mapper.send directly to exercise the hosting seam without synthesizing NSEvents.
        mapper.send?(.touch(TouchEvent(action: .down, nx: 0.5, ny: 0.5)))
        mapper.send?(.nav("back"))
        mapper.send?(.text("a"))
        XCTAssertEqual(host.sink.sent, ["touch:7", "nav:7:back", "text:7:a"])
        XCTAssertEqual(host.calls.filter { $0 == "personInput" }.count, 3)
    }

    func testStyleDensityAndKeepOnTopAreStoredThroughTheHost() {
        let (controller, host) = makeWindow()
        defer { controller.window?.close() }
        let styleKey = WindowStyleStore.key(forPackage: Self.pkg)
        let before = controller.style
        controller.toggleStyle()
        XCTAssertNotEqual(controller.style, before)
        XCTAssertEqual(host.styleStore.style(forKey: styleKey), controller.style)

        controller.adjustDensity(0.25)
        XCTAssertEqual(host.densitySets.map(\.pkg), [Self.pkg])
        XCTAssertNotNil(host.densitySets.first?.value)

        XCTAssertFalse(controller.keepOnTop)
        controller.toggleKeepOnTop()
        XCTAssertTrue(controller.keepOnTop)
        XCTAssertTrue(host.keepOnTopStore.isOn(forKey: KeepOnTopStore.key(forPackage: Self.pkg)))
    }

    func testClosingTellsTheHostAndSendsTheClose() throws {
        let (controller, host) = makeWindow()
        let window = try XCTUnwrap(controller.window)
        window.close()
        XCTAssertTrue(controller.hasClosed)
        XCTAssertEqual(host.sink.sent.last, "closeWindow:7")
        for call in [
            "closeFocusWillClose", "noteKeyLost", "recordClose", "macClosed", "remove:7",
            "closeFocusDidClose",
        ] {
            XCTAssertTrue(host.calls.contains(call), call)
        }
        let will = try XCTUnwrap(host.calls.firstIndex(of: "closeFocusWillClose"))
        let removed = try XCTUnwrap(host.calls.firstIndex(of: "remove:7"))
        let did = try XCTUnwrap(host.calls.firstIndex(of: "closeFocusDidClose"))
        XCTAssertLessThan(will, removed)
        XCTAssertLessThan(removed, did)
    }

    func testTheInProcessHostIsTheManagersAdapter() {
        let defaults = makeIsolatedDefaults("window-hosting-in-process")
        let session = Session(
            endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
            clientId: "test-client")
        let manager = WindowManager(session: session, defaults: defaults)
        let controller = AppWindowController(
            stream: 3, pkg: Self.pkg, activity: nil, label: "Example",
            manager: manager)
        defer { controller.window?.close() }
        let host = controller.host as? InProcessWindowHost
        XCTAssertTrue(host?.manager === manager)
        XCTAssertTrue(controller.session as AnyObject === session)
    }

    func testTheMenusHearTheWindowThroughItsHost() {
        let (controller, host) = makeWindow()
        defer { controller.window?.close() }
        controller.refreshMenuState()
        XCTAssertEqual(host.calls.last, "menuKey:streamValuesChanged")
    }

    // MARK: The shared library

    func testTheLibraryNamesItsWindowHostVersion() {
        // The C entry a Dock shim checks after `dlopen` (window-host.md §"The split").
        XCTAssertEqual(contiguaWindowHostABIVersion(), 1)
    }

    // MARK: The glass pill is AppKit

    func testTheGlassPillShowsItsTextAndSpinner() {
        let pill = GlassPillView(text: "Sending…", showsProgress: true)
        XCTAssertEqual(pill.text, "Sending…")
        XCTAssertTrue(pill.showsProgress)
        XCTAssertNil(pill.actionButton)
        XCTAssertEqual(pill.cornerRadius, 18)
        XCTAssertTrue(pill.contentView is NSStackView)
        XCTAssertGreaterThanOrEqual(pill.fittingSize.height, 36)
        XCTAssertGreaterThan(pill.fittingSize.width, 28)

        pill.setText("Sent", showsProgress: false)
        XCTAssertEqual(pill.text, "Sent")
        XCTAssertFalse(pill.showsProgress)
        XCTAssertNil(pill.actionButton)
    }

    func testTheGlassPillsButtonActsAndNamesItsHelp() throws {
        var pressed = 0
        let button = GlassPillButton(title: "Cancel", help: "Stop sending this file.") { pressed += 1 }
        let pill = GlassPillView(text: "Sending…", showsProgress: true, button: button)
        let link = try XCTUnwrap(pill.actionButton)
        XCTAssertEqual(link.title, "Cancel")
        XCTAssertEqual(link.attributedAlternateTitle.string, "Cancel")
        XCTAssertEqual(link.toolTip, "Stop sending this file.")
        XCTAssertEqual(link.accessibilityLabel(), "Stop sending this file.")
        link.performClick(nil)
        XCTAssertEqual(pressed, 1)
        let wide = pill.fittingSize.width

        pill.setText("Sending…", showsProgress: true)
        XCTAssertNil(pill.actionButton)
        XCTAssertLessThan(pill.fittingSize.width, wide)
    }

    func testTheGlassPillFadesAtOnceUnderReduceMotion() {
        let pill = GlassPillView(text: "Opened", showsProgress: false)
        XCTAssertNil(pill.fadeTarget)
        var done = false
        pill.fade(to: 1, reduceMotion: true) { done = true }
        XCTAssertTrue(done)
        XCTAssertEqual(pill.alphaValue, 1)
        XCTAssertEqual(pill.fadeTarget, 1)
        pill.fade(to: 0, reduceMotion: true)
        XCTAssertEqual(pill.alphaValue, 0)
        XCTAssertEqual(pill.fadeTarget, 0)
    }

    // MARK: The shim's video router (docs/design/window-host.md §"The split")

    /// A shim's window gets its frames off the main actor with the host's
    /// `seq` and `receivedAtUs` as its MCP-20 stamp, counts them in its
    /// stats, and its opening cover comes down at the stream's first frame,
    /// so the person's input is no longer held behind it.
    func testTheShimsRouterKeepsTheWireStampAndLiftsTheOpeningCover() {
        let (controller, _) = makeWindow()
        defer { controller.window?.close() }
        controller.present(activate: false)
        XCTAssertTrue(controller.isOpening, "the cover is up before any frame")
        let router = RemoteVideoRouter()
        router.set(WindowHostShimDriver.routerTarget(for: controller), stream: 7)
        router.file(
            .videoConfig(
                stream: 7, picture: PictureRect(x: 0, y: 0, w: 16, h: 16),
                config: VideoConfig(width: 16, height: 16, parameterSets: [0x67])))
        router.file(
            .videoData(
                stream: 7, seq: 41, receivedAtUs: 2_000_000,
                frame: VideoFrameData(ptsUs: 1, flags: 1, annexB: [0, 0, 1, 0x65])))
        router.file(
            .videoData(
                stream: 7, seq: 42, receivedAtUs: 2_016_000,
                frame: VideoFrameData(ptsUs: 2, flags: 0, annexB: [0, 0, 1, 0x41])))
        XCTAssertEqual(controller.frameClock.newest, 42)
        XCTAssertEqual(controller.frameClock.lastFrame ?? 0, 2.016, accuracy: 0.000_001)

        let deadline = Date().addingTimeInterval(2)
        while controller.isOpening, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(controller.isOpening, "the first frame lifted the cover")

        // A frame for a stream the router no longer has goes nowhere.
        router.set(nil, stream: 7)
        router.file(
            .videoData(
                stream: 7, seq: 43, receivedAtUs: 2_032_000,
                frame: VideoFrameData(ptsUs: 3, flags: 0, annexB: [0, 0, 1, 0x41])))
        XCTAssertEqual(controller.frameClock.newest, 42)
    }
}
