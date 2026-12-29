// The automation server's gate (docs/design/mcp.md): one setting per profile,
// the socket's lifetime tied to it, the connected-client count the menu bar and
// Settings show, and the configuration snippet a person pastes into an MCP
// client. Off by default; while off no socket exists.

import ContiguaCore
import Foundation
import Observation

/// Why automation could not start, as the one plain sentence Settings shows
/// (SET-WIN-12). The system error's own text can carry a path, so it is mapped
/// to a closed reason and never shown or logged (R-PRIV-1).
enum AutomationFailure: String, CaseIterable {
    case noStorage
    case listener
    case socketPathTooLong

    var message: String {
        switch self {
        case .noStorage:
            return "Contigua couldn't find a place to keep automation's connection. Turn it off and on again."
        case .listener:
            return "Contigua couldn't start automation. Turn it off and on again."
        case .socketPathTooLong:
            return "Automation can't start for this profile: its connection address is too long. "
                + "Rename the profile, then turn automation on again."
        }
    }

    static func from(_ error: Error) -> AutomationFailure {
        guard let error = error as? MCPServerError else { return .listener }
        switch error {
        case .socket: return .listener
        case .pathTooLong: return .socketPathTooLong
        }
    }
}

/// Settings ▸ AI agents' Copy setup button (SET-WIN-12): "Copied" for two seconds,
/// then back to "Copy setup", and VoiceOver hears the result once.
enum AutomationCopy {
    static let copiedLabel = "Copied"
    static let idleLabel = "Copy setup"
    static let announcement = "Setup copied"
    static let resetDelay: Duration = .seconds(2)

    static func label(copied: Bool) -> String { copied ? copiedLabel : idleLabel }
}

@MainActor
@Observable
final class MCPAutomation {
    static let enabledKey = MCPProtocol.enabledKey
    static let notificationsKey = "automation.readNotifications"
    static let clipboardKey = "automation.readClipboard"

    /// "Allow AI agents to control your phone".
    private(set) var enabled = false
    /// "Let agents read notifications" and "Let agents read the phone's
    /// clipboard" (SET-WIN-15): off until the person turns each on.
    private(set) var readsNotifications = false
    private(set) var readsClipboard = false
    private(set) var clientCount = 0
    /// MCP-126: how many windows a hand-over waits on (the window manager
    /// sets it); the menu bar's waiting marker and the card's row follow it.
    var handOversWaiting = 0
    /// Set when the socket could not be created; Settings shows it.
    private(set) var lastError: String?

    @ObservationIgnored private var profile: Profile = .active
    @ObservationIgnored private var defaults: UserDefaults = .standard
    @ObservationIgnored private var server: MCPSocketServer?
    /// `--mcp-dev-tools`: `input_probe` is listed and accepted (MCP-99).
    @ObservationIgnored private var devTools = false
    /// The app side of a tool call; nil while shutting down.
    @ObservationIgnored var hostProvider: (@MainActor () -> MCPToolHost?)?
    @ObservationIgnored var onClientClosed: (@MainActor (MCPClientID) -> Void)?
    /// `notifications/cancelled` named a running call: it ends as a closed
    /// connection's calls do (MCP-84, MCP-123).
    @ObservationIgnored var onCallCancelled: (@MainActor (MCPCallID) -> Void)?
    /// The running calls, by connection and JSON-RPC id (MCP-123).
    @ObservationIgnored private var calls = MCPCallRegistry()

    /// `forced` is the e2e hook (`--mcp-enable`, test builds only): it turns
    /// the setting on in this profile without asking, then the normal path runs.
    func configure(profile: Profile, forced: Bool, devTools: Bool = false) {
        self.profile = profile
        self.devTools = devTools
        defaults = profile.defaults
        if forced { defaults.set(true, forKey: Self.enabledKey) }
        enabled = defaults.bool(forKey: Self.enabledKey)
        readsNotifications = defaults.bool(forKey: Self.notificationsKey)
        readsClipboard = defaults.bool(forKey: Self.clipboardKey)
    }

