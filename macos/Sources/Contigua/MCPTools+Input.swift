// tap, swipe, type_text and press_key (docs/design/mcp.md "The act
// envelope", MCP-80…94). Each call is one `MCPActMachine` run by
// `MCPActRunner`: its turn on the window (WindowActQueue), the input, the
// phone's settle (the window's settle queue, PhoneSettleQueues) and the tree
// read after it (PhoneReadQueue), and one answer with no `ok`.

import ContiguaCore
import ContiguaWindowHost
import Foundation

extension MCPToolHost {
    /// MCP-8: an input tool's bound is its gesture's `ms` plus 5 s (the
    /// settle's 2 s plus 3 s).
    nonisolated static func actDeadline(gestureMs: Int = 0) -> Duration {
        .milliseconds(gestureMs + MCPActMachine.timeoutMs + 3000)
    }

    // MARK: Input

    /// A point tap; `holdMs` holds the press that long (the long press, MCP-88).
    func tap(window id: Int, x: Double, y: Double, holdMs: Int?,
             wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        let stream = UInt32(id)
        return try await act(id, wait: wait, observe: observe, gestureMs: holdMs ?? 0,
                             did: { MCPActDid.tap(x: x, y: y, holdMs: holdMs,
                                                  latest: controller.uiTreeLatest(stream: stream)) },
                             input: { window in
                                 send(.touch(TouchEvent(action: .down, nx: Float(x), ny: Float(y))), to: window)
                                 if let holdMs { try? await Task.sleep(for: .milliseconds(holdMs)) }
                                 send(.touch(TouchEvent(action: .up, nx: Float(x), ny: Float(y))), to: window)
                             })
    }

