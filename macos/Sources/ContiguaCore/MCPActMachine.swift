// One act call (docs/specs/mcp.md "One act call", docs/design/mcp.md "Settle
// and observe"): queue on the window → press, type or send → settle → read →
// answer, with the window closing, the link dropping, the deadline and the
// client leaving as events from every state.
//
// Pure: `step(machine, event) -> (machine, actions)`. The runner
// (`MCPActRunner`) owns the continuation, the deadline timer and the phone's
// seq; the machine numbers its own requests (`req`) so a late reply, one the
// call no longer waits on, is ignored here.

import Foundation

/// `wait` on a tool that acts, opens or reads (MCP-81).
public enum MCPWait: String, Equatable, CaseIterable {
    case settle, none
}

/// `observe`: the screen an action returns after its settle (MCP-82): the
/// `ui_tree` answer, its text view (MCP-74), or none.
public enum MCPObserve: String, Equatable, CaseIterable {
    case tree, text, none
}

public struct MCPActMachine: Equatable {
    /// Fixed by MCP-81: no tool argument changes them.
    public static let quietMs = 300
    public static let timeoutMs = 2000
    /// How long a settle that found the display gone waits for the phone's
    /// `window.closed` reason (MCP-83).
    public static let closeWaitMs = 500
    /// How long an open waits for its window's first frame (MCP-41).
    public static let openBoundMs = 10_000

    /// How the input reaches the phone: as input frames (a point, a key, a
    /// swipe, and S1's ref tap), as `ui.press` (T10), as `ui.type` (T13), as
    /// both — `type_text` with a `ref` presses the element first, then types
    /// into it (MCP-113) — or as `link.navigate` (`send_link` with `window`,
    /// MCP-114).
    public enum Path: Equatable {
        case input, press, type, pressThenType, navigate
    }

    public enum State: Equatable {
        case queued
        case opening
        /// The input is going out; the call holds the window's turn until it has.
        case sending
        /// Answered (or abandoned) while sending: the turn is held until the
        /// input finishes (MCP-84), and nothing else is answered.
        case draining
        case pressing
        case typing
        /// `link.navigate` is out: the phone is starting the link on the
        /// window's display (MCP-114).
        case navigating
        case sent
        case settling(Int)
        case observing(Int)
        /// The settle found the display gone: up to 500 ms for the phone's
        /// close reason (MCP-83).
        case closing
        case done
    }

    /// The window when the call's turn comes (MCP-85).
    public enum Condition: Equatable {
        case live
        case notReady
        case gone
        case phoneOffline
    }

    public struct Settle: Equatable {
        public var state: String
        public var waitedMs: Int?
        public var reason: String?

        public init(state: String, waitedMs: Int? = nil, reason: String? = nil) {
            self.state = state
            self.waitedMs = waitedMs
            self.reason = reason
        }
    }

    public struct Closed: Equatable {
        public let reason: String
        public let by: String
    }

    /// What the answer says beyond `did` and `on`. `state` is set only when
    /// the call itself knows it (closed, offline, opening); otherwise the
    /// window's state when the answer is made.
    public struct Answer: Equatable {
        public var settle: Settle
        public var state: String?
        public var closed: Closed?
        /// The observed tree, as the `ui_tree` answer's JSON text.
        public var tree: String?
        public var treeError: String?
        public var alsoActed: [String]
        public var entry: String?
        public var via: String?

        public init(settle: Settle, state: String? = nil, closed: Closed? = nil, tree: String? = nil,
             treeError: String? = nil, alsoActed: [String] = [], entry: String? = nil,
             via: String? = nil) {
            self.settle = settle
            self.state = state
            self.closed = closed
            self.tree = tree
            self.treeError = treeError
            self.alsoActed = alsoActed
            self.entry = entry
            self.via = via
        }
    }

    public enum Event: Equatable {
        /// The window's queue reached the call.
        case turn(Condition)
        /// S1: the ref was checked against the window's latest tree and
        /// refused (`stale_ref`, `off_screen`); nothing is pressed.
        case refused(String)
        case pressOK
        case pressFailed(String)
        case typeOK(entry: String, via: String)
        case typeFailed(String)
        /// The phone started the link on the window's display (MCP-114).
        case navigateOK
        /// The phone refused the link (`bad_url`, `no_window`,
        /// `launch_failed`, `failed`) or never answered (`timeout`,
        /// `phone_offline`).
        case navigateFailed(String)
        /// The phone's `window.opened` for the call's window (MCP-41).
        case windowOpened
        /// The window's first frame was shown (MCP-41).
        case firstFrame
        case openBound
        case openFailed(String)
        /// The input finished going out (`sendInput` returned).
        case inputSent
        /// Entering Sent: the input is on the phone.
        case entry
        case settleReply(req: Int, settled: Bool, waitedMs: Int, reason: String?)
        case settleFailed(req: Int, code: String)
        case treeReply(req: Int, String)
        case treeFailed(req: Int, code: String)
        case windowClosed(reason: String, by: String)
        case linkLost
        /// `waitedMs` is the time since `sendSettle`, nil when none was sent.
        case deadline(waitedMs: Int?)
        /// The 500 ms wait for a close reason ran out.
        case closeWaitOver
        case clientGone
        case otherInput(String)
    }

