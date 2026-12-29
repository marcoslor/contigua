// The opening cover's machine (docs/UX.md "Opening a window", the L1 design):
// opening -> slow at 5 s -> failed at 20 s, the first frame ending it, the
// phone's refusal failing it at once, and Cancel closing the window. The
// transition is pure, so every edge is pinned with a fake clock.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

final class OpeningCoverTests: XCTestCase {
    private func transition(_ state: OpeningCover.State, _ event: OpeningCover.Event,
                            startedAt: TimeInterval = 100, now: TimeInterval = 100)
        -> (OpeningCover.State, [OpeningCover.Action]) {
        OpeningCover.transition(state, event, startedAt: startedAt, now: now)
    }

    func testTheCoverMovesThroughItsPhasesAtFiveAndTwentySeconds() {
        let cover = OpeningCover(startedAt: 100)
        XCTAssertEqual(cover.phase(at: 100), .opening)
        XCTAssertEqual(cover.phase(at: 104.9), .opening)
        XCTAssertEqual(cover.phase(at: 105), .slow)
        XCTAssertEqual(cover.phase(at: 119.9), .slow)
        XCTAssertEqual(cover.phase(at: 120), .failed(reason: nil))
        XCTAssertEqual(cover.phase(at: 400), .failed(reason: nil))
        XCTAssertTrue(cover.isUp)
    }

    func testTheFirstFrameEndsTheCoverForGoodAndIsNotedOnce() {
        var cover = OpeningCover(startedAt: 0)
        XCTAssertEqual(cover.handle(.firstFrame, at: 3), [])
        XCTAssertEqual(cover.phase(at: 3), nil)
        XCTAssertNil(cover.handle(.firstFrame, at: 4), "the first frame is noted once")
        XCTAssertNil(cover.phase(at: 30), "no failure once the picture is in")
        XCTAssertNil(cover.handle(.refused("app_disabled"), at: 5), "a refusal cannot reopen a live cover")
        XCTAssertNil(cover.handle(.cancel, at: 6), "Cancel does nothing once the picture is in")
    }

    func testALateFirstFrameEndsTheFailure() {
        var cover = OpeningCover(startedAt: 0)
        XCTAssertEqual(cover.phase(at: 21), .failed(reason: nil))
        XCTAssertEqual(cover.handle(.firstFrame, at: 22), [])
        XCTAssertNil(cover.phase(at: 22), "the phone can still produce the picture after the 20 s mark")
    }

    func testARefusalFailsTheCoverAtOnceWithItsReason() {
        var cover = OpeningCover(startedAt: 0)
        XCTAssertEqual(cover.handle(.refused("app_disabled"), at: 2), [])
        XCTAssertEqual(cover.phase(at: 2), .failed(reason: "The app is disabled on the phone."))
        XCTAssertEqual(cover.phase(at: 60), cover.phase(at: 2),
                       "the refusal stands; the 20 s clock never takes it over")
        XCTAssertNil(cover.handle(.refused("app_missing"), at: 3), "the first refusal is the one shown")
        XCTAssertEqual(cover.phase(at: 3), .failed(reason: "The app is disabled on the phone."))
    }

    func testRefusedCodesMapToTheirReasonLine() {
        XCTAssertEqual(OpeningCover.reason(for: "app_disabled"), "The app is disabled on the phone.")
        XCTAssertEqual(OpeningCover.reason(for: "app_missing"), "The app isn't installed any more.")
        XCTAssertEqual(OpeningCover.reason(for: "not_installed"), "The app isn't installed any more.")
        XCTAssertEqual(OpeningCover.reason(for: "mirror_unavailable"),
                       "This phone can't share its screen with Contigua.")
        XCTAssertNil(OpeningCover.reason(for: "launch_failed"))
        XCTAssertNil(OpeningCover.reason(for: "bad_request"))
        XCTAssertNil(OpeningCover.reason(for: "something_new"))
    }

