// Who has a window (MCP-126): every (state, event) pair of MCPHandOver, one
// assertion each, and the lock-out it implies.

import ContiguaCore
import XCTest

final class MCPHandOverTests: XCTestCase {
    private let reason = "Log in with your account, then press Done."
    private let other = "Enter the code we sent you."

    private func next(_ state: MCPHandOver.State, _ event: MCPHandOver.Event)
        -> (MCPHandOver.State, [MCPHandOver.Action]) {
        MCPHandOver.next(state, event)
    }

    /// [MCP-126] Agent + ask: the person has the window, which comes front
    /// with the keyboard and the band's "Your turn".
    func testMCP126_AskHandsTheWindowToThePerson() {
        let (state, actions) = next(.agent, .ask(reason: reason))
        XCTAssertEqual(state, .person(reason: reason))
        XCTAssertEqual(actions, [.giveToPerson(reason: reason)])
    }

    /// [MCP-126] Person + ask: a further call keeps waiting on the same
    /// hand-over; the reason the person reads does not change.
    func testMCP126_AFurtherAskKeepsWaitingWithTheFirstReason() {
        let (state, actions) = next(.person(reason: reason), .ask(reason: other))
        XCTAssertEqual(state, .person(reason: reason))
        XCTAssertEqual(actions, [])
    }

    /// [MCP-126] Person + done: the window is the agent's again and every
    /// waiting call answers `done`.
    func testMCP126_DoneGivesTheWindowBackAndAnswersDone() {
        let (state, actions) = next(.person(reason: reason), .done)
        XCTAssertEqual(state, .agent)
        XCTAssertEqual(actions, [.giveBack, .answer(.done)])
    }

    /// [MCP-126] Person + windowClosed: every waiting call answers `closed`.
    func testMCP126_AClosedWindowAnswersClosed() {
        let (state, actions) = next(.person(reason: reason), .windowClosed)
        XCTAssertEqual(state, .closed)
        XCTAssertEqual(actions, [.answer(.closed)])
    }

    /// [MCP-126] Agent + done: no band offers Done; nothing happens.
    func testMCP126_DoneWithNoHandOverDoesNothing() {
        let (state, actions) = next(.agent, .done)
        XCTAssertEqual(state, .agent)
        XCTAssertEqual(actions, [])
    }

    /// [MCP-126] Agent + windowClosed: the window is closed; nobody waits.
    func testMCP126_AClosedWindowWithNoHandOverAnswersNothing() {
        let (state, actions) = next(.agent, .windowClosed)
        XCTAssertEqual(state, .closed)
        XCTAssertEqual(actions, [])
    }

    /// [MCP-126] Closed + any event: nothing happens to a closed window.
    func testMCP126_AClosedWindowIgnoresEveryEvent() {
        for event in [MCPHandOver.Event.ask(reason: reason), .done, .windowClosed] {
            let (state, actions) = next(.closed, event)
            XCTAssertEqual(state, .closed, "\(event)")
            XCTAssertEqual(actions, [], "\(event)")
        }
    }

    /// [MCP-126] Only the person's state locks agents out, and only it has a
    /// reason for the band.
    func testMCP126_OnlyThePersonsStateLocksAgentsOut() {
        XCTAssertTrue(MCPHandOver.isPersons(.person(reason: reason)))
        XCTAssertFalse(MCPHandOver.isPersons(.agent))
        XCTAssertFalse(MCPHandOver.isPersons(.closed))
        XCTAssertEqual(MCPHandOver.reason(.person(reason: reason)), reason)
        XCTAssertNil(MCPHandOver.reason(.agent))
        XCTAssertNil(MCPHandOver.reason(.closed))
    }

    /// [MCP-126] Nothing but Done or a close ends a hand-over: no event of the
    /// machine is a bound, a cancel or a connection's end, and every event
    /// but those two leaves the person's state as it is.
    func testMCP126_OnlyDoneOrACloseEndsAHandOver() {
        let events: [MCPHandOver.Event] = [.ask(reason: reason), .ask(reason: other), .done, .windowClosed]
        for event in events {
            let (state, _) = next(.person(reason: reason), event)
            switch event {
            case .done: XCTAssertEqual(state, .agent)
            case .windowClosed: XCTAssertEqual(state, .closed)
            case .ask: XCTAssertEqual(state, .person(reason: reason), "\(event) ended the hand-over")
            }
        }
    }

    /// [MCP-126] The answers' tokens and the call's bound.
    func testMCP126_TheAnswersAndTheBound() {
        XCTAssertEqual(MCPHandOver.Answer.allCases.map(\.rawValue), ["done", "closed", "still_waiting"])
        XCTAssertEqual(MCPHandOver.waitBound, .seconds(50))
        XCTAssertEqual(MCPHandOver.maxReason, 120)
    }
}
