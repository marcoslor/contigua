// `run_steps`' machine (docs/specs/mcp.md "A run of steps", MCP-135): every
// state × event.

import ContiguaCore
import XCTest

final class MCPStepsMachineTests: XCTestCase {
    private typealias Machine = MCPStepsMachine

    private func machine(_ steps: Int = 3, observes: Bool = true) -> Machine {
        Machine(needsMs: Array(repeating: Machine.minStepMs, count: steps), observes: observes)
    }

    /// The machine after `ends`, each at 1 s.
    private func after(_ ends: [Machine.StepEnd], steps: Int = 3, observes: Bool = true) -> (Machine, [Machine.Action]) {
        var machine = machine(steps, observes: observes)
        var last = machine.handle(.begin)
        for end in ends { last = machine.handle(.stepEnded(end, elapsedMs: 1000)) }
        return (machine, last)
    }

    /// [MCP-135] The steps go out one at a time, in order, then one read.
    func testStepsRunInOrderThenOneRead_MCP135() {
        var run = machine()
        XCTAssertEqual(run.handle(.begin), [.run(0)])
        XCTAssertEqual(run.handle(.stepEnded(.finished, elapsedMs: 900)), [.run(1)])
        XCTAssertEqual(run.handle(.stepEnded(.finished, elapsedMs: 1800)), [.run(2)])
        XCTAssertEqual(run.handle(.stepEnded(.finished, elapsedMs: 2700)), [.read])
        XCTAssertEqual(run.handle(.read), [.answer])
        XCTAssertEqual(run.state, .done)
        XCTAssertEqual(run.finished, 3)
        XCTAssertNil(run.stop)
    }

    /// [MCP-135] Anything unplanned stops the run: no later step goes out.
    func testAnUnplannedEndStopsTheRun_MCP135() {
        let cases: [(Machine.StepEnd, Machine.Reason, Int, [Machine.Action])] = [
            (.failed, .failed, 1, [.read]), (.notMet, .notMet, 2, [.read]),
            (.personActed, .personActed, 2, [.read]), (.closed, .windowClosed, 2, [.answer]),
        ]
        for (end, reason, finished, actions) in cases {
            let (run, last) = after([.finished, end])
            XCTAssertEqual(last, actions, "\(end)")
            XCTAssertEqual(run.stop, Machine.Stop(step: 2, reason: reason), "\(end)")
            XCTAssertEqual(run.finished, finished, "\(end)")
        }
    }

    /// [MCP-135] The last step may close the window, and the person's input
    /// during it stops nothing; a failure or an unmet wait still says so.
    func testTheLastStepsEnd_MCP135() {
        XCTAssertNil(after([.finished, .closed], steps: 2).0.stop)
        XCTAssertNil(after([.finished, .personActed], steps: 2).0.stop)
        XCTAssertEqual(after([.finished, .notMet], steps: 2).0.stop, Machine.Stop(step: 2, reason: .notMet))
        XCTAssertEqual(after([.finished, .failed], steps: 2).0.stop, Machine.Stop(step: 2, reason: .failed))
    }

    /// [MCP-135] [MCP-8] A step that cannot fit in what is left is not started.
    func testAStepThatCannotFitIsNotStarted_MCP135() {
        var fits = machine(2)
        _ = fits.handle(.begin)
        XCTAssertEqual(fits.handle(.stepEnded(.finished, elapsedMs: Machine.budgetMs - Machine.minStepMs)), [.run(1)])
        var late = machine(2)
        _ = late.handle(.begin)
        XCTAssertEqual(late.handle(.stepEnded(.finished, elapsedMs: Machine.budgetMs - Machine.minStepMs + 1)), [.read])
        XCTAssertEqual(late.stop, Machine.Stop(step: 2, reason: .outOfTime))
        XCTAssertEqual(late.finished, 1)
    }

    /// [MCP-135] `observe: "none"` reads nothing.
    func testObservingNothingReadsNothing_MCP135() {
        XCTAssertEqual(after([.finished], steps: 1, observes: false).1, [.answer])
        XCTAssertEqual(after([.failed], steps: 2, observes: false).1, [.answer])
    }

    /// [MCP-135] A cancelled call or a client that left sends nothing more.
    func testACallThatIsGoneSendsNothingMore_MCP135() {
        for ends: [Machine.StepEnd] in [[], [.finished], [.finished, .finished, .finished]] {
            var (run, _) = after(ends)
            XCTAssertEqual(run.handle(.callGone), [])
            XCTAssertEqual(run.state, .done)
            for event: Machine.Event in [.begin, .stepEnded(.finished, elapsedMs: 0), .read, .callGone] {
                XCTAssertEqual(run.handle(event), [], "\(event)")
            }
        }
        var ready = machine()
        XCTAssertEqual(ready.handle(.callGone), [])
        XCTAssertEqual(ready.state, .done)
    }

    /// [MCP-135] An event its state does not take changes nothing.
    func testAnEventOutOfPlaceIsIgnored_MCP135() {
        let reading = after([.finished, .finished, .finished]).0
        let cases: [(Machine, [Machine.Event])] = [
            (machine(), [.stepEnded(.finished, elapsedMs: 0), .read]),
            (after([]).0, [.begin, .read]),
            (reading, [.begin, .stepEnded(.finished, elapsedMs: 0)]),
        ]
        for (start, events) in cases {
            for event in events {
                var run = start
                XCTAssertEqual(run.handle(event), [], "\(start.state) \(event)")
                XCTAssertEqual(run, start, "\(start.state) \(event)")
            }
        }
    }

    /// [MCP-135] A clock is never cut short; a condition's wait ends inside the call.
    func testAWaitFitsWhatIsLeft_MCP135() {
        let clock = MCPCall.wait(window: 3, mode: .clock(ms: 9000), timeoutMs: 10_000, observe: .none)
        XCTAssertEqual(clock.stepNeedsMs, 12_000)
        XCTAssertEqual(clock.step(leftMs: 6000), clock)
        let text = MCPCall.wait(window: 3, mode: .text("Done", gone: false), timeoutMs: 10_000, observe: .none)
        XCTAssertEqual(text.stepNeedsMs, Machine.minStepMs)
        XCTAssertEqual(text.step(leftMs: 6000),
                       .wait(window: 3, mode: .text("Done", gone: false), timeoutMs: 3000, observe: .none))
        XCTAssertEqual(text.step(leftMs: 50_000), text)
    }
}