    /// WIN-74: a phone that would share its own screen's display group refuses
    /// the window; the cover fails at once and says why, Close only.
    func testTheUnsupportedPhoneSaysWhy() {
        XCTAssertEqual(OpeningCover.reason(for: "windows_unsupported"),
                       "This phone can't give app windows a screen of their own.")
        var cover = OpeningCover(startedAt: 0)
        cover.handle(.refused("windows_unsupported"), at: 0.4)
        XCTAssertEqual(cover.phase(at: 0.4),
                       .failed(reason: "This phone can't give app windows a screen of their own."))
    }

    func testAnUnknownCodeFailsWithoutAReasonLine() {
        var cover = OpeningCover(startedAt: 0)
        cover.handle(.refused("something_new"), at: 1)
        XCTAssertEqual(cover.phase(at: 1), .failed(reason: nil))
    }

    func testCancelClosesTheWindowFromOpeningOrSlowOnly() {
        for state in [OpeningCover.State.opening, .slow] {
            let (next, actions) = transition(state, .cancel)
            XCTAssertEqual(next, .closed)
            XCTAssertEqual(actions, [.closeWindow])
        }
        XCTAssertEqual(transition(.failed(reason: nil), .cancel).1, [], "a failed cover offers Close only")
        XCTAssertEqual(transition(.live, .cancel).1, [], "a live window has no cover to cancel")
    }

    func testIgnoredEventsLeaveTheStateAlone() {
        // A tick after the failure, and a tick in the opening state under 5 s.
        XCTAssertEqual(transition(.failed(reason: nil), .tick(30)).0, .failed(reason: nil))
        XCTAssertEqual(transition(.opening, .tick(1)).0, .opening)
        XCTAssertEqual(transition(.slow, .tick(6)).1, [])
        // A refusal with no state to move.
        XCTAssertEqual(transition(.live, .refused("app_missing")).0, .live)
        XCTAssertEqual(transition(.closed, .tick(1)).0, .closed)
        XCTAssertEqual(transition(.closed, .firstFrame).0, .closed)
        // handle() reports an ignored event as nil, so nothing is logged.
        var cover = OpeningCover(startedAt: 0)
        XCTAssertEqual(cover.handle(.cancel, at: 1), [.closeWindow])
        XCTAssertNil(cover.handle(.cancel, at: 2), "the second Cancel is ignored in .closed")
    }

    func testTheTitlesAndSentencesAreTheDocumentedOnes() {
        XCTAssertEqual(OpeningCover.title(name: "Chrome", phone: "Pixel 9", phoneMode: false), "Chrome")
        XCTAssertEqual(OpeningCover.title(name: "Pixel 9", phone: "Pixel 9", phoneMode: true), "Pixel 9")
        XCTAssertEqual(OpeningCover.title(name: "", phone: "", phoneMode: true), "Your phone")
        XCTAssertEqual(OpeningCover.spokenTitle(name: "Chrome", phone: "Pixel 9", phoneMode: false),
                       "Chrome — opening on Pixel 9")
        XCTAssertEqual(OpeningCover.spokenTitle(name: "Pixel 9", phone: "Pixel 9", phoneMode: true),
                       "Phone — opening on Pixel 9")
        XCTAssertEqual(OpeningCover.spokenTitle(name: "Chrome", phone: "", phoneMode: false),
                       "Chrome — opening on your phone")
        XCTAssertEqual(OpeningCover.lead(name: "Chrome", phoneMode: false), "Can't open Chrome")
        XCTAssertEqual(OpeningCover.lead(name: "Pixel 9", phoneMode: true), "Can't show your phone")
    }

