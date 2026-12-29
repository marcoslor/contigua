// `target` on tap and type_text (MCP-133): one element named by what it reads
// or by its view id, found in a tree read for the call. It never guesses: no
// match and several matches both press nothing.
//
// Pure. The words are on-screen content and a client's: never logged (MCP-14).

import Foundation

public enum MCPTarget: Equatable {
    /// A node whose text, description or hint is this, ignoring case, accents
    /// and the space around it.
    case text(String)
    /// A node whose view id is exactly this.
    case id(String)

    /// What the client asked for, for a sentence.
    public var words: String {
        switch self {
        case .text(let words), .id(let words): return words
        }
    }
}

public enum UITreeTarget {
    public enum Resolution: Equatable {
        case one(UITree.Node)
        case none
        /// The first match of each control, in reading order.
        case several([UITree.Node])

        /// The nodes the answer names to the client.
        public var answered: [UITree.Node] {
            switch self {
            case .one(let node): return [node]
            case .none: return []
            case .several(let nodes): return Array(nodes.prefix(maxMatches))
            }
        }
    }

    /// The most matches an `ambiguous` failure lists.
    public static let maxMatches = 10

    /// Matches in one control count once, and the first of them is the one
    /// pressed: its own centre is inside the control, where a page-wide
    /// control's centre may be elsewhere. A plain label (a screen's title)
    /// yields to a control of the same name: pressing it does nothing.
    public static func resolve(_ target: MCPTarget, in nodes: [UITree.Node]) -> Resolution {
        var byIndex: [Int: UITree.Node] = [:]
        for node in nodes where byIndex[node.index] == nil { byIndex[node.index] = node }
        var seen: Set<Int> = []
        var controls: [UITree.Node] = []
        var labels: [UITree.Node] = []
        for node in nodes where !node.off && !node.ref.isEmpty && matches(target, node) {
            let control = control(of: node, in: byIndex, limit: nodes.count)
            if seen.insert(control ?? node.index).inserted {
                if control == nil { labels.append(node) } else { controls.append(node) }
            }
        }
        let found = controls.isEmpty ? labels : controls
        switch found.count {
        case 0: return .none
        case 1: return .one(found[0])
        default: return .several(found)
        }
    }

    private static func matches(_ target: MCPTarget, _ node: UITree.Node) -> Bool {
        switch target {
        case .id(let id): return node.id == id
        case .text(let words):
            let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
            return [node.password ? nil : node.text, node.desc, node.hintText].contains { value in
                value?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
        }
    }

    /// The `i` of the control a node stands for: itself when it acts, else its
    /// nearest clickable ancestor, else the outermost of the selected rows it
    /// is in (a bottom bar's chosen tab is selected and not clickable, and so
    /// is every row in it); nil for a plain label. Bounded by the row count,
    /// so a malformed parent loop ends.
    private static func control(of node: UITree.Node, in byIndex: [Int: UITree.Node], limit: Int) -> Int? {
        if node.click || node.edit || node.check != nil { return node.index }
        var chosen = node.selected ? node.index : nil
        var inChosen = node.selected
        var parent = node.parent
        var steps = 0
        while let at = parent, let row = byIndex[at], steps < limit {
            if row.click { return row.index }
            inChosen = inChosen && row.selected
            if inChosen { chosen = row.index }
            parent = row.parent
            steps += 1
        }
        return chosen
    }

    /// MCP-133's refusals; nothing was pressed.
    public static func refusal(_ resolution: Resolution, target: MCPTarget, window: Int) -> MCPToolError? {
        switch resolution {
        case .one: return nil
        case .none:
            return MCPToolError(.notFound,
                                "Nothing on window \(window) matches \"\(target.words)\", so nothing was pressed. Call ui_tree with find to look off screen, or screenshot with ocr: true if the screen has no labels.",
                                ["window": window])
        case .several(let nodes):
            let matches = resolution.answered.map { node -> [String: Any] in
                ["ref": node.ref, "label": UITreeText.label(node) ?? node.id ?? node.role]
            }
            return MCPToolError(.ambiguous,
                                "\(nodes.count) elements on window \(window) match \"\(target.words)\", so nothing was pressed. Pass one of these refs as ref.",
                                ["window": window, "matches": matches])
        }
    }
}
