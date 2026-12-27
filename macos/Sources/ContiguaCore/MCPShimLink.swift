// The stdio shim's link to the app (docs/specs/mcp.md "The shim's link",
// MCP-128): `contigua-mcp` outlives the app, links on the first `tools/call`
// and answers every call exactly once. A call is never sent twice: when the
// link ends, what was in flight is answered `connection_lost`, and the first
// call after it is too, because the windows the session knew are closed and a
// restarted app counts its window ids from 1 again.
//
// Pure: `step(link, event) -> (link, actions)`. The driver (macos/Shim/mcp.swift)
// owns the socket, stdin and stdout.

import Foundation

/// Why the app ends or refuses a connection (MCP-129): the `reason` of the one
/// `notifications/contigua/closing` line it writes first.
public enum MCPClosingReason: String, CaseIterable, Sendable {
    /// The person chose "Disconnect agent".
    case disconnected
    /// The person turned Settings › Automation off.
    case automationOff = "automation_off"
    case quitting
    /// The connection would be one more than `MCPProtocol.maxClients`.
    case tooManyClients = "too_many_clients"

    public static let method = "notifications/contigua/closing"

    /// The line the app writes.
    public var line: Data {
        MCPJSON.data(["jsonrpc": "2.0", "method": Self.method, "params": ["reason": rawValue]] as [String: Any])
            + Data("\n".utf8)
    }
}

public struct MCPShimLink: Equatable {
    public enum State: Equatable, CaseIterable {
        /// No link; the next call makes one.
        case idle
        /// `connect` is out; calls are held.
        case linking
        case linked
        /// The person disconnected this session's agent: no link until the
        /// client starts the shim again.
        case barred
        /// stdin closed with calls in flight: finish them, then exit.
        case draining
        case done
    }

    /// A `tools/call` line. `seq` counts the lines read from the client.
    public struct Call: Equatable {
        public let id: MCPID
        public let line: Data
        public let seq: Int

        public init(id: MCPID, line: Data, seq: Int) {
            self.id = id
            self.line = line
            self.seq = seq
        }
    }

    /// Whether a failed call reached the app: `no`, or `unknown` when the link
    /// ended with it in flight.
    public enum Sent: Equatable {
        case no, unknown
    }

    public enum Event: Equatable {
        case call(Call)
        /// `tools/list`: the app's while linked, the shim's own otherwise.
        case list(id: MCPID, line: Data)
        /// `notifications/cancelled` naming `id`.
        case cancel(id: MCPID, line: Data)
        case connected
        /// `automation_off` or `app_not_running`.
        case connectFailed(MCPErrorCode)
        /// A line from the app; `id` is nil when it answers no request.
        case reply(id: MCPID?, line: Data)
        case closing(MCPClosingReason)
        case eof
        case stdinEOF
        /// The driver wrote the answers before `fence`; `upTo` is the newest
        /// line it had read from the client by then.
        case fenced(upTo: Int)
    }

    public enum Action: Equatable {
        case connect
        /// Send a client's line to the app.
        case relay(Data)
        /// Write the app's line to the client.
        case write(Data)
        /// Answer `tools/list` with the shim's own list.
        case answerList(MCPID)
        case fail(MCPID, MCPErrorCode, Sent)
        /// Report `fenced(upTo:)` now, after the writes before it.
        case fence
        case closeLink
        /// Leave: 1 with this sentence on stderr, 0 when nil (MCP-11).
        case exit(String?)
    }

    private struct Pending: Equatable {
        let id: MCPID
        /// A `tools/list`, which the shim can answer itself.
        let isList: Bool
    }

    public private(set) var state: State = .idle
    /// A link ended since the client was last told (its windows are gone).
    public private(set) var lost = false
    private var held: [Call] = []
    private var inFlight: [Pending] = []
    /// Calls read up to here were written before the client heard of the loss.
    private var fence = 0
    private var stdinClosed = false
    /// The last link error a call failed with, as its sentence: the exit's (MCP-11).
    private var failure: String?

