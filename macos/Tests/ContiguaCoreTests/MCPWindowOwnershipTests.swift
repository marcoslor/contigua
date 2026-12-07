// Who owns a window (WIN-90, MCP-51): every (owner, event) pair of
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

    /// [WIN-90] Only an agent's window offers Keep.
    func testWIN90_OnlyAnAgentsWindowCanBeKept() {
        XCTAssertTrue(MCPWindowOwnership.canKeep(.client(c1)))
        XCTAssertTrue(MCPWindowOwnership.canKeep(.client(c2)))
        XCTAssertFalse(MCPWindowOwnership.canKeep(.person))
        XCTAssertFalse(MCPWindowOwnership.canKeep(.app))
    }
}
