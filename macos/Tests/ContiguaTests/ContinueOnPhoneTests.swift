// Phone ▸ Continue on Phone on the Mac (StreamWindow+ContinueOnPhone.swift,
// MenuMarks.swift, WindowManager.swift): when the item may act, the one
// `task.release` it sends, the window that stays with one line on
// `cannot_return` or a silent phone, and the window that closes on its existing
// path on `moved_to_phone` [WIN-83] [MENU-20].

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class ContinueOnPhoneTests: XCTestCase {
    private var fixture: MultiWindowFixture!
    private var extra: [NSWindowController] = []

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
    }

    override func tearDown() {
        for controller in extra { controller.window?.close() }
        extra = []
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    /// A clock that never answers: the deadline and the line's hold stay
    /// pending until their task is cancelled (the window's close does it).
    /// An empty stream parks the task without any wall-clock wait.
    private static let never: @Sendable (Duration) async -> Void = { _ in
        await parkUntilCancelled()
    }

    private func liveApp() -> AppWindowController {
        let window = fixture.open()
        window.continueOnPhoneSleep = Self.never
        return window
    }

    private func releases() -> [[String: Any]] { fixture.session.sent("task.release") }

    private func escEvent() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                         keyCode: InputMapper.keyCodeEscape)!
    }

    private func spin(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return condition()
    }

    // MARK: When the item may act

    /// [MENU-20] A live app, link or handoff window may continue on the phone;
    /// a window still opening, the Phone Mirror and a dropped link may not.
    func testTheRuleFollowsTheWindowKindAndItsState() {
        let app = liveApp()
        XCTAssertTrue(app.canContinueOnPhone)
        XCTAssertTrue(app.menuValues.continueOnPhone, "the menu reads the window's own rule")

        let opening = fixture.open(MultiWindowFixture.settings, firstFrame: false)
        XCTAssertFalse(opening.canContinueOnPhone, "no first frame yet")

        let handoff = HandoffWindowController(stream: 20, manager: fixture.manager)
        extra.append(handoff)
        handoff.noteFirstFrame()
        XCTAssertTrue(handoff.canContinueOnPhone, "a handoff window is one task on its own display")

        let link = LinkWindowController(stream: 21, url: "https://example.com", manager: fixture.manager)
        extra.append(link)
        link.noteFirstFrame()
        XCTAssertTrue(link.canContinueOnPhone, "a link window too")

        let mirror = PhoneWindowController(stream: 22, phone: nil, manager: fixture.manager)
        extra.append(mirror)
        mirror.noteFirstFrame()
        XCTAssertFalse(mirror.canContinueOnPhone, "the Phone Mirror shows display 0 already")
        XCTAssertFalse(mirror.menuValues.continueOnPhone)

        fixture.manager.linkLost()
        XCTAssertFalse(app.canContinueOnPhone, "a dropped link")
    }

    /// [MENU-20] The item follows the key window and the connection: enabled
    /// for a key app window on an online phone, disabled with the Deck (or
    /// any non-stream window) key, the window's own rule off, or the phone away.
    func testTheMenuItemFollowsTheKeyWindowAndTheConnection() {
        let items = [MenuMarks.Item(title: "Continue on Phone")]
        let stream = StreamMenuState()
        var phone = PhoneControlsState()
        phone.connection = .online
        func edit() -> MenuMarks.Edit? {
            MenuMarks.phoneEdits(items: items, phone: phone, stream: stream)
                .first { if case .enable = $0 { return true } else { return false } }
        }

        XCTAssertEqual(edit(), .enable(["Continue on Phone"], false), "no stream window key")
        stream.handle(.streamBecameKey(StreamMenuValues(stream: 1, continueOnPhone: true)))
        XCTAssertEqual(edit(), .enable(["Continue on Phone"], true))
        XCTAssertTrue(MenuSnapshot(stream: stream, phone: MenuSnapshot.Phone(phone)).continueOnPhoneEnabled)

        for away in [PhoneControlsState.Connection.idle, .reconnecting, .offline, .connecting] {
            phone.connection = away
            XCTAssertEqual(edit(), .enable(["Continue on Phone"], false), "\(away)")
            XCTAssertFalse(MenuSnapshot(stream: stream, phone: MenuSnapshot.Phone(phone)).continueOnPhoneEnabled,
                           "\(away)")
        }
        phone.connection = .online

        stream.handle(.streamValuesChanged(StreamMenuValues(stream: 1, continueOnPhone: false)))
        XCTAssertEqual(edit(), .enable(["Continue on Phone"], false), "the window's rule says no")
        stream.handle(.streamBecameKey(StreamMenuValues(stream: 2, phoneWindow: true)))
        XCTAssertEqual(edit(), .enable(["Continue on Phone"], false), "the Phone Mirror")
        stream.handle(.streamBecameKey(StreamMenuValues(stream: 1, continueOnPhone: true)))
        stream.handle(.otherWindowBecameKey)
        XCTAssertEqual(edit(), .enable(["Continue on Phone"], false), "the Deck, Settings or a sheet")
    }

    /// [MENU-20] The help tag is honest about the lock, and the title is the
    /// one the menus check reads back.
    func testTheHelpTagSaysTheLockStays() {
        XCTAssertEqual(ContinueOnPhoneCopy.title, "Continue on Phone")
        XCTAssertTrue(ContinueOnPhoneCopy.help.contains("stays behind the lock screen until you unlock"))
    }

    /// [MENU-20] ⇧⌘↩ stays the Mac's in a stream window; ⌘↩ alone still
    /// reaches the phone's app as before.
    func testShiftCommandReturnNeverReachesThePhone() {
        XCTAssertNil(InputMapper.chordKey(keyCode: 36, characters: "\r", flags: [.command, .shift]))
        XCTAssertNotNil(InputMapper.chordKey(keyCode: 36, characters: "\r", flags: [.command]))
    }

    // MARK: The request

    /// [WIN-83] The pick sends one `task.release` for the window's stream, and
    /// a second pick while it is in flight sends nothing.
    func testThePickSendsOneReleaseAndOnlyOne() {
        let app = liveApp()
        fixture.session.clearSent()

        app.requestContinueOnPhone()
        XCTAssertEqual(releases().count, 1)
        XCTAssertEqual(releases().first?["stream"] as? Int, Int(app.stream))
        XCTAssertEqual(Set(releases().first?.keys.map { $0 } ?? []), ["t", "stream"])
        XCTAssertTrue(app.continueOnPhone.isPending)
        XCTAssertFalse(app.canContinueOnPhone, "the item is disabled while one is in flight")

        app.requestContinueOnPhone()
        XCTAssertEqual(releases().count, 1, "one request in flight per window")
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty)
    }

    /// [WIN-83] The Phone Mirror and a window still opening send nothing.
    func testTheMirrorAndAnOpeningWindowSendNothing() {
        let mirror = PhoneWindowController(stream: 22, phone: nil, manager: fixture.manager)
        extra.append(mirror)
        mirror.noteFirstFrame()
        let opening = fixture.open(firstFrame: false)
        fixture.session.clearSent()

        mirror.requestContinueOnPhone()
        opening.requestContinueOnPhone()

        XCTAssertTrue(releases().isEmpty)
    }

    /// [WIN-83] `cannot_return`: the window stays open, says so in one line
    /// with the app's name, and may be asked again.
    func testCannotReturnKeepsTheWindowAndShowsTheLine() {
        let app = liveApp()
        app.requestContinueOnPhone()
        fixture.session.clearSent()

        fixture.manager.handle(.phoneError(code: "cannot_return", message: nil, stream: app.stream))

        XCTAssertEqual(fixture.manager.appWindows(pkg: MultiWindowFixture.chrome.pkg).count, 1)
        XCTAssertTrue(app.window?.isVisible == true, "the window stays open")
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty)
        XCTAssertTrue(app.isContinueOnPhoneNoticeVisible)
        XCTAssertEqual(app.continueOnPhoneNotice?.text,
                       "Couldn't move Chrome to your phone. It's still open here.")
        XCTAssertFalse(app.continueOnPhone.isPending)
        XCTAssertTrue(app.canContinueOnPhone, "the person may try again")
    }

    /// [WIN-83] Esc takes the line away and never becomes the phone's Back.
    func testEscDismissesTheLineWithoutSendingBack() {
        let app = liveApp()
        app.requestContinueOnPhone()
        fixture.manager.handle(.phoneError(code: "cannot_return", message: nil, stream: app.stream))
        let mapper = app.videoView.inputMapper
        var commands: [InputMapper.Command] = []
        mapper?.send = { commands.append($0) }
        mapper?.escapeAllowed = { true }

        mapper?.keyDown(escEvent())

        XCTAssertFalse(app.isContinueOnPhoneNoticeVisible, "Esc left the line up")
        XCTAssertTrue(commands.isEmpty, "Esc became the phone's Back over the line")
    }

    /// [WIN-83] The line leaves on its own after its hold.
    func testTheLineLeavesAfterItsHold() {
        let app = liveApp()
        app.continueOnPhoneSleep = { _ in }
        app.showContinueOnPhoneNotice()
        XCTAssertTrue(spin { !app.isContinueOnPhoneNoticeVisible }, "the line stayed up after its hold")
    }

    /// [WIN-83] No answer within the deadline shows the same line; the window stays.
    func testNoAnswerInTimeShowsTheLine() {
        let app = liveApp()
        app.continueOnPhoneNoticeHold = .seconds(600)
        // The deadline passes at once; the line's own hold never does.
        app.continueOnPhoneSleep = { duration in
            guard duration == .seconds(600) else { return }
            await parkUntilCancelled()
        }

        app.requestContinueOnPhone()

        XCTAssertTrue(spin { app.isContinueOnPhoneNoticeVisible }, "no line after the deadline")
        XCTAssertFalse(app.continueOnPhone.isPending)
        XCTAssertTrue(app.window?.isVisible == true)
    }

    /// [WIN-83] `moved_to_phone` closes the window on its existing remote path:
    /// no `window.close` goes back, no line shows, and a late refusal finds
    /// the request closed.
    func testMovedToPhoneClosesTheWindowQuietly() {
        let app = liveApp()
        app.requestContinueOnPhone()
        fixture.session.clearSent()

        fixture.manager.handle(.windowClosed(stream: app.stream, reason: "moved_to_phone"))

        XCTAssertTrue(fixture.manager.appWindows(pkg: MultiWindowFixture.chrome.pkg).isEmpty)
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty)
        XCTAssertEqual(app.continueOnPhone.state, .closed)
        XCTAssertNil(app.continueOnPhoneNotice)

        app.continueOnPhoneRefused()
        XCTAssertNil(app.continueOnPhoneNotice, "a late answer acts on nothing")
    }

    /// [WIN-83] A link that drops while waiting ends the wait without the line.
    func testALinkDropEndsTheWaitWithoutTheLine() {
        let app = liveApp()
        app.requestContinueOnPhone()

        fixture.manager.linkLost()

        XCTAssertFalse(app.continueOnPhone.isPending)
        XCTAssertFalse(app.isContinueOnPhoneNoticeVisible)
    }
}

/// Suspends until the calling task is cancelled, with no clock: a stream that
/// never yields, finished by the cancellation handler (which also keeps its
/// continuation alive until then).
private func parkUntilCancelled() async {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    await withTaskCancellationHandler {
        for await _ in stream {}
    } onCancel: {
        continuation.finish()
    }
}
