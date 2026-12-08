// The stream view as an input-method client (app-windows.md WIN-82): dead keys
// and accents, CJK candidates, the press-and-hold accent menu, the emoji
// picker and dictation compose on the Mac and reach the phone as committed
// text (the `text` message, WIN-80).
//
// A key down first meets the window's own keys (the bar, an overlay, a frozen
// picture), then `InputKeyRoute`: a key that cannot type text (a ⌘ or ⌃
// chord, Esc, Return, Delete, Tab, the arrows, the function keys) keeps the
// direct path untouched, so games and shortcuts work as before; a key that may
// type goes through `interpretKeyEvents`, and one the input method hands back
// (`doCommand(by:)`) while nothing is marked takes the direct path once. While
// marked text is up every key is the input method's but Esc, which drops it.
// The pure parts — the machine, the routing, the key ledger and the strip's
// geometry — are `InputComposition.swift` in the core. Nothing here logs text:
// the transition log carries the states, the event's kind and lengths only.

import AppKit
import ContiguaCore

extension VideoLayerView {
    // MARK: Keys

    func routeKeyDown(_ event: NSEvent) {
        guard let mapper = inputMapper else { return }
        // The mode's own keys (Esc, ⌘C) are read by a local monitor while it
        // is on; the mapper's gate drops everything else.
        if mapper.localKeyDown(event) { return }
        let flags = event.modifierFlags
        let route = InputKeyRoute.route(keyCode: event.keyCode,
                                        command: flags.contains(.command),
                                        control: flags.contains(.control),
                                        mapped: InputMapper.keyMap[event.keyCode] != nil,
                                        characters: event.characters,
                                        composing: composition.isComposing)
        switch route {
        case .direct:
            sendKeyDirect(event, to: mapper)
        case .cancelComposition:
            keyLedger.inputMethodTook(event.keyCode)
            cancelComposition(.escape)
        case .inputMethod:
            keyLedger.inputMethodTook(event.keyCode)
            inputMethodKey = event
            interpretKeyEvents([event])
            inputMethodKey = nil
        }
    }

    func routeKeyUp(_ event: NSEvent) {
        // A key whose down the input method took is its key: the phone never
        // gets an up without its down.
        guard keyLedger.releaseIsDirect(event.keyCode) else { return }
        inputMapper?.keyUp(event)
    }

    private func sendKeyDirect(_ event: NSEvent, to mapper: InputMapper) {
        keyLedger.directTook(event.keyCode)
        runComposition(.directInput)
        mapper.phoneKeyDown(event)
    }

    // MARK: The machine

    /// Drop any marked text without sending it (Esc, focus loss, a resize, a
    /// frozen picture, a lost link, a press, a close).
    func cancelComposition(_ reason: InputComposition.CancelReason) {
        runComposition(.cancel(reason))
    }

    func runComposition(_ event: InputComposition.Event) {
        let fromState = composition.name
        let actions = composition.handle(event)
        let toState = composition.name
        if fromState != toState {
            let eventKind = InputComposition.name(of: event)
            let markedLength = composition.markedText.utf16.count
            Log.input.info("ime: \(fromState, privacy: .public) --\(eventKind, privacy: .public)--> \(toState, privacy: .public) marked.length=\(markedLength, privacy: .public)")
        }
        for action in actions { performComposition(action) }
    }

    private func performComposition(_ action: InputComposition.Action) {
        switch action {
        case .showStrip(let text, _):
            showPreeditStrip(text)
        case .hideStrip:
            hidePreeditStrip()
        case .deleteBackward(let count):
            inputMapper?.deleteBackward(count)
        case .commit(let text):
            inputMapper?.typeCommitted(text)
        case .discardInputMethod:
            // The machine is idle already: whatever the input method calls
            // back while discarding finds nothing to do.
            inputContext?.discardMarkedText()
        }
    }

    // MARK: The pre-edit strip

    /// The strip's font: the glass pill's caption (GlassPillView).
    static var preeditFont: NSFont { NSFont.preferredFont(forTextStyle: .caption1) }

    /// The marked text on a compact glass strip at the picture's bottom edge,
    /// never over the bar.
    private func showPreeditStrip(_ text: String) {
        preeditText = text
        if preeditStrip.superview == nil {
            preeditStrip.alphaValue = 1
            addSubview(preeditStrip)
        }
        preeditStrip.setText(text, showsProgress: false)
        placePreeditStrip()
    }

