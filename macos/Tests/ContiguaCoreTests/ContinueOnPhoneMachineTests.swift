// Phone ▸ Continue on Phone's pure parts (ContinueOnPhone.swift): the rule that
// enables the item, every transition of one window's release request, and the
// copy [WIN-83] [MENU-20].

import XCTest
@testable import ContiguaCore

final class ContinueOnPhoneMachineTests: XCTestCase {
    private func machine(at state: ContinueOnPhoneMachine.State) -> ContinueOnPhoneMachine {
        var machine = ContinueOnPhoneMachine()
        switch state {
        case .idle:
            break
        case .requested:
            _ = machine.handle(.request(eligible: true))
        case .closed:
            _ = machine.handle(.windowClosed)
        }
        XCTAssertEqual(machine.state, state)
        return machine
    }

    private func step(_ from: ContinueOnPhoneMachine.State, _ event: ContinueOnPhoneMachine.Event)
        -> (ContinueOnPhoneMachine.State, [ContinueOnPhoneMachine.Action]) {
        var machine = machine(at: from)
        let actions = machine.handle(event)
        return (machine.state, actions)
    }

    // MARK: Every transition

    /// [WIN-83] An eligible pick sends one `task.release` and starts the deadline.
    func testAnEligibleRequestSendsAndStartsTheDeadline() {
        let (state, actions) = step(.idle, .request(eligible: true))
        XCTAssertEqual(state, .requested)
        XCTAssertEqual(actions, [.send, .startTimeout])
    }

    /// [WIN-83] An ineligible pick (the Mirror, frozen, offline) sends nothing.
    func testAnIneligibleRequestSendsNothing() {
        let (state, actions) = step(.idle, .request(eligible: false))
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(actions, [])
    }

    /// [WIN-83] One request per window while one is in flight.
    func testASecondRequestInFlightSendsNothing() {
        XCTAssertEqual(step(.requested, .request(eligible: true)).1, [])
        XCTAssertEqual(step(.requested, .request(eligible: false)).1, [])
        XCTAssertEqual(step(.requested, .request(eligible: true)).0, .requested)
    }

    /// [WIN-83] `cannot_return`: the window stays and says so; the deadline stops.
    func testARefusalKeepsTheWindowAndShowsTheLine() {
        let (state, actions) = step(.requested, .refused)
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(actions, [.cancelTimeout, .showRefusal])
    }

    /// [WIN-83] No answer in time: the same line, the window stays.
    func testATimeoutShowsTheLine() {
        let (state, actions) = step(.requested, .timedOut)
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(actions, [.showRefusal])
    }

    /// [WIN-83] A dropped link ends the wait without a line: the offline
    /// cover already says why.
    func testALinkDropEndsTheWaitWithoutALine() {
        let (state, actions) = step(.requested, .linkDown)
        XCTAssertEqual(state, .idle)
        XCTAssertEqual(actions, [.cancelTimeout])
    }

    /// [WIN-83] `moved_to_phone` (or any close) ends the request with the window.
    func testTheWindowClosingEndsTheRequest() {
        let (state, actions) = step(.requested, .windowClosed)
        XCTAssertEqual(state, .closed)
        XCTAssertEqual(actions, [.cancelTimeout])
        let (idleState, idleActions) = step(.idle, .windowClosed)
        XCTAssertEqual(idleState, .closed)
        XCTAssertEqual(idleActions, [])
    }

    /// [WIN-83] A stray answer with nothing in flight says nothing.
    func testStrayAnswersWhileIdleDoNothing() {
        for event in [ContinueOnPhoneMachine.Event.refused, .timedOut, .linkDown] {
            let (state, actions) = step(.idle, event)
            XCTAssertEqual(state, .idle, "\(event)")
            XCTAssertEqual(actions, [], "\(event)")
        }
    }

    /// [WIN-83] A closed window absorbs every later event: a late answer
    /// cannot act on a window that has gone.
    func testAClosedWindowAbsorbsEverything() {
        let events: [ContinueOnPhoneMachine.Event] = [.request(eligible: true), .request(eligible: false),
                                                      .refused, .timedOut, .linkDown, .windowClosed]
        for event in events {
            let (state, actions) = step(.closed, event)
            XCTAssertEqual(state, .closed, "\(event)")
            XCTAssertEqual(actions, [], "\(event)")
        }
    }

    /// [WIN-83] The in-flight flag, the closed log names and the deadline.
    func testPendingNamesAndTimeout() {
        XCTAssertFalse(machine(at: .idle).isPending)
        XCTAssertTrue(machine(at: .requested).isPending)
        XCTAssertFalse(machine(at: .closed).isPending)
        XCTAssertEqual(machine(at: .requested).name, "requested")
        XCTAssertEqual(ContinueOnPhoneMachine.name(of: .request(eligible: true)), "request")
        XCTAssertEqual(ContinueOnPhoneMachine.name(of: .timedOut), "timedOut")
        XCTAssertEqual(ContinueOnPhoneMachine.timeout, .seconds(5))
    }

    // MARK: The rule

    /// [MENU-20] Only a live app window on an online phone, unfrozen and with
    /// nothing in flight.
    func testTheRuleEnablesOnlyALiveAppWindow() {
        XCTAssertTrue(ContinueOnPhoneRule.enabled(kind: .appWindow, live: true, frozen: false,
                                                  offline: false, pending: false))
        XCTAssertFalse(ContinueOnPhoneRule.enabled(kind: .phoneMirror, live: true, frozen: false,
                                                   offline: false, pending: false), "the Mirror")
        XCTAssertFalse(ContinueOnPhoneRule.enabled(kind: .appWindow, live: false, frozen: false,
                                                   offline: false, pending: false), "still opening")
        XCTAssertFalse(ContinueOnPhoneRule.enabled(kind: .appWindow, live: true, frozen: true,
                                                   offline: false, pending: false), "frozen")
        XCTAssertFalse(ContinueOnPhoneRule.enabled(kind: .appWindow, live: true, frozen: false,
                                                   offline: true, pending: false), "offline")
        XCTAssertFalse(ContinueOnPhoneRule.enabled(kind: .appWindow, live: true, frozen: false,
                                                   offline: false, pending: true), "in flight")
    }

    // MARK: The copy

    /// [WIN-83] The help tag says where the app goes and that the lock stays.
    func testTheHelpTagIsHonestAboutTheLock() {
        XCTAssertEqual(ContinueOnPhoneCopy.title, "Continue on Phone")
        XCTAssertEqual(ContinueOnPhoneCopy.help,
                       "The app moves to your phone's screen. It stays behind the lock screen until you unlock.")
    }

    /// [WIN-83] The refusal line names the app, or "the app" when unknown.
    func testTheRefusalLineNamesTheApp() {
        XCTAssertEqual(ContinueOnPhoneCopy.refusal(app: "Chrome"),
                       "Couldn't move Chrome to your phone. It's still open here.")
        XCTAssertEqual(ContinueOnPhoneCopy.refusal(app: nil),
                       "Couldn't move the app to your phone. It's still open here.")
        XCTAssertEqual(ContinueOnPhoneCopy.refusal(app: "  "),
                       "Couldn't move the app to your phone. It's still open here.")
    }
}