    func testTheDisplayFollowsThePhase() {
        let opening = OpeningCover.display(.opening, name: "Chrome", phone: "Pixel 9", phoneMode: false)
        XCTAssertEqual(opening?.secondary, nil)
        XCTAssertEqual(opening?.showsCancel, false)
        XCTAssertEqual(opening?.showsClose, false)
        let slow = OpeningCover.display(.slow, name: "Chrome", phone: "Pixel 9", phoneMode: false)
        XCTAssertEqual(slow?.secondary, "Taking longer than usual")
        XCTAssertEqual(slow?.showsCancel, true)
        let failed = OpeningCover.display(.failed(reason: "The app is disabled on the phone."),
                                          name: "Chrome", phone: "Pixel 9", phoneMode: false)
        XCTAssertEqual(failed?.lead, "Can't open Chrome")
        XCTAssertEqual(failed?.reason, "The app is disabled on the phone.")
        XCTAssertEqual(failed?.showsClose, true)
        XCTAssertEqual(failed?.showsCancel, false)
        XCTAssertNil(OpeningCover.display(nil, name: "Chrome", phone: "Pixel 9", phoneMode: false))
    }

    // MARK: The parked states (WIN-32, WIN-93)

    private static let line = "Pixel 9 runs 4 app windows at once. Close one here."
    private static let parked: [OpeningCover.State] = [.noRoom(line: line), .moved(mac: "Studio")]

    /// [WIN-32, WIN-93] Every state that has, or waits for, a stream can lose
    /// it; a window the person closed cannot.
    func testEveryOpenStateCanBeParked() {
        for state in [OpeningCover.State.opening, .slow, .failed(reason: nil), .live] {
            XCTAssertEqual(transition(state, .noRoom(line: Self.line)).0, .noRoom(line: Self.line), "\(state)")
            XCTAssertEqual(transition(state, .moved(mac: "Studio")).0, .moved(mac: "Studio"), "\(state)")
            XCTAssertEqual(transition(state, .moved(mac: "Studio")).1, [], "\(state)")
            XCTAssertEqual(transition(state, .askAgain).0, state, "only a parked window asks again")
            XCTAssertEqual(transition(state, .askAgain).1, [])
        }
        XCTAssertEqual(transition(.closed, .moved(mac: "Studio")).0, .closed)
        XCTAssertEqual(transition(.closed, .noRoom(line: Self.line)).0, .closed)
        XCTAssertEqual(transition(.closed, .askAgain).1, [])
    }

    /// [WIN-32, WIN-93] The clock, a late frame, a second refusal and Cancel
    /// change nothing: only the person moves a parked window.
    func testAParkedWindowWaitsForThePerson() {
        for state in Self.parked {
            for event in [OpeningCover.Event.tick(500), .firstFrame, .refused("no_stream"), .cancel,
                          .noRoom(line: "other"), .moved(mac: "Other")] {
                let (next, actions) = transition(state, event)
                XCTAssertEqual(next, state, "\(event)")
                XCTAssertEqual(actions, [], "\(event)")
            }
            XCTAssertEqual(transition(state, .askAgain).0, .opening)
            XCTAssertEqual(transition(state, .askAgain).1, [.reopen])
        }
    }

    /// [WIN-32] No room, asked again, refused again, asked again, then room:
    /// each opening has its own 5 s and 20 s.
    func testNoRoomThenTryAgainThenRoom() {
        var cover = OpeningCover(startedAt: 0)
        cover.handle(.noRoom(line: Self.line), at: 1)
        XCTAssertTrue(cover.isParked)
        XCTAssertTrue(cover.isUp)
        XCTAssertNil(cover.movedTo)
        XCTAssertEqual(cover.phase(at: 300), .noRoom(line: Self.line), "it never fails by the clock")
        XCTAssertEqual(cover.handle(.askAgain, at: 300), [.reopen])
        XCTAssertEqual(cover.phase(at: 304), .opening)
        XCTAssertEqual(cover.phase(at: 305), .slow)
        cover.handle(.noRoom(line: Self.line), at: 306)
        XCTAssertEqual(cover.phase(at: 306), .noRoom(line: Self.line))
        XCTAssertEqual(cover.handle(.askAgain, at: 400), [.reopen])
        XCTAssertEqual(cover.handle(.firstFrame, at: 401), [])
        XCTAssertNil(cover.phase(at: 401))
        XCTAssertFalse(cover.isParked)
    }