    public enum Action: Equatable {
        case sendInput
        case sendPress
        case sendType
        case sendNavigate
        case sendSettle(req: Int, quietMs: Int, timeoutMs: Int)
        case sendTree(req: Int)
        /// Feed `closeWaitOver` after `ms` (MCP-83).
        case waitForClose(ms: Int)
        case answer(Answer)
        case fail(String)
    }

    public var state: State
    public let path: Path
    public let wait: MCPWait
    public let observe: MCPObserve
    public var alsoActed: [String] = []
    public var nextReq = 1
    /// The settle's outcome, once known.
    public var settle: Settle?
    public var entry: String?
    public var via: String?
    /// Opening: what has arrived of the window's open (MCP-41).
    public var sawWindowOpened = false
    public var sawFirstFrame = false

    public init(path: Path, wait: MCPWait, observe: MCPObserve) {
        self.state = .queued
        self.path = path
        self.wait = wait
        self.observe = observe
    }

    /// `open_app` and `send_link` enter at Opening (T6).
    public init(opening wait: MCPWait, observe: MCPObserve) {
        self.init(path: .input, wait: wait, observe: observe)
        state = .opening
    }

    /// `screenshot` with `wait: "settle"` enters at Sent with no input (MCP-64).
    public init(screenshotWaiting: Void) {
        self.init(path: .input, wait: .settle, observe: .none)
        state = .sent
    }

    public static func step(_ machine: MCPActMachine, _ event: Event) -> (MCPActMachine, [Action]) {
        var m = machine
        var actions = m.handle(event)
        // Sent is passed through: its entry decides the next state at once.
        if m.state == .sent, event != .entry {
            actions += m.handle(.entry)
        }
        return (m, actions)
    }

