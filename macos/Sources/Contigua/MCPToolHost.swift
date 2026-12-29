// The automation server's tools (docs/design/mcp.md): validated `MCPCall`s are
// carried out over the same layers the UI uses — IntentsBridge for phone/app/
// link/file resolution, WindowManager for windows, Session for input, FrameGrab
// for a screenshot. Nothing here synthesizes NSEvents or reimplements a policy.
//
// This file is the dispatch and the shared helpers; each tool family lives in
// an `MCPTools+<Family>.swift` extension. Every throw becomes one closed code
// (MCPToolError, MCP-6).

import ContiguaCore
import ContiguaWindowHost
import Foundation

@MainActor
struct MCPToolHost {
    unowned let controller: ConnectionController
    /// The connection the call came on: its window turns (MCP-84).
    var client: MCPClientID?
    /// The call itself: what `notifications/cancelled` ends (MCP-123).
    var callID: MCPCallID?
    /// When the call's line was read: its MCP-8 bound counts from here (MCP-123).
    var started = ContinuousClock.now
    /// MCP-135: what is left of `run_steps`' bound for the step this host runs.
    var stepBound: Duration?
    /// MCP-8: `open_app`'s and `send_link`'s bound, 20 s (tests shorten it).
    var openBound: Duration = MCPToolHost.openDeadline
    /// MCP-126: the clock `ask_person`'s 50 s bound sleeps on; the tests
    /// inject one they drive, so no test waits 50 s.
    var handOverSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    init(controller: ConnectionController, client: MCPClientID? = nil) {
        self.controller = controller
        self.client = client
    }

    func perform(_ call: MCPCall, client: MCPClientID, id: MCPCallID? = nil) async -> MCPToolResult {
        var host = self
        host.client = client
        host.callID = id
        host.started = .now
        // MCP-126: while the person has a window, every call naming it but
        // ask_person is refused before anything (the hold's resume included)
        // reaches the phone.
        if let id = call.window, controller.windows.personHas(UInt32(id)) {
            if case .askPerson = call {} else { return .failure(.personHasIt(window: id)) }
        }
        // MCP-22: the hold runs from the call's start until 15 s after its end.
        host.hold(call)
        defer { host.hold(call) }
        // The window is resolved before the call: one that closes during it
        // still answers `state: "closed"` and the frame it last had.
        let window = call.window.flatMap { controller.windows.controller(for: UInt32($0)) }
        return host.shown(host.stamped(await host.run(call), for: call, window: window), for: call)
    }

    /// MCP-136: every whole screen an answer or a refusal carries is the last
    /// one this connection was given for that window; with `observe:
    /// "changes"` the answer keeps only what differs from the one before it.
    private func shown(_ result: MCPToolResult, for call: MCPCall) -> MCPToolResult {
        guard let client else { return result }
        // Part of a screen is nothing to compare the next one with.
        if case .uiTree(_, _, _, let find, let root) = call, find != nil || root != nil { return result }
        switch result {
        case .image: return result
        case .failure(let error):
            if let text = error.extra["text"] as? String, let id = error.extra["window"] as? Int {
                _ = controller.uiTreeShown(UITreeShown(text: text, snapshot: error.extra["snapshot"] as? Int),
                                           client: client, stream: UInt32(id))
            }
            return result
        case .answer(var answer):
            guard let id = answer["window"] as? Int else { return result }
            let tree = answer["tree"] as? [String: Any] ?? answer
            let text: String
            if let answered = answer["text"] as? String {
                text = answered
            } else if tree["nodes"] != nil {
                text = UITreeText.text(answer: tree)
            } else {
                return result
            }
            let before = controller.uiTreeShown(UITreeShown(text: text, snapshot: tree["snapshot"] as? Int),
                                                client: client, stream: UInt32(id))
            guard call.observe == .changes, let before, let since = before.snapshot,
                  let changes = UITreeChanges.text(from: before.text, to: text) else { return result }
            answer["text"] = nil
            answer["changes"] = changes
            answer["since"] = since
            return .answer(answer)
        }
    }

    /// MCP-20/21: the tree and every input answer carry the window's `state`
    /// and `frame` as they are when the answer is made. `window` is the one
    /// the call named, looked up when the call began.
    private func stamped(_ result: MCPToolResult, for call: MCPCall,
                         window: StreamWindowController?) -> MCPToolResult {
        switch call {
        case .uiTree, .inputProbe:
            guard case .answer(let answer) = result, let window else { return result }
            let open = controller.windows.controller(for: window.stream) === window
            return .answer(MCPFreshness.stamp(answer, state: open ? stateToken(for: window) : "closed",
                                              frame: frameObject(for: window)))
        case .phoneStatus, .listApps, .openApp, .listWindows, .screenshot, .closeWindow,
             .sendLink, .sendFile, .wait, .askPerson, .runSteps,
             .listNotifications, .readClipboard:
            return result
        case .tap, .tapRef, .tapTarget, .swipe, .swipeDirection, .swipeShow, .typeText, .pressKey:
            // The envelope stamps itself: a window that closed during the call
            // keeps `state: closed` and the frame it last had (MCP-83).
            return result
        }
    }

