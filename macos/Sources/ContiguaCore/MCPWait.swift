// `wait` (docs/design/mcp.md, MCP-96, MCP-97, MCP-111, MCP-112; plan T11): a
// clock, a text or view-id condition polled at most twice a second, any of
// several conditions, or the phone's settle. The decisions (when to read next,
// whether a tree meets a condition, the call's bound) are pure; the runner
// drives them against an environment whose clock, tree reads and settle are
// injected, so the tests run on a virtual clock.

import Foundation

/// One condition `wait` polls for (MCP-97, MCP-112): exactly one of `text`
/// (a node's text or description) or `id` (a node's view id), and whether the
/// wait is for it to go. The argument checks keep `text` and `id` exclusive.
public struct MCPWaitCondition: Equatable {
    public var text: String?
    public var id: String?
    public var gone: Bool

    public init(text: String? = nil, id: String? = nil, gone: Bool = false) {
        self.text = text
        self.id = id
        self.gone = gone
    }
}

/// What `wait` waits for. The argument checks keep these exclusive.
public enum MCPWaitMode: Equatable {
    /// MCP-96: `ms` milliseconds.
    case clock(ms: Int)
    /// MCP-97: until a node's text or description contains it (with `gone`:
    /// until none does).
    case text(String, gone: Bool)
    /// MCP-112: until a node's view id contains it (with `gone`: until none
    /// does), case and accents ignored as `find` does (MCP-75).
    case id(String, gone: Bool)
    /// MCP-112: until any of 1–16 conditions is met; the lowest matching
    /// index wins.
    case any([MCPWaitCondition])
    /// MCP-111: the settle of MCP-81 and MCP-107, for up to `timeoutMs`.
    case settle
}

/// One tree read while waiting: the `ui_tree` answer, or its failure code.
public enum MCPWaitRead {
    case tree([String: Any])
    case failed(String)
}

/// The answer before the host stamps `window`, `state` and `frame`.
public struct MCPWaitAnswer {
    public var waitedMs: Int
    public var until: String?
    /// MCP-112: the 0-based index into `any` that matched, only for an `any`
    /// wait that was met.
    public var matchedIndex: Int? = nil
    public var match: [String: Any]?
    public var reason: String?
    public var tree: [String: Any]?
    public var text: String?
    /// With `text`: what the read says of itself (`UITreeText.notes`).
    public var notes: [String: Any] = [:]
    public var treeError: String?

    /// The observed read as [observe] shows it (MCP-82).
    public mutating func observed(_ read: [String: Any], _ observe: MCPObserve) {
        switch observe {
        case .tree: tree = read
        case .text, .changes:
            text = UITreeText.text(answer: read)
            notes = UITreeText.notes(read)
        case .none: break
        }
    }

    public func object(window: Int) -> [String: Any] {
        var object: [String: Any] = ["window": window, "waitedMs": waitedMs]
        if let until { object["until"] = until }
        if let matchedIndex { object["matchedIndex"] = matchedIndex }
        if let match { object["match"] = match }
        if let reason { object["reason"] = reason }
        if let tree { object["tree"] = tree }
        if let text {
            object["text"] = text
            object.merge(notes) { mine, _ in mine }
        }
        if let treeError { object["treeError"] = treeError }
        return object
    }
}

public enum MCPWaitOutcome {
    case answer(MCPWaitAnswer)
    case fail(String)
}

/// The clock, the reads and the settle, in milliseconds on one clock. Every
/// call carries `untilMs`, the call's own bound (MCP-8); reads take their
/// turn in the phone's read queue and settles in the window's settle queue
/// (MCP-9, MCP-115).
@MainActor
public protocol MCPWaitEnvironment: AnyObject {
    func nowMs() -> Int
    func pause(untilMs: Int) async
    func readTree(untilMs: Int) async -> MCPWaitRead
    func settle(quietMs: Int, timeoutMs: Int, untilMs: Int) async -> MCPSettleResult
}

public enum MCPWaitPlan {
    /// MCP-97: never two reads less than this apart.
    public static let pollMs = 500
    public static let defaultTimeoutMs = 10_000
    public static let maxMs = 30_000
    /// PROTOCOL.md "UI tree" §7: the phone's largest settle timeout.
    public static let settleCapMs = 10_000
    /// MCP-8: what a call may take beyond its own wait.
    public static let graceMs = 3000

    /// When the next read may start: at once for the first, else 500 ms after
    /// the last read started.
    public static func nextRead(lastReadAt: Int?, now: Int) -> Int {
        guard let lastReadAt else { return now }
        return max(now, lastReadAt + pollMs)
    }

    /// A settle with less than this left is not sent (MCP-111).
    public static let settleFloorMs = 200

    /// MCP-111: the next settle's timeout, or nil when the wait is over.
    public static func nextSettle(remainingMs: Int) -> Int? {
        remainingMs < settleFloorMs ? nil : min(remainingMs, settleCapMs)
    }

