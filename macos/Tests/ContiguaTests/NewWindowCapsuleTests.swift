// The app window's "+" (WIN-25, WIN-27): New <App> Window on the bar after
// Live Text (Back · Live Text · +), the File item's own state — enabled for an app that opens several
// windows, dimmed with the item's sentence otherwise, following every change
// at once — and hidden with the bar under the cover and in full screen.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class NewWindowCapsuleTests: XCTestCase {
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

    private func capsule(_ window: AppWindowController,
                         file: StaticString = #filePath, line: UInt = #line) throws -> HeaderActionButton {
        try XCTUnwrap(window.chrome.headerButton(for: .newWindow), "no \"+\" on the bar", file: file, line: line)
    }

    private func click(_ button: HeaderActionButton) {
        let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: centre, modifierFlags: [], timestamp: 0,
                                           windowNumber: button.window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
        }
    }

    private var chromePkg: String { MultiWindowFixture.chrome.pkg }

    // MARK: Its words

    func testTheCapsuleNamesTheAppAndItsKey_WIN27() throws {
        let window = fixture.open()
        let action = try XCTUnwrap(window.chrome.actionsForTesting.last)
        XCTAssertEqual(action.kind, .newWindow)
        XCTAssertEqual(action.symbol, "plus.rectangle.on.rectangle")
        XCTAssertEqual(action.help, "New Chrome Window (⌘N)", "[WIN-27] the help tag names the item and its key")
        let button = try capsule(window)
        XCTAssertTrue(button.isEnabled, "[WIN-27] Chrome may open another window")
        XCTAssertNil(button.disabledReason)
        XCTAssertEqual(button.toolTip, "New Chrome Window (⌘N)")
        XCTAssertEqual(button.accessibilityLabel(), "New Chrome Window (⌘N)")
    }

    func testAClickOpensOneMoreWindowWithNewInstance_WIN25() throws {
        let window = fixture.open()
        let before = fixture.openRequests.count
        click(try capsule(window))
        XCTAssertEqual(fixture.openRequests.count, before + 1, "[WIN-25] one window.open")
        XCTAssertEqual(fixture.openRequests.last?["newInstance"] as? Bool, true)
        XCTAssertEqual(fixture.manager.appWindows(pkg: chromePkg).count, 2)
    }

    // MARK: Dimmed, with the item's sentence

    func testASingleWindowAppDimsItWithItsSentenceAndSendsNothing_WIN27() throws {
        let window = fixture.open(MultiWindowFixture.settings)
        let button = try capsule(window)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.disabledReason, "Settings opens one window at a time.")
        XCTAssertEqual(button.toolTip, "Settings opens one window at a time.")
        XCTAssertEqual(button.accessibilityHelp(), "Settings opens one window at a time.",
                       "[WIN-27] the VoiceOver hint is the same sentence")
        XCTAssertFalse(window.chrome.enabledHeaderKinds.contains("newWindow"))
        let before = fixture.openRequests.count
        click(button)
        window.openAnotherWindow()
        XCTAssertEqual(fixture.openRequests.count, before, "[WIN-27] a dimmed \"+\" sends nothing")
    }

    func testAtTheCapEveryWindowOfTheAppSaysCloseOneAndAClosedOneFreesIt_WIN27() throws {
        fixture.manager.setMaxWindows(2)
        let first = fixture.open(taskLabel: "Docs")
        let second = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        for window in [first, second] {
            let button = try capsule(window)
            XCTAssertFalse(button.isEnabled)
            XCTAssertEqual(button.disabledReason, "Close a Chrome window to open another.")
        }
        let before = fixture.openRequests.count
        click(try capsule(first))
        XCTAssertEqual(fixture.openRequests.count, before, "[WIN-27] nothing at the cap")
        second.window?.close()
        let freed = try capsule(first)
        XCTAssertTrue(freed.isEnabled, "[WIN-27] a closed window frees the \"+\" at once")
        XCTAssertNil(freed.disabledReason)
    }

    /// The cap the phone reports moves the "+" as soon as it arrives.
    func testANewCapIsFollowedAtOnce_WIN27() throws {
        let window = fixture.open()
        XCTAssertTrue(try capsule(window).isEnabled)
        fixture.manager.setMaxWindows(1)
        XCTAssertEqual(try capsule(window).disabledReason, "Close a Chrome window to open another.")
        fixture.manager.setMaxWindows(nil)
        XCTAssertTrue(try capsule(window).isEnabled)
    }

    /// One window still opening holds the "+" of the app's other windows with
    /// its own sentence; its first frame frees them.
    func testAWindowStillOpeningHoldsTheOthersUntilItsFirstFrame_WIN27() throws {
        let first = fixture.open(taskLabel: "Docs")
        let second = try XCTUnwrap(fixture.add(taskLabel: "Mail", firstFrame: false))
        let held = try capsule(first)
        XCTAssertFalse(held.isEnabled)
        XCTAssertEqual(held.disabledReason, "Opening on your phone…")
        second.noteFirstFrame()
        XCTAssertTrue(try capsule(first).isEnabled, "[WIN-27] the first frame frees the app's \"+\"")
    }

    // MARK: Frozen and offline

    func testWhileTheLinkIsDownItIsDimmedWithTheOfflineSentence_WIN27() throws {
        let window = fixture.open()
        fixture.manager.linkLost()
        let button = try capsule(window)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.disabledReason, "Connect your phone to open another window.")
        let before = fixture.openRequests.count
        click(button)
        XCTAssertEqual(fixture.openRequests.count, before, "[WIN-27] nothing into a dead link")
        fixture.manager.linkRestored()
        XCTAssertTrue(try capsule(window).isEnabled)
    }

    /// A frozen picture dims it like every bar control (WIN-22); a reason of
    /// its own still reads through.
    func testAFrozenPictureDimsIt_WIN27() throws {
        let opening = fixture.open(firstFrame: false)
        XCTAssertTrue(opening.frozen)
        XCTAssertFalse(try capsule(opening).isEnabled)
        let plain = HeaderAction.newWindow(NewWindowItem(title: "New Chrome Window", enabled: true), perform: {})
        let single = HeaderAction.newWindow(NewWindowItem(title: "New Settings Window", enabled: false,
                                                          help: "Settings opens one window at a time."),
                                            perform: {})
        let policy = HeaderActionPolicy.state(plain, frozen: true, offline: false)
        XCTAssertFalse(policy.enabled)
        XCTAssertNil(policy.reason, "frozen alone: the help tag stays the item's name")
        let own = HeaderActionPolicy.state(single, frozen: true, offline: false)
        XCTAssertEqual(own.reason, "Settings opens one window at a time.")
        let offline = HeaderActionPolicy.state(single, frozen: false, offline: true)
        XCTAssertEqual(offline.reason, "Connect your phone to open another window.", "the link's reason first")
    }

    // MARK: Hidden

    func testItHidesWithTheBarUnderTheCoverAndInFullScreen_WIN27() throws {
        let window = fixture.open(firstFrame: false)
        window.chrome.layoutChrome()
        XCTAssertTrue(window.chrome.actionsHiddenForTesting, "[WIN-27] hidden under the opening cover")
        XCTAssertNil(window.chrome.headerButtonCentre(.newWindow))
        window.noteFirstFrame()
        window.chrome.layoutChrome()
        XCTAssertFalse(window.chrome.actionsHiddenForTesting, "the first frame brings it")
        window.simulateFullScreenForTesting(true)
        window.chrome.layoutChrome()
        XCTAssertTrue(window.chrome.actionsHiddenForTesting, "[WIN-27] hidden in full screen")
        XCTAssertNil(window.chrome.headerButtonCentre(.newWindow))
        window.simulateFullScreenForTesting(false)
        window.chrome.layoutChrome()
        XCTAssertFalse(window.chrome.actionsHiddenForTesting)
    }

    // MARK: The phone's other windows

    func testOnlyAppWindowsCarryIt_WIN27() {
        let link = fixture.manager.openLink("https://example.com/a")
        let handoff = fixture.manager.openHandoffWindow()
        let phone = fixture.manager.openPhoneWindow()
        for controller in [link, handoff, phone] as [StreamWindowController] {
            XCTAssertNil(controller.chrome.headerButton(for: .newWindow), "\(type(of: controller))")
        }
    }
}
