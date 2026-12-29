// Input calls on one window run one at a time, in arrival order across
// clients (MCP-84), and the person's input that reaches the window during a
// call is reported to that call. Every agent input is sent by the call that
// holds the window's turn, so no call sees another agent's input.
// `MCPActRunner` drives one call's `MCPActMachine`: it owns the continuation,
// the deadline timer and the order its actions run in.

import Foundation

@MainActor
public final class WindowActQueue {
    /// How a wait for the window's turn ended.
    private enum Turn { case holds, gone, timedOut }

    private struct Waiter {
        let id: Int
        let client: MCPClientID?
        /// The call waiting (MCP-123): `cancel` takes it out of the queue.
        let call: MCPCallID?
        let cont: CheckedContinuation<Turn, Never>
    }

    private struct Holder {
        let client: MCPClientID?
        let call: MCPCallID?
        var listener: ((MCPActMachine.Event) -> Void)?
    }

    private var holders: [UInt32: Holder] = [:]
    private var waiting: [UInt32: [Waiter]] = [:]
    private var nextWaiter = 0
    private var runs: [Run] = []

    /// One `run_steps` call (MCP-135): between two steps it holds no turn, so
    /// the end of its call or its connection is kept here.
    public final class Run {
        fileprivate let client: MCPClientID?
        fileprivate let call: MCPCallID?
        public fileprivate(set) var ended = false

        fileprivate init(client: MCPClientID?, call: MCPCallID?) {
            self.client = client
            self.call = call
        }
    }

    public func beginRun(client: MCPClientID?, call: MCPCallID?) -> Run {
        let run = Run(client: client, call: call)
        runs.append(run)
        return run
    }

    public func endRun(_ run: Run) {
        runs.removeAll { $0 === run }
    }

    /// Wait for the window's turn. False: the client left, or cancelled the
    /// call, while it queued, and the call must send nothing (MCP-84, MCP-123).
    public func enter(window: UInt32, client: MCPClientID? = nil, call: MCPCallID? = nil) async -> Bool {
        await wait(window: window, client: client, call: call, until: nil) == .holds
    }

    /// The turn, or `gone`, or with `until` set `timedOut` once it passes
    /// with the call still queued: it then leaves the queue.
    private func wait(window: UInt32, client: MCPClientID?, call: MCPCallID?,
                      until: ContinuousClock.Instant?) async -> Turn {
        guard holders[window] != nil else {
            holders[window] = Holder(client: client, call: call)
            return .holds
        }
        nextWaiter += 1
        let id = nextWaiter
        let timer = until.map { until in
            Task { [weak self] in
                try? await Task.sleep(until: until, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.remove(window: window, where: { $0.id == id }, with: .timedOut)
            }
        }
        defer { timer?.cancel() }
        return await withCheckedContinuation { (cont: CheckedContinuation<Turn, Never>) in
            waiting[window, default: []].append(Waiter(id: id, client: client, call: call, cont: cont))
        }
    }

    /// Take the waiters `matching` out of `window`'s queue, answering `turn`.
    private func remove(window: UInt32, where matching: (Waiter) -> Bool, with turn: Turn) {
        guard let queue = waiting[window] else { return }
        let gone = queue.filter(matching)
        guard !gone.isEmpty else { return }
        let kept = queue.filter { !matching($0) }
        waiting[window] = kept.isEmpty ? nil : kept
        for waiter in gone { waiter.cont.resume(returning: turn) }
    }

    /// The holder of the window's turn hears other input, the window's close
    /// and the link's loss until it leaves.
    public func listen(window: UInt32, _ listener: @escaping (MCPActMachine.Event) -> Void) {
        holders[window]?.listener = listener
    }

    public func leave(window: UInt32) {
        if var queue = waiting[window], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[window] = queue.isEmpty ? nil : queue
            holders[window] = Holder(client: next.client, call: next.call)
            next.cont.resume(returning: .holds)
        } else {
            holders[window] = nil
        }
    }