    private func hidePreeditStrip() {
        preeditText = nil
        preeditStrip.removeFromSuperview()
    }

    /// Follows the picture; called from layout while the strip is up.
    func placePreeditStrip() {
        guard preeditText != nil else { return }
        preeditStrip.frame = InputStripGeometry.strip(in: videoRect(),
                                                      fittingWidth: preeditStrip.fittingSize.width)
    }

    /// The strip's frame, or where an empty one would sit: the press-and-hold
    /// accent menu asks for a rect before anything is marked.
    private func preeditAnchor() -> CGRect {
        if preeditText != nil { return preeditStrip.frame }
        return InputStripGeometry.strip(in: videoRect(), fittingWidth: 0)
    }

    private static func width(of text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return (text as NSString).size(withAttributes: [.font: preeditFont]).width
    }

    private static func plainText(_ string: Any) -> String {
        if let attributed = string as? NSAttributedString { return attributed.string }
        return string as? String ?? ""
    }

    private static func range(_ range: NSRange) -> InputTextRange? {
        guard range.location != NSNotFound else { return nil }
        return InputTextRange(location: range.location, length: range.length)
    }

    private static func nsRange(_ range: InputTextRange?) -> NSRange {
        guard let range else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: range.location, length: range.length)
    }
}

// The protocol is not main-actor annotated; AppKit calls a view's client
// methods on the main thread, which `@preconcurrency` checks at run time.
extension VideoLayerView: @preconcurrency NSTextInputClient {
    public func insertText(_ string: Any, replacementRange: NSRange) {
        runComposition(.insertText(Self.plainText(string), replacement: Self.range(replacementRange)))
    }

    /// The key bindings' own insert, when no input context reads the key.
    public override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The input method did not take the key. While nothing is marked the key
    /// takes the direct path, once (Korean commits a syllable, then Return is
    /// still Return); while composing it is the input method's to drop. A
    /// command that comes with no key (a menu, the palette) does nothing.
    public override func doCommand(by selector: Selector) {
        guard let event = inputMethodKey, !composition.isComposing, let mapper = inputMapper else { return }
        inputMethodKey = nil
        sendKeyDirect(event, to: mapper)
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = Self.plainText(string)
        let selected = Self.range(selectedRange) ?? InputTextRange(location: text.utf16.count, length: 0)
        runComposition(.setMarkedText(text, selected: selected, replacement: Self.range(replacementRange)))
    }

    public func unmarkText() {
        runComposition(.unmarkText)
    }

    public func selectedRange() -> NSRange {
        Self.nsRange(composition.selectedRange)
    }

    public func markedRange() -> NSRange {
        Self.nsRange(composition.markedRange)
    }

    public func hasMarkedText() -> Bool {
        composition.isComposing
    }

    /// What the Mac committed a moment ago and the marked text: all the
    /// document it knows (the phone's field is the phone's).
    public func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? {
        let document = composition.document as NSString
        guard range.location != NSNotFound, range.location <= document.length else { return nil }
        let clamped = NSRange(location: range.location,
                              length: min(range.length, document.length - range.location))
        actualRange?.pointee = clamped
        guard clamped.length > 0 else { return nil }
        return NSAttributedString(string: document.substring(with: clamped))
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    /// The candidate window's anchor: the asked run of the marked text on the
    /// strip, in screen coordinates (WIN-82). Before the strip is up, the
    /// caret where it would be.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let marked = composition.markedText as NSString
        let base = composition.markedRange?.location ?? composition.selectedRange.location
        let asked = range.location == NSNotFound ? base : range.location
        let start = min(max(asked - base, 0), marked.length)
        let end = min(max(asked + max(range.length, 0) - base, start), marked.length)
        actualRange?.pointee = NSRange(location: base + start, length: end - start)
        let font = Self.preeditFont
        let rect = InputStripGeometry.characterRect(
            strip: preeditAnchor(),
            prefixWidth: Self.width(of: marked.substring(to: start)),
            runWidth: Self.width(of: marked.substring(with: NSRange(location: start, length: end - start))),
            lineHeight: ceil(font.ascender - font.descender))
        guard let window else { return .zero }
        return window.convertToScreen(convert(rect, to: nil))
    }

    public func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
