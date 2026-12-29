// One act call (docs/specs/mcp.md "One act call", docs/design/mcp.md "Settle
// and observe"): queue on the window → press, type, scroll or send → settle →
// read → answer, with the window closing, the link dropping, the deadline and
// the client leaving as events from every state. A `swipe` with `until`
// (MCP-118) repeats send/scroll → settle → read inside the one turn until the
// read matches, a page no longer moves, or `maxSteps` swipes were made.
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
/// `ui_tree` answer, its text view (MCP-74), the text view's lines that differ
/// from the last screen this connection was given (MCP-136), or none.
public enum MCPObserve: String, Equatable, CaseIterable {
    case tree, text, changes, none
}

/// `swipe`'s `until` (MCP-118): the on-screen element a repeated swipe stops
/// at, and how many swipes it may make.
public struct MCPSwipeUntil: Equatable {
    public enum Condition: Equatable {
        /// A node whose text or description contains it, ignoring case and
        /// accents, as `wait` matches (MCP-97).
        case text(String)
        /// A node whose view id is exactly it (`id` in a row).
        case id(String)
    }

    public static let defaultMaxSteps = 10
    public static let maxMaxSteps = 20
    /// The call's bound never passes this, whatever `maxSteps` (MCP-8).
    public static let maxBoundMs = 60_000

    public let condition: Condition
    public let maxSteps: Int

    public init(_ condition: Condition, maxSteps: Int = MCPSwipeUntil.defaultMaxSteps) {
        self.condition = condition
        self.maxSteps = maxSteps
    }

    /// MCP-8: `maxSteps` × (the gesture's `ms` + 5 s), at most 60 s.
    public func boundMs(gestureMs: Int) -> Int {
        min(Self.maxBoundMs, maxSteps * (gestureMs + MCPActMachine.timeoutMs + 3000))
    }

    /// The first on-screen row of an observed `ui_tree` answer (its JSON
    /// text) that meets the condition, in reading order; nil when none does.
    /// An off-screen row never meets it: the read leaves them out.
    public func match(tree: String) -> MCPUntilMatch? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(tree.utf8)) as? [String: Any] else {
            return nil
        }
        return match(in: object)
    }

    public func match(in tree: [String: Any]) -> MCPUntilMatch? {
        let nodes = tree["nodes"] as? [[String: Any]] ?? []
        for node in nodes where (node["off"] as? Bool) != true {
            let text = node["text"] as? String
            let id = node["id"] as? String
            let met: Bool
            switch condition {
            case .text(let wanted):
                met = MCPWaitPlan.match(MCPWaitCondition(text: wanted), in: ["nodes": [node]]) != nil
            case .id(let wanted):
                met = id == wanted
            }
            if met { return MCPUntilMatch(ref: node["ref"] as? String, text: text, id: id) }
        }
        return nil
    }
}

/// The row `until` met (MCP-118): its ref, its own text and its view id.
public struct MCPUntilMatch: Equatable {
    public let ref: String?
    public let text: String?
    public let id: String?

    public init(ref: String?, text: String?, id: String?) {
        self.ref = ref
        self.text = text
        self.id = id
    }

    public var object: [String: Any] {
        var out: [String: Any] = [:]
        if let ref { out["ref"] = ref }
        if let text { out["text"] = text }
        if let id { out["id"] = id }
        return out
    }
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
    /// into it (MCP-113) — as `link.navigate` (`send_link` with `window`,
    /// MCP-114) or as `ui.scroll` (a page or `toRef`, MCP-118).
    public enum Path: Equatable {
        case input, press, type, pressThenType, navigate, scroll
    }