    /// Run `body` holding the window's turn (input_probe, MCP-84).
    public func exclusive<T>(window: UInt32, client: MCPClientID?, _ body: () async throws -> T) async rethrows -> T? {
        guard await enter(window: window, client: client) else { return nil }
        defer { leave(window: window) }
        return try await body()
    }

    /// What a bounded wait for the window's turn gave (input_probe, MCP-123).
    public enum Exclusive<T> {
        case ran(T)
        /// The client left, or cancelled the call, while it queued (MCP-84).
        case gone
        /// `until` passed while it queued: nothing ran (MCP-8).
        case timedOut
    }

    /// Run `body` holding the window's turn, if the turn comes by `until`.
    public func exclusive<T>(window: UInt32, client: MCPClientID?, call: MCPCallID? = nil,
                             until: ContinuousClock.Instant,
                             _ body: () async throws -> T) async rethrows -> Exclusive<T> {
        switch await wait(window: window, client: client, call: call, until: until) {
        case .gone: return .gone
        case .timedOut: return .timedOut
        case .holds: break
        }
        defer { leave(window: window) }
        return .ran(try await body())
    }

    /// Input from the person reached the window: the call holding its turn
    /// lists it in `alsoActed`.
    public func report(window: UInt32, source: String) {
        holders[window]?.listener?(.otherInput(source))
    }

    /// The window closed (MCP-83): the call holding its turn answers why.
    public func closed(window: UInt32, reason: String, by: String) {
        holders[window]?.listener?(.windowClosed(reason: reason, by: by))
    }

    /// The Mac closed the window itself (MCP-52): `you` or `another_agent`
    /// as the holder's connection sees the closer, `person` for no connection.
    public func macClosed(window: UInt32, by closer: MCPClientID?) {
        guard let holder = holders[window] else { return }
        let closed = MCPCloseReason.mac(closer: closer, asker: holder.client)
        holder.listener?(.windowClosed(reason: closed.reason, by: closed.by))
    }

    /// The link went down: every call holding a turn answers or fails.
    public func linkLost() {
        for listener in holders.values.compactMap(\.listener) { listener(.linkLost) }
    }

    /// A connection closed: its queued calls leave without sending, and its
    /// running ones end with no answer (MCP-84).
    public func clientGone(_ client: MCPClientID) {
        for run in runs where run.client == client { run.ended = true }
        for window in Array(waiting.keys) {
            remove(window: window, where: { $0.client == client }, with: .gone)
        }
        for holder in holders.values where holder.client == client {
            holder.listener?(.clientGone)
        }
    }

    /// `notifications/cancelled` named `call` (MCP-123): it ends as a closed
    /// connection's calls do (MCP-84). Queued, it leaves without sending;
    /// holding a turn, it ends with no answer and drains any input still out.
    public func cancel(_ call: MCPCallID) {
        for run in runs where run.call == call { run.ended = true }
        for window in Array(waiting.keys) {
            remove(window: window, where: { $0.call == call }, with: .gone)
        }
        for holder in holders.values where holder.call == call {
            holder.listener?(.clientGone)
        }
    }

    public init() {}
}

/// MCP-52's closed set of close reasons, from the phone's `window.closed`.
public enum MCPCloseReason {
    public static let all: Set<String> = ["closed", "app_exited", "moved_to_phone", "moved_to_computer", "phone_closed",
                                   "open_failed", "phone_switched"]

    /// The phone's `requested`/`error` is `phone_closed` (design/mcp.md
    /// "Close reasons"); a reason outside the set is the app ending its own
    /// screen.
    public static func token(phone reason: String) -> String {
        switch reason {
        case "requested", "error": return "phone_closed"
        default: return all.contains(reason) ? reason : "app_exited"
        }
    }