    /// [WIN-32, WIN-93] The words, the one button, and what VoiceOver hears.
    func testTheParkedWords() {
        let room = OpeningCover.display(.noRoom(line: Self.line), name: "Chat", phone: "Pixel 9", phoneMode: false)
        XCTAssertEqual(room?.title, "No room for Chat yet")
        XCTAssertEqual(room?.secondary, Self.line)
        XCTAssertEqual(room?.askAgain, "Try Again")
        XCTAssertEqual(OpeningCover.announcement(.noRoom(line: Self.line), name: "Chat"),
                       "No room for Chat yet. Pixel 9 runs 4 app windows at once. Close one here.")
        let moved = OpeningCover.display(.moved(mac: "Studio Mac"), name: "Chat", phone: "Pixel 9", phoneMode: false)
        XCTAssertEqual(moved?.title, "Moved to Studio Mac")
        XCTAssertEqual(moved?.spokenTitle, "Chat moved to Studio Mac")
        XCTAssertNil(moved?.secondary)
        XCTAssertEqual(moved?.askAgain, "Bring It Here")
        XCTAssertEqual(OpeningCover.announcement(.moved(mac: "Studio Mac"), name: "Chat"), "Chat moved to Studio Mac.")
        XCTAssertEqual(OpeningCover.display(.moved(mac: ""), name: "Chat", phone: "", phoneMode: false)?.title,
                       "Moved to another Mac")
        for phase in [OpeningCover.Phase.opening, .slow, .failed(reason: nil)] {
            XCTAssertNil(OpeningCover.announcement(phase, name: "Chat"))
            XCTAssertNil(OpeningCover.display(phase, name: "Chat", phone: "", phoneMode: false)?.askAgain)
        }
    }

    /// [WIN-32, WIN-93] No room wears the colour of what needs you; what moved
    /// lies over the last picture. The button waits for the phone.
    @MainActor
    func testTheParkedCoversLookAndTheirButton() {
        let view = OpeningCoverView(frame: NSRect(x: 0, y: 0, width: 420, height: 640))
        var asked = 0
        view.onAskAgain = { asked += 1 }
        view.show(OpeningCover.display(.noRoom(line: Self.line), name: "Chat", phone: "Pixel 9", phoneMode: false),
                  icon: nil)
        view.layout()
        XCTAssertEqual(view.backdrop, .look(.needsYou))
        XCTAssertEqual(view.displayedTitle, "No room for Chat yet")
        XCTAssertEqual(view.displayedSecondary, Self.line)
        XCTAssertEqual(view.buttonLabel, "Try Again")
        XCTAssertTrue(view.press("Try Again"))
        XCTAssertEqual(asked, 1)
        let moved = OpeningCover.display(.moved(mac: "Studio"), name: "Chat", phone: "Pixel 9", phoneMode: false)
        view.show(moved, icon: nil, offline: true)
        XCTAssertNotEqual(view.backdrop, .look(.needsYou))
        XCTAssertEqual(view.buttonLabel, "Bring It Here")
        XCTAssertFalse(view.buttonIsEnabled)
        XCTAssertEqual(view.buttonHelp, "Connect your phone to use this.")
        _ = view.press("Bring It Here")
        XCTAssertEqual(asked, 1, "a dimmed button sends nothing")
        view.show(moved, icon: nil)
        XCTAssertTrue(view.buttonIsEnabled)
        XCTAssertNil(view.buttonHelp)
    }