    func run(_ call: MCPCall) async -> MCPToolResult {
        do {
            switch call {
            case .phoneStatus:
                return .answer(await phoneStatus())
            case .listApps(let query, let limit):
                return .answer(try await listApps(query: query, limit: limit))
            case .openApp(let query, let newWindow, let shape, let hidden, let wait, let observe):
                return .answer(try await openApp(query, newWindow: newWindow, shape: shape, hidden: hidden,
                                                 wait: wait, observe: observe))
            case .listWindows:
                return .answer(listWindows())
            case .screenshot(let window, let ref, let wait, let ocr, let grid, let picture):
                let shot = try await screenshot(window, ref: ref, wait: wait, ocr: ocr, grid: grid)
                return picture ? shot : Screenshot.withoutPicture(shot)
            case .uiTree(let window, let wait, let format, let find, let root):
                return .answer(try await uiTree(window, wait: wait, format: format, find: find, root: root))
            case .wait(let window, let mode, let timeoutMs, let observe):
                return .answer(try await wait(window: window, mode: mode, timeoutMs: timeoutMs,
                                              observe: observe))
            case .tap(let window, let x, let y, let holdMs, let wait, let observe):
                return .answer(try await tap(window: window, x: x, y: y, holdMs: holdMs,
                                             wait: wait, observe: observe))
            case .tapRef(let window, let ref, let holdMs, let wait, let observe):
                return .answer(try await tap(window: window, ref: ref, holdMs: holdMs,
                                             wait: wait, observe: observe))
            case .tapTarget(let window, let target, let holdMs, let wait, let observe):
                return .answer(try await tap(window: window, target: target, holdMs: holdMs,
                                             wait: wait, observe: observe))
            case .swipe(let window, let x1, let y1, let x2, let y2, let ms, let until, let wait, let observe):
                return .answer(try await swipe(window: window, x1: x1, y1: y1, x2: x2, y2: y2, ms: ms,
                                               until: until, wait: wait, observe: observe))
            case .swipeDirection(let window, let direction, let ref, let ms, let mode, let until, let wait,
                                 let observe):
                if mode == .page, let ref {
                    return .answer(try await swipePage(window: window, direction: direction, ref: ref,
                                                       until: until, wait: wait, observe: observe))
                }
                return .answer(try await swipe(window: window, direction: direction, ref: ref, ms: ms,
                                               until: until, wait: wait, observe: observe))
            case .swipeShow(let window, let toRef, let wait, let observe):
                return .answer(try await swipeShow(window: window, toRef: toRef, wait: wait, observe: observe))
            case .typeText(let window, let text, let clear, let submit, let ref, let target, let wait, let observe):
                return .answer(try await typeText(window: window, text: text, ref: ref, target: target, clear: clear,
                                                  submit: submit, wait: wait, observe: observe))
            case .pressKey(let window, let key, let wait, let observe):
                return .answer(try await pressKey(window: window, key: key, wait: wait, observe: observe))
            case .runSteps(let window, let steps, let observe):
                return .answer(try await runSteps(window: window, steps: steps, observe: observe))
            case .inputProbe(let window, let x, let y, let width, let height):
                return .answer(try await inputProbe(window: window, x: x, y: y,
                                                    width: width, height: height))
            case .closeWindow(let window, let force):
                return .answer(try closeWindow(window, force: force))
            case .askPerson(let window, let reason):
                return .answer(try await askPerson(window, reason: reason))
            case .sendLink(let url, let shape, let hidden, let window, let wait, let observe):
                if let window {
                    return .answer(try await navigateLink(url, window: window, wait: wait, observe: observe))
                }
                return .answer(try await sendLink(url, shape: shape, hidden: hidden, wait: wait, observe: observe))
            case .sendFile(let path):
                return .answer(try await sendFile(path))
            case .listNotifications(let query, let limit):
                return .answer(try listNotifications(query: query, limit: limit))
            case .readClipboard:
                return .answer(try await readClipboard())
            }
        } catch {
            return .failure(MCPToolError.mapping(error, phone: phoneName))
        }
    }

    // MARK: Helpers

    /// MCP-22: a call naming an open window holds its stream unpaused.
    func hold(_ call: MCPCall) {
        guard let id = call.window, let window = controller.windows.controller(for: UInt32(id))
        else { return }
        window.agentCalled()
    }

    /// MCP-20: the window's `frame` object now.
    func frameObject(for window: StreamWindowController) -> [String: Any] {
        window.frameClock.object(now: ProcessInfo.processInfo.systemUptime)
    }