    /// The Mac closed the stream itself: ⌘W, the close light, Close All
    /// (`person`) or a connection's `close_window` (`you` to that connection,
    /// `another_agent` to every other; MCP-52).
    public static func mac(closer: MCPClientID?, asker: MCPClientID?) -> MCPActMachine.Closed {
        guard let closer else { return MCPActMachine.Closed(reason: "closed", by: "person") }
        return MCPActMachine.Closed(reason: "closed", by: closer == asker ? "you" : "another_agent")
    }
}

public enum MCPSettleResult: Equatable {
    case reply(settled: Bool, waitedMs: Int, reason: String?)
    case failed(String)
}

public enum MCPTreeResult: Equatable {
    /// The `ui_tree` answer's JSON text.
    case ok(String)
    case failed(String)
}

public enum MCPActOutcome: Equatable {
    case answer(MCPActMachine.Answer)
    case fail(String)
    /// MCP-131: `fail` with the screen as it is now.
    case refused(String, tree: String)
}

/// What one call's actions do: the window, the phone and the session.
@MainActor
public protocol MCPActEnvironment: AnyObject {
    func windowCondition() -> MCPActMachine.Condition
    /// S1: for a ref tap, the refusal code when the window's latest tree
    /// refuses the ref; nil to press.
    func refusal() -> String?
    /// MCP-126: the person has the window (an `ask_person` hand-over): the
    /// call is refused `person_has_it` at its turn and nothing is sent.
    func personHasIt() -> Bool
    func sendInput() async
    /// MCP-133: read the tree and find the call's `target`; nil when one
    /// element is it (the press that follows is its), else why not.
    func resolveTarget(until: ContinuousClock.Instant) async -> String?
    func sendPress() async -> MCPActMachine.Event
    func sendType() async -> MCPActMachine.Event
    /// MCP-114: `link.navigate` on the window's display; `navigateOK` or
    /// `navigateFailed(code)`.
    func sendNavigate() async -> MCPActMachine.Event
    /// `ui.scroll` (MCP-118): `scrollOK(moved)` or `scrollFailed(code)`.
    func sendScroll() async -> MCPActMachine.Event
    /// `until`: the call's own deadline; a read queued past it fails `timeout` (MCP-9).
    func settle(quietMs: Int, timeoutMs: Int, until: ContinuousClock.Instant) async -> MCPSettleResult
    func readTree(until: ContinuousClock.Instant) async -> MCPTreeResult
    /// Opening (MCP-41): feed the open's `windowOpened`, `firstFrame`,
    /// `openFailed` and `windowClosed` as they happen.
    func watchOpen(_ feed: @escaping @MainActor (MCPActMachine.Event) -> Void)
    func stopWatchingOpen()
    /// The call is failing `timeout` (MCP-123): where it was when it did.
    func timedOut(at stage: MCPTimeoutStage)
}

extension MCPActEnvironment {
    /// An environment with no hand-over (the tests' fakes).
    public func personHasIt() -> Bool { false }
    /// An environment whose calls name no target.
    public func resolveTarget(until: ContinuousClock.Instant) async -> String? { "failed" }
    public func sendNavigate() async -> MCPActMachine.Event { .navigateFailed("failed") }
    /// An environment with no `ui.scroll` (a call that never scrolls).
    public func sendScroll() async -> MCPActMachine.Event { .scrollFailed("failed") }
    public func watchOpen(_ feed: @escaping @MainActor (MCPActMachine.Event) -> Void) {}
    public func stopWatchingOpen() {}
    public func timedOut(at stage: MCPTimeoutStage) {}
}

