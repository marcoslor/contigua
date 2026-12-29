// `run_steps` (docs/design/mcp.md "Several steps in one call", MCP-135): up to
// ten checked calls on one window, run in order and stopped at the first thing
// the client did not plan for. Each step is its own tool's call, with that
// tool's turn, settle and checks; this machine only says whether the next one
// goes out.
//
// Pure: `handle(event) -> actions`. The host runs the steps, reads the screen
// once at the end and builds the answer.

import Foundation

public struct MCPStepsMachine: Equatable {
    public static let maxSteps = 10
    /// The steps' share of the call's 60 s; the last read has the other 5 s.
    public static let budgetMs = 55_000
    /// A step is not started with less than this left: an input tool's own bound.
    public static let minStepMs = 5000

    public enum Reason: String, CaseIterable, Equatable {
        /// The step was refused or failed as its own tool does; it did nothing
        /// its error does not say.
        case failed
        case windowClosed = "window_closed"
        /// The person used the window during the step.
        case personActed = "person_acted"
        /// A `wait` that timed out, or a swipe whose `until` was not reached.
        case notMet = "not_met"
        /// Too little of the call's bound was left to start the step.
        case outOfTime = "out_of_time"
    }

    /// Why the run ended early, and the step (from 1) it ended at.
    public struct Stop: Equatable {
        public let step: Int
        public let reason: Reason

        public init(step: Int, reason: Reason) {
            self.step = step
            self.reason = reason
        }
    }

    public enum StepEnd: Equatable, CaseIterable {
        case finished, closed, personActed, notMet, failed
    }

    public enum State: Equatable {
        case ready
        /// The step at this index is running.
        case running(Int)
        /// Every step that will run has: the screen is being read once.
        case reading
        case done
    }

    public enum Event: Equatable {
        case begin
        /// `elapsedMs` counts from when the call's line was read (MCP-8).
        case stepEnded(StepEnd, elapsedMs: Int)
        case read
        /// The client left or cancelled the call: nothing more is sent.
        case callGone
    }

    public enum Action: Equatable {
        case run(Int)
        case read
        case answer
    }

    public private(set) var state: State = .ready
    /// How many steps finished.
    public private(set) var finished = 0
    public private(set) var stop: Stop?
    /// The least time each step needs to be started.
    private let needsMs: [Int]
    private let observes: Bool

    public init(needsMs: [Int], observes: Bool) {
        self.needsMs = needsMs
        self.observes = observes
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.done, _): return []
        case (_, .callGone):
            state = .done
            return []

        case (.ready, .begin):
            state = .running(0)
            return [.run(0)]

        case (.running(let at), .stepEnded(let end, let elapsedMs)):
            let last = at + 1 == needsMs.count
            switch end {
            case .failed:
                return finish(.failed, at: at)
            case .closed:
                finished += 1
                // The last step closing the window is what a Back may be for.
                if !last { stop = Stop(step: at + 1, reason: .windowClosed) }
                state = .done
                return [.answer]
            case .notMet:
                finished += 1
                return finish(.notMet, at: at)
            case .personActed where !last:
                finished += 1
                return finish(.personActed, at: at)
            case .personActed, .finished:
                finished += 1
            }
            guard !last else { return finish(nil, at: at) }
            guard elapsedMs + needsMs[at + 1] <= Self.budgetMs else { return finish(.outOfTime, at: at + 1) }
            state = .running(at + 1)
            return [.run(at + 1)]

        case (.reading, .read):
            state = .done
            return [.answer]

        case (.ready, .stepEnded), (.ready, .read), (.running, .begin), (.running, .read),
             (.reading, .begin), (.reading, .stepEnded):
            return []
        }
    }

    /// No further step: read the screen once, unless the client asked for none.
    private mutating func finish(_ reason: Reason?, at index: Int) -> [Action] {
        stop = reason.map { Stop(step: index + 1, reason: $0) }
        state = observes ? .reading : .done
        return [observes ? .read : .answer]
    }
}

extension MCPCall {
    /// The least of the call's bound this step needs to start: a clock wait
    /// is never cut short, everything else ends itself at the bound.
    public var stepNeedsMs: Int {
        if case .wait(_, .clock(let ms), _, _) = self { return ms + MCPWaitPlan.graceMs }
        return MCPStepsMachine.minStepMs
    }

    /// This step with a `wait`'s `timeoutMs` inside what is left of the call.
    public func step(leftMs: Int) -> MCPCall {
        guard case .wait(let window, let mode, let timeoutMs, let observe) = self else { return self }
        if case .clock = mode { return self }
        return .wait(window: window, mode: mode, timeoutMs: min(timeoutMs, max(1, leftMs - MCPWaitPlan.graceMs)),
                     observe: observe)
    }
}