    /// MCP-50/62: the window's pixel space, the one `ui_tree`'s `box` is in:
    /// the display's pixels for that window, not the stream's.
    func pixelSize(of window: StreamWindowController) -> (Int, Int) {
        let stream = (Int(window.videoView.videoSize.width.rounded()),
                      Int(window.videoView.videoSize.height.rounded()))
        return MCPWindowSize.pixels(treeSize: controller.uiTreeSize(stream: window.stream),
                                    mirrorScreen: (window as? PhoneWindowController)?.phoneScreen,
                                    stream: stream)
    }

    /// MCP-21: the window's closed state token.
    func stateToken(for window: StreamWindowController) -> String {
        MCPWindowState.token(window.mcpLifecycle)
    }

    /// The phone's name for a sentence's blank; never logged (MCP-14).
    var phoneName: String? {
        (try? IntentsBridge.resolve(nil, in: controller))?.name
    }

    func requireWindow(_ id: Int) throws -> StreamWindowController {
        let window = try openWindow(id)
        // MCP-139: there is nothing to act on or read under "Moved to …".
        if let moved = movedError(window) { throw moved }
        return window
    }

    /// The window as it stands, whatever it shows: `close_window` only.
    func openWindow(_ id: Int) throws -> StreamWindowController {
        guard let window = controller.windows.controller(for: UInt32(id)) else { throw noWindow(id) }
        return window
    }

    /// MCP-139: `in_use` for a window whose app went to another Mac.
    func movedError(_ window: StreamWindowController) -> MCPToolError? {
        window.movedTo.map {
            MCPToolError.inUse(app: label(of: window) ?? "This window's app", mac: $0, window: Int(window.stream))
        }
    }

    /// MCP-53: `no_window`, with the close record when the window is in
    /// `recentlyClosed`.
    /// A window whose app moved while a call was on it is still open: `in_use`.
    func noWindow(_ id: Int) -> MCPToolError {
        if let window = controller.windows.controller(for: UInt32(id)), let moved = movedError(window) { return moved }
        let closed = controller.windows.ledger.closeRecord(UInt32(id), asker: client,
                                                           now: ProcessInfo.processInfo.systemUptime)
        return MCPToolError.noWindow(id, closed: closed)
    }

    func requireInputWindow(_ id: Int) throws -> StreamWindowController {
        let window = try requireWindow(id)
        guard controller.link.isOnline else { throw IntentFailure.phoneNotConnected }
        return window
    }

    // MARK: Pure decisions (unit-tested)

    /// MCP-34: a query's answer holds at most this many apps unless `limit` says.
    nonisolated static let appsQueryLimit = 20

    /// MCP-33: an empty list is "not arrived yet", never an empty answer.
    /// MCP-34: [query] keeps the apps whose label or package contains it,
    /// ignoring case and accents: label-prefix matches, then the other label
    /// matches, then the package-only ones, each by label; at most [limit]
    /// (20 with a query, every app without). `total` counts every match.
    nonisolated static func appsAnswer(_ apps: [AppInfo], query: String? = nil,
                                       limit: Int? = nil) throws -> [String: Any] {
        guard !apps.isEmpty else { throw MCPToolError.appsNotReady }
        let sorted = apps.sorted { ($0.label.lowercased(), $0.pkg) < ($1.label.lowercased(), $1.pkg) }
        let folded = query.map(IntentPhoneResolver.fold) ?? ""
        var matches = sorted
        var cap = limit ?? sorted.count
        if !folded.isEmpty {
            let labels = sorted.map { IntentPhoneResolver.fold($0.label) }
            let packages = sorted.map { IntentPhoneResolver.fold($0.pkg) }
            let indices = sorted.indices
            let prefix = indices.filter { labels[$0].hasPrefix(folded) }
            let inLabel = indices.filter { !labels[$0].hasPrefix(folded) && labels[$0].contains(folded) }
            let inPackage = indices.filter { !labels[$0].contains(folded) && packages[$0].contains(folded) }
            matches = (prefix + inLabel + inPackage).map { sorted[$0] }
            cap = limit ?? appsQueryLimit
        }
        return ["apps": matches.prefix(cap).map { ["label": $0.label, "package": $0.pkg] },
                "total": matches.count]
    }

    /// MCP-33/MCP-40: the app `open_app` names, or its closed failure.
    nonisolated static func chooseApp(_ query: String, in apps: [AppInfo]) throws -> AppInfo {
        guard !apps.isEmpty else { throw MCPToolError.appsNotReady }
        switch IntentAppCatalog.app(named: query, in: apps) {
        case .app(let app): return app
        case .ambiguous(let matches): throw MCPToolError.ambiguous(query, matches: matches)
        case .none: throw MCPToolError.notFound(query)
        }
    }
}

/// MCP-20/21: the freshness fields an answer about a window's screen carries.
enum MCPFreshness {
    static func stamp(_ answer: [String: Any], state: String, frame: [String: Any]) -> [String: Any] {
        var answer = answer
        answer["state"] = state
        answer["frame"] = frame
        return answer
    }
}
