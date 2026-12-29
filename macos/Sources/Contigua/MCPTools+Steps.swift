// run_steps (docs/design/mcp.md "Several steps in one call", MCP-135).

import ContiguaCore
import ContiguaWindowHost
import Foundation

extension MCPToolHost {
    /// Runs `MCPStepsMachine`: each step is its own tool's call through `run`,
    /// so it takes the window's turn, settles and is refused exactly as that
    /// tool is. The screen is read once, after the last step.
    func runSteps(window id: Int, steps: [MCPCall], observe: MCPObserve) async throws -> [String: Any] {
        let window = try requireWindow(id)
        let run = controller.windowActs.beginRun(client: client, call: callID)
        defer { controller.windowActs.endRun(run) }

        var machine = MCPStepsMachine(needsMs: steps.map(\.stepNeedsMs), observes: observe != .none)
        var report = MCPStepsReport()
        var pending = machine.handle(.begin)
        while !pending.isEmpty {
            switch pending.removeFirst() {
            case .run(let at):
                window.agentCalled()  // MCP-22: the hold covers a long run
                let left = MCPStepsMachine.budgetMs - elapsedMs
                var host = self
                host.stepBound = .milliseconds(left)
                let end = report.add(await host.run(steps[at].step(leftMs: left)))
                pending = machine.handle(run.ended ? .callGone : .stepEnded(end, elapsedMs: elapsedMs))
            case .read:
                do {
                    let read = try await uiTree(id, until: .now + .seconds(UITreeBroker.deadline))
                    MCPObserved.add(read, observe: observe, to: &report.answer)
                } catch {
                    report.answer["treeError"] = MCPToolError.mapping(error, phone: phoneName).code.rawValue
                }
                pending = machine.handle(run.ended ? .callGone : .read)
            case .answer:
                return finish(report, machine: machine, of: steps.count, window: window)
            }
        }
        // The client left or cancelled: nobody reads this.
        throw MCPToolError.failed("The call was cancelled.", window: id)
    }

    /// Since the call's line was read (MCP-8).
    private var elapsedMs: Int {
        let elapsed = (ContinuousClock.now - started).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    private func finish(_ report: MCPStepsReport, machine: MCPStepsMachine, of count: Int,
                        window: StreamWindowController) -> [String: Any] {
        var answer = report.answer
        answer["window"] = Int(window.stream)
        answer["finished"] = machine.finished
        answer["of"] = count
        answer["steps"] = report.steps
        if let stop = machine.stop {
            var stopped: [String: Any] = ["step": stop.step, "reason": stop.reason.rawValue]
            if stop.reason == .failed, let error = report.error { stopped["error"] = error }
            answer["stopped"] = stopped
        }
        let open = controller.windows.controller(for: window.stream) === window
        return MCPFreshness.stamp(answer, state: open ? stateToken(for: window) : "closed",
                                  frame: frameObject(for: window))
    }
}

/// What the steps did, gathered from their own answers.
struct MCPStepsReport {
    var steps: [[String: Any]] = []
    /// `closed`, `alsoActed` and the last read.
    var answer: [String: Any] = [:]
    /// The failed step's error object.
    var error: [String: Any]?

    /// Keep what [result] says of its step, and how that step ended.
    mutating func add(_ result: MCPToolResult) -> MCPStepsMachine.StepEnd {
        switch result {
        case .failure(let failure):
            error = failure.object["error"] as? [String: Any]
            return .failed
        case .image:
            return .finished  // no step takes a picture
        case .answer(let step):
            var kept = step["did"] as? [String: Any] ?? ["action": "wait"]
            for key in ["waitedMs", "until", "matchedIndex", "match", "reason", "steps"] {
                if let value = step[key] { kept[key] = value }
            }
            if let settle = (step["settle"] as? [String: Any])?["state"] as? String,
               settle != "settled", settle != "not_waited" { kept["settle"] = settle }
            steps.append(kept)
            if let closed = step["closed"] { answer["closed"] = closed }
            if step["state"] as? String == "closed" { return .closed }
            if let until = step["until"] as? String, until != "met" { return .notMet }
            if let acted = step["alsoActed"] {
                answer["alsoActed"] = acted
                return .personActed
            }
            return .finished
        }
    }
}