    public init() {}

    public static func step(_ link: MCPShimLink, _ event: Event) -> (MCPShimLink, [Action]) {
        var next = link
        let actions = next.handle(event)
        return (next, actions)
    }

    private mutating func handle(_ event: Event) -> [Action] {
        switch state {
        case .idle: return idle(event)
        case .linking: return linking(event)
        case .linked: return linked(event)
        case .barred: return barred(event)
        case .draining: return draining(event)
        case .done: return []
        }
    }

    private mutating func idle(_ event: Event) -> [Action] {
        switch event {
        case .call(let call):
            held.append(call)
            state = .linking
            return [.connect]
        case .list(let id, _): return [.answerList(id)]
        case .stdinEOF: return leave()
        case .fenced(let upTo): return fenced(upTo)
        case .cancel, .connected, .connectFailed, .reply, .closing, .eof: return []
        }
    }

    private mutating func linking(_ event: Event) -> [Action] {
        switch event {
        case .call(let call):
            held.append(call)
            return []
        case .list(let id, _): return [.answerList(id)]
        case .cancel(let id, _):
            held.removeAll { $0.id == id }
            return []
        case .connected:
            state = .linked
            let calls = held
            held = []
            var actions = lost ? tellLost(calls) : calls.map { relay($0) }
            if stdinClosed { actions += drain() }
            return actions
        case .connectFailed(let code):
            state = .idle
            let actions = held.map { fail($0.id, code, .no) }
            held = []
            return stdinClosed ? actions + leave() : actions
        case .stdinEOF:
            stdinClosed = true
            return []
        case .fenced(let upTo): return fenced(upTo)
        case .reply, .closing, .eof: return []
        }
    }

    private mutating func linked(_ event: Event) -> [Action] {
        switch event {
        case .call(let call):
            // Written before the client heard the link was lost: its window
            // ids may name other windows now.
            if lost { return tellLost([call]) }
            guard call.seq > fence else { return [fail(call.id, .connectionLost, .no)] }
            return [relay(call)]
        case .list(let id, let line):
            inFlight.append(Pending(id: id, isList: true))
            return [.relay(line)]
        case .cancel(let id, let line):
            answered(id)
            return [.relay(line)]
        case .reply(let id, let line):
            if let id { answered(id) }
            return [.write(line)]
        case .closing(let reason): return ended(reason)
        case .eof: return ended(nil)
        case .stdinEOF: return drain()
        case .fenced(let upTo): return fenced(upTo)
        case .connected, .connectFailed: return []
        }
    }

    private mutating func barred(_ event: Event) -> [Action] {
        switch event {
        case .call(let call): return [fail(call.id, .disconnected, .no)]
        case .list(let id, _): return [.answerList(id)]
        case .stdinEOF: return leave()
        case .cancel, .connected, .connectFailed, .reply, .closing, .eof, .fenced: return []
        }
    }

    private mutating func draining(_ event: Event) -> [Action] {
        switch event {
        case .reply(let id, let line):
            if let id { answered(id) }
            return [.write(line)] + (inFlight.isEmpty ? leave() : [])
        case .closing(let reason): return ended(reason) + leave()
        case .eof: return ended(nil) + leave()
        case .call, .list, .cancel, .connected, .connectFailed, .stdinEOF, .fenced: return []
        }
    }

    /// The app ended the link: answer what was in flight, never send it again.
    private mutating func ended(_ reason: MCPClosingReason?) -> [Action] {
        let code: MCPErrorCode
        var sent = Sent.unknown
        switch reason {
        case .disconnected:
            code = .disconnected
            state = .barred
        case .tooManyClients:
            // Refused before a line of it was read.
            code = .tooManyClients
            sent = .no
            state = .idle
        case .automationOff, .quitting, nil:
            code = .connectionLost
            lost = true
            state = .idle
        }
        let pending = inFlight
        inFlight = []
        return [.closeLink] + pending.map { $0.isList ? .answerList($0.id) : fail($0.id, code, sent) }
    }

