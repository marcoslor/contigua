// ui_tree (docs/design/mcp.md, MCP-70, WIN-79).

import ContiguaCore
import Foundation

extension MCPToolHost {
    /// WIN-79/ISS-160: the display's accessibility tree, trimmed by the phone
    /// for a reader. The text in it is on-screen content and lives in the result
    /// only; the app's log line for the call carries name, duration, code and
    /// window (MCP-14). The phone's failure codes map per MCP-70. `find` keeps
    /// the matches, reading the off-screen nodes too (MCP-75, MCP-106);
    /// `format: text` answers the text view (MCP-74); `root` keeps one subtree
    /// (MCP-116).
    func uiTree(_ id: Int, wait: MCPWait, format: MCPTreeFormat = .tree,
                find: String? = nil, root: String? = nil) async throws -> [String: Any] {
        var settled: MCPActMachine.Settle?
        if wait == .settle {
            _ = try requireWindow(id)
            settled = await settleOnly(id)
        }
        var answer = try await uiTree(id, format: format, find: find, root: root)
        if let settled { answer["settle"] = MCPActEnvelope.settle(settled) }
        return answer
    }

    /// One read shaped as [format] asks, filtered by [root] and [find].
    func uiTree(_ id: Int, until: ContinuousClock.Instant? = nil, format: MCPTreeFormat,
                find: String? = nil, root: String? = nil) async throws -> [String: Any] {
        let (tree, answer) = try await readTree(id, until: until, offscreen: find != nil)
        // MCP-116: `root` scopes every shape to that node and its descendants.
        // A ref the fresh read does not name is stale, never an empty answer.
        let scoped: [UITree.Node]?
        if let root {
            guard let kept = UITreeText.scope(root, in: tree.nodes) else {
                throw MCPToolError.rootMissing(ref: root, window: id, snapshot: tree.snapshot)
            }
            scoped = kept
        } else {
            scoped = nil
        }
        let nodes = scoped ?? tree.nodes
        let scopedAnswer = UITreeText.scopedAnswer(answer, rows: nodes.map(\.index))
        guard let find else {
            // MCP-86: only the rows this client was shown become its `expect`s.
            controller.uiTreeAnswered(tree, client: client,
                                      only: scoped.map { Set($0.compactMap(\.k)) })
            switch format {
            case .tree: return scopedAnswer
            case .text: return UITreeText.textAnswer(scopedAnswer, text: UITreeText.text(nodes))
            }
        }
        // MCP-116: a scoped find searches the subtree, and `total` counts it;
        // `in` still names the scrollable that holds a match (it may sit above
        // the subtree).
        let found = UITreeText.find(find, in: nodes, lookup: scoped == nil ? nil : tree.nodes)
        let kept = Set(found.rows)
        let shown = nodes.filter { kept.contains($0.index) }
        controller.uiTreeAnswered(tree, client: client, only: Set(shown.compactMap(\.k)))
        let filtered = UITreeText.findAnswer(scopedAnswer, found)
        switch format {
        case .tree: return filtered
        case .text:
            return UITreeText.textAnswer(filtered, text: UITreeText.text(shown, within: found.within))
        }
    }

    /// MCP-64, MCP-81: settle the window with no input (the machine's Sent
    /// entry), for `screenshot` and `ui_tree` with `wait: "settle"`. A window
    /// that closes meanwhile answers through the read that follows.
    func settleOnly(_ id: Int) async -> MCPActMachine.Settle {
        let env = MCPHostActEnvironment(host: self, id: id, ref: nil,
                                        did: { MCPActDid.key("none") }, input: { _ in })
        let outcome = await MCPActRunner.run(MCPActMachine(screenshotWaiting: ()), window: UInt32(id),
                                             queue: nil, deadline: Self.actDeadline(), env: env)
        switch outcome {
        case .answer(let answer): return answer.settle
        case .fail, .refused: return MCPActMachine.Settle(state: "unavailable")
        }
    }

    func uiTree(_ id: Int, until: ContinuousClock.Instant? = nil) async throws -> [String: Any] {
        let (tree, answer) = try await readTree(id, until: until, offscreen: false)
        controller.uiTreeAnswered(tree, client: client)  // MCP-86: this client's expects
        return answer
    }

    /// MCP-133: the ref of the one on-screen element `target` names, or the
    /// refusal. Only the labels it is answered become its `expect` (MCP-86):
    /// that element's, or each listed match's, whose ref it may press next.
    func resolve(_ target: MCPTarget, window id: Int, until: ContinuousClock.Instant) async throws -> String {
        let (tree, _) = try await readTree(id, until: until, offscreen: false)
        let found = UITreeTarget.resolve(target, in: tree.nodes)
        controller.uiTreeAnswered(tree, client: client, only: Set(found.answered.compactMap(\.k)))
        if let refusal = UITreeTarget.refusal(found, target: target, window: id) { throw refusal }
        guard case .one(let node) = found else { throw MCPToolError.failed("No element to press.", window: id) }
        return node.ref
    }

    /// One `ui.tree` read and its encoded answer; a failed read throws.
    private func readTree(_ id: Int, until: ContinuousClock.Instant?,
                          offscreen: Bool) async throws -> (UITree, [String: Any]) {
        _ = try requireWindow(id)
        // MCP-126: no read of a window the person has, even from a call that
        // began before the hand-over (a `wait`, an observe).
        if controller.windows.personHas(UInt32(id)) { throw MCPToolError.personHasIt(window: id) }
        let sent = MCPSentFlag()
        let tree: UITree
        do {
            tree = try await controller.uiTree(stream: UInt32(id), until: until, offscreen: offscreen,
                                               sent: { sent.value = true })
        } catch UITreeError.timedOut {
            // MCP-123: still in the phone's read queue (MCP-9), or sent and unanswered.
            throw MCPToolError.timeout(phoneName, stage: sent.value ? .read : .queued)
        }
        guard tree.ok else {
            throw MCPToolError.uiTreeFailed(code: tree.code, message: tree.message,
                                            window: id, phone: phoneName)
        }
        let object = try JSONSerialization.jsonObject(with: Data(tree.encoded().utf8))
        guard let answer = object as? [String: Any] else {
            throw MCPToolError.failed("The phone could not read that display's accessibility tree. Use screenshot instead.",
                                      window: id)
        }
        return (tree, answer)
    }
}

/// MCP-123: whether a phone request has left its queue for the phone, so its
/// `timeout` can say `queued` or its own stage.
@MainActor
final class MCPSentFlag {
    var value = false
}
