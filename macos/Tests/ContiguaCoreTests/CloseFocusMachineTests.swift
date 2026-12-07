// Where the keyboard goes when a stream window closes (CloseFocus.swift): the
// rule for one close and every transition of the machine [WIN-88].

import XCTest
@testable import ContiguaCore

final class CloseFocusMachineTests: XCTestCase {
    private let chrome = CloseFocusSubject.app(pkg: "com.android.chrome", deviceId: "phone-1")

    private func request(_ stream: UInt32 = 3, subject: CloseFocusSubject? = nil, wasKey: Bool = true,
                         cause: CloseFocusCause = .person, siblings: [UInt32] = []) -> CloseFocusRequest {
        CloseFocusRequest(stream: stream, subject: subject ?? chrome, wasKey: wasKey, cause: cause,
                          siblings: siblings)
    }

    private func holding(_ stream: UInt32 = 3) -> CloseFocusMachine {
        var machine = CloseFocusMachine()
        _ = machine.handle(.willClose(request(stream)))
        XCTAssertEqual(machine.state, .holding(stream: stream))
        return machine
    }

    // MARK: The rule

    /// [WIN-88] The key window of an app with another window: that app's next
    /// window, front to back, whatever else is in front of it.
    func testWIN88_AKeyCloseWithASiblingFocusesTheSameAppsNextWindow() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(siblings: [5, 2])), .focusSameApp(stream: 5))
    }

    /// [WIN-88] The closing window itself is never its own sibling.
    func testWIN88_TheClosingWindowIsNeverItsOwnSibling() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(3, siblings: [3, 2])), .focusSameApp(stream: 2))
        XCTAssertEqual(CloseFocusPolicy.decide(request(3, siblings: [3])), .holdQuiet)
    }

    /// [WIN-88] The last key window of an app holds quiet: no other Contigua
    /// window takes the keyboard, and no Mac app is activated.
    func testWIN88_TheLastKeyWindowOfAnAppHoldsQuiet() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(siblings: [])), .holdQuiet)
    }

    /// [WIN-88] The Phone Mirror, a handoff and a link window have no same-app
    /// window: a key close holds quiet.
    func testWIN88_TheMirrorHandoffAndLinkWindowsHoldQuiet() {
        for subject in [CloseFocusSubject.phone, .handoff, .link] {
            XCTAssertEqual(CloseFocusPolicy.decide(request(subject: subject, siblings: [7])),
                           .holdQuiet, "\(subject)")
        }
    }

    /// [WIN-88] A window that was not key moves nothing, whoever closed it.
    func testWIN88_ANonKeyCloseLeavesFocusAlone() {
        for cause in [CloseFocusCause.person, .remote, .bulk] {
            XCTAssertEqual(CloseFocusPolicy.decide(request(wasKey: false, cause: cause, siblings: [5])),
                           .none, cause.rawValue)
            XCTAssertEqual(CloseFocusPolicy.decide(request(wasKey: false, cause: cause)), .none, cause.rawValue)
        }
    }

    /// [WIN-88] The phone closing the key window follows the person's rule.
    func testWIN88_ARemoteCloseOfTheKeyWindowFollowsTheSameRule() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(cause: .remote, siblings: [5])), .focusSameApp(stream: 5))
        XCTAssertEqual(CloseFocusPolicy.decide(request(cause: .remote)), .holdQuiet)
    }

    /// [WIN-88] Every window closing at once (a phone switch, the phone gone,
    /// quitting) leaves focus to AppKit.
    func testWIN88_ABulkCloseLeavesFocusAlone() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(cause: .bulk, siblings: [5])), .none)
        XCTAssertEqual(CloseFocusPolicy.decide(request(cause: .bulk)), .none)
        XCTAssertEqual(CloseFocusPolicy.decide(request(subject: .phone, cause: .bulk)), .none)
    }

    /// [WIN-88] The log reads a state token, never a name.
    func testWIN88_TheDecisionsLogTokens() {
        XCTAssertEqual(CloseFocusDecision.focusSameApp(stream: 4).token, "same_app")
        XCTAssertEqual(CloseFocusDecision.holdQuiet.token, "hold")
        XCTAssertEqual(CloseFocusDecision.none.token, "none")
    }

    // MARK: idle

    /// [WIN-88] idle + a key close with a sibling: focus it, no hold.
    func testWIN88_IdleKeyCloseWithASiblingFocusesIt() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.willClose(request(siblings: [5, 2]))), [.focus(stream: 5)])
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] idle + the last key window closes: hold key promotion and
    /// nothing else; no Mac app is activated or stepped back from.
    func testWIN88_IdleLastKeyCloseOnlyHoldsKeyPromotion() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.willClose(request(3))), [.holdKeyPromotion])
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] idle + a key close of the mirror, a handoff or a link: the
    /// same quiet hold.
    func testWIN88_IdleKeyCloseOfAWindowWithoutSiblingsHolds() {
        for subject in [CloseFocusSubject.phone, .handoff, .link] {
            var machine = CloseFocusMachine()
            XCTAssertEqual(machine.handle(.willClose(request(4, subject: subject))), [.holdKeyPromotion],
                           "\(subject)")
            XCTAssertEqual(machine.state, .holding(stream: 4), "\(subject)")
        }
    }

    /// [WIN-88] idle + a non-key or bulk close: nothing.
    func testWIN88_IdleNonKeyOrBulkCloseDoesNothing() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.willClose(request(wasKey: false))), [])
        XCTAssertEqual(machine.handle(.willClose(request(wasKey: false, siblings: [5]))), [])
        XCTAssertEqual(machine.handle(.willClose(request(cause: .bulk))), [])
        XCTAssertEqual(machine.handle(.willClose(request(cause: .bulk, siblings: [5]))), [])
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] idle + a close finishing: nothing to release.
    func testWIN88_IdleDidCloseDoesNothing() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.didClose(stream: 3)), [])
        XCTAssertEqual(machine.state, .idle)
    }

    // MARK: holding

    /// [WIN-88] holding + the held close finishes: release the hold.
    func testWIN88_HoldingReleasesWhenTheHeldCloseFinishes() {
        var machine = holding(3)
        XCTAssertEqual(machine.handle(.didClose(stream: 3)), [.releaseKeyPromotion])
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] holding + another window's close finishing: still held.
    func testWIN88_HoldingIgnoresAnotherWindowsDidClose() {
        var machine = holding(3)
        XCTAssertEqual(machine.handle(.didClose(stream: 9)), [])
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] holding + a close inside the held one: the first close owns
    /// the keyboard; nothing more.
    func testWIN88_HoldingIgnoresANestedClose() {
        var machine = holding(3)
        XCTAssertEqual(machine.handle(.willClose(request(9, siblings: [5]))), [])
        XCTAssertEqual(machine.handle(.willClose(request(9))), [])
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] After a release the next close is decided afresh.
    func testWIN88_AfterAReleaseTheNextCloseIsDecidedAgain() {
        var machine = holding(3)
        _ = machine.handle(.didClose(stream: 3))
        XCTAssertEqual(machine.handle(.willClose(request(4, siblings: [6]))), [.focus(stream: 6)])
        XCTAssertEqual(machine.handle(.willClose(request(6))), [.holdKeyPromotion])
        XCTAssertEqual(machine.state, .holding(stream: 6))
    }
}