    /// The session's windows went with the last link: these calls say so and
    /// are not sent, and neither is any the client wrote before it reads that.
    /// With no call to say it (a cancel took them), the next one does.
    private mutating func tellLost(_ calls: [Call]) -> [Action] {
        guard !calls.isEmpty else { return [] }
        lost = false
        return calls.map { fail($0.id, .connectionLost, .no) } + [.fence]
    }

    private mutating func drain() -> [Action] {
        guard !inFlight.isEmpty else { return leave() }
        state = .draining
        return []
    }

    private mutating func leave() -> [Action] {
        state = .done
        return [.exit(failure)]
    }

    private mutating func fenced(_ upTo: Int) -> [Action] {
        fence = max(fence, upTo)
        return []
    }

    private mutating func relay(_ call: Call) -> Action {
        inFlight.append(Pending(id: call.id, isList: false))
        return .relay(call.line)
    }

    private mutating func fail(_ id: MCPID, _ code: MCPErrorCode, _ sent: Sent) -> Action {
        failure = MCPToolError.linkSentence(code, sent)
        return .fail(id, code, sent)
    }

    private mutating func answered(_ id: MCPID) {
        guard let at = inFlight.firstIndex(where: { $0.id == id }) else { return }
        inFlight.remove(at: at)
    }
}

extension MCPToolError {
    /// The shim's own failures (MCP-128): the call never reached a tool.
    public static func link(_ code: MCPErrorCode, _ sent: MCPShimLink.Sent) -> MCPToolError {
        let fields: [String: Any]
        switch sent {
        case .no: fields = ["sent": false]
        case .unknown: fields = ["sent": "unknown"]
        }
        return MCPToolError(code, linkSentence(code, sent), fields)
    }

    public static func linkSentence(_ code: MCPErrorCode, _ sent: MCPShimLink.Sent) -> String {
        switch (code, sent) {
        case (.automationOff, _):
            return "Turn on Settings › Automation in Contigua on this Mac, then try again."
        case (.tooManyClients, _):
            return "Contigua already has \(MCPProtocol.maxClients) agents connected. Disconnect one, then try again."
        case (.disconnected, _):
            return "The person disconnected agents in Contigua. Ask them before trying again: this session stays disconnected until its MCP server is restarted."
        case (.connectionLost, .unknown):
            return "The connection to Contigua ended while this call ran, so it may or may not have happened. The windows this session opened were closed. Call list_windows and read the screen before repeating it."
        case (.connectionLost, .no):
            return "The connection to Contigua had ended, so this call was not sent. The windows this session opened were closed and old window ids are not valid. Call list_windows, then open what you need."
        default:
            return "Contigua isn't answering on this Mac. Open Contigua, then try again."
        }
    }
}

/// Whether the client's tool list is still the app's (MCP-128): the shim's own
/// answers `tools/list` while unlinked, and the app may list others (another
/// version, `--mcp-dev-tools`).
public struct MCPShimTools {
    private var shown: String?

    public init() {}

    /// A `tools/list` answer went to the client.
    public mutating func answered(_ line: Data) {
        if let tools = Self.tools(line) { shown = tools }
    }

    /// The linked app's own list: true when the client was shown another.
    public func isStale(_ line: Data) -> Bool {
        guard let shown, let tools = Self.tools(line) else { return false }
        return shown != tools
    }

    public static let changedLine = Data(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8) + Data("\n".utf8)

    private static func tools(_ line: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let result = object["result"] as? [String: Any], let tools = result["tools"] as? [Any],
              let data = try? JSONSerialization.data(withJSONObject: tools, options: .sortedKeys) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
