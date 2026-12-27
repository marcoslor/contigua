// The Deck's search field, for the window's own Find key and the e2e.
//
// The field is SwiftUI's `.searchable` field, which macOS puts in the window's
// toolbar (an NSSearchToolbarItem). The Deck's ⌘F focuses it and selects what
// is already typed, as ⌘F does in any Mac window; the e2e reads the same
// AppKit state back (`decksearch`) instead of trusting a debug shortcut.

import AppKit

@MainActor
enum DeckSearch {
    /// The Deck window's search field: the toolbar's, else the first one in
    /// the content (a future placement that is not the toolbar).
    static func field(in window: NSWindow) -> NSSearchField? {
        for item in window.toolbar?.items ?? [] {
            if let search = item as? NSSearchToolbarItem { return search.searchField }
            if let field = item.view as? NSSearchField { return field }
        }
        return find(in: window.contentView)
    }

    /// Whether a click there lands in the field.
    static func isField(at point: NSPoint, in window: NSWindow) -> Bool {
        guard let field = field(in: window), field.window === window else { return false }
        return field.convert(field.bounds, to: nil).contains(point)
    }

    /// The window's bar where nothing of its own stands: beside its buttons,
    /// its title and its field.
    static func isBar(at point: NSPoint, in window: NSWindow) -> Bool {
        guard point.y > window.contentLayoutRect.maxY, !isField(at: point, in: window) else { return false }
        var view = window.contentView?.superview?.hitTest(point)
        while let shown = view {
            if shown is NSControl || shown.className.contains("ToolbarItem") { return false }
            view = shown.superview
        }
        return true
    }

    /// One width at rest, in use and after: AppKit's own field grows when it is
    /// clicked and shrinks as the bar's buttons change with the page.
    static let width: CGFloat = 240
    private static let widthKey = "deck.search.width"

    static func holdWidth(in window: NSWindow) {
        for case let item as NSSearchToolbarItem in window.toolbar?.items ?? [] { holdWidth(of: item) }
    }

    /// The same for an item the bar is adding, so it is never drawn at another
    /// width first.
    static func holdWidth(of item: NSSearchToolbarItem) {
        item.preferredWidthForSearchField = width
        let field = item.searchField
        guard !field.constraints.contains(where: { $0.identifier == widthKey }) else { return }
        let hold = field.widthAnchor.constraint(equalToConstant: width)
        hold.identifier = widthKey
        hold.isActive = true
    }

    /// The field's help tag and AX help: ⌘F is deliberately not a menu item (a
    /// menu item would eat the key in every stream window), so the control's
    /// own help is where a person finds the shortcut (CONV-MAC-06, DECK-9).
    static let findHelp = "Find (⌘F)"

    /// Puts the Find key on the field SwiftUI built. SwiftUI owns the toolbar
    /// field and rebuilds it with the toolbar, so the Deck's view applies this
    /// again after its first layout and on every ⌘F.
    @discardableResult
    static func applyFindHelp(in window: NSWindow) -> Bool {
        guard let field = field(in: window) else { return false }
        holdWidth(in: window)
        field.toolTip = findHelp
        field.setAccessibilityHelp(findHelp)
        return true
    }

    /// Focus the field and select all of its text: the ⌘F behaviour.
    static func selectAll(in window: NSWindow) {
        guard let field = field(in: window) else { return }
        window.makeFirstResponder(field)
        field.selectText(nil)
        applyFindHelp(in: window)
    }

    /// The Deck's Find: the window's own search-focus path (SwiftUI's
    /// `searchFocusRequest`), then the field's text selected. The second pass
    /// runs after SwiftUI applies the focus request, so a re-render cannot put
    /// the caret back at the end or take the field's editor away.
    static func focusAndSelect(in window: NSWindow, request: () -> Void) {
        request()
        selectAll(in: window)
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            selectAll(in: window)
        }
    }

    private static func find(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        for child in view.subviews {
            if let found = find(in: child) { return found }
        }
        return nil
    }

    /// Setup for the e2e: put `text` in the field through its editor, as typing
    /// would (the ⌘F press itself is a real key event).
    static func setText(_ text: String, in window: NSWindow) {
        guard let field = field(in: window) else { return }
        window.makeFirstResponder(field)
        field.selectText(nil)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: field.stringValue.count))
        } else {
            field.stringValue = text
        }
    }

    /// The field's state as JSON (the e2e's read): focused, its text, the
    /// selection, which window is key, and the help tag that names ⌘F.
    private struct Report: Encodable {
        var focused: Bool
        var text: String
        var selection: [Int]
        var keyWindow: String
        /// The window's first responder, by class: whether the field editor
        /// really has the keys (currentEditor alone can outlive the focus).
        var firstResponder: String
        /// CONV-MAC-06: the shortcut is not a menu item (a menu item would eat
        /// ⌘F in every stream window), so the field's help has to name it.
        var tooltip: String
        /// The field's width, which no state changes (DECK-13).
        var width: Int
        var help: String
    }

    static func dump(to path: String) -> Bool {
        guard let window = DeckWindow.window, let field = field(in: window) else { return false }
        let editor = field.currentEditor()
        let key: String
        if let keyWindow = NSApp.keyWindow {
            key = keyWindow === window ? "deck" : "other"
        } else {
            key = "none"
        }
        let report = Report(focused: editor != nil && window.isKeyWindow && window.firstResponder === editor,
                            text: field.stringValue,
                            selection: (editor as? NSTextView).map {
                                [($0).selectedRange.location, ($0).selectedRange.length]
                            } ?? [0, 0],
                            keyWindow: key,
                            firstResponder: window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil",
                            tooltip: field.toolTip ?? "",
                            width: Int(field.frame.width.rounded()),
                            help: field.accessibilityHelp() ?? "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }
}
