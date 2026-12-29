// list_notifications and read_clipboard (docs/design/mcp.md "What the person
// lets an agent read", MCP-137, MCP-138). Each is behind its own switch in
// Settings › AI agents, off until the person turns it on, and only reads. The
// words are the person's: they go to the client, never to a log line (MCP-14).

import ContiguaCore
import Foundation

/// One notification as `list_notifications` sees it.
struct AgentNotification: Equatable {
    var app: String?
    var pkg: String
    var title: String?
    var text: String?
    var when: Date?
    var kind: String?
    var quiet = false
}

extension MCPToolHost {
    nonisolated static let agentSettings = "Contigua's Settings › AI agents"

    func listNotifications(query: String?, limit: Int) throws -> [String: Any] {
        guard controller.mcp.readsNotifications else {
            throw MCPToolError.switchedOff("Let agents read notifications", in: Self.agentSettings)
        }
        let phone = try IntentsBridge.resolve(nil, in: controller)
        guard controller.link.isOnline else { throw IntentFailure.phoneNotConnected }
        // With sharing off the phone sends none: an empty list would be a lie.
        guard controller.notificationsEnabled(deviceId: phone.id) else {
            throw MCPToolError.switchedOff("Share notifications and Now Playing", in: "this phone's page in Contigua's Settings")
        }
        guard !controller.notifyAccessMissing(deviceId: phone.id) else {
            throw MCPToolError.switchedOff("Notification access for Contigua", in: "the phone's own settings")
        }
        return Self.notificationsAnswer(controller.notifyCenter.agentRows(phoneId: phone.id),
                                        query: query, limit: limit, now: Date())
    }

    /// MCP-137's answer, pure: [rows] newest first, the matches counted in
    /// `total` and at most [limit] of them listed.
    nonisolated static func notificationsAnswer(_ rows: [AgentNotification], query: String?, limit: Int,
                                                now: Date) -> [String: Any] {
        let wanted = query.map(IntentPhoneResolver.fold) ?? ""
        let matches = wanted.isEmpty ? rows : rows.filter { row in
            [row.app, row.pkg, row.title, row.text].contains { $0.map { IntentPhoneResolver.fold($0).contains(wanted) } == true }
        }
        let listed = matches.prefix(limit).map { row -> [String: Any] in
            var object: [String: Any] = [
                "app": row.app.map { $0 as Any } ?? NSNull(), "package": row.pkg,
                "title": row.title.map { $0 as Any } ?? NSNull(), "text": row.text.map { $0 as Any } ?? NSNull(),
                // The phone's clock can be ahead of this Mac's: never a negative age.
                "agoMs": row.when.map { max(0, Int(now.timeIntervalSince($0) * 1000)) as Any } ?? NSNull(),
            ]
            if let kind = row.kind { object["kind"] = kind }
            if row.quiet { object["quiet"] = true }
            return object
        }
        return ["notifications": Array(listed), "total": matches.count]
    }

    /// How long a read waits for a pull that is already out (MCP-8: 10 s in all).
    nonisolated static let clipboardTurn: Duration = .seconds(5)

    func readClipboard() async throws -> [String: Any] {
        guard controller.mcp.readsClipboard else {
            throw MCPToolError.switchedOff("Let agents read the phone's clipboard", in: Self.agentSettings)
        }
        _ = try IntentsBridge.resolve(nil, in: controller)
        guard controller.link.isOnline else { throw IntentFailure.phoneNotConnected }
        guard let outcome = await controller.readPhoneClipboard(until: started + Self.clipboardTurn) else {
            throw MCPToolError.timeout(phoneName, stage: .queued)
        }
        return try Self.clipboardAnswer(outcome, phone: phoneName)
    }

    /// MCP-138's answer, pure.
    nonisolated static func clipboardAnswer(_ outcome: ClipPullMachine.ReadOutcome, phone: String?) throws -> [String: Any] {
        switch outcome {
        case .text(let text):
            let scalars = text.unicodeScalars
            guard scalars.count > MCPTools.maxClipboard else { return ["kind": "text", "text": text] }
            return ["kind": "text", "text": String(String.UnicodeScalarView(scalars.prefix(MCPTools.maxClipboard))),
                    "truncated": true]
        case .refused(let kind) where kind == .sensitive || kind == .none || kind == .tooLarge:
            return ["kind": kind.rawValue]
        case .refused:
            throw MCPToolError(.notSupported, "\(phone ?? "The phone") can't read its clipboard right now.")
        case .timedOut: throw MCPToolError.timeout(phone, stage: .read)
        case .disconnected: throw MCPToolError.phoneOffline(phone)
        }
    }
}