    private mutating func handle(_ event: Event) -> [Action] {
        if state == .done { return [] }
        if state == .draining {
            // The phone is done with the call's input: its input went out, or
            // its `ui.press`/`ui.type`/`link.navigate` was answered or ran out
            // its own bound.
            switch event {
            case .inputSent, .pressOK, .pressFailed, .typeOK, .typeFailed, .navigateOK, .navigateFailed:
                state = .done
            default: break
            }
            return []
        }
        switch event {
        case .otherInput(let source):
            if !alsoActed.contains(source) { alsoActed.append(source) }
            return []
        case .clientGone:
            return finish(nil, draining: state == .pressing || state == .typing || state == .navigating)
        case .deadline(let waitedMs):
            return onDeadline(waitedMs)
        case .linkLost:
            switch state {
            case .queued, .opening, .pressing, .typing, .navigating:
                return finish(.fail("phone_offline"))
            case .sending, .sent, .settling, .observing:
                return finish(answer(settle: Settle(state: "interrupted"), state: "offline"))
            case .closing:
                return finish(answer(settle: Settle(state: "window_closed"), state: "closed"))
            case .draining, .done:
                return []
            }
        case .windowClosed(let reason, let by):
            switch state {
            case .queued, .opening, .pressing, .typing, .navigating:
                return finish(.fail("no_window"))
            case .sending, .sent, .settling, .observing, .closing:
                return finish(answer(settle: Settle(state: "window_closed"), state: "closed",
                                     closed: Closed(reason: reason, by: by)))
            case .draining, .done:
                return []
            }
        default:
            break
        }

        switch (state, event) {
        case (.queued, .turn(let condition)):
            switch condition {
            case .live:
                switch path {
                case .press, .pressThenType:
                    state = .pressing
                    return [.sendPress]
                case .type:
                    state = .typing
                    return [.sendType]
                case .input:
                    state = .sending
                    return [.sendInput]
                case .navigate:
                    state = .navigating
                    return [.sendNavigate]
                }
            case .notReady: return finish(.fail("not_ready"))
            case .gone: return finish(.fail("no_window"))
            case .phoneOffline: return finish(.fail("phone_offline"))
            }
        case (.queued, .refused(let code)):
            return finish(.fail(code))

        case (.pressing, .pressOK):
            if path == .pressThenType {
                // MCP-113: the field is focused; the text goes out next.
                state = .typing
                return [.sendType]
            }
            state = .sent
            return []
        case (.pressing, .pressFailed(let why)):
            switch why {
            case "gone", "not_visible", "changed": return finish(.fail("stale_ref"))
            case "off_screen", "covered", "no_window", "timeout", "phone_offline":
                return finish(.fail(why))
            default: return finish(.fail("failed"))  // busy, failed
            }

        case (.typing, .typeOK(let entry, let via)):
            self.entry = entry
            self.via = via
            state = .sent
            return []
        case (.typing, .typeFailed(let why)):
            // The phone's own codes that are no closed MCP code (busy) are failed (MCP-6).
            switch why {
            case "no_field", "not_supported", "no_window", "timeout", "phone_offline":
                return finish(.fail(why))
            default:
                return finish(.fail("failed"))
            }

        case (.navigating, .navigateOK):
            state = .sent
            return []
        case (.navigating, .navigateFailed(let why)):
            // MCP-114: the phone's `launch_failed` (no app opens the link) and
            // its `failed` are `failed`; nothing else is a closed MCP code.
            switch why {
            case "bad_url", "no_window", "timeout", "phone_offline": return finish(.fail(why))
            default: return finish(.fail("failed"))
            }

        case (.sending, .inputSent):
            state = .sent
            return []

        case (.opening, .windowOpened):
            sawWindowOpened = true
            if sawFirstFrame { state = .sent }
            return []
        case (.opening, .firstFrame):
            sawFirstFrame = true
            if sawWindowOpened { state = .sent }
            return []
        case (.opening, .openBound):
            return finish(answer(settle: Settle(state: "not_ready"), state: "opening"))
        case (.opening, .openFailed(let code)):
            return finish(.fail(code))

        case (.sent, .entry):
            switch wait {
            case .settle:
                let req = takeReq()
                state = .settling(req)
                return [.sendSettle(req: req, quietMs: Self.quietMs, timeoutMs: Self.timeoutMs)]
            case .none:
                settle = Settle(state: "not_waited")
                return observeOrAnswer()
            }

        case (.settling(let req), .settleReply(let got, let settled, let waitedMs, let reason)) where got == req:
            settle = settled
                ? Settle(state: "settled", waitedMs: waitedMs)
                : Settle(state: "still_changing", waitedMs: waitedMs, reason: reason ?? "changes")
            return observeOrAnswer()
        case (.settling(let req), .settleFailed(let got, let code)) where got == req:
            switch code {
            case "no_window", "no_display":
                // The display is gone: the phone's close reason is on its way.
                state = .closing
                return [.waitForClose(ms: Self.closeWaitMs)]
            case "timeout":
                // The Mac's own wait on the settle ran out (MCP-8).
                settle = Settle(state: "still_changing", waitedMs: Self.timeoutMs, reason: "deadline")
            default:
                // busy, failed, not_available, not_connected: the phone cannot watch (MCP-81).
                settle = Settle(state: "unavailable")
            }
            return observeOrAnswer()

        case (.closing, .closeWaitOver):
            return finish(answer(settle: Settle(state: "window_closed"), state: "closed"))

        case (.observing(let req), .treeReply(let got, let tree)) where got == req:
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), tree: tree))
        case (.observing(let req), .treeFailed(let got, let code)) where got == req:
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), treeError: code))

        default:
            // A late or early reply, or an event this state does not take.
            return []
        }
    }

    private mutating func onDeadline(_ waitedMs: Int?) -> [Action] {
        switch state {
        case .queued:
            return finish(.fail("timeout"))
        case .pressing, .typing, .navigating:
            // The phone may still be pressing, typing or starting the link:
            // the turn drains (MCP-84).
            return finish(.fail("timeout"), draining: true)
        case .opening:
            return finish(answer(settle: Settle(state: "not_ready"), state: "opening"))
        case .sending, .sent:
            return finish(answer(settle: Settle(state: "not_waited", reason: "deadline")))
        case .settling:
            // waitedMs counts from sendSettle (MCP-8).
            guard let waitedMs else {
                return finish(answer(settle: Settle(state: "not_waited", reason: "deadline")))
            }
            return finish(answer(settle: Settle(state: "still_changing", waitedMs: waitedMs,
                                                reason: "deadline")))
        case .closing:
            return finish(answer(settle: Settle(state: "window_closed"), state: "closed"))
        case .observing:
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), treeError: "timeout"))
        case .draining, .done:
            return []
        }
    }

    private mutating func observeOrAnswer() -> [Action] {
        switch observe {
        case .tree, .text:
            // `text` reads the same tree; the answer shows its text view (MCP-82).
            let req = takeReq()
            state = .observing(req)
            return [.sendTree(req: req)]
        case .none:
            return finish(answer(settle: settle ?? Settle(state: "not_waited")))
        }
    }

    private mutating func takeReq() -> Int {
        let req = nextReq
        nextReq += 1
        return req
    }

    private func answer(settle: Settle, state: String? = nil, closed: Closed? = nil,
                        tree: String? = nil, treeError: String? = nil) -> Action {
        .answer(Answer(settle: settle, state: state, closed: closed, tree: tree,
                       treeError: treeError, alsoActed: alsoActed, entry: entry, via: via))
    }

    /// End the call. While the input is still going out the call drains:
    /// answered, but holding the window's turn until `inputSent` (MCP-84).
    /// `draining`: a `ui.press`, `ui.type` or `link.navigate` is still out, so the turn is
    /// held until the phone answers it or it runs out its own bound.
    private mutating func finish(_ action: Action?, draining: Bool = false) -> [Action] {
        state = state == .sending || draining ? .draining : .done
        return action.map { [$0] } ?? []
    }
}