    /// T10 (MCP-86): a ref is the phone's key; the call sends `ui.press` with
    /// it and the label this client was last answered for it, and the phone
    /// presses the node where it is now or refuses and presses nothing.
    /// `did.node` is the node as the phone read it at the press (MCP-108).
    /// `holdMs` goes in the `ui.press` (MCP-88): the phone holds the node.
    func tap(window id: Int, ref: String, holdMs: Int?,
             wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, ref: ref, path: .press, holdMs: holdMs,
                      gestureMs: holdMs ?? 0,
                      did: { MCPActDid(object: ["action": "tap", "ref": ref], snapshot: nil) },
                      input: { _ in })
    }

    /// MCP-133: the ref tap on the one element the target names, found in a
    /// tree read inside the call's own turn.
    func tap(window id: Int, target: MCPTarget, holdMs: Int?,
             wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, target: target, path: .press, holdMs: holdMs,
                      gestureMs: holdMs ?? 0,
                      did: { MCPActDid(object: ["action": "tap"], snapshot: nil) },
                      input: { _ in })
    }

    /// Down, ~60 Hz interpolated moves for `ms`, up. The endpoints are exact;
    /// intermediate steps never overshoot either end. With `until` the swipe
    /// repeats, each step settled and read, inside one turn (MCP-118).
    func swipe(window id: Int, x1: Double, y1: Double, x2: Double, y2: Double, ms: Int,
               until: MCPSwipeUntil? = nil, wait: MCPWait, observe: MCPObserve,
               named: (MCPSwipeDirection, String?)? = nil) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, gestureMs: ms, until: until,
                      did: { MCPActDid.swipe(from: [x1, y1], to: [x2, y2], ms: ms,
                                             direction: named?.0, ref: named?.1) },
                      input: { window in
                          let steps = max(1, Int((Double(ms) / 1000 * 60).rounded()))
                          let interval = ms / steps
                          send(.touch(TouchEvent(action: .down, nx: Float(x1), ny: Float(y1))), to: window)
                          for step in 1...steps {
                              if interval > 0 {
                                  try? await Task.sleep(for: .milliseconds(interval))
                              }
                              let t = Double(step) / Double(steps)
                              send(.touch(TouchEvent(action: .move, nx: Float(x1 + (x2 - x1) * t),
                                                     ny: Float(y1 + (y2 - y1) * t))), to: window)
                          }
                          send(.touch(TouchEvent(action: .up, nx: Float(x2), ny: Float(y2))), to: window)
                      })
    }

    /// MCP-90: a direction through the centre of the ref's box (the window's
    /// latest tree; refused as a tap by ref would be) or of the window.
    func swipe(window id: Int, direction: MCPSwipeDirection, ref: String?, ms: Int,
               until: MCPSwipeUntil? = nil, wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        let window = try requireWindow(id)
        var box: [Int]?
        if let ref {
            box = try Self.swipeBox(controller.uiTreeResolved(ref: ref, stream: window.stream), ref: ref, window: id)
        }
        let size = pixelSize(of: window)
        let line = SwipePath.line(direction: direction, box: box, size: [size.0, size.1])
        return try await swipe(window: id, x1: line.from[0], y1: line.from[1], x2: line.to[0], y2: line.to[1],
                               ms: ms, until: until, wait: wait, observe: observe, named: (direction, ref))
    }

    /// MCP-118: `mode: "page"`: one page of the ref's list by its
    /// accessibility scroll action (`ui.scroll`), up/left forward and
    /// down/right backward; the phone resolves the ref, as for a tap by ref.
    func swipePage(window id: Int, direction: MCPSwipeDirection, ref: String, until: MCPSwipeUntil?,
                   wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, ref: ref, path: .scroll,
                      scroll: direction.scrollAction, until: until,
                      did: { MCPActDid(object: ["action": "swipe", "mode": MCPSwipeMode.page.rawValue,
                                                "direction": direction.rawValue, "ref": ref], snapshot: nil) },
                      input: { _ in })
    }

    /// MCP-118: `toRef`: bring the ref's element on screen in one step
    /// (`ui.scroll` `show`), an off-screen `find` match included.
    func swipeShow(window id: Int, toRef: String, wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, ref: toRef, path: .scroll, scroll: "show",
                      did: { MCPActDid(object: ["action": "swipe", "toRef": toRef], snapshot: nil) },
                      input: { _ in })
    }

    /// The ref's box in the display's pixels, refused as a tap by ref or a
    /// screenshot's crop is: gone (`stale_ref`) or off screen (`off_screen`).
    nonisolated static func swipeBox(_ resolution: UITreeResolution, ref: String, window: Int) throws -> [Int] {
        if let refusal = MCPToolError.tapRefusal(resolution, ref: ref, window: window) { throw refusal }
        guard case .placed(_, let placed) = resolution, let box = placed.box, box.count == 4 else {
            throw MCPToolError(.offScreen, UITreeRefusal.offScreen(ref), ["window": window, "ref": ref])
        }
        return box
    }

    /// T13 (MCP-92, MCP-109): the text goes to the phone as `ui.type`, never
    /// as the `text` message, and neither clipboard is touched (MCP-110).
    /// With `ref` the element is pressed first, in the same call (MCP-113);
    /// a refused press types nothing; `target` finds that element (MCP-133).
    /// `did` never carries the text: its
    /// `ref`, length, `clear`, `submit`, and the phone's `entry` and `via`.
    func typeText(window id: Int, text: String, ref: String?, target: MCPTarget? = nil, clear: Bool, submit: Bool,
                  wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        try await act(id, wait: wait, observe: observe, ref: ref, target: target,
                      path: ref == nil && target == nil ? .type : .pressThenType,
                      typing: MCPTyping(text: text, clear: clear, submit: submit),
                      did: { MCPActDid.type(ref: ref, characters: text.unicodeScalars.count,
                                            clear: clear, submit: submit) },
                      input: { _ in })
    }

    /// MCP-94: home and recents act only in the Phone Mirror (WIN-47); in
    /// an app window they send nothing and `did` says `ignored`.
    func pressKey(window id: Int, key: MCPKey, wait: MCPWait, observe: MCPObserve) async throws -> [String: Any] {
        let ignored = (key == .home || key == .recents)
            && !(controller.windows.controller(for: UInt32(id)) is PhoneWindowController)
        if ignored {
            return try await act(id, wait: wait, observe: observe,
                                 did: { MCPActDid.key(key.rawValue, ignored: true) },
                                 input: { _ in })
        }
        return try await act(id, wait: wait, observe: observe,
                      did: { MCPActDid.key(key.rawValue) },
                      input: { window in
                          let session = controller.windows.session
                          if let action = key.navAction {
                              session.nav(stream: window.stream, action: action)
                          } else if let keycode = key.keycode {
                              session.key(KeyEvent(action: 0, keycode: keycode), stream: window.stream)
                              session.key(KeyEvent(action: 1, keycode: keycode), stream: window.stream)
                          }
                      })
    }

    func send(_ command: InputMapper.Command, to window: StreamWindowController) {
        let session = controller.windows.session
        switch command {
        case .touch(let event): session.touch(event, stream: window.stream)
        case .key(let event): session.key(event, stream: window.stream)
        case .text(let text): session.text(stream: window.stream, text: text)
        case .nav(let action): session.nav(stream: window.stream, action: action)
        default: break
        }
    }

    // MARK: One act call

    /// Run one input call through its machine and build the envelope. `did`
    /// is computed when the call's turn comes (from the window's latest tree
    /// then), `input` sends it.
    private func act(_ id: Int, wait: MCPWait, observe: MCPObserve, ref: String? = nil,
                     target: MCPTarget? = nil,
                     path: MCPActMachine.Path = .input, typing: MCPTyping? = nil, holdMs: Int? = nil,
                     scroll: String? = nil, gestureMs: Int = 0, until: MCPSwipeUntil? = nil,
                     did: @escaping @MainActor () -> MCPActDid,
                     input: @escaping @MainActor (StreamWindowController) async -> Void) async throws -> [String: Any] {
        let client = self.client
        let acts = controller.windowActs
        let env = MCPHostActEnvironment(host: self, id: id, ref: ref, target: target, holdMs: holdMs, typing: typing,
                                        scroll: scroll, client: client, did: did, input: input)
        // MCP-8: one step's bound, or `until`'s steps × that, at most 60 s (MCP-118).
        let own = until.map { Duration.milliseconds($0.boundMs(gestureMs: gestureMs)) }
            ?? Self.actDeadline(gestureMs: gestureMs)
        // A step of `run_steps` also ends inside that call's bound (MCP-135).
        let deadline = stepBound.map { min($0, own) } ?? own
        let outcome = await MCPActRunner.run(MCPActMachine(path: path, wait: wait, observe: observe, until: until,
                                                           target: target != nil),
                                             window: UInt32(id), queue: acts,
                                             deadline: deadline, env: env,
                                             ref: ref != nil, client: client, call: callID)
        switch outcome {
        case .answer(let answer):
            var envelope = MCPActEnvelope.answer(window: id, did: env.didNow ?? did(),
                                                 frameAtInput: env.frameAtInput, result: answer,
                                                 observe: observe, field: typing?.readBack(answer.tree))
            if until == nil, env.screenIsUnchanged(result: answer) { envelope["treeChanged"] = false }
            // MCP-20/21: state and frame as they are now; a window gone during
            // the call answers the frame it last had.
            if let window = controller.windows.controller(for: UInt32(id)) {
                if envelope["state"] == nil { envelope["state"] = stateToken(for: window) }
                envelope["frame"] = frameObject(for: window)
            } else {
                if envelope["state"] == nil { envelope["state"] = "closed" }
                envelope["frame"] = env.lastFrame ?? FrameClock.object(seq: 0, ageMs: nil)
            }
            return envelope
        case .fail(let code):
            throw env.error(for: code)
        case .refused(let code, let tree):
            throw env.error(for: code).showing(tree)
        }
    }

    /// MCP-85: the window as an input sees it when its turn comes.
    func actCondition(_ id: Int) -> MCPActMachine.Condition {
        guard let window = controller.windows.controller(for: UInt32(id)) else { return .gone }
        guard controller.link.isOnline else { return .phoneOffline }
        switch window.mcpLifecycle {
        case .opening, .stalled: return .notReady
        case .closed, .moved: return .gone
        case .linkDown, .reconnecting, .offline: return .phoneOffline
        case .live, .paused: return .live
        }
    }

    /// The phone's settle of the window's display (MCP-81), as the machine's
    /// result.
    /// `sent` runs when the settle leaves the window's settle queue (MCP-123).
    func settleResult(_ id: Int, quietMs: Int, timeoutMs: Int,
                      until: ContinuousClock.Instant,
                      sent: (@MainActor () -> Void)? = nil) async -> MCPSettleResult {
        do {
            let reply = try await controller.uiSettle(stream: UInt32(id), quietMs: quietMs,
                                                      timeoutMs: timeoutMs, until: until, sent: sent)
            guard reply.ok else { return .failed(reply.code ?? "failed") }
            return .reply(settled: reply.settled, waitedMs: reply.waitedMs, reason: reply.reason)
        } catch UITreeError.timedOut {
            return .failed("timeout")
        } catch UITreeError.notConnected {
            return .failed("not_connected")
        } catch {
            return .failed("failed")
        }
    }

    /// The `ui_tree` answer read after the settle (MCP-82), as JSON text; or
    /// the failure's code. `state` and `frame` stay on the outer act/open/wait
    /// envelope (`observedTree` in MCPCore.swift does not declare them here).
    func observedTree(_ id: Int, until: ContinuousClock.Instant? = nil) async -> MCPTreeResult {
        do {
            let answer = try await uiTree(id, until: until)
            return .ok(MCPJSON.string(answer))
        } catch {
            return .failed(MCPToolError.mapping(error, phone: phoneName).code.rawValue)
        }
    }
}

