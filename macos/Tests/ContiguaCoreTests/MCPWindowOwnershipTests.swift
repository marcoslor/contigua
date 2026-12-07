// Who owns a window (WIN-90, MCP-51, MCP-124, MCP-126): every (owner, event) pair of
// MCPWindowOwnership, one assertion each.

import ContiguaCore
import XCTest

final class MCPWindowOwnershipTests: XCTestCase {
    private let c1 = MCPClientID(1)
    private let c2 = MCPClientID(2)

    private func next(_ owner: MCPWindowLedger.Opener, _ event: MCPWindowOwnership.Event)
        -> (MCPWindowLedger.Opener, [MCPWindowOwnership.Action]) {
        MCPWindowOwnership.next(owner, event)
    }

    /// [WIN-90] Keep takes an agent's window out of its task: the person's now.
    func testWIN90_KeepMakesAnAgentsWindowThePersons() {
        let (owner, actions) = next(.client(c1), .keep)
        XCTAssertEqual(owner, .person)
        XCTAssertEqual(actions, [])
    }

    /// [WIN-90] Keep on a window no agent owns changes nothing.
    func testWIN90_KeepOnThePersonsOrTheAppsWindowChangesNothing() {
        XCTAssertEqual(next(.person, .keep).0, .person)
        XCTAssertEqual(next(.person, .keep).1, [])
        XCTAssertEqual(next(.app, .keep).0, .app)
        XCTAssertEqual(next(.app, .keep).1, [])
    }

    /// [MCP-124] The connection that owns a window ends: the window closes, as
    /// that connection's close; it stays the agent's until it is gone.
    func testMCP124_TheOwnersEndClosesItsWindow() {
        let (owner, actions) = next(.client(c1), .clientGone(c1))
        XCTAssertEqual(owner, .client(c1))
        XCTAssertEqual(actions, [.close(by: c1)])
    }

    /// [MCP-124] Another connection's end leaves an agent's window alone.
    func testMCP124_AnotherConnectionsEndClosesNothing() {
        let (owner, actions) = next(.client(c1), .clientGone(c2))
        XCTAssertEqual(owner, .client(c1))
        XCTAssertEqual(actions, [])
    }

    /// [MCP-124] The person's window (opened by the person or kept) and the
    /// app's never close when an agent leaves.
    func testMCP124_ThePersonsAndTheAppsWindowsNeverCloseWhenAnAgentLeaves() {
        for client in [c1, c2] {
            XCTAssertEqual(next(.person, .clientGone(client)).0, .person)
            XCTAssertEqual(next(.person, .clientGone(client)).1, [])
            XCTAssertEqual(next(.app, .clientGone(client)).0, .app)
            XCTAssertEqual(next(.app, .clientGone(client)).1, [])
        }
        // A kept window is the person's: its agent's end closes nothing.
        let kept = next(.client(c1), .keep).0
        XCTAssertEqual(next(kept, .clientGone(c1)).1, [])
    }

    /// [MCP-126] The owner leaves while the person has the window (a
    /// hand-over): the window becomes the person's and nothing closes.
    func testMCP126_TheOwnersEndDuringAHandOverMakesTheWindowThePersons() {
        let (owner, actions) = next(.client(c1), .handedOverAtEnd(c1))
        XCTAssertEqual(owner, .person)
        XCTAssertEqual(actions, [])
        // From then on no connection's end closes it.
        XCTAssertEqual(next(owner, .clientGone(c1)).1, [])
    }

    /// [MCP-126] Another connection's end during a hand-over changes nothing.
    func testMCP126_AnotherConnectionsEndDuringAHandOverChangesNothing() {
        let (owner, actions) = next(.client(c1), .handedOverAtEnd(c2))
        XCTAssertEqual(owner, .client(c1))
        XCTAssertEqual(actions, [])
    }

    /// [MCP-126] The person's and the app's windows stay theirs.
    func testMCP126_ThePersonsAndTheAppsWindowsStayTheirsDuringAHandOver() {
        for client in [c1, c2] {
            XCTAssertEqual(next(.person, .handedOverAtEnd(client)).0, .person)
            XCTAssertEqual(next(.person, .handedOverAtEnd(client)).1, [])
            XCTAssertEqual(next(.app, .handedOverAtEnd(client)).0, .app)
            XCTAssertEqual(next(.app, .handedOverAtEnd(client)).1, [])
        }
    }

    /// [WIN-90] Only an agent's window offers Keep.
    func testWIN90_OnlyAnAgentsWindowCanBeKept() {
        XCTAssertTrue(MCPWindowOwnership.canKeep(.client(c1)))
        XCTAssertTrue(MCPWindowOwnership.canKeep(.client(c2)))
        XCTAssertFalse(MCPWindowOwnership.canKeep(.person))
        XCTAssertFalse(MCPWindowOwnership.canKeep(.app))
    }
}
