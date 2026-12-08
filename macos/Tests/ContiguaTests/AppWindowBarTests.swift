// The one-click Back on app, link and handoff windows (WIN-22): beside Live
// Text, the same Back as ⌘[, dimmed by the same rule while the picture is
// frozen or the phone is away, and a window minimum that fits the bar.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AppWindowBarTests: XCTestCase {
    private var fixture: MultiWindowFixture!

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    /// A click as the pointer makes it: a down and an up at the button's
    /// centre, in window coordinates.
    private func click(_ button: HeaderActionButton) {
        let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: centre, modifierFlags: [], timestamp: 0,
                                           windowNumber: button.window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
        }
    }

    private var navBacks: Int {
        fixture.session.sent("nav").filter { $0["action"] as? String == "back" }.count
    }

    func testAppLinkAndHandoffWindowsCarryBackBeforeLiveText_WIN22() {
        let app = fixture.open()
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .newWindow],
                       "[WIN-22] an app window: Back, then its \"+\", then Live Text")
        let back = app.chrome.actionsForTesting[0]
        XCTAssertEqual(back.symbol, "chevron.backward")
        XCTAssertEqual(back.help, "Back")
        let link = fixture.manager.openLink("https://example.com/a")
        XCTAssertEqual(link.chrome.actionsForTesting.map(\.kind), [.back], "[WIN-22] a link window: Back only")
        let handoff = fixture.manager.openHandoffWindow()
        XCTAssertEqual(handoff.chrome.actionsForTesting.map(\.kind), [.back], "[WIN-22] a handoff window: Back only")
        let phone = fixture.manager.openPhoneWindow()
        XCTAssertEqual(phone.chrome.actionsForTesting.map(\.kind), [.back, .home, .recents, .custom],
                       "the Phone Mirror keeps its own four")
    }

    func testAClickOnBackSendsOneBack_WIN22() throws {
        let app = fixture.open()
        app.window?.orderFront(nil)
        app.chrome.layoutChrome()
        let button = try XCTUnwrap(app.chrome.headerButton(for: .back))
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.toolTip, "Back")
        XCTAssertEqual(button.accessibilityLabel(), "Back")
        XCTAssertEqual(button.accessibilityRole(), .button)
        let before = navBacks
        click(button)
        XCTAssertEqual(navBacks, before + 1, "[WIN-22] one click is one nav back, as ⌘[")
    }

    /// The cover is a frozen mode from the open: Back is dimmed, says nothing
    /// of its own and sends nothing; the first frame brings it back.
    func testBackIsDimmedUnderTheOpeningCover_WIN22() throws {
        let app = fixture.open(firstFrame: false)
        let button = try XCTUnwrap(app.chrome.headerButton(for: .back))
        XCTAssertTrue(app.frozen)
        XCTAssertFalse(button.isEnabled, "[WIN-22] a frozen Back is dimmed")
        XCTAssertNil(button.disabledReason)
        XCTAssertFalse(app.chrome.enabledHeaderKinds.contains("back"))
        let before = navBacks
        click(button)
        XCTAssertEqual(navBacks, before, "a dimmed Back sends nothing")
        app.noteFirstFrame()
        // The first frame also refreshes the "+" (the bar may rebuild): read
        // the button the bar holds now.
        XCTAssertEqual(app.chrome.headerButton(for: .back)?.isEnabled, true, "the first frame frees it")
        XCTAssertEqual(app.chrome.enabledHeaderKinds.first, "back")
    }

    func testBackIsDimmedWithItsReasonWhileTheLinkIsDown_WIN22() throws {
        let app = fixture.open()
        let button = try XCTUnwrap(app.chrome.headerButton(for: .back))
        app.setLinkDown(true, at: ProcessInfo.processInfo.systemUptime)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.disabledReason, "Connect your phone to use these.")
        XCTAssertEqual(button.toolTip, "Connect your phone to use these.")
        XCTAssertFalse(HeaderActionPolicy.allowsPhoneShortcut(frozen: app.frozen, offline: true))
        let before = navBacks
        click(button)
        app.navigateBack(nil)
        XCTAssertEqual(navBacks, before, "[WIN-22] neither the dimmed button nor ⌘[ reaches a dead link")
        app.setLinkDown(false)
        XCTAssertTrue(button.isEnabled)
        XCTAssertNil(button.disabledReason)
    }

    // MARK: The order

    /// [WIN-22] [WIN-27] On a real app window the bar reads Back · Live Text ·
    /// +, in Framed (our bar) and Compact (AppKit's title bar), a capsule gap
    /// apart.
    func testAnAppWindowsBarIsBackThenLiveTextThenPlus_WIN22() throws {
        for style in [WindowStyle.framed, .compact] {
            fixture.manager.styleStore.set(style, forKey: WindowStyleStore.key(forPackage: MultiWindowFixture.chrome.pkg))
            let app = fixture.open()
            defer { app.window?.close() }
            XCTAssertEqual(app.style, style)
            app.window?.orderFront(nil)
            app.chrome.layoutChrome()
            let host = try XCTUnwrap(app.chrome.liveTextButton.superview, "\(style)")
            let backButton = try XCTUnwrap(app.chrome.headerButton(for: .back), "\(style)")
            let plusButton = try XCTUnwrap(app.chrome.headerButton(for: .newWindow), "\(style)")
            let back = backButton.convert(backButton.bounds, to: host)
            let live = app.chrome.liveTextButton.frame
            let plus = plusButton.convert(plusButton.bounds, to: host)
            XCTAssertLessThan(back.maxX, live.minX, "[WIN-22] \(style): Back before Live Text")
            XCTAssertLessThan(live.maxX, plus.minX, "[WIN-27] \(style): the \"+\" after Live Text")
            XCTAssertEqual(live.minX - back.maxX, HeaderBar.capsuleGap, accuracy: 0.5, "\(style)")
            XCTAssertEqual(plus.minX - live.maxX, HeaderBar.capsuleGap, accuracy: 0.5, "\(style)")
            // The action view spans Live Text's slot; Live Text is above it,
            // so its own click stays its own.
            let order = host.subviews
            let actionsIndex = try XCTUnwrap(order.firstIndex { backButton.isDescendant(of: $0) }, "\(style)")
            let liveIndex = try XCTUnwrap(order.firstIndex { $0 === app.chrome.liveTextButton }, "\(style)")
            XCTAssertGreaterThan(liveIndex, actionsIndex, "\(style): Live Text sits above the action view")
        }
    }

    // MARK: The minimum size

    func testTheMinimumSizeFitsTheBar_WIN22() throws {
        let floor = NSSize(width: 100, height: 80)
        let actions: [HeaderAction] = [.back {}, .newWindow(NewWindowItem(title: "New Chrome Window", enabled: true)) {}]
        let widened = HeaderBar.minimumWindowSize(floor: floor, actions: actions)
        XCTAssertEqual(widened.width, HeaderBar.minimumWidth(for: actions), "a narrow floor widens to the bar")
        XCTAssertEqual(widened.height, 80, "the height is the floor's")
        XCTAssertGreaterThan(HeaderBar.minimumWidth(for: actions), HeaderBar.minimumWidth(for: []),
                             "each control widens the bar's minimum")
        let wide = HeaderBar.minimumWindowSize(floor: NSSize(width: 900, height: 600), actions: actions)
        XCTAssertEqual(wide, NSSize(width: 900, height: 600), "a wider floor is kept")

        let app = fixture.open()
        let link = fixture.manager.openLink("https://example.com/b")
        let handoff = fixture.manager.openHandoffWindow()
        for controller in [app, link, handoff] as [StreamWindowController] {
            let window = try XCTUnwrap(controller.window)
            let streamFloor = controller.style.windowSize(stream: NSSize(width: 320, height: 240))
            XCTAssertEqual(window.minSize,
                           HeaderBar.minimumWindowSize(floor: streamFloor, actions: controller.headerActions()),
                           "[WIN-22] \(type(of: controller))'s minimum is the stream floor widened to its bar")
            XCTAssertGreaterThanOrEqual(window.minSize.width,
                                        HeaderBar.minimumWidth(for: controller.chrome.actionsForTesting))
        }
    }
}