/// The host's side of one call: the real window, session and phone.
@MainActor
final class MCPHostActEnvironment: MCPActEnvironment {
    private let host: MCPToolHost
    private let id: Int
    /// The element to press: the call's ref, or the one its target was found
    /// to be (MCP-133).
    private var ref: String?
    private let target: MCPTarget?
    private let holdMs: Int?
    private let typing: MCPTyping?
    /// MCP-114: the checked URL `link.navigate` opens in the window.
    private let navigate: String?
    /// `ui.scroll`'s action (MCP-118): `forward`, `backward` or `show`.
    private let scroll: String?
    private let did: () -> MCPActDid
    private let input: (StreamWindowController) async -> Void
    /// What the call pressed, fixed when the input went out.
    private(set) var didNow: MCPActDid?
    /// The window's frame seq when the input was sent (`on.frame`).
    private(set) var frameAtInput: Int?
    /// The window's `frame` object, last seen while it was open.
    var lastFrame: [String: Any]? {
        if let window = host.controller.windows.controller(for: UInt32(id)) {
            return host.frameObject(for: window)
        }
        return frameAtSend
    }
    private var frameAtSend: [String: Any]?
    /// MCP-132: the window's latest read when the call's first input went out.
    private var treeAtInput: UITree?
    /// MCP-113: the latest snapshot the ref's press was resolved from, carried
    /// into the type that follows as `on.snapshot`.
    private var pressSnapshot: Int?
    private var refusalError: MCPToolError?
    /// MCP-123: where the runner said the call was when it failed `timeout`.
    private var timeoutStage: MCPTimeoutStage?
    /// MCP-123: a `ui.press`, `ui.type` or `ui.scroll` is still in the
    /// phone's read queue (MCP-9), not yet sent.
    private var inPhoneQueue = false

