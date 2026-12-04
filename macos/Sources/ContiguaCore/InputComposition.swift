// Input-method composition in a stream window (app-windows.md WIN-82): dead
// keys and accents, CJK candidates, the press-and-hold accent menu, the emoji
// picker and dictation.
//
// The stream view is an `NSTextInputClient`. This file is everything about it
// that does not need AppKit, so K2 tests it in the core:
//
// - `InputComposition`, one explicit machine, a pure `(state, event) ->
//   (state, actions)`: `idle` or `composing(markedText, selectedRange)`. The
//   input method's calls and the window's cancels are its events; showing the
//   pre-edit strip, committing text to the phone's `text` message (WIN-80) and
//   discarding the input method's marked text are its actions.
// - `InputKeyRoute`, which key goes to the input method and which keeps the
//   direct key path every key took before (games, shortcuts, arrows).
// - `InputKeyLedger`, so a key whose down the input method took never sends
//   the phone an up without its down.
// - `InputStripGeometry`, where the strip sits on the picture and the rect the
//   system's candidate window is placed beside.
//
// Nothing here logs. The machine's names are closed tokens; the text it holds
// is never part of one (R-PRIV-1).

import CoreGraphics
import Foundation

/// A UTF-16 range, as `NSTextInputClient` counts. Kept AppKit-free.
public struct InputTextRange: Equatable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public var end: Int { location + length }
}

