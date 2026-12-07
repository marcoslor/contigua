// Handing a window to the person (MCP-126, docs/design/mcp.md "Handing a
// window to the person"): each window's `MCPHandOver` state and the
// `ask_person` calls waiting on it. The window manager feeds the machine (an
// agent's ask, the strip's Done, the window's close) and runs its actions;
// a waiting call ends with the machine's answer, or with `still_waiting` at
// its own bound. A call's bound, its cancel and its connection's end end
// only that call's wait, never the hand-over.

import AppKit
import ContiguaCore

/// Main thread only, like the window manager that holds it.
final class HandOverWaits {
    private struct Waiter {
        let id: Int
        let client: MCPClientID?
        let call: MCPCallID?
        let continuation: CheckedContinuation<MCPHandOver.Answer, Never>
    }

    private var states: [UInt32: MCPHandOver.State] = [:]
    private var waiters: [UInt32: [Waiter]] = [:]
    private var nextID = 0

    func state(_ stream: UInt32) -> MCPHandOver.State { states[stream] ?? .agent }

    /// Feeds one event to the window's machine; the caller runs the actions.
    func handle(_ stream: UInt32, _ event: MCPHandOver.Event) -> [MCPHandOver.Action] {
        let (next, actions) = MCPHandOver.next(state(stream), event)
        switch next {
        case .agent, .closed: states[stream] = nil  // a closed id is never reused
        case .person: states[stream] = next
        }
        return actions
    }

    /// The windows the person has now, in id order.
    var waiting: [UInt32] {
        states.filter { MCPHandOver.isPersons($0.value) }.keys.sorted()
    }

    /// Waits for the window's answer, or `still_waiting` once `sleep(bound)`
    /// returns. `sleep` is the clock: the tests inject one they drive.
    func wait(_ stream: UInt32, client: MCPClientID?, call: MCPCallID?, bound: Duration,
              sleep: @escaping @Sendable (Duration) async -> Void) async -> MCPHandOver.Answer {
        nextID += 1
        let id = nextID
        let timer = Task { @MainActor [weak self] in
            await sleep(bound)
            guard !Task.isCancelled else { return }
            self?.resume(stream, where: { $0.id == id }, with: .stillWaiting)
        }
        let answer = await withCheckedContinuation { continuation in
            waiters[stream, default: []].append(Waiter(id: id, client: client, call: call,
                                                       continuation: continuation))
        }
        timer.cancel()
        return answer
    }

    /// Every call waiting on the window hears `answer`.
    func answer(_ stream: UInt32, _ answer: MCPHandOver.Answer) {
        resume(stream, where: { _ in true }, with: answer)
    }

    /// `notifications/cancelled` named this call: its wait ends (its reply is
    /// dropped); the hand-over goes on.
    func cancel(call: MCPCallID) {
        for stream in Array(waiters.keys) { resume(stream, where: { $0.call == call }, with: .stillWaiting) }
    }

    /// The connection ended: its calls stop waiting; the hand-over goes on.
    func clientGone(_ client: MCPClientID) {
        for stream in Array(waiters.keys) { resume(stream, where: { $0.client == client }, with: .stillWaiting) }
    }

    /// How many calls wait on the window (tests).
    func waiterCount(_ stream: UInt32) -> Int { waiters[stream]?.count ?? 0 }

    private func resume(_ stream: UInt32, where matches: (Waiter) -> Bool, with answer: MCPHandOver.Answer) {
        guard let all = waiters[stream] else { return }
        let due = all.filter(matches)
        let kept = all.filter { !matches($0) }
        waiters[stream] = kept.isEmpty ? nil : kept
        for waiter in due { waiter.continuation.resume(returning: answer) }
    }
}

extension WindowManager {
    /// MCP-126: the reason the window's band shows while the person has it.
    func handOverReason(_ stream: UInt32) -> String? {
        MCPHandOver.reason(handOvers.state(stream))
    }

    /// MCP-126: whether every agent is locked out of the window (`person_has_it`).
    func personHas(_ stream: UInt32) -> Bool {
        MCPHandOver.isPersons(handOvers.state(stream))
    }

    /// MCP-126: the windows a hand-over waits on, in id order. The Deck's
    /// Agents section (#460) and the menu bar's waiting marker read it.
    var handOversWaiting: [UInt32] { handOvers.waiting }

    /// An agent's `ask_person`: the window is the person's until Done or its close.
    func handOver(_ stream: UInt32, reason: String) {
        run(stream, handOvers.handle(stream, .ask(reason: reason)))
    }

    /// The strip's Done (MCP-126).
    func handOverDone(_ stream: UInt32) {
        run(stream, handOvers.handle(stream, .done))
    }

    /// The window went, whoever closed it: waiting calls answer `closed`.
    func handOverWindowClosed(_ stream: UInt32) {
        run(stream, handOvers.handle(stream, .windowClosed))
    }

    private func run(_ stream: UInt32, _ actions: [MCPHandOver.Action]) {
        for action in actions {
            switch action {
            case .giveToPerson:
                guard let controller = controller(for: stream), let window = controller.window else { continue }
                // MCP-125's one exception: the window takes the keyboard and
                // Contigua activates, because the person is meant to type now.
                bringFront(controller, steps: WindowFront.steps(asker: .handOver, miniaturized: window.isMiniaturized,
                                                                activate: true))
                noteFront(stream)
                controller.refreshHandOver()
                // An id only: the reason is never logged (MCP-14).
                Log.app.notice("stream \(stream, privacy: .public): handed to the person")  // log-ok: an id only
                onHandOversChanged?()
            case .giveBack:
                controller(for: stream)?.refreshHandOver()
                Log.app.notice("stream \(stream, privacy: .public): the person pressed Done")  // log-ok: an id only
                onHandOversChanged?()
            case .answer(let answer):
                handOvers.answer(stream, answer)
                if answer == .closed { onHandOversChanged?() }
            }
        }
    }
}