    private let client: MCPClientID?

    init(host: MCPToolHost, id: Int, ref: String?, target: MCPTarget? = nil, holdMs: Int? = nil, typing: MCPTyping? = nil,
         navigate: String? = nil, scroll: String? = nil, client: MCPClientID? = nil,
         did: @escaping () -> MCPActDid, input: @escaping (StreamWindowController) async -> Void) {
        self.host = host
        self.id = id
        self.ref = ref
        self.target = target
        self.holdMs = holdMs
        self.typing = typing
        self.navigate = navigate
        self.scroll = scroll
        self.client = client
        self.did = did
        self.input = input
    }

    func windowCondition() -> MCPActMachine.Condition { host.actCondition(id) }

    /// MCP-126: the person has the window: nothing is sent at the turn.
    func personHasIt() -> Bool { host.controller.windows.personHas(UInt32(id)) }

    /// T10: before the press, the Mac refuses only what the phone cannot
    /// judge: a window with no tree since it opened or the phone reconnected (F4).
    func refusal() -> String? {
        let error = Self.refusal(ref: ref, window: id,
                                 latestSnapshot: host.controller.uiTreeLatestSnapshot(stream: UInt32(id)))
        if let error { refusalError = error }
        return error?.code.rawValue
    }

    /// The Mac's refusal, pure (WIN-79, MCP-86): nil for a point (no ref) and
    /// for a ref on a window with a tree, which the phone judges; for a ref on
    /// a window with no tree read since it opened or since the phone
    /// reconnected (no latest snapshot), `stale_ref` with WIN-79's sentence,
    /// which never says the window closed. A ref that is no key never gets
    /// here: the argument check refuses it (MCP-71).
    nonisolated static func refusal(ref: String?, window id: Int, latestSnapshot: Int?) -> MCPToolError? {
        guard let ref, latestSnapshot == nil else { return nil }
        return MCPToolError(.staleRef, UITreeRefusal.noTree(ref), ["window": id, "ref": ref])
    }

    /// `"e12"` → 12 (MCP-71).
    nonisolated static func key(_ ref: String) -> Int? {
        guard ref.first == "e", ref.count > 1, ref.dropFirst().allSatisfy(\.isASCII),
              let k = Int(ref.dropFirst()), k >= 0 else { return nil }
        return k
    }

    /// `on.frame` is the frame at the first input: a loop's later steps keep it (MCP-118).
    func sendInput() async {
        guard let window = host.controller.windows.controller(for: UInt32(id)) else { return }
        noteTree()
        didNow = did()
        let frame = host.frameObject(for: window)
        frameAtSend = frame
        if frameAtInput == nil { frameAtInput = frame["seq"] as? Int }
        await input(window)
    }

