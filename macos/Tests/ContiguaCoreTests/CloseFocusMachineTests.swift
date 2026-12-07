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

    private func holding(_ stream: UInt32 = 3, external: Int32? = nil) -> CloseFocusMachine {
        var machine = CloseFocusMachine()
        if let external { _ = machine.handle(.externalAppActivated(pid: external)) }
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
        XCTAssertEqual(CloseFocusPolicy.decide(request(3, siblings: [3])), .yieldToExternalApp)
    }

    /// [WIN-88] The last key window of an app yields: no other streamed app
    /// and no Deck takes the keyboard.
    func testWIN88_TheLastKeyWindowOfAnAppYields() {
        XCTAssertEqual(CloseFocusPolicy.decide(request(siblings: [])), .yieldToExternalApp)
    }

    /// [WIN-88] The Phone Mirror, a handoff and a link window have no same-app
    /// window: a key close yields.
    func testWIN88_TheMirrorHandoffAndLinkWindowsYield() {
        for subject in [CloseFocusSubject.phone, .handoff, .link] {
            XCTAssertEqual(CloseFocusPolicy.decide(request(subject: subject, siblings: [7])),
                           .yieldToExternalApp, "\(subject)")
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
        XCTAssertEqual(CloseFocusPolicy.decide(request(cause: .remote)), .yieldToExternalApp)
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
        XCTAssertEqual(CloseFocusDecision.yieldToExternalApp.token, "yield")
        XCTAssertEqual(CloseFocusDecision.none.token, "none")
    }

    // MARK: idle

    /// [WIN-88] idle + another Mac app activates: remembered, nothing done.
    func testWIN88_IdleRemembersTheLastExternalApp() {
        var machine = CloseFocusMachine()
        XCTAssertNil(machine.lastExternalApp)
        XCTAssertEqual(machine.handle(.externalAppActivated(pid: 41)), [])
        XCTAssertEqual(machine.handle(.externalAppActivated(pid: 42)), [])
        XCTAssertEqual(machine.lastExternalApp, 42)
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] idle + the remembered app quits: forgotten; another app's
    /// quit changes nothing.
    func testWIN88_IdleForgetsTheExternalAppWhenItQuits() {
        var machine = CloseFocusMachine()
        _ = machine.handle(.externalAppActivated(pid: 42))
        XCTAssertEqual(machine.handle(.externalAppTerminated(pid: 7)), [])
        XCTAssertEqual(machine.lastExternalApp, 42)
        XCTAssertEqual(machine.handle(.externalAppTerminated(pid: 42)), [])
        XCTAssertNil(machine.lastExternalApp)
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] idle + a key close with a sibling: focus it, no hold.
    func testWIN88_IdleKeyCloseWithASiblingFocusesIt() {
        var machine = CloseFocusMachine()
        _ = machine.handle(.externalAppActivated(pid: 42))
        XCTAssertEqual(machine.handle(.willClose(request(siblings: [5, 2]))), [.focus(stream: 5)])
        XCTAssertEqual(machine.state, .idle)
    }

    /// [WIN-88] idle + the last key window closes: hold key promotion, then
    /// yield to the remembered app.
    func testWIN88_IdleLastKeyCloseHoldsAndYieldsToTheExternalApp() {
        var machine = CloseFocusMachine()
        _ = machine.handle(.externalAppActivated(pid: 42))
        XCTAssertEqual(machine.handle(.willClose(request(3))), [.holdKeyPromotion, .yieldActivation(to: 42)])
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] With no other Mac app known, the yield names none.
    func testWIN88_IdleLastKeyCloseWithNoExternalAppYieldsToNone() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.willClose(request(3))), [.holdKeyPromotion, .yieldActivation(to: nil)])
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] idle + a non-key or bulk close: nothing.
    func testWIN88_IdleNonKeyOrBulkCloseDoesNothing() {
        var machine = CloseFocusMachine()
        XCTAssertEqual(machine.handle(.willClose(request(wasKey: false))), [])
        XCTAssertEqual(machine.handle(.willClose(request(cause: .bulk))), [])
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

    /// [WIN-88] holding + an app activates or quits: the fact moves, the hold stays.
    func testWIN88_HoldingStillFollowsTheExternalApp() {
        var machine = holding(3, external: 42)
        XCTAssertEqual(machine.handle(.externalAppActivated(pid: 50)), [])
        XCTAssertEqual(machine.lastExternalApp, 50)
        XCTAssertEqual(machine.handle(.externalAppTerminated(pid: 50)), [])
        XCTAssertNil(machine.lastExternalApp)
        XCTAssertEqual(machine.state, .holding(stream: 3))
    }

    /// [WIN-88] After a release the next close is decided afresh.
    func testWIN88_AfterAReleaseTheNextCloseIsDecidedAgain() {
        var machine = holding(3, external: 42)
        _ = machine.handle(.didClose(stream: 3))
        XCTAssertEqual(machine.handle(.willClose(request(4, siblings: [6]))), [.focus(stream: 6)])
        XCTAssertEqual(machine.handle(.willClose(request(6))), [.holdKeyPromotion, .yieldActivation(to: 42)])
    }
}
