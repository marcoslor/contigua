// A window whose app went to another Mac, and one the phone has no room for
// (docs/specs/app-windows.md "An app that moved to another Mac", WIN-32,
// WIN-93, WIN-94): every row of the table, against a WindowManager and what
// reached the phone.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AppWindowMovedTests: XCTestCase {
    private var fixture: MultiWindowFixture!
    private let settings = MultiWindowFixture.settings
    private let chrome = MultiWindowFixture.chrome

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    private func move(_ window: StreamWindowController, to mac: String? = "Studio") {
        fixture.manager.handle(.windowClosed(stream: window.stream, reason: "moved_to_computer", mac: mac))
    }

    private var opens: [[String: Any]] { fixture.openRequests }

    // MARK: Moved

    /// [WIN-93] The window stays where it is, frozen, says where the app went
    /// once, and is no longer one of the phone's windows.
    func testAMovedAppLeavesItsWindowUnderTheCover() {
        let window = fixture.open(settings)
        let frame = window.window?.frame
        var spoken: [String] = []
        window.announceParked = { spoken.append($0) }
        XCTAssertTrue(fixture.manager.hasLiveStream)

        move(window)

        XCTAssertNotNil(fixture.manager.controller(for: window.stream))
        XCTAssertEqual(window.window?.frame, frame)
        XCTAssertEqual(window.movedTo, "Studio")
        XCTAssertTrue(window.frozen)
        XCTAssertEqual(window.mcpLifecycle, .moved)
        XCTAssertEqual(window.chrome.openingCover.displayedTitle, "Moved to Studio")
        XCTAssertEqual(window.chrome.openingCover.buttonLabel, "Bring It Here")
        XCTAssertEqual(spoken, ["Settings moved to Studio."])
        XCTAssertFalse(fixture.manager.hasLiveStream, "a moved window plays no sound")
        move(window, to: "Air")
        XCTAssertEqual(window.movedTo, "Studio", "a second close is ignored")
        window.noteFirstFrame()
        XCTAssertEqual(window.movedTo, "Studio", "a late frame is ignored")
        fixture.manager.handle(.phoneError(code: "no_stream", message: nil, stream: window.stream))
        XCTAssertEqual(window.movedTo, "Studio", "no_stream is ignored")
        XCTAssertEqual(spoken.count, 1)
    }

    /// [WIN-93] Any other close closes the window, as before.
    func testOtherClosesStillClose() {
        for reason in ["moved_to_phone", "app_exited", "requested", "error"] {
            let window = fixture.open(settings)
            fixture.manager.handle(.windowClosed(stream: window.stream, reason: reason))
            XCTAssertNil(fixture.manager.controller(for: window.stream), reason)
        }
    }

    /// [WIN-93] A moved window is not counted, and does not hold the New item
    /// as an opening one would.
    func testAMovedWindowIsNotOneOfThePhonesWindows() {
        fixture.manager.setMaxWindows(2)
        fixture.open(chrome)
        let moved = fixture.open(settings)
        XCTAssertEqual(fixture.manager.newWindowItem(for: chrome.pkg).blocker, .atCap)
        move(moved)
        XCTAssertTrue(fixture.manager.newWindowItem(for: chrome.pkg).enabled)
        let own = fixture.open(chrome)
        move(own)
        XCTAssertNotEqual(fixture.manager.newWindowItem(for: chrome.pkg).blocker, .opening)
    }

    /// [WIN-93] Bring It Here sends one open at the window's size that takes
    /// the app, under the opening cover; the first frame makes it live.
    func testBringItHereOpensTheAppHere() throws {
        let window = fixture.open(settings)
        window.agentCalled()  // a runner's screen may cover the window, which pauses it
        move(window)
        fixture.session.clearSent()
        XCTAssertTrue(window.chrome.openingCover.press("Bring It Here"))
        XCTAssertEqual(opens.count, 1)
        let asked = try XCTUnwrap(opens.first)
        XCTAssertEqual(asked["pkg"] as? String, settings.pkg)
        XCTAssertEqual(asked["stream"] as? Int, Int(window.stream))
        XCTAssertNil(asked["take"], "a person's open takes")
        XCTAssertNil(asked["newInstance"])
        XCTAssertFalse(window.isParked)
        XCTAssertTrue(window.isOpening)
        XCTAssertEqual(window.mcpLifecycle, .opening)
        XCTAssertFalse(window.askAgain(), "one press, one open")
        XCTAssertEqual(opens.count, 1)
        XCTAssertTrue(fixture.manager.markFirstFrame(stream: window.stream, hasWindow: true),
                      "the new stream's first frame is news")
        window.noteFirstFrame()
        XCTAssertFalse(window.isOpening)
        XCTAssertEqual(window.mcpLifecycle, .live)
    }

    /// [WIN-93] Brought back and refused, it fails as any opening does (WIN-11).
    func testBringItHereCanFailLikeAnyOpening() {
        let window = fixture.open(settings)
        move(window)
        window.askAgain()
        fixture.manager.handle(.phoneError(code: "launch_failed", message: nil, stream: window.stream))
        XCTAssertEqual(window.chrome.openingCover.displayedMessage, "Can't open Settings")
    }

    /// [WIN-2, WIN-93] Any request for the app brings it here, once, in the
    /// window that lost it.
    func testAskingForTheAppBringsItHere() {
        let window = fixture.open(settings)
        move(window)
        fixture.session.clearSent()
        XCTAssertTrue(fixture.manager.openOrRaise(pkg: settings.pkg) === window)
        XCTAssertEqual(opens.count, 1)
        fixture.manager.openOrRaise(pkg: settings.pkg)
        XCTAssertEqual(opens.count, 1, "it is opening now: WIN-2's raise")
        window.noteFirstFrame()
        move(window)
        fixture.manager.raiseByPerson(stream: window.stream)
        XCTAssertEqual(opens.count, 2, "the app's Dock icon")
    }

    /// [MCP-139] An agent's request raises nothing back: only a person does.
    func testAnAgentDoesNotBringTheAppHere() {
        let window = fixture.open(settings)
        move(window)
        fixture.session.clearSent()
        _ = fixture.manager.opening(by: .client(MCPClientID(1))) {
            fixture.manager.openOrRaise(pkg: settings.pkg)
        }
        XCTAssertEqual(opens.count, 0)
        XCTAssertEqual(window.movedTo, "Studio")
    }

    /// [WIN-93] While the phone is away the button is dimmed with its reason,
    /// no overlay replaces the words, and a reconnect sends nothing.
    func testADroppedLinkLeavesAMovedWindowAsItIs() {
        let window = fixture.open(settings)
        let live = fixture.open(chrome)
        move(window)
        fixture.session.clearSent()
        fixture.manager.linkLost()
        window.tickPicture(at: ProcessInfo.processInfo.systemUptime + 20)
        XCTAssertFalse(window.chrome.stallOverlay.isShowing)
        XCTAssertFalse(window.chrome.openingCover.buttonIsEnabled)
        XCTAssertEqual(window.chrome.openingCover.buttonHelp, "Connect your phone to use this.")
        XCTAssertFalse(window.askAgain())
        fixture.manager.openOrRaise(pkg: settings.pkg)
        XCTAssertEqual(opens.count, 0)
        fixture.manager.linkRestored()
        fixture.manager.reopenAll()
        XCTAssertEqual(opens.map { $0["stream"] as? Int }, [Int(live.stream)])
        XCTAssertEqual(window.movedTo, "Studio")
        XCTAssertTrue(window.chrome.openingCover.buttonIsEnabled)
    }

    /// [WIN-93] ⌘W closes it and the phone hears nothing.
    func testClosingAMovedWindowSendsNothing() {
        let window = fixture.open(settings)
        move(window)
        fixture.session.clearSent()
        window.window?.close()
        XCTAssertEqual(fixture.closeRequests.count, 0)
        XCTAssertNil(fixture.manager.controller(for: window.stream))
    }

    /// [WIN-93, WIN-90] A window an agent owns has no such state: it closes.
    func testAnAgentsWindowCloses() {
        let window = fixture.manager.opening(by: .client(MCPClientID(1))) {
            fixture.manager.openOrRaise(pkg: settings.pkg)
        }
        move(window!)
        XCTAssertNil(fixture.manager.controller(for: window!.stream))
    }

    /// [WIN-93] A link window asks for the app it showed, not for the link.
    func testALinkWindowAsksForItsApp() throws {
        let window = LinkWindowController(stream: 90, url: "https://example.com/a",
                                          manager: fixture.manager)
        defer { window.window?.close() }
        window.adopt(pkg: chrome.pkg)
        window.noteFirstFrame()
        window.appMoved(to: "Studio")
        XCTAssertEqual(window.movedTo, "Studio")
        XCTAssertEqual(window.chrome.openingCover.displayedTitle, "Moved to Studio")
        fixture.session.clearSent()
        XCTAssertTrue(window.askAgain())
        XCTAssertTrue(window.isOpening, "it wears the opening cover now")
        XCTAssertEqual(opens.first?["pkg"] as? String, chrome.pkg)
        XCTAssertEqual(fixture.session.sent("link.open").count, 0)
    }

    // MARK: Nobody asked just now (WIN-94)

    /// [WIN-94] A reopened window never takes an app; one another Mac has goes
    /// under the cover, and the others stream.
    func testAReconnectTakesNoApp() {
        let lost = fixture.open(settings)
        let kept = fixture.open(chrome)
        fixture.manager.linkLost()
        fixture.manager.linkRestored()
        fixture.session.clearSent()
        fixture.manager.reopenAll()
        XCTAssertEqual(opens.count, 2)
        XCTAssertTrue(opens.allSatisfy { $0["take"] as? Bool == false })
        fixture.manager.handle(.phoneError(code: "in_use", message: nil, stream: lost.stream, mac: "Studio"))
        XCTAssertEqual(lost.movedTo, "Studio")
        XCTAssertNil(kept.movedTo)
    }

    /// [WIN-94, MCP-139] An agent's open says so, and leaves no window behind.
    func testAnAgentsOpenTakesNothingAndCloses() throws {
        let window = try XCTUnwrap(fixture.manager.opening(by: .client(MCPClientID(1))) {
            fixture.manager.openOrRaise(pkg: settings.pkg)
        })
        XCTAssertEqual(opens.last?["take"] as? Bool, false)
        fixture.manager.handle(.phoneError(code: "in_use", message: nil, stream: window.stream, mac: "Studio"))
        XCTAssertNil(fixture.manager.controller(for: window.stream))
        XCTAssertEqual(fixture.manager.inUseMacs[window.stream], "Studio")
    }

    // MARK: No room (WIN-32)

    /// [WIN-32] The phone's refusal stays in the window that asked, with where
    /// the windows are; Try Again sends the same open once.
    func testNoRoomStaysInItsOwnWindow() throws {
        var banners: [String] = []
        fixture.manager.onTooManyWindows = { banners.append($0) }
        fixture.manager.handle(.otherMacs([OtherMac(name: "Studio", windows: 3)]))
        fixture.open(chrome, taskLabel: "Docs")
        let window = fixture.open(settings, firstFrame: false)
        var spoken: [String] = []
        window.announceParked = { spoken.append($0) }
        fixture.session.clearSent()

        fixture.manager.handle(.phoneError(code: "too_many_windows", message: nil, stream: window.stream))

        let line = "Pixel 9 runs 4 app windows at once. Close one here or on Studio."
        XCTAssertEqual(window.chrome.openingCover.displayedTitle, "No room for Settings yet")
        XCTAssertEqual(window.chrome.openingCover.displayedSecondary, line)
        XCTAssertEqual(spoken, ["No room for Settings yet. \(line)"])
        XCTAssertEqual(banners, [], "the window says it; no banner somewhere else")
        XCTAssertEqual(opens.count, 0, "nothing retries by itself")
        XCTAssertTrue(window.chrome.openingCover.press("Try Again"))
        XCTAssertEqual(opens.count, 1)
        fixture.manager.handle(.phoneError(code: "too_many_windows", message: nil, stream: window.stream))
        XCTAssertTrue(window.isParked, "refused twice")
        window.agentCalled()  // a runner's screen may cover the window, which pauses it
        window.askAgain()
        window.noteFirstFrame()
        XCTAssertFalse(window.isParked)
        XCTAssertEqual(window.mcpLifecycle, .live)
    }

    /// [WIN-32, WIN-25] An added window asks again for another task of its app.
    func testTryAgainSendsTheSameOpen() throws {
        fixture.open(chrome, taskLabel: "Docs")
        let added = try XCTUnwrap(fixture.add(chrome, firstFrame: false))
        fixture.manager.handle(.phoneError(code: "too_many_windows", message: nil, stream: added.stream))
        fixture.session.clearSent()
        added.askAgain()
        XCTAssertEqual(opens.first?["newInstance"] as? Bool, true)
    }

    /// [WIN-32, MCP-6] A window an agent asked for closes; its call answers,
    /// and the person's Deck shows nothing.
    func testAnAgentsWindowWithoutRoomCloses() throws {
        var banners: [String] = []
        fixture.manager.onTooManyWindows = { banners.append($0) }
        let window = try XCTUnwrap(fixture.manager.opening(by: .client(MCPClientID(1))) {
            fixture.manager.openOrRaise(pkg: settings.pkg)
        })
        fixture.manager.handle(.phoneError(code: "too_many_windows", message: nil, stream: window.stream))
        XCTAssertNil(fixture.manager.controller(for: window.stream))
        XCTAssertEqual(banners, [])
    }
}