    public enum State: Equatable {
        case queued
        case opening
        /// The input is going out; the call holds the window's turn until it has.
        case sending
        /// Answered (or abandoned) while sending: the turn is held until the
        /// input finishes (MCP-84), and nothing else is answered.
        case draining
        /// The window's tree is being read to find the call's `target`
        /// (MCP-133); nothing is on its way to the phone yet.
        case resolving(Int)
        case pressing
        case typing
        /// `link.navigate` is out: the phone is starting the link on the
        /// window's display (MCP-114).
        case navigating
        /// A `ui.scroll` is out (MCP-118); like Pressing, the turn drains on a deadline.
        case scrolling
        case sent
        case settling(Int)
        case observing(Int)
        /// The settle found the display gone: up to 500 ms for the phone's
        /// close reason (MCP-83).
        case closing
        /// The ref was refused with this code: the screen is read once for the
        /// error to carry (MCP-131). Nothing was pressed, and nothing will be.
        case refreshing(Int, String)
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
        /// `ui.scroll`'s `moved`, the last step's (MCP-118).
        public var moved: Bool?
        /// With `until`: the swipes made, and why the loop stopped (`met`,
        /// `end`, `limit`; nil when the window closed, the link dropped or a
        /// read failed) and what it met (MCP-118).
        public var steps: Int?
        public var until: String?
        public var match: MCPUntilMatch?

        public init(settle: Settle, state: String? = nil, closed: Closed? = nil, tree: String? = nil,
             treeError: String? = nil, alsoActed: [String] = [], entry: String? = nil,
             via: String? = nil, moved: Bool? = nil, steps: Int? = nil, until: String? = nil,
             match: MCPUntilMatch? = nil) {
            self.settle = settle
            self.state = state
            self.closed = closed
            self.tree = tree
            self.treeError = treeError
            self.alsoActed = alsoActed
            self.entry = entry
            self.via = via
            self.moved = moved
            self.steps = steps
            self.until = until
            self.match = match
        }
    }

    public enum Event: Equatable {
        /// The window's queue reached the call.
        case turn(Condition)
        /// S1: the ref was checked against the window's latest tree and
        /// refused (`stale_ref`, `off_screen`); nothing is pressed.
        case refused(String)
        /// The target is one element: press it (MCP-133).
        case resolved(req: Int)
        /// None or several matched (`not_found`, `ambiguous`), or the read failed.
        case unresolved(req: Int, String)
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
        /// The phone's `ui.scroll` answer (MCP-118).
        case scrollOK(moved: Bool)
        case scrollFailed(String)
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
        /// Read the tree and find the target (MCP-133).
        case resolveTarget(req: Int)
        case sendPress
        case sendType
        case sendNavigate
        case sendScroll
        case sendSettle(req: Int, quietMs: Int, timeoutMs: Int)
        case sendTree(req: Int)
        /// Feed `closeWaitOver` after `ms` (MCP-83).
        case waitForClose(ms: Int)
        case answer(Answer)
        case fail(String)
        /// `fail` with the screen as it is now, the `ui_tree` answer's JSON
        /// text (MCP-131).
        case refuse(String, tree: String)
    }

    public var state: State
    public let path: Path
    /// The press names its element by `target`, not by a ref (MCP-133).
    public let target: Bool
    public let wait: MCPWait
    public let observe: MCPObserve
    public var alsoActed: [String] = []
    public var nextReq = 1
    /// The settle's outcome, once known.
    public var settle: Settle?
    public var entry: String?
    public var via: String?
    /// The last `ui.scroll`'s `moved` (MCP-118).
    public var moved: Bool?
    /// `swipe`'s `until` (MCP-118): the loop's condition and step cap.
    public let until: MCPSwipeUntil?
    /// Swipes (or pages) whose input went out.
    public var steps = 0
    /// Opening: what has arrived of the window's open (MCP-41).
    public var sawWindowOpened = false
    public var sawFirstFrame = false