    /// MCP-118: `ui.scroll` through the phone's read queue. The phone performs
    /// one accessibility action or refuses and performs nothing.
    func sendScroll() async -> MCPActMachine.Event {
        guard let ref, let k = Self.key(ref), let scroll else { return .scrollFailed("gone") }
        let stream = UInt32(id)
        guard let window = host.controller.windows.controller(for: stream) else { return .scrollFailed("no_window") }
        noteTree()
        let frame = host.frameObject(for: window)
        frameAtSend = frame
        if frameAtInput == nil { frameAtInput = frame["seq"] as? Int }
        didNow = did()
        let snapshot = host.controller.uiTreeLatestSnapshot(stream: stream)
        let reply: UIScrollReply
        do {
            inPhoneQueue = true
            reply = try await host.controller.uiScroll(stream: stream, k: k, action: scroll,
                                                       until: .now + MCPToolHost.actDeadline(),
                                                       sent: { [weak self] in self?.inPhoneQueue = false })
        } catch UITreeError.timedOut {
            return .scrollFailed("timeout")
        } catch UITreeError.notConnected {
            return .scrollFailed("phone_offline")
        } catch {
            return .scrollFailed("failed")  // the client left, or the queue failed
        }
        guard reply.ok else {
            let code = reply.code ?? "failed"
            refusalError = MCPToolError.scrollRefusal(code: code, ref: ref, window: id, latestSnapshot: snapshot,
                                                      action: scroll)
            return .scrollFailed(code)
        }
        return .scrollOK(moved: reply.moved)
    }

    /// MCP-133: one read, one element; its label is this client's `expect` for
    /// the press that follows (MCP-86).
    func resolveTarget(until: ContinuousClock.Instant) async -> String? {
        guard let target else { return "failed" }
        do {
            ref = try await host.resolve(target, window: id, until: until)
            // The person may have taken the window during the read (MCP-126).
            return personHasIt() ? "person_has_it" : nil
        } catch {
            let refusal = MCPToolError.mapping(error, phone: host.phoneName)
            refusalError = refusal
            return refusal.code.rawValue
        }
    }

    func sendPress() async -> MCPActMachine.Event {
        guard let ref, let k = Self.key(ref) else { return .pressFailed("gone") }
        let stream = UInt32(id)
        guard let window = host.controller.windows.controller(for: stream) else { return .pressFailed("no_window") }
        noteTree()
        let frame = host.frameObject(for: window)
        frameAtSend = frame
        frameAtInput = frame["seq"] as? Int
        let expect = host.controller.uiTreeExpect(client: client, stream: stream, k: k)
        let snapshot = host.controller.uiTreeLatestSnapshot(stream: stream)
        let result: UIPressResult
        do {
            inPhoneQueue = true
            result = .reply(try await host.controller.uiPress(stream: stream, k: k, holdMs: holdMs, client: client,
                                                              until: .now + MCPToolHost.actDeadline(gestureMs: holdMs ?? 0),
                                                              sent: { [weak self] in self?.inPhoneQueue = false }))
        } catch UITreeError.timedOut {
            result = .failed("timeout")
        } catch UITreeError.notConnected {
            result = .failed("phone_offline")
        } catch is CancellationError {
            // The client left with the press already sent: it may have landed.
            result = .failed(UIPressResult.cancelled)
        } catch {
            result = .failed("failed")
        }
        switch result {
        case .failed(UIPressResult.cancelled):
            return .pressFailed("failed")  // the machine knows no cancelled code
        case .failed(let code):
            return .pressFailed(code)
        case .reply(let reply) where !reply.ok:
            let code = reply.code ?? "failed"
            refusalError = MCPToolError.pressRefusal(code: code, ref: ref, window: id, latestSnapshot: snapshot,
                                                     expect: expect, now: reply.now, coveredBy: reply.coveredBy)
            return .pressFailed(code)
        case .reply(let reply):
            if let typing {
                // MCP-113: the press only focuses the field; `did` is the type's.
                pressSnapshot = snapshot
                didNow = MCPActDid.type(ref: ref, characters: typing.text.unicodeScalars.count,
                                        clear: typing.clear, submit: typing.submit, snapshot: snapshot)
            } else {
                didNow = MCPActDid.press(ref: ref, holdMs: holdMs, reply: reply, snapshot: snapshot)
            }
            return .pressOK
        }
    }