@MainActor
public final class MCPActRunner {
    private var machine: MCPActMachine
    private let env: MCPActEnvironment
    private let window: UInt32
    private let queue: WindowActQueue?
    private var continuation: CheckedContinuation<MCPActOutcome, Never>?
    private var holdsTurn = false
    private var deadlineTask: Task<Void, Never>?
    private let client: MCPClientID?
    private let call: MCPCallID?
    private var deadlineAt = ContinuousClock.now
    /// When `sendSettle` went out: the deadline's `waitedMs` counts from it (MCP-8).
    private var settleSentAt: ContinuousClock.Instant?
    /// Opening: `drive` waits here until the machine leaves Opening.
    private var openWait: CheckedContinuation<[MCPActMachine.Action], Never>?
    private var openBoundTask: Task<Void, Never>?

    private init(_ machine: MCPActMachine, env: MCPActEnvironment, window: UInt32, queue: WindowActQueue?,
                 client: MCPClientID?, call: MCPCallID?) {
        self.machine = machine
        self.env = env
        self.window = window
        self.queue = queue
        self.client = client
        self.call = call
    }

    /// Run one call to its answer, within `deadline` from now (MCP-8). `ref`
    /// marks S1's ref tap, which the window's latest tree may refuse.
    public static func run(_ machine: MCPActMachine, window: UInt32, queue: WindowActQueue?,
                    deadline: Duration, env: MCPActEnvironment, ref: Bool = false,
                    client: MCPClientID? = nil, call: MCPCallID? = nil) async -> MCPActOutcome {
        let runner = MCPActRunner(machine, env: env, window: window, queue: queue, client: client, call: call)
        return await runner.run(deadline: deadline, ref: ref)
    }

    private func run(deadline: Duration, ref: Bool) async -> MCPActOutcome {
        await withCheckedContinuation { (cont: CheckedContinuation<MCPActOutcome, Never>) in
            continuation = cont
            deadlineAt = .now + deadline
            deadlineTask = Task { [weak self] in
                try? await Task.sleep(for: deadline)
                guard !Task.isCancelled, let self else { return }
                _ = self.feed(.deadline(waitedMs: self.settleSentAt.map { Self.ms(.now - $0) }))
            }
            Task { await self.drive(ref: ref) }
        }
    }