/// The composition of one stream window (WIN-82).
public struct InputComposition: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// No marked text: keys take the direct path unless they type text.
        case idle
        /// The input method's marked text and its selection inside it (UTF-16,
        /// relative to the marked text), shown on the pre-edit strip.
        case composing(markedText: String, selectedRange: InputTextRange)
    }

    /// Why the window ends a composition without committing it. Each one
    /// drops the marked text: nothing is sent, and Esc's cancel never becomes
    /// the phone's Back.
    public enum CancelReason: String, Equatable, Sendable, CaseIterable {
        /// Esc while composing (the idle Esc is still Back).
        case escape
        /// The window resigned key: the keyboard left it.
        case focusLost
        /// The window or its picture changed size.
        case resize
        /// The picture froze: Live Text, a stall, the opening cover, the
        /// mirror's sleep or secure cover.
        case frozen
        /// The link went down.
        case offline
        /// A press on the picture: a touch may move the phone's caret.
        case pointer
        /// The window closed.
        case closed
    }

    public enum Event: Equatable, Sendable {
        /// `setMarkedText(_:selectedRange:replacementRange:)`. Empty text ends
        /// the composition. `replacement` is the range the input method asked
        /// to replace (nil for `NSNotFound`).
        case setMarkedText(String, selected: InputTextRange, replacement: InputTextRange?)
        /// `insertText(_:replacementRange:)`: the final text.
        case insertText(String, replacement: InputTextRange?)
        /// `unmarkText()`: the input method dropped its marked text.
        case unmarkText
        /// The window's cancel (Esc, focus, resize, freeze, offline, a press,
        /// a close).
        case cancel(CancelReason)
        /// A key or a press reached the phone by the direct path: the text
        /// just before the phone's caret is no longer the text committed here.
        case directInput
    }

    public enum Action: Equatable, Sendable {
        /// Show (or update) the pre-edit strip with this marked text.
        case showStrip(markedText: String, selectedRange: InputTextRange)
        /// The strip goes.
        case hideStrip
        /// Delete this many characters before the phone's caret (Backspace
        /// presses): the text an accent menu or an input method replaces.
        case deleteBackward(Int)
        /// Send this text to the phone's focused field (the `text` message,
        /// WIN-80).
        case commit(String)
        /// Tell the input method to drop its marked text
        /// (`NSTextInputContext.discardMarkedText()`).
        case discardInputMethod
    }

    /// The most text the machine remembers before the caret.
    public static let tailLimit = 32

    public private(set) var phase: Phase = .idle
    /// What this window committed since the last direct key, press or cancel:
    /// the text just before the phone's caret, as far as the Mac knows. The
    /// accent menu and some input methods replace a character typed a moment
    /// ago through it (`replacementRange`). Never logged.
    public private(set) var tail: String = ""

    public init() {}

    public var isComposing: Bool {
        if case .composing = phase { return true }
        return false
    }

    public var markedText: String {
        if case .composing(let text, _) = phase { return text }
        return ""
    }

    /// The document the input method sees: the remembered tail, then the
    /// marked text. Never logged.
    public var document: String { tail + markedText }

    /// `markedRange()`: nil (`NSNotFound`) while idle.
    public var markedRange: InputTextRange? {
        guard case .composing(let text, _) = phase else { return nil }
        return InputTextRange(location: tail.utf16.count, length: text.utf16.count)
    }

    /// `selectedRange()`: the caret after the tail while idle, the input
    /// method's selection inside the marked text while composing.
    public var selectedRange: InputTextRange {
        let base = tail.utf16.count
        guard case .composing(_, let selected) = phase else {
            return InputTextRange(location: base, length: 0)
        }
        return InputTextRange(location: base + selected.location, length: selected.length)
    }

    /// The state's name for the transition log: a closed token.
    public var name: String { isComposing ? "composing" : "idle" }

    /// The event's name for the transition log: a closed token, never the text.
    public static func name(of event: Event) -> String {
        switch event {
        case .setMarkedText(let text, _, _): text.isEmpty ? "setMarkedText.empty" : "setMarkedText"
        case .insertText: "insertText"
        case .unmarkText: "unmarkText"
        case .cancel(let reason): "cancel.\(reason.rawValue)"
        case .directInput: "directInput"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (phase, event) {
        case (.idle, .setMarkedText(let text, let selected, let replacement)),
             (.composing, .setMarkedText(let text, let selected, let replacement)):
            let wasComposing = isComposing
            let deleted = replaceTail(replacement)
            guard !text.isEmpty else {
                phase = .idle
                return deleted + (wasComposing ? [.hideStrip] : [])
            }
            let clamped = Self.clamp(selected, to: text)
            phase = .composing(markedText: text, selectedRange: clamped)
            return deleted + [.showStrip(markedText: text, selectedRange: clamped)]
        case (.idle, .insertText(let text, let replacement)),
             (.composing, .insertText(let text, let replacement)):
            let wasComposing = isComposing
            let deleted = replaceTail(replacement)
            phase = .idle
            var actions = deleted + (wasComposing ? [.hideStrip] : [])
            let committed = Self.committable(text)
            if !committed.isEmpty {
                remember(committed)
                actions.append(.commit(committed))
            }
            return actions
        case (.idle, .unmarkText):
            return []
        case (.composing, .unmarkText):
            // The input method itself dropped the marked text: it needs no
            // discard back.
            phase = .idle
            return [.hideStrip]
        case (.idle, .cancel):
            tail = ""
            return []
        case (.composing, .cancel):
            tail = ""
            phase = .idle
            return [.hideStrip, .discardInputMethod]
        case (.idle, .directInput), (.composing, .directInput):
            // Composing keys go to the input method, so a direct key only
            // arrives idle; the tail is forgotten either way.
            tail = ""
            return []
        }
    }

    /// The part of `replacement` that lies in the committed tail is deleted
    /// on the phone; the part over the marked text is the marked text being
    /// replaced, which the new phase does by itself. Only a range that runs
    /// to the tail's end is honoured (the accent menu replaces the character
    /// just typed): Backspace cannot reach into the middle. A range outside
    /// what the Mac knows, or one that splits a character, deletes nothing.
    private mutating func replaceTail(_ replacement: InputTextRange?) -> [Action] {
        guard let replacement, replacement.length > 0, replacement.location >= 0 else { return [] }
        let tailLength = tail.utf16.count
        guard replacement.location < tailLength, replacement.end >= tailLength else { return [] }
        let start = String.Index(utf16Offset: replacement.location, in: tail)
        guard let from = start.samePosition(in: tail) else { return [] }
        let removed = tail[from...]
        let count = removed.count
        guard count > 0 else { return [] }
        tail = String(tail[..<from])
        return [.deleteBackward(count)]
    }

    private mutating func remember(_ text: String) {
        tail += text
        if tail.count > Self.tailLimit { tail = String(tail.suffix(Self.tailLimit)) }
    }

    /// A selection kept inside the marked text (UTF-16).
    static func clamp(_ range: InputTextRange, to text: String) -> InputTextRange {
        let length = text.utf16.count
        let location = min(max(range.location, 0), length)
        return InputTextRange(location: location, length: min(max(range.length, 0), length - location))
    }

    /// What of an input method's final text reaches the phone as text: the
    /// control characters go (the direct path's Return and Tab are keys, not
    /// text), like the direct path's own printable rule.
    public static func committable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }))
    }
}