    public init(path: Path, wait: MCPWait, observe: MCPObserve, until: MCPSwipeUntil? = nil,
                target: Bool = false) {
        self.state = .queued
        self.path = path
        self.target = target
        self.wait = wait
        self.observe = observe
        self.until = until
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

    /// MCP-123: the `stage` of a `timeout` the call fails with in `state`;
    /// nil for Done, which fails nothing.
    public static func timeoutStage(_ state: State) -> MCPTimeoutStage? {
        switch state {
        case .queued: return .queued
        case .opening: return .opening
        case .sending, .draining, .pressing, .typing, .navigating, .scrolling, .sent: return .input
        case .settling, .closing: return .settle
        case .resolving, .observing, .refreshing: return .read
        case .done: return nil
        }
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
            case .inputSent, .pressOK, .pressFailed, .typeOK, .typeFailed, .navigateOK, .navigateFailed,
                 .scrollOK, .scrollFailed:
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
            return finish(nil, draining: state == .pressing || state == .typing || state == .navigating
                              || state == .scrolling)
        case .deadline(let waitedMs):
            return onDeadline(waitedMs)
        case .linkLost:
            switch state {
            case .scrolling where steps > 0:
                // A loop past its first step: what it did stands (MCP-118).
                return finish(answer(settle: Settle(state: "interrupted"), state: "offline"))
            case .queued, .opening, .resolving, .pressing, .typing, .navigating, .scrolling, .refreshing:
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
            case .scrolling where steps > 0:
                return finish(answer(settle: Settle(state: "window_closed"), state: "closed",
                                     closed: Closed(reason: reason, by: by)))
            case .queued, .opening, .resolving, .pressing, .typing, .navigating, .scrolling, .refreshing:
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
                case .press where target, .pressThenType where target:
                    let req = takeReq()
                    state = .resolving(req)
                    return [.resolveTarget(req: req)]
                case .press, .pressThenType:
                    state = .pressing
                    return [.sendPress]
                case .type:
                    state = .typing
                    return [.sendType]
                case .scroll:
                    state = .scrolling
                    return [.sendScroll]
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
            return refuse(code)

        case (.resolving(let req), .resolved(let got)) where got == req:
            state = .pressing
            return [.sendPress]
        case (.resolving(let req), .unresolved(let got, let code)) where got == req:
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
            case "gone", "not_visible", "changed": return refuse("stale_ref")
            case "off_screen", "covered": return refuse(why)
            // MCP-119/MCP-120: a locked mirror or a secure screen keeps its own code.
            case "no_window", "timeout", "phone_offline", "locked", "secure":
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
            case "no_field", "not_supported", "no_window", "timeout", "phone_offline", "locked", "secure":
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

        case (.scrolling, .scrollOK(let moved)):
            self.moved = moved
            steps += 1
            state = .sent
            return []
        case (.scrolling, .scrollFailed(let why)):
            // Nothing scrolled. The phone's own codes that are no closed MCP code
            // (busy) are failed (MCP-6); `gone` is the ref's node gone.
            switch why {
            case "gone": return refuse("stale_ref")
            // MCP-119/MCP-120: a locked mirror or a secure screen keeps its own code.
            case "not_supported", "no_window", "timeout", "phone_offline", "locked", "secure":
                return finish(.fail(why))
            default: return finish(.fail("failed"))
            }

        case (.sending, .inputSent):
            steps += 1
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
            if let until { return loopStep(until, tree: tree) }
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), tree: tree))
        case (.observing(let req), .treeFailed(let got, let code)) where got == req:
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), treeError: code))

        case (.refreshing(let req, let code), .treeReply(let got, let tree)) where got == req:
            return finish(.refuse(code, tree: tree))
        case (.refreshing(let req, let code), .treeFailed(let got, _)) where got == req:
            // The refusal is what the client needs; the read was a courtesy.
            return finish(.fail(code))

        default:
            // A late or early reply, or an event this state does not take.
            return []
        }
    }

    private mutating func onDeadline(_ waitedMs: Int?) -> [Action] {
        switch state {
        case .queued, .resolving:
            return finish(.fail("timeout"))
        case .pressing, .typing, .navigating:
            // The phone may still be pressing, typing or starting the link:
            // the turn drains (MCP-84).
            return finish(.fail("timeout"), draining: true)
        case .scrolling:
            // The phone may still be scrolling: the turn drains (MCP-84). A loop
            // past its first step answers what it did, at its limit (MCP-118).
            guard steps > 0 else { return finish(.fail("timeout"), draining: true) }
            return finish(answer(settle: Settle(state: "not_waited", reason: "deadline"), until: "limit"),
                          draining: true)
        case .opening:
            return finish(answer(settle: Settle(state: "not_ready"), state: "opening"))
        case .sending, .sent:
            return finish(answer(settle: Settle(state: "not_waited", reason: "deadline"), until: "limit"))
        case .settling:
            // waitedMs counts from sendSettle (MCP-8).
            guard let waitedMs else {
                return finish(answer(settle: Settle(state: "not_waited", reason: "deadline"), until: "limit"))
            }
            return finish(answer(settle: Settle(state: "still_changing", waitedMs: waitedMs,
                                                reason: "deadline"), until: "limit"))
        case .closing:
            return finish(answer(settle: Settle(state: "window_closed"), state: "closed"))
        case .observing:
            return finish(answer(settle: settle ?? Settle(state: "not_waited"), treeError: "timeout",
                                 until: "limit"))
        case .refreshing(_, let code):
            return finish(.fail(code))
        case .draining, .done:
            return []
        }
    }

    /// MCP-131: the codes that say the client's picture of the screen is old.
    public static let refreshed: Set<String> = ["stale_ref", "off_screen", "covered"]

    /// Nothing was pressed. A ref the screen has moved on from is refused with
    /// that screen, so the client's next call can act, unless it asked for no
    /// screen; every other refusal stands alone.
    private mutating func refuse(_ code: String) -> [Action] {
        guard observe != .none, Self.refreshed.contains(code) else { return finish(.fail(code)) }
        let req = takeReq()
        state = .refreshing(req, code)
        return [.sendTree(req: req)]
    }

    /// MCP-118: one step's read is in. Met ends the loop with its match; a
    /// page that did not move ends it at the list's end; `maxSteps` ends it at
    /// its limit; otherwise the next swipe goes out in the same turn.
    private mutating func loopStep(_ until: MCPSwipeUntil, tree: String) -> [Action] {
        let settled = settle ?? Settle(state: "not_waited")
        if let match = until.match(tree: tree) {
            return finish(answer(settle: settled, tree: tree, until: "met", match: match))
        }
        if moved == false { return finish(answer(settle: settled, tree: tree, until: "end")) }
        if steps >= until.maxSteps { return finish(answer(settle: settled, tree: tree, until: "limit")) }
        settle = nil
        switch path {
        case .scroll:
            state = .scrolling
            return [.sendScroll]
        case .input, .press, .type, .pressThenType, .navigate:
            state = .sending
            return [.sendInput]
        }
    }

    private mutating func observeOrAnswer() -> [Action] {
        // A loop reads every step's screen to check `until` (MCP-118).
        if until != nil {
            let req = takeReq()
            state = .observing(req)
            return [.sendTree(req: req)]
        }
        switch observe {
        case .tree, .text, .changes:
            // `text` and `changes` read the same tree; the answer shows its
            // text view (MCP-82) or that view's lines that differ (MCP-136).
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

    /// `until` is the loop's outcome; it is kept only on a call with `until`.
    private func answer(settle: Settle, state: String? = nil, closed: Closed? = nil,
                        tree: String? = nil, treeError: String? = nil, until outcome: String? = nil,
                        match: MCPUntilMatch? = nil) -> Action {
        .answer(Answer(settle: settle, state: state, closed: closed, tree: tree,
                       treeError: treeError, alsoActed: alsoActed, entry: entry, via: via, moved: moved,
                       steps: until == nil ? nil : steps, until: until == nil ? nil : outcome,
                       match: until == nil ? nil : match))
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
