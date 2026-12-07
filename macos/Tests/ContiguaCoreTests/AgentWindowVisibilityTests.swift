// MCP-127: every state × event of a window's visibility (docs/specs/mcp.md
// "A window's visibility"). A hidden window takes no step to the front until
// the Deck's Show or Keep; `hidden` on a raise of a shown window changes
// nothing.

import ContiguaCore
import XCTest

final class AgentWindowVisibilityTests: XCTestCase {
    private typealias V = AgentWindowVisibility

    func testMCP127_ANewWindowIsHiddenOnlyForAnAgentsHiddenOpen() {
        XCTAssertEqual(V.opened(hidden: true, asker: .agent), .hidden, "[MCP-127]")
        XCTAssertEqual(V.opened(hidden: false, asker: .agent), .shown, "[MCP-127]")
        XCTAssertEqual(V.opened(hidden: true, asker: .person), .shown, "[MCP-127] only an agent opens a hidden window")
        XCTAssertEqual(V.opened(hidden: false, asker: .person), .shown, "[MCP-127]")
    }

    func testMCP127_HiddenOnARaiseOfAShownWindowChangesNothing() {
        for hidden in [true, false] {
            let (state, actions) = V.next(.shown, .agentRaise(hidden: hidden))
            XCTAssertEqual(state, .shown, "[MCP-127] hidden: \(hidden)")
            XCTAssertEqual(actions, [.front(.agent)], "[MCP-127] a raise of a shown window is MCP-125's, hidden: \(hidden)")
        }
    }

    func testMCP127_AHiddenRaiseOfAHiddenWindowLeavesItHidden() {
        let (state, actions) = V.next(.hidden, .agentRaise(hidden: true))
        XCTAssertEqual(state, .hidden, "[MCP-127]")
        XCTAssertEqual(actions, [], "[MCP-127] a hidden raise took a step to the front")
    }

    func testMCP127_AnAgentsRaiseWithoutHiddenShowsAHiddenWindow() {
        let (state, actions) = V.next(.hidden, .agentRaise(hidden: false))
        XCTAssertEqual(state, .shown, "[MCP-127]")
        XCTAssertEqual(actions, [.front(.agent), .reevaluatePause], "[MCP-127]")
    }

    func testMCP127_ThePersonsRaiseShowsTheWindowTheirWay() {
        XCTAssertEqual(V.next(.shown, .personRaise).0, .shown)
        XCTAssertEqual(V.next(.shown, .personRaise).1, [.front(.person)], "[MCP-127] WIN-2's raise")
        XCTAssertEqual(V.next(.hidden, .personRaise).0, .shown)
        XCTAssertEqual(V.next(.hidden, .personRaise).1, [.front(.person), .reevaluatePause], "[MCP-127]")
    }

    func testMCP127_ShowBringsTheWindowOnScreenWithoutTheKeyboard() {
        XCTAssertEqual(V.next(.hidden, .show).0, .shown, "[MCP-127]")
        XCTAssertEqual(V.next(.hidden, .show).1, [.front(.agent), .reevaluatePause],
                       "[MCP-127] Show is MCP-125's steps, and the window is judged by its occlusion from now on")
        XCTAssertEqual(V.next(.shown, .show).0, .shown)
        XCTAssertEqual(V.next(.shown, .show).1, [.front(.agent)], "[MCP-127]")
    }

    func testMCP127_KeepShowsAHiddenWindowFirst() {
        XCTAssertEqual(V.next(.hidden, .keep).0, .shown, "[MCP-127] a kept window stayed out of sight")
        XCTAssertEqual(V.next(.hidden, .keep).1, [.front(.agent), .reevaluatePause], "[MCP-127]")
        XCTAssertEqual(V.next(.shown, .keep).0, .shown)
        XCTAssertEqual(V.next(.shown, .keep).1, [], "[MCP-127] Keep on a shown window moved it")
    }

    func testMCP127_NoStepToTheFrontIsKeyForAnAgentsEvent() {
        let agentEvents: [V.Event] = [.agentRaise(hidden: true), .agentRaise(hidden: false), .show, .keep]
        for state in V.State.allCases {
            for event in agentEvents {
                for action in V.next(state, event).1 {
                    XCTAssertNotEqual(action, .front(.person), "[MCP-127] \(state) × \(event) takes the keyboard")
                }
            }
        }
    }
}