    /// The first node a condition meets, ignoring case and accents as `find`
    /// does (MCP-75), as `match`: its ref, its own text and its view id.
    /// Returns nil when no node meets it.
    public static func match(_ condition: MCPWaitCondition, in tree: [String: Any]) -> [String: Any]? {
        let nodes = tree["nodes"] as? [[String: Any]] ?? []
        for node in nodes {
            let hit: Bool
            if let text = condition.text {
                func has(_ value: String?) -> Bool {
                    value?.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
                hit = has(node["text"] as? String) || has(node["desc"] as? String)
            } else if let id = condition.id {
                hit = (node["id"] as? String)?.range(of: id, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            } else {
                hit = false
            }
            guard hit else { continue }
            var found: [String: Any] = [:]
            if let ref = node["ref"] { found["ref"] = ref }
            if let label = node["text"] as? String { found["text"] = label }
            if let viewID = node["id"] as? String { found["id"] = viewID }
            return found
        }
        return nil
    }
}

@MainActor
public enum MCPWaitRunner {
    /// MCP-8: `ms` + 3 s for a clock; `timeoutMs` + 3 s for a condition.
    public nonisolated static func boundMs(_ mode: MCPWaitMode, timeoutMs: Int) -> Int {
        switch mode {
        case .clock(let ms): return ms + MCPWaitPlan.graceMs
        case .text, .id, .any, .settle: return timeoutMs + MCPWaitPlan.graceMs
        }
    }

    public static func run(_ mode: MCPWaitMode, timeoutMs: Int, observe: MCPObserve,
                    env: MCPWaitEnvironment) async -> MCPWaitOutcome {
        let start = env.nowMs()
        let until = start + boundMs(mode, timeoutMs: timeoutMs)
        switch mode {
        case .clock(let ms):
            await env.pause(untilMs: start + ms)
            var answer = MCPWaitAnswer(waitedMs: env.nowMs() - start)
            await observeRead(&answer, observe: observe, env: env, until: until)
            return .answer(answer)

        case .text(let text, let gone):
            return await poll([MCPWaitCondition(text: text, gone: gone)], timeoutMs: timeoutMs,
                              observe: observe, env: env, start: start, until: until)

        case .id(let id, let gone):
            return await poll([MCPWaitCondition(id: id, gone: gone)], timeoutMs: timeoutMs,
                              observe: observe, env: env, start: start, until: until)

        case .any(let conditions):
            return await poll(conditions, timeoutMs: timeoutMs, observe: observe, env: env,
                              start: start, until: until, isAny: true)

        case .settle:
            // PROTOCOL.md "UI tree" §7 caps one settle at 10 s: chain them,
            // each its own turn in the window's settle queue, until one settles or less
            // than 200 ms of timeoutMs is left (MCP-111). The first is always
            // sent: the floor applies only to the chained ones.
            let end = start + timeoutMs
            var reason = "changes"
            var settled = false
            var next: Int? = min(timeoutMs, MCPWaitPlan.settleCapMs)
            while let timeout = next {
                switch await env.settle(quietMs: MCPActMachine.quietMs, timeoutMs: timeout, untilMs: until) {
                case .reply(true, _, _):
                    settled = true
                case .reply(false, _, let last):
                    reason = last ?? "changes"
                case .failed(let code):
                    return .fail(code)
                }
                if settled { break }
                next = MCPWaitPlan.nextSettle(remainingMs: end - env.nowMs())
            }
            var answer = MCPWaitAnswer(waitedMs: env.nowMs() - start, until: settled ? "met" : "timeout",
                                       reason: settled ? nil : reason)
            await observeRead(&answer, observe: observe, env: env, until: until)
            return .answer(answer)
        }
    }

    /// MCP-97, MCP-112: read at most every 500 ms until a condition is met (or
    /// goes) or the timeout passes. The first read is at once; a timeout always
    /// means the screen was read and did not match. Any failed read ends the
    /// call with its code.
    private static func poll(_ conditions: [MCPWaitCondition], timeoutMs: Int, observe: MCPObserve,
                             env: MCPWaitEnvironment, start: Int, until: Int,
                             isAny: Bool = false) async -> MCPWaitOutcome {
        let end = start + timeoutMs
        var lastReadAt: Int?
        var lastTree: [String: Any]?
        while true {
            let next = MCPWaitPlan.nextRead(lastReadAt: lastReadAt, now: env.nowMs())
            if lastReadAt != nil && next > end {
                await env.pause(untilMs: end)
                var answer = MCPWaitAnswer(waitedMs: env.nowMs() - start, until: "timeout")
                if let lastTree { answer.observed(lastTree, observe) }
                return .answer(answer)
            }
            await env.pause(untilMs: next)
            lastReadAt = env.nowMs()
            switch await env.readTree(untilMs: until) {
            case .failed(let code):
                return .fail(code)
            case .tree(let tree):
                lastTree = tree
                // MCP-112: the lowest matching index wins.
                for (index, condition) in conditions.enumerated() {
                    let found = MCPWaitPlan.match(condition, in: tree)
                    guard condition.gone ? found == nil : found != nil else { continue }
                    var answer = MCPWaitAnswer(waitedMs: env.nowMs() - start, until: "met",
                                               match: condition.gone ? nil : found)
                    if isAny { answer.matchedIndex = index }
                    answer.observed(tree, observe)
                    return .answer(answer)
                }
            }
        }
    }

    private static func observeRead(_ answer: inout MCPWaitAnswer, observe: MCPObserve,
                                    env: MCPWaitEnvironment, until: Int) async {
        guard observe != .none else { return }
        switch await env.readTree(untilMs: until) {
        case .tree(let tree): answer.observed(tree, observe)
        case .failed(let code): answer.treeError = code
        }
    }
}