/// Where a key down goes (WIN-82).
public enum InputKeyRoute: String, Equatable, Sendable {
    /// Today's direct path: the stream's key map, chords and shortcuts.
    case direct
    /// `interpretKeyEvents`: the input method may type, compose or hand the
    /// key back (`doCommand(by:)`), and a key handed back while idle takes the
    /// direct path.
    case inputMethod
    /// Esc while composing: the marked text goes, the phone gets nothing.
    case cancelComposition

    public static let escapeKeyCode: UInt16 = 53

    /// - Parameters:
    ///   - keyCode: the Mac key code.
    ///   - command: ⌘ is down.
    ///   - control: ⌃ is down.
    ///   - mapped: the key is in the stream's key map (Return, Delete, Tab,
    ///     the arrows, Home/End, Page Up/Down): a key event, never text.
    ///   - characters: the event's characters; empty for a dead key.
    ///   - composing: marked text is up.
    /// - Returns: where the key down goes.
    public static func route(keyCode: UInt16, command: Bool, control: Bool, mapped: Bool,
                             characters: String?, composing: Bool) -> InputKeyRoute {
        if composing {
            // Every key is the input method's while it composes (its arrows,
            // Return, Delete and ⌃ keys edit the marked text), except Esc.
            return keyCode == escapeKeyCode ? .cancelComposition : .inputMethod
        }
        if command || control || mapped || keyCode == escapeKeyCode { return .direct }
        // The function keys type characters in the private-use block AppKit
        // reserves for them; they stay on the direct path.
        if let characters, characters.unicodeScalars.contains(where: { (0xF700...0xF8FF).contains($0.value) }) {
            return .direct
        }
        return .inputMethod
    }
}

/// The key downs the input method took: their ups are the input method's too,
/// so the phone never gets an up without its down (WIN-82).
public struct InputKeyLedger: Equatable, Sendable {
    private var taken: Set<UInt16> = []

    public init() {}

    /// The input method took this key's down (it typed, composed or cancelled).
    public mutating func inputMethodTook(_ keyCode: UInt16) { taken.insert(keyCode) }

    /// This key's down reached the phone by the direct path (routed there, or
    /// handed back by the input method while idle).
    public mutating func directTook(_ keyCode: UInt16) { taken.remove(keyCode) }

    /// The key came up. True when the up takes the direct path, false when
    /// its down was the input method's.
    public mutating func releaseIsDirect(_ keyCode: UInt16) -> Bool {
        taken.remove(keyCode) == nil
    }
}

/// The pre-edit strip's place on the picture and the candidate window's anchor
/// (WIN-82). View coordinates with the origin at the bottom left (the stream
/// view is not flipped).
public enum InputStripGeometry {
    /// The gap between the strip and the picture's bottom and side edges.
    public static let inset: CGFloat = 12
    /// The pill's own height and the text's padding inside it (GlassPillView).
    public static let height: CGFloat = 36
    public static let padding: CGFloat = 14

    /// The strip: centred at the picture's bottom edge, `inset` above it, no
    /// wider than the picture allows; the top bar is never under it.
    public static func strip(in picture: CGRect, fittingWidth: CGFloat) -> CGRect {
        let room = max(picture.width - 2 * inset, 2 * padding)
        let width = min(max(fittingWidth, 2 * padding), room)
        return CGRect(x: picture.midX - width / 2, y: picture.minY + inset,
                      width: width, height: height)
    }

    /// The rect of a run of the marked text inside the strip, given the width
    /// of the text before it and of the run: the candidate window is placed
    /// beside it. Kept inside the strip's text area; an empty run is a caret.
    public static func characterRect(strip: CGRect, prefixWidth: CGFloat, runWidth: CGFloat,
                                     lineHeight: CGFloat) -> CGRect {
        let left = strip.minX + padding
        let right = max(strip.maxX - padding, left)
        let x = min(left + max(prefixWidth, 0), right)
        let width = min(max(runWidth, 0), right - x)
        let height = min(max(lineHeight, 0), strip.height)
        return CGRect(x: x, y: strip.midY - height / 2, width: width, height: height)
    }
}
