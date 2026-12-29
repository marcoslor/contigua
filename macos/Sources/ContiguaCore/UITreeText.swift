// Reading less of a window (docs/design/mcp.md "ui_tree", plan T9, #170): the
// text view of a tree (MCP-74) — a covered node saying what sits over it
// (MCP-73) — a hint read as a hint (MCP-104, and `find` reading it), and
// `find`, which keeps only the matching nodes, the off-screen ones included,
// each of those naming the scrollable to swipe (MCP-75, MCP-106).
//
// Pure: a parsed tree in, text or a filtered answer out. The text and the
// query are on-screen content and a client's words: they go to the client,
// never to a log line. A row has one parser, `UITree.Node.parse` (a wire row
// and an encoded one alike), so this view and `find` cannot drift apart.

import Foundation

/// What `find` kept of one read (MCP-75).
public struct UITreeFind: Equatable {
    /// The matching rows' `i`, in reading order.
    public var rows: [Int]
    public var matched: Int { rows.count }
    /// Every row the read held, the matches and the rest.
    public var total: Int
    /// For each off-screen match's `i`, the ref of the scrollable that holds
    /// it (MCP-106): swiping that ref reaches it.
    public var within: [Int: String]
}

public enum UITreeText {
    // MARK: The text view (MCP-74)

    /// One line per labelled or actionable node, in reading order.
    /// [within] adds `, in <ref>` to an off-screen match's bracket.
    public static func text(_ nodes: [UITree.Node], within: [Int: String] = [:]) -> String {
        lines(nodes.map { ($0, within[$0.index]) })
    }

    /// The text view of an encoded `ui_tree` answer (an observed read, MCP-82):
    /// the same rows again, parsed by the one parser, with each row's `in` as
    /// the `find` that answered it named it.
    public static func text(answer: [String: Any]) -> String {
        var within: [Int: String] = [:]
        let rows = answer["nodes"] as? [[String: Any]] ?? []
        let nodes = rows.compactMap { row -> UITree.Node? in
            guard let node = UITree.Node.parse(row) else { return nil }
            if let holder = row["in"] as? String { within[node.index] = holder }
            return node
        }
        return text(nodes, within: within)
    }