    private static func ms(_ elapsed: Duration) -> Int {
        Int(elapsed.components.seconds * 1000)
            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    private func drive(ref: Bool) async {
        var pending: [MCPActMachine.Action]
        switch machine.state {
        case .queued:
            if let queue {
                guard await queue.enter(window: window, client: client, call: call) else {
                    _ = feed(.clientGone)  // the client left (or cancelled) while the call queued: nothing is sent
                    return
                }
                holdsTurn = true
                if machine.state == .done {  // the deadline ended the call while it queued
                    releaseTurn()
                    return
                }
                queue.listen(window: window) { [weak self] event in
                    _ = self?.feed(event)
                }
            }
            let condition = env.windowCondition()
            if condition == .live, env.personHasIt() {
                // MCP-126: a call that queued before the hand-over began sends nothing.
                pending = feed(.refused(MCPErrorCode.personHasIt.rawValue))
            } else if condition == .live, ref, let code = env.refusal() {
                pending = feed(.refused(code))
            } else {
                pending = feed(.turn(condition))
            }
        case .sent:
            pending = feed(.entry)
        case .opening:
            pending = await withCheckedContinuation { (cont: CheckedContinuation<[MCPActMachine.Action], Never>) in
                openWait = cont
                openBoundTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(MCPActMachine.openBoundMs))
                    guard !Task.isCancelled else { return }
                    _ = self?.feed(.openBound)
                }
                env.watchOpen { [weak self] event in _ = self?.feed(event) }
            }
        default:
            pending = []
        }
        while !pending.isEmpty, continuation != nil {
            let action = pending.removeFirst()
            switch action {
            case .sendInput:
                await env.sendInput()
                // Fed even after an answer: a draining call releases the turn here.
                pending += feed(.inputSent)
            case .resolveTarget(let req):
                let refusal = await env.resolveTarget(until: deadlineAt)
                pending += feed(refusal.map { .unresolved(req: req, $0) } ?? .resolved(req: req))
            case .sendPress:
                pending += feed(await env.sendPress())
            case .sendType:
                pending += feed(await env.sendType())
            case .sendNavigate:
                pending += feed(await env.sendNavigate())
            case .sendScroll:
                pending += feed(await env.sendScroll())
            case .sendSettle(let req, let quietMs, let timeoutMs):
                settleSentAt = .now
                switch await env.settle(quietMs: quietMs, timeoutMs: timeoutMs, until: deadlineAt) {
                case .reply(let settled, let waitedMs, let reason):
                    pending += feed(.settleReply(req: req, settled: settled, waitedMs: waitedMs, reason: reason))
                case .failed(let code):
                    pending += feed(.settleFailed(req: req, code: code))
                }
            case .sendTree(let req):
                switch await env.readTree(until: deadlineAt) {
                case .ok(let tree): pending += feed(.treeReply(req: req, tree))
                case .failed(let code): pending += feed(.treeFailed(req: req, code: code))
                }
            case .waitForClose(let ms):
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(ms))
                    _ = self?.feed(.closeWaitOver)
                }
            case .answer(let answer):
                complete(.answer(answer))  // after the sends before it
            case .fail(let code):
                complete(.fail(code))
            case .refuse(let code, let tree):
                complete(.refused(code, tree: tree))
            }
        }
    }

    /// Step the machine; an answer or failure completes the call at once, the
    /// sends are returned for `drive` to run in order.
    public func feed(_ event: MCPActMachine.Event) -> [MCPActMachine.Action] {
        let (next, actions) = MCPActMachine.step(machine, event)
        let wasOpening = machine.state == .opening
        // MCP-123: a `timeout` says where the call was when it failed.
        if actions.contains(.fail("timeout")), let stage = MCPActMachine.timeoutStage(machine.state) {
            env.timedOut(at: stage)
        }
        machine = next
        if wasOpening, machine.state != .opening {
            return leftOpening(actions, after: event)
        }
        // The turn is released only when Done: a draining call still has
        // its input going out (MCP-84).
        if machine.state == .done { releaseTurn() }
        // An answer that follows sends in the same step (wait none, observe
        // none) waits for `drive` to run them first; one alone answers now.
        let sends = actions.filter {
            switch $0 {
            case .answer, .fail, .refuse: return false
            default: return true
            }
        }
        if !sends.isEmpty { return actions }
        for action in actions {
            switch action {
            case .answer(let answer): complete(.answer(answer))
            case .fail(let code): complete(.fail(code))
            case .refuse(let code, let tree): complete(.refused(code, tree: tree))
            default: break
            }
        }
        if event == .clientGone, continuation != nil {
            // clientGone: no answer, but the waiter still returns.
            complete(.fail("cancelled"))
        }
        return []
    }

    /// The open is over: its sends go to `drive`, an answer completes now.
    private func leftOpening(_ actions: [MCPActMachine.Action], after event: MCPActMachine.Event) -> [MCPActMachine.Action] {
        openBoundTask?.cancel()
        var sends: [MCPActMachine.Action] = []
        for action in actions {
            switch action {
            case .answer(let answer) where sends.isEmpty: complete(.answer(answer))
            case .fail(let code) where sends.isEmpty: complete(.fail(code))
            default: sends.append(action)
            }
        }
        if event == .clientGone, continuation != nil { complete(.fail("cancelled")) }
        let wait = openWait
        openWait = nil
        wait?.resume(returning: sends)
        return []
    }

    private func complete(_ outcome: MCPActOutcome) {
        deadlineTask?.cancel()
        openBoundTask?.cancel()
        env.stopWatchingOpen()
        if machine.state == .done { releaseTurn() }
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: outcome)
    }

    private func releaseTurn() {
        guard holdsTurn else { return }
        holdsTurn = false
        queue?.leave(window: window)
    }
}