    /// T13 (MCP-109): `ui.type` through the phone's read queue. The phone
    /// types nothing when it refuses; with no answer the text may be in.
    func sendType() async -> MCPActMachine.Event {
        guard let typing else { return .typeFailed("failed") }
        let stream = UInt32(id)
        guard let window = host.controller.windows.controller(for: stream) else { return .typeFailed("no_window") }
        noteTree()
        let frame = host.frameObject(for: window)
        frameAtSend = frame
        frameAtInput = frame["seq"] as? Int
        let reply: UITypeReply
        do {
            inPhoneQueue = true
            reply = try await host.controller.uiType(stream: stream, text: typing.text, clear: typing.clear,
                                                     submit: typing.submit,
                                                     until: .now + MCPToolHost.actDeadline(),
                                                     sent: { [weak self] in self?.inPhoneQueue = false })
        } catch {
            // No answer: the text may have gone in.
            switch error {
            case UITreeError.timedOut: return .typeFailed("timeout")
            case UITreeError.notConnected: return .typeFailed("phone_offline")
            default: return .typeFailed("failed")  // the client left, or the queue failed
            }
        }
        guard reply.ok else {
            let code = reply.code ?? "failed"
            refusalError = MCPToolError.typeRefusal(code: code, window: id, clear: typing.clear)
            return .typeFailed(code)
        }
        didNow = MCPActDid.type(ref: ref,
                                characters: reply.characters ?? typing.text.unicodeScalars.count,
                                clear: typing.clear, submit: typing.submit,
                                snapshot: ref == nil ? nil : pressSnapshot)
        // A phone always names both; "unknown"/"keys" only stand in for a torn reply.
        return .typeOK(entry: reply.entry ?? "unknown", via: reply.via ?? "keys")
    }

    /// MCP-114: `link.navigate` on the window's display. The phone's refusal
    /// keeps its sentence; with no answer the link may have opened.
    func sendNavigate() async -> MCPActMachine.Event {
        guard let navigate else { return .navigateFailed("failed") }
        let stream = UInt32(id)
        guard let window = host.controller.windows.controller(for: stream) else {
            return .navigateFailed("no_window")
        }
        let frame = host.frameObject(for: window)
        frameAtSend = frame
        frameAtInput = frame["seq"] as? Int
        let reply: LinkNavigateReply
        do {
            reply = try await host.controller.linkNavigate(stream: stream, url: navigate)
        } catch UITreeError.timedOut {
            return .navigateFailed("timeout")
        } catch UITreeError.notConnected {
            return .navigateFailed("phone_offline")
        } catch {
            return .navigateFailed("failed")
        }
        guard reply.ok else {
            let code = reply.code ?? "failed"
            refusalError = MCPOpenAnswer.navigateRefusal(code: code, window: id)
            return .navigateFailed(code)
        }
        return .navigateOK
    }

    func settle(quietMs: Int, timeoutMs: Int, until: ContinuousClock.Instant) async -> MCPSettleResult {
        await host.settleResult(id, quietMs: quietMs, timeoutMs: timeoutMs, until: until)
    }

    func readTree(until: ContinuousClock.Instant) async -> MCPTreeResult {
        await host.observedTree(id, until: until)
    }

    private func noteTree() {
        if treeAtInput == nil { treeAtInput = host.controller.uiTreeLatest(stream: UInt32(id)) }
    }

    /// MCP-132: the settled screen reads exactly as the window's last read
    /// before the input did. Unknown (no read before, no settle, no read
    /// after) is not unchanged.
    func screenIsUnchanged(result: MCPActMachine.Answer) -> Bool {
        guard result.settle.state == "settled", let before = treeAtInput,
              let after = MCPObserved.object(result.tree) else { return false }
        return UITreeText.sameScreen(before, after)
    }

    func timedOut(at stage: MCPTimeoutStage) {
        timeoutStage = stage
    }

    /// MCP-123: a `timeout`'s stage. A request still in the phone's read
    /// queue is `queued`, whatever the call was doing; otherwise the
    /// runner's, else the phone's own `timeout` answer to the input.
    var stage: MCPTimeoutStage {
        inPhoneQueue ? .queued : timeoutStage ?? .input
    }

    /// The failure a machine's `fail(code)` throws, with its sentence.
    func error(for code: String) -> MCPToolError {
        if let refusalError, refusalError.code.rawValue == code || code == "stale_ref" && refusalError.code == .staleRef {
            return refusalError
        }
        let state = host.controller.windows.controller(for: UInt32(id)).map { host.stateToken(for: $0) }
        switch code {
        case "no_window": return host.noWindow(id)
        case "person_has_it": return .personHasIt(window: id)
        case "phone_offline": return .phoneOffline(host.phoneName)
        case "timeout": return .timeout(host.phoneName, stage: stage)
        case "not_ready":
            let shown = state ?? "opening"
            return MCPToolError(.notReady,
                                "Window \(id) is \(shown): it takes no input until its picture is live. Call list_windows, or try again in a moment.",
                                ["window": id, "state": shown])
        default:
            return MCPToolError(MCPErrorCode(rawValue: code) ?? .failed,
                                "The phone could not do that in window \(id).", ["window": id])
        }
    }
}

