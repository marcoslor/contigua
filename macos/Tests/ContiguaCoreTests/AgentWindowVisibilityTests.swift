// MCP-127: every state × event of a window's visibility (docs/specs/mcp.md
// "A window's visibility"). A hidden window stays hidden until someone asks
// for that window: the Deck's Show or Keep, an agent's raise without `hidden`,
// or the person's explicit raise. An implicit raise (a task the app started,
// the close-focus raise, ⌘`) leaves it hidden and takes no step. `hidden` on
// a raise of a shown window changes nothing.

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

    func testMCP127_AnImplicitRaiseLeavesAHiddenWindowHidden() {
        let (state, actions) = V.next(.hidden, .appRaise)
        XCTAssertEqual(state, .hidden, "[MCP-127] a task, a close-focus raise or ⌘` showed a hidden window")
        XCTAssertEqual(actions, [], "[MCP-127] an implicit raise took a step for a hidden window")
        XCTAssertEqual(V.next(.shown, .appRaise).0, .shown)
        XCTAssertEqual(V.next(.shown, .appRaise).1, [.front(.person)],
                       "[MCP-127] an implicit raise of a shown window is not WIN-2's")
    }

    func testMCP126_MCP127_AHandOverShowsTheWindowWithTheKeyboard() {
        XCTAssertEqual(V.next(.hidden, .handOver).0, .shown, "[MCP-126] [MCP-127] a hand-over left the window hidden")
        XCTAssertEqual(V.next(.hidden, .handOver).1, [.front(.handOver), .reevaluatePause],
                       "[MCP-126] [MCP-127] a hand-over of a hidden window is not the hand-over's steps")
        XCTAssertEqual(V.next(.shown, .handOver).0, .shown)
        XCTAssertEqual(V.next(.shown, .handOver).1, [.front(.handOver)], "[MCP-126]")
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
