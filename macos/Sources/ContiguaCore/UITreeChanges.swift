// `observe: "changes"` (docs/design/mcp.md "Only what changed", MCP-136): the
// lines of a window's text view (MCP-74) that differ from the last screen the
// same connection was given. Pure. The lines are on-screen content: they go to
// the client, never to a log line.

import Foundation

/// The last whole screen a connection was answered for a window.
public struct UITreeShown: Equatable {
    public let text: String
    public let snapshot: Int?

    public init(text: String, snapshot: Int?) {
        self.text = text
        self.snapshot = snapshot
    }
}

public enum UITreeChanges {
    /// `+ ` a line that is new, `- ` one that is gone, `~ ` an element (the
    /// same ref) whose line reads otherwise, as it reads now; in reading order.
    /// Empty when nothing differs. nil when the whole new text is no longer
    /// than that: the client is then better served by the screen itself.
    public static func text(from old: String, to new: String) -> String? {
        let before = old.components(separatedBy: "\n")
        let after = new.components(separatedBy: "\n")
        var gone: Set<Int> = []
        var came: Set<Int> = []
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): came.insert(offset)
            }
        }
        // An element that is still there is one changed line, not two.
        var refsBefore: [String: Int] = [:]
        for at in gone { if let ref = ref(before[at]) { refsBefore[ref] = at } }
        var changed: Set<Int> = []
        // Lines of either text the answer says nothing more about.
        var paired: Set<Int> = []
        var moved: Set<Int> = []
        for at in came {
            guard let ref = ref(after[at]), let was = refsBefore.removeValue(forKey: ref) else { continue }
            paired.insert(was)
            // The same line in another place is not a change worth a line.
            if before[was] == after[at] { moved.insert(at) } else { changed.insert(at) }
        }

        var out: [String] = []
        var i = 0
        var j = 0
        // Walk both texts together: the lines in neither set pair up in order.
        while i < before.count || j < after.count {
            if i < before.count, gone.contains(i) {
                if !paired.contains(i) { out.append("- " + before[i]) }
                i += 1
            } else if j < after.count, came.contains(j) {
                if !moved.contains(j) { out.append((changed.contains(j) ? "~ " : "+ ") + after[j]) }
                j += 1
            } else {
                i += 1
                j += 1
            }
        }
        let text = out.joined(separator: "\n")
        return text.utf8.count < new.utf8.count ? text : nil
    }

    /// The ref in a line's closing bracket, `… [e12 Button …]`.
    private static func ref(_ line: String) -> String? {
        guard line.hasSuffix("]"), let open = line.lastIndex(of: "[") else { return nil }
        let word = line[line.index(after: open)...].prefix { $0 != " " && $0 != "]" }
        guard word.count >= 2, word.first == "e",
              word.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(word)
    }
}