    /// The lines of [rows], each with the `find`'s scrollable. An unlabelled
    /// clickable wrapper adopts the labels under it that no other line acts on
    /// (MCP-74): a cross-platform toolkit's icon button is one `View` a client
    /// can press, wrapping the text it shows, and two disconnected lines read
    /// as two controls.
    private static func lines(_ rows: [(UITree.Node, String?)]) -> String {
        let absorbed = wrappers(rows)
        var out: [String] = []
        for (at, entry) in rows.enumerated() {
            if absorbed.swallowed.contains(at) { continue }
            let (row, within) = entry
            guard let line = line(row, within: within, label: absorbed.joined[at] ?? label(row)) else {
                continue
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// The most labels a wrapper that also holds a control takes (MCP-74): a
    /// card's own words, never a page's.
    static let maxCardLabels = 6

    /// Which unlabelled clickable wrappers take the labels under them, and
    /// whose lines then go (MCP-74).
    private struct Absorbed {
        var joined: [Int: String] = [:]
        var swallowed: Set<Int> = []
    }

    private static func wrappers(_ rows: [(UITree.Node, String?)]) -> Absorbed {
        var out = Absorbed()
        guard rows.count > 1 else { return out }
        /// The positions under [at], pre-order: the run after it until a row
        /// whose parent is not one of them. A row's `p` names a node's `i`, not
        /// its position — the rows left out off screen make the two differ on
        /// every real screen — so both sides of the comparison are `i`. `next`
        /// advances every pass, so a malformed parent loop ends at the row count.
        func descendants(of at: Int) -> [Int] {
            var under: Set<Int> = [rows[at].0.index]
            var found: [Int] = []
            var next = at + 1
            while next < rows.count {
                guard let parent = rows[next].0.parent, under.contains(parent) else { break }
                under.insert(rows[next].0.index)
                found.append(next)
                next += 1
            }
            return found
        }
        for (at, entry) in rows.enumerated() {
            let row = entry.0
            // Only a clickable wrapper with no label of its own, and not a
            // field, a list or a check: those act on themselves.
            guard row.click, !row.edit, !row.scroll, row.check == nil, label(row) == nil else { continue }
            let under = descendants(of: at)
            // A descendant that acts or is off screen keeps its own line, and
            // so does everything under it: a card's inner button keeps its
            // words, and a swipe may reach the row that is off screen.
            var kept: Set<Int> = []
            var taken: [Int] = []
            for other in under {
                let node = rows[other].0
                if acts(node) || node.off || node.parent.map(kept.contains) == true {
                    kept.insert(node.index)
                } else if label(node) != nil {
                    taken.append(other)
                }
            }
            guard !taken.isEmpty else { continue }
            // A wrapper around a control is a card, or it is a whole page
            // someone made clickable: a list, a heading or many labels in it
            // say page, whose lines stay apart.
            if under.contains(where: { acts(rows[$0].0) }) {
                let page = under.contains { rows[$0].0.scroll || rows[$0].0.heading }
                guard !page, taken.count <= maxCardLabels else { continue }
            }
            out.joined[at] = taken.compactMap { label(rows[$0].0) }.joined(separator: " ")
            out.swallowed.formUnion(taken)
        }
        return out
    }

    private static func acts(_ node: UITree.Node) -> Bool {
        node.click || node.edit || node.scroll || node.check != nil
    }

    /// `# ` for a heading, the label (a shown hint as `<hint> (hint)`, never a
    /// password's text), then `[<ref> <role> <states>]` for a node a client can
    /// act on; nil for a node with neither.
    private static func line(_ node: UITree.Node, within: String?, label: String? = nil) -> String? {
        var parts: [String] = []
        if let label = label ?? self.label(node) {
            parts.append(node.heading ? "# " + label : label)
        }
        if let bracket = bracket(node, within: within, labelled: !parts.isEmpty) { parts.append(bracket) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The words a line leads with. A formatted value can carry a different
    /// accessible description — a price's ImageSpan placeholders as `text`,
    /// "36 reais com 69 centavos" as `desc` — so both are said, and neither
    /// the visible text nor what the page reads out is lost (MCP-74). A
    /// password field's text never is.
    static func label(_ node: UITree.Node) -> String? {
        if node.hint, let hint = node.hintText, !hint.isEmpty { return hint + " (hint)" }
        if !node.password, let text = node.text, !text.isEmpty {
            if let desc = node.desc, !desc.isEmpty, desc != text { return text + " — " + desc }
            return text
        }
        if let desc = node.desc, !desc.isEmpty { return desc }
        return nil
    }

    /// A node takes a tap, text, a swipe or a check; an off-screen match is
    /// bracketed too, so the reader sees it is off and where; so is a clipped
    /// one (MCP-116), so a sliver is never read as the whole control. One that
    /// acts and has no words to go by names its view id, `#send`.
    private static func bracket(_ node: UITree.Node, within: String?, labelled: Bool) -> String? {
        guard acts(node) || node.off || node.clipped else { return nil }
        var words: [String] = node.ref.isEmpty ? [] : [node.ref]
        words.append(node.role)
        if !labelled, acts(node), let id = node.id, !id.isEmpty { words.append("#" + id) }
        // The row's own keys, in the row's order (WIN-79), true ones only,
        // except a check: what is off says so too, or it reads as no check.
        // MCP-75: an off-screen row names which way it is, right after `off`.
        // MCP-116: a clipped row says so, before the off that can never
        // accompany it.
        let states: [(Bool, String)] = [
            (node.edit, "edit"), (node.scroll, "scroll"),
            (node.check == true, "checked"), (node.check == false, "unchecked"),
            (node.selected, "sel"), (node.focused, "focus"), (node.disabled, "disabled"),
            (node.password, "pwd"), (node.clipped, "clipped"),
            (node.off, node.whereOff.map { "off \($0)" } ?? "off"),
        ]
        words += states.filter(\.0).map(\.1)
        var inside = words.joined(separator: " ")
        if let hidden = node.hidden, hidden.count == 2 {
            inside += ", \(hidden[0]) before, \(hidden[1]) after"
        }
        // MCP-73: a covered row says what sits over it, so a text read tells
        // a promo modal's button from one nothing covers.
        if let covered = node.covered, !covered.isEmpty { inside += ", covered by \(covered)" }
        if let within { inside += ", in \(within)" }
        return "[" + inside + "]"
    }

    // MARK: find (MCP-75, MCP-106)

    /// MCP-116: [root] (`e<k>`) and the rows under it, in document order, or nil
    /// when the read names no such row. A row is kept when its `p` names a kept
    /// `i`: the rows left out off screen make a row's `i` and its position
    /// differ, so a position never decides.
    public static func scope(_ root: String, in nodes: [UITree.Node]) -> [UITree.Node]? {
        guard let head = nodes.first(where: { $0.ref == root }) else { return nil }
        var kept: Set<Int> = [head.index]
        var out: [UITree.Node] = []
        for node in nodes {
            if node.index == head.index || node.parent.map(kept.contains) == true {
                out.append(node)
                kept.insert(node.index)
            }
        }
        return out
    }

    /// The `ui_tree` answer [answer] (the encoded tree) keeping only the rows
    /// whose `i` is in [rows], in the answer's order (MCP-116). Everything else
    /// the read said — `snapshot`, `size`, `omitted` — stays as it was.
    public static func scopedAnswer(_ answer: [String: Any], rows: [Int]) -> [String: Any] {
        var out = answer
        let keep = Set(rows)
        out["nodes"] = (answer["nodes"] as? [[String: Any]] ?? []).filter { row in
            guard let index = row["i"] as? Int else { return false }
            return keep.contains(index)
        }
        return out
    }

    /// The rows whose text, description, hint or view id contains [needle],
    /// ignoring case and accents, as `wait`'s text does (MCP-97). An empty
    /// field keeps its words in `hintText` (MCP-104), so `find` reads it or a
    /// search bar can never be found. [lookup] is the whole read when [nodes]
    /// is one subtree (`root`, MCP-116): `in` names the scrollable that holds
    /// an off-screen match even when that scrollable sits above the subtree.
    public static func find(_ needle: String, in nodes: [UITree.Node],
                            lookup: [UITree.Node]? = nil) -> UITreeFind {
        func has(_ value: String?) -> Bool {
            value?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var byIndex: [Int: UITree.Node] = [:]
        for node in lookup ?? nodes where byIndex[node.index] == nil { byIndex[node.index] = node }
        var rows: [Int] = []
        var within: [Int: String] = [:]
        for node in nodes where has(node.text) || has(node.desc) || has(node.hintText) || has(node.id) {
            rows.append(node.index)
            if node.off, let holder = scrollable(holding: node, in: byIndex, limit: nodes.count) {
                within[node.index] = holder
            }
        }
        return UITreeFind(rows: rows, total: nodes.count, within: within)
    }

    /// The ref of the nearest on-screen scrollable above [node] by `p`: the
    /// one a client can swipe. Bounded by the row count, so a malformed
    /// parent loop ends.
    private static func scrollable(holding node: UITree.Node, in byIndex: [Int: UITree.Node],
                                   limit: Int) -> String? {
        var parent = node.parent
        var steps = 0
        while let at = parent, let row = byIndex[at], steps < limit {
            if row.scroll, !row.off, !row.ref.isEmpty { return row.ref }
            parent = row.parent
            steps += 1
        }
        return nil
    }

    // MARK: Answers

    /// An encoded answer's rows (a node's `k` is only in its `ref`).
    public static func nodes(_ answer: [String: Any]) -> [UITree.Node] {
        (answer["nodes"] as? [[String: Any]] ?? []).compactMap(UITree.Node.parse)
    }

    /// MCP-132: whether [answer]'s on-screen rows read exactly as [before]'s.
    /// A row's `i` and `p` count rows, off-screen ones included, so they are
    /// left out: a `find` before an action numbers them otherwise.
    public static func sameScreen(_ before: UITree, _ answer: [String: Any]) -> Bool {
        func shown(_ read: [String: Any]) -> [NSDictionary] {
            (read["nodes"] as? [[String: Any]] ?? []).filter { $0["off"] as? Bool != true }.map { row in
                var row = row
                row["i"] = nil
                row["p"] = nil
                return row as NSDictionary
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(before.encoded().utf8)),
              let old = object as? [String: Any] else { return false }
        return shown(old) == shown(answer)
    }

    /// What an observed read says of itself beside its text view (MCP-82): a
    /// tree the phone cut, or a screen still loading, must not read as whole.
    /// `snapshot` names the read, for `changes`' `since` (MCP-136).
    public static let noteKeys = ["note", "truncated", "loading", "snapshot"]

    /// [answer]'s [noteKeys], the flags only when true.
    public static func notes(_ answer: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in ["note", "snapshot"] { if let value = answer[key] { out[key] = value } }
        for key in ["truncated", "loading"] where answer[key] as? Bool == true { out[key] = true }
        return out
    }

    /// The `ui_tree` answer [answer] (the encoded tree) keeping only [found]'s
    /// rows, each off-screen one with `in`, plus `matched` and `total`.
    public static func findAnswer(_ answer: [String: Any], _ found: UITreeFind) -> [String: Any] {
        var out = answer
        let keep = Set(found.rows)
        let nodes = (answer["nodes"] as? [[String: Any]] ?? []).compactMap { row -> [String: Any]? in
            guard let index = row["i"] as? Int, keep.contains(index) else { return nil }
            var row = row
            if let holder = found.within[index] { row["in"] = holder }
            return row
        }
        out["nodes"] = nodes
        out["matched"] = found.matched
        out["total"] = found.total
        return out
    }

    /// The `format: "text"` answer: the read's window and snapshot, the text,
    /// and what the tree said of itself when it says something (a note, the
    /// node cap, a loading screen). No rows.
    public static func textAnswer(_ answer: [String: Any], text: String) -> [String: Any] {
        var out: [String: Any] = ["format": "text", "text": text]
        for key in ["window", "settle", "matched", "total"] {
            if let value = answer[key] { out[key] = value }
        }
        return out.merging(notes(answer)) { mine, _ in mine }
    }
}
