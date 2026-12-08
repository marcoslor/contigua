// WIN-2, MCP-125 and MCP-126: how a window comes to the front, for every asker, a
// minimised window or not, and the caller's own activation say.

import ContiguaCore
import XCTest

final class WindowFrontTests: XCTestCase {
    /// [WIN-2] A person's path raises, makes the window key and activates.
    func testWIN2_APersonsRaiseMakesTheWindowKeyAndActivates() {
        XCTAssertEqual(WindowFront.steps(asker: .person, miniaturized: false, activate: true),
                       [.makeKeyAndOrderFront, .activateApp])
        XCTAssertEqual(WindowFront.steps(asker: .person, miniaturized: true, activate: true),
                       [.deminiaturize, .makeKeyAndOrderFront, .activateApp])
        // The app's own task (WIN-89) makes its window key but activates nothing.
        XCTAssertEqual(WindowFront.steps(asker: .person, miniaturized: false, activate: false),
                       [.makeKeyAndOrderFront])
        XCTAssertEqual(WindowFront.steps(asker: .person, miniaturized: true, activate: false),
                       [.deminiaturize, .makeKeyAndOrderFront])
    }

    /// [MCP-125] An agent's open or raise only orders the window front: never
    /// key, never an activation, and a minimised window gives the keyboard back.
    func testMCP125_AnAgentsRaiseNeverTakesTheKeyboard() {
        for activate in [true, false] {
            XCTAssertEqual(WindowFront.steps(asker: .agent, miniaturized: false, activate: activate),
                           [.orderFrontRegardless])
            XCTAssertEqual(WindowFront.steps(asker: .agent, miniaturized: true, activate: activate),
                           [.deminiaturize, .keepKey, .orderFrontRegardless])
        }
    }

    /// [MCP-125] Over every input, an agent's steps hold no key and no activation.
    func testMCP125_NoAgentStepIsKeyOrActivation() {
        for miniaturized in [true, false] {
            for activate in [true, false] {
                let steps = WindowFront.steps(asker: .agent, miniaturized: miniaturized, activate: activate)
                XCTAssertFalse(steps.contains(.makeKeyAndOrderFront))
                XCTAssertFalse(steps.contains(.activateApp))
                XCTAssertEqual(steps.last, .orderFrontRegardless)
            }
        }
    }

    /// [MCP-126] `ask_person` is MCP-125's one exception: the window takes
    /// the keyboard and Contigua activates, whatever the caller's own say.
    func testMCP126_AHandOverTakesTheKeyboardAndActivates() {
        for activate in [true, false] {
            XCTAssertEqual(WindowFront.steps(asker: .handOver, miniaturized: false, activate: activate),
                           [.makeKeyAndOrderFront, .activateApp])
            XCTAssertEqual(WindowFront.steps(asker: .handOver, miniaturized: true, activate: activate),
                           [.deminiaturize, .makeKeyAndOrderFront, .activateApp])
        }
    }
}