    /// The failure's sentence is whole at the phone window's width, and Close
    /// alone is centred; the slow phase shows one Cancel and no Close.
    @MainActor
    func testTheFailureAndSlowLayoutsPutTheirButtonsWhereTheDesignDoes() {
        let view = OpeningCoverView(frame: NSRect(x: 0, y: 0, width: 353, height: 793))
        let failed = OpeningCover.display(.failed(reason: "This phone can't share its screen with Contigua."),
                                          name: "Pixel 9", phone: "Pixel 9", phoneMode: true)
        view.show(failed, icon: nil)
        view.layout()
        XCTAssertEqual(view.messageText, "Can't show your phone")
        XCTAssertEqual(view.backdrop, .look(.needsYou))
        XCTAssertFalse(view.showsWaitingShape, "nothing is coming any more")
        XCTAssertEqual(view.displayedReason, "This phone can't share its screen with Contigua.")
        XCTAssertGreaterThan(view.messageFrame.height, 15,
                             "the sentence wraps instead of being clipped at the window's edge")
        XCTAssertLessThanOrEqual(view.messageFrame.maxX, view.bounds.width - 20,
                                 "the sentence stays inside the window")
        XCTAssertEqual(view.visibleButtonFrames.count, 1, "Close only")
        XCTAssertEqual(view.visibleButtonFrames[0].midX, view.bounds.width / 2, accuracy: 1,
                       "Close is centred")
        XCTAssertGreaterThan(view.visibleButtonFrames[0].minY, 0, "the button sits inside the cover")
        XCTAssertLessThan(view.visibleButtonFrames[0].maxY, view.bounds.height)

        let slow = OpeningCover.display(.slow, name: "Pixel 9", phone: "Pixel 9", phoneMode: true)
        view.show(slow, icon: nil)
        view.layout()
        XCTAssertEqual(view.displayedSecondary, "Taking longer than usual")
        XCTAssertEqual(view.visibleButtonFrames.count, 1, "Cancel alone")
        XCTAssertEqual(view.visibleButtonFrames[0].midX, view.bounds.width / 2, accuracy: 1)
        XCTAssertTrue(view.showsWaitingShape, "the shape keeps changing while the phone is slow")
    }

    /// The opening phase has no buttons at all: the person waits, or the phone
    /// answers.
    @MainActor
    func testTheOpeningPhaseHasNoButtons() {
        let view = OpeningCoverView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        view.show(OpeningCover.display(.opening, name: "Chrome", phone: "Pixel 9", phoneMode: false), icon: nil)
        view.layout()
        XCTAssertEqual(view.displayedTitle, "Chrome")
        XCTAssertEqual(view.spokenTitle, "Chrome — opening on Pixel 9")
        XCTAssertEqual(view.backdrop, .look(.looking))
        XCTAssertTrue(view.showsWaitingShape)
        XCTAssertTrue(view.visibleButtonFrames.isEmpty)
        XCTAssertTrue(view.displayedSecondary.isEmpty)
        XCTAssertTrue(view.displayedReason.isEmpty)
    }
}

/// Issue #45's e2e: a window that opened on a stream id the phone had just
/// closed kept its opening cover for good, the ⌥⌘F cycle stuck behind it.
/// The closed stream's last frame arrived after the close, with no window,
/// and still took the id's one "first frame" note; the new window's real
/// first frame was then never noted.
@MainActor
final class FirstFrameNoteTests: XCTestCase {
    private func makeManager() -> WindowManager {
        let defaults = makeIsolatedDefaults("firstframe")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client", pinStore: PhonePinStoreV2())
        return WindowManager(session: session, defaults: defaults)
    }

    func testAFrameWithNoWindowDoesNotTakeTheNextWindowsFirstFrame() {
        let manager = makeManager()
        XCTAssertTrue(manager.markFirstFrame(stream: 1, hasWindow: true), "the window's first frame")
        XCTAssertFalse(manager.markFirstFrame(stream: 1, hasWindow: true), "noted once")
        manager.remove(stream: 1)
        XCTAssertFalse(manager.markFirstFrame(stream: 1, hasWindow: false),
                       "the closed stream's late frame has no window to note")
        XCTAssertTrue(manager.markFirstFrame(stream: 1, hasWindow: true),
                      "the next window on the same id still gets its first frame")
    }
}
