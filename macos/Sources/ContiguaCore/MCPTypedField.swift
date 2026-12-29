// `type_text`'s readback (MCP-134). Pure. The words are on-screen content and
// a client's: never logged (MCP-14).

import Foundation

/// `type_text`'s readback (MCP-134): whether the focused field reads what was
/// typed. A fact, never a failure: a phone mask or autocomplete changes text
/// for good reasons.
public enum MCPTypedField: String, Equatable, CaseIterable {
    case matches, differs

    /// The phone caps a label at this many UTF-16 units (WIN-79).
    static let labelCap = 200

    /// nil when the field cannot be read back: none has focus, a password, a
    /// shown hint, no text at all, or text long enough to be cut.
    public static func read(typed: String, clear: Bool, in nodes: [UITree.Node]) -> MCPTypedField? {
        guard let field = nodes.first(where: { $0.focused && $0.edit && !$0.off }),
              !field.password, !field.hint, let text = field.text,
              text.utf16.count < labelCap, typed.utf16.count < labelCap else { return nil }
        let wanted = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        let now = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (clear ? now == wanted : now.contains(wanted)) ? .matches : .differs
    }
}