/// What an input call did (MCP-80): the `did` object and the snapshot of the
/// tree it acted on (`on.snapshot`). Pure, from the window's latest tree.
struct MCPActDid {
    var object: [String: Any]
    var snapshot: Int?

    init(object: [String: Any], snapshot: Int?) {
        self.object = object
        self.snapshot = snapshot
    }

    /// A point tap names the smallest clickable node of the latest tree whose
    /// box holds the point, in that tree's pixels (MCP-87).
    static func tap(x: Double, y: Double, holdMs: Int?, latest: UITree?) -> MCPActDid {
        var object: [String: Any] = ["action": "tap", "at": [x, y]]
        if let holdMs { object["holdMs"] = holdMs }
        guard let latest, let size = latest.size, size.count == 2 else {
            return MCPActDid(object: object, snapshot: latest?.snapshot)
        }
        let px = x * Double(size[0])
        let py = y * Double(size[1])
        let holding = latest.nodes.filter { node in
            guard node.click, !node.off, let box = node.box, box.count == 4 else { return false }
            return Double(box[0]) <= px && px <= Double(box[2]) && Double(box[1]) <= py && py <= Double(box[3])
        }
        let smallest = holding.min { area($0.box ?? []) < area($1.box ?? []) }
        if let hit = smallest {
            var named: [String: Any] = ["ref": hit.ref, "role": hit.role]
            if let text = hit.text { named["text"] = text }
            if let desc = hit.desc { named["desc"] = desc }
            object["hit"] = named
        }
        return MCPActDid(object: object, snapshot: latest.snapshot)
    }

    /// A press by key names what the phone pressed, as it read the node at
    /// the press (MCP-108); `on.snapshot` is the window's latest read.
    static func press(ref: String, holdMs: Int? = nil, reply: UIPressReply, snapshot: Int?) -> MCPActDid {
        var named: [String: String] = ["role": reply.role ?? ""]
        if let text = reply.text { named["text"] = text }
        if let desc = reply.desc { named["desc"] = desc }
        var object: [String: Any] = ["action": "tap", "ref": ref, "node": named]
        if let holdMs { object["holdMs"] = holdMs }
        if let at = reply.at { object["at"] = at }
        if let box = reply.box { object["box"] = box }
        return MCPActDid(object: object, snapshot: snapshot)
    }

    static func swipe(from: [Double], to: [Double], ms: Int,
                      direction: MCPSwipeDirection? = nil, ref: String? = nil) -> MCPActDid {
        var object: [String: Any] = ["action": "swipe", "from": from, "to": to, "ms": ms]
        if let direction { object["direction"] = direction.rawValue }
        if let ref { object["ref"] = ref }
        return MCPActDid(object: object, snapshot: nil)
    }

    /// Never the text: only how many characters, in code points (MCP-14, MCP-92).
    /// `ref` is the element the call pressed first (MCP-113); `snapshot` is the
    /// latest tree the ref was resolved from, as a ref tap's `on.snapshot`.
    static func type(ref: String? = nil, characters: Int, clear: Bool, submit: Bool,
                     snapshot: Int? = nil) -> MCPActDid {
        var object: [String: Any] = ["action": "type", "characters": characters, "clear": clear,
                                     "submit": submit]
        if let ref { object["ref"] = ref }
        return MCPActDid(object: object, snapshot: snapshot)
    }

    /// `ignored`: home or recents in an app window, which sent nothing (MCP-94).
    static func key(_ key: String, ignored: Bool = false) -> MCPActDid {
        var object: [String: Any] = ["action": "key", "key": key]
        if ignored { object["ignored"] = true }
        return MCPActDid(object: object, snapshot: nil)
    }

    private static func area(_ box: [Int]) -> Int {
        guard box.count == 4 else { return .max }
        return (box[2] - box[0]) * (box[3] - box[1])
    }
}