    /// Start listening if the setting is on. Called once at launch; the toggle
    /// calls `setEnabled`.
    func start() {
        guard enabled else {
            if let path = socketPath {
                MCPSocketServer.removeStaleSocket(at: path)
            }
            return
        }
        guard server == nil else { return }
        guard let path = socketPath else {
            lastError = AutomationFailure.noStorage.message
            Log.app.error("mcp server: failed reason=\(AutomationFailure.noStorage.rawValue, privacy: .public)")
            return
        }
        let server = MCPSocketServer(path: path) { [weak self] line, client in
            guard let self else { return nil }
            return await self.handle(line, client: client)
        }
        server.onClientCountChanged = { [weak self] count in
            self?.clientCount = count
        }
        server.onClientClosed = { [weak self] client in
            self?.onClientClosed?(client)
        }
        server.onCallCancelled = { [weak self] client, id in
            self?.cancel(client: client, id: id)
        }
        do {
            try server.start()
            self.server = server
            lastError = nil
        } catch {
            let failure = AutomationFailure.from(error)
            lastError = failure.message
            Log.app.error("mcp server: failed reason=\(failure.rawValue, privacy: .public)")
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        defaults.set(on, forKey: Self.enabledKey)
        if on {
            start()
        } else {
            stop(.automationOff)
        }
    }

    func setReadsNotifications(_ on: Bool) {
        readsNotifications = on
        defaults.set(on, forKey: Self.notificationsKey)
    }

    func setReadsClipboard(_ on: Bool) {
        readsClipboard = on
        defaults.set(on, forKey: Self.clipboardKey)
    }

    /// Every client hears `reason` before it is closed (MCP-129).
    func stop(_ reason: MCPClosingReason) {
        server?.stop(reason)
        server = nil
        clientCount = 0
        lastError = nil
    }

    /// The menu bar's "Disconnect agent": every client goes, the listener stays
    /// so a person can turn the setting off from Settings without a race. Each
    /// one's shim stays disconnected until its session restarts it (MCP-128).
    func disconnectAgents() {
        server?.disconnectClients()
    }

    /// The socket file of the active profile.
    var socketPath: String? {
        let manager = FileManager.default
        guard let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base.appendingPathComponent(profile.supportDirectoryName, isDirectory: true)
            .appendingPathComponent("mcp.sock").path
    }

    /// What a person pastes into an MCP client. The default profile is the
    /// documented command; another profile names itself explicitly.
    var configSnippet: String {
        let command = "/Applications/Contigua.app/Contents/Helpers/contigua-mcp"
        if profile.isDefault {
            return #"{"command": "\#(command)"}"#
        }
        return #"{"command": "\#(command)", "args": ["--profile", "\#(profile.name)"]}"#
    }

    // MARK: Dispatch

    /// `notifications/cancelled` named request `id` on `client` (MCP-123).
    func cancel(client: MCPClientID, id: MCPID) {
        guard let call = calls.cancel(client: client, id: id) else { return }
        onCallCancelled?(call)
    }

    /// One line, run as soon as it is read (MCP-123): its call's id lets a
    /// later `notifications/cancelled` find it.
    func handle(_ line: Data, client: MCPClientID) async -> Data? {
        let callID = calls.begin(client: client, id: MCPDispatcher.requestID(line))
        defer { calls.end(callID) }
        return await MCPDispatcher.handle(line: line, client: client, devTools: devTools, perform: { [weak self] call, client in
            guard let self else { return .failure(Self.shuttingDown) }
            return await self.perform(call, client: client, id: callID)
        }, log: { tool, seconds, code, window in
            // Name, duration, outcome code and window only: never arguments,
            // text, URLs, file names, the client's name or pixels (MCP-14).
            let line = MCPLogLine.format(tool: tool, duration: seconds, code: code, window: window)
            Log.app.notice("\(line, privacy: .public)")  // log-ok: tool name, duration, closed code and window id only (MCPLogLine)
        })
    }

    private static let shuttingDown = MCPToolError.failed("Contigua is shutting down.")

    @MainActor
    private func perform(_ call: MCPCall, client: MCPClientID, id: MCPCallID) async -> MCPToolResult {
        guard let host = hostProvider?() else {
            return .failure(Self.shuttingDown)
        }
        return await host.perform(call, client: client, id: id)
    }
}