/// The act envelope (MCP-80): `window`, `did`, `on`, `settle`, and what the
/// machine's answer adds. `state` and `frame` are stamped when the answer is
/// made, unless the call itself knows the state (closed, offline).
enum MCPActEnvelope {
    static func answer(window: Int, did: MCPActDid, frameAtInput: Int?,
                       result: MCPActMachine.Answer, observe: MCPObserve = .tree,
                       field: MCPTypedField? = nil) -> [String: Any] {
        var didObject = did.object
        if let entry = result.entry { didObject["entry"] = entry }
        if let via = result.via { didObject["via"] = via }
        if let moved = result.moved { didObject["moved"] = moved }
        if let field { didObject["field"] = field.rawValue }
        var answer: [String: Any] = [
            "window": window,
            "did": didObject,
            "on": ["snapshot": did.snapshot.map { $0 as Any } ?? NSNull(),
                   "frame": frameAtInput.map { $0 as Any } ?? NSNull()] as [String: Any],
            "settle": settle(result.settle),
        ]
        if let state = result.state { answer["state"] = state }
        if !result.alsoActed.isEmpty { answer["alsoActed"] = result.alsoActed }
        if let closed = result.closed {
            answer["closed"] = ["reason": closed.reason, "closedBy": closed.by]
        }
        MCPObserved.add(result.tree, observe: observe, to: &answer)
        if let treeError = result.treeError { answer["treeError"] = treeError }
        // `until`'s loop (MCP-118).
        if let steps = result.steps { answer["steps"] = steps }
        if let until = result.until { answer["until"] = until }
        if let match = result.match { answer["match"] = match.object }
        return answer
    }

    static func settle(_ settle: MCPActMachine.Settle) -> [String: Any] {
        var object: [String: Any] = ["state": settle.state]
        if let waitedMs = settle.waitedMs { object["waitedMs"] = waitedMs }
        if let reason = settle.reason { object["reason"] = reason }
        return object
    }
}

/// The observed read as an answer shows it (MCP-82): the `ui_tree` answer as
/// `tree`, or its text view (MCP-74) as `text` with what the read says of itself.
enum MCPObserved {
    /// An observed read's JSON text as the answer object it is.
    static func object(_ tree: String?) -> [String: Any]? {
        guard let tree else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(tree.utf8)) as? [String: Any]
    }

    static func add(_ tree: String?, observe: MCPObserve, to answer: inout [String: Any]) {
        guard let object = object(tree) else { return }
        add(object, observe: observe, to: &answer)
    }

    static func add(_ tree: [String: Any], observe: MCPObserve, to answer: inout [String: Any]) {
        switch observe {
        case .tree: answer["tree"] = tree
        case .text, .changes:
            answer["text"] = UITreeText.text(answer: tree)
            answer.merge(UITreeText.notes(tree)) { mine, _ in mine }
        case .none: break
        }
    }
}

/// What `type_text` sends as `ui.type` (MCP-109). Never logged.
struct MCPTyping {
    let text: String
    let clear: Bool
    let submit: Bool

    /// MCP-134: the focused field after the settle against what was typed;
    /// nil with `submit`, whose Enter may have cleared or left the field.
    func readBack(_ tree: String?) -> MCPTypedField? {
        guard !submit, let answer = MCPObserved.object(tree) else { return nil }
        return MCPTypedField.read(typed: text, clear: clear, in: UITreeText.nodes(answer))
    }
}

extension MCPToolError {
    /// MCP-131: the refusal with the screen as it is now, as the text view
    /// whatever `observe` asked: an error has one text block.
    func showing(_ tree: String) -> MCPToolError {
        guard let answer = MCPObserved.object(tree) else { return self }
        var fields = extra
        fields["text"] = UITreeText.text(answer: answer)
        // `snapshot` is now that screen's, not the one the ref was refused by.
        fields.merge(UITreeText.notes(answer)) { _, fresh in fresh }
        return MCPToolError(code, message + " text is the screen as it is now: no need to read it again.", fields)
    }

    /// The phone's `ui.type` refusal as a closed code with design/mcp.md's
    /// sentence; nil for a code whose generic sentence stands (MCP-6, MCP-109).
    /// [clear] is whether the call already asked to replace the field's text: a
    /// call that did is never told to pass `clear: true` again, since that
    /// hides the real way through — plain keyboard characters (S3).
    static func typeRefusal(code: String, window id: Int, clear: Bool = false) -> MCPToolError? {
        switch code {
        case "no_field":
            return MCPToolError(.noField, "Window \(id) has no focused text field. Tap the field first.",
                                ["window": id])
        case "not_supported":
            let message = clear
                ? "The focused field on window \(id) can't take non-keyboard characters: type only plain letters, digits and symbols a keyboard has (no accents or emoji)."
                : "The focused field on window \(id) can't take this text: type only letters, digits and symbols a keyboard has, or pass clear: true to replace what is there."
            return MCPToolError(.notSupported, message, ["window": id])
        case "locked":
            return .locked(window: id)
        case "secure":
            return .secure(window: id)
        default:
            return nil
        }
    }
}
