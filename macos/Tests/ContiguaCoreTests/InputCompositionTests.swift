// Input-method composition in a stream window (InputComposition.swift): every
// state × event transition of the machine, Esc's precedence and the key routes,
// the key ledger's down/up pairing, and the strip's and the candidate window's
// geometry [WIN-82].

import CoreGraphics
import XCTest
@testable import ContiguaCore

final class InputCompositionTests: XCTestCase {
    private typealias Machine = InputComposition

    private func range(_ location: Int, _ length: Int) -> InputTextRange {
        InputTextRange(location: location, length: length)
    }

    /// A machine composing `text` with the caret at its end.
    private func composing(_ text: String, tail: String = "") -> Machine {
        var machine = Machine()
        if !tail.isEmpty { _ = machine.handle(.insertText(tail, replacement: nil)) }
        _ = machine.handle(.setMarkedText(text, selected: range(text.utf16.count, 0), replacement: nil))
        XCTAssertTrue(machine.isComposing)
        return machine
    }

    // MARK: idle

    /// [WIN-82] Marked text enters composing and shows the strip.
    func testIdleSetMarkedTextComposesAndShowsTheStrip() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.setMarkedText("´", selected: range(1, 0), replacement: nil)),
                       [.showStrip(markedText: "´", selectedRange: range(1, 0))])
        XCTAssertEqual(machine.phase, .composing(markedText: "´", selectedRange: range(1, 0)))
        XCTAssertEqual(machine.name, "composing")
    }

    /// [WIN-82] Empty marked text while idle changes nothing and shows nothing.
    func testIdleEmptyMarkedTextStaysIdle() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.setMarkedText("", selected: range(0, 0), replacement: nil)), [])
        XCTAssertEqual(machine.phase, .idle)
    }

    /// [WIN-82] A plain key's text (or the emoji picker's, or dictation's)
    /// commits at once through the `text` message (WIN-80); no strip.
    func testIdleInsertTextCommits() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.insertText("a", replacement: nil)), [.commit("a")])
        XCTAssertEqual(machine.handle(.insertText("😀", replacement: nil)), [.commit("😀")])
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.tail, "a😀")
    }

    /// [WIN-82] Control characters never become text: an empty commit sends
    /// nothing.
    func testIdleInsertOfOnlyControlCharactersSendsNothing() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.insertText("\n\t", replacement: nil)), [])
        XCTAssertEqual(machine.handle(.insertText("a\u{7F}b", replacement: nil)), [.commit("ab")])
    }

    /// [WIN-82] unmarkText with nothing marked does nothing.
    func testIdleUnmarkTextDoesNothing() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.unmarkText), [])
        XCTAssertEqual(machine.phase, .idle)
    }

    /// [WIN-82] A cancel while idle sends nothing and discards nothing (the
    /// idle Esc is not this event: it stays the phone's Back), and forgets the
    /// tail.
    func testIdleCancelForgetsTheTailAndSendsNothing() {
        for reason in Machine.CancelReason.allCases {
            var machine = Machine()
            _ = machine.handle(.insertText("ab", replacement: nil))
            XCTAssertEqual(machine.handle(.cancel(reason)), [], "\(reason)")
            XCTAssertEqual(machine.phase, .idle)
            XCTAssertEqual(machine.tail, "")
        }
    }

    /// [WIN-82] A direct key forgets the tail: the phone's caret may have moved.
    func testIdleDirectInputForgetsTheTail() {
        var machine = Machine()
        _ = machine.handle(.insertText("ab", replacement: nil))
        XCTAssertEqual(machine.handle(.directInput), [])
        XCTAssertEqual(machine.tail, "")
        XCTAssertEqual(machine.selectedRange, range(0, 0))
    }

    // MARK: composing

    /// [WIN-82] New marked text updates the strip; the selection is kept
    /// inside it.
    func testComposingSetMarkedTextUpdatesTheStrip() {
        var machine = composing("に")
        XCTAssertEqual(machine.handle(.setMarkedText("にほ", selected: range(2, 0), replacement: nil)),
                       [.showStrip(markedText: "にほ", selectedRange: range(2, 0))])
        XCTAssertEqual(machine.handle(.setMarkedText("日本", selected: range(0, 9), replacement: nil)),
                       [.showStrip(markedText: "日本", selectedRange: range(0, 2))],
                       "a selection past the text is clamped to it")
        XCTAssertEqual(machine.markedText, "日本")
    }

    /// [WIN-82] Empty marked text ends the composition: the strip goes and
    /// nothing is sent.
    func testComposingEmptyMarkedTextReturnsToIdle() {
        var machine = composing("k")
        XCTAssertEqual(machine.handle(.setMarkedText("", selected: range(0, 0), replacement: nil)),
                       [.hideStrip])
        XCTAssertEqual(machine.phase, .idle)
    }

    /// [WIN-82] The final text commits through the `text` message (WIN-80):
    /// the strip goes first.
    func testComposingInsertTextCommitsAndHidesTheStrip() {
        var machine = composing("にほんご")
        XCTAssertEqual(machine.handle(.insertText("日本語", replacement: nil)),
                       [.hideStrip, .commit("日本語")])
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.tail, "日本語")
    }

    /// [WIN-82] A dead key then its letter: "´" is marked, "é" is committed.
    func testADeadKeyComposesThenCommitsTheAccentedLetter() {
        var machine = composing("´")
        XCTAssertEqual(machine.handle(.insertText("é", replacement: nil)), [.hideStrip, .commit("é")])
    }

    /// [WIN-82] The input method replacing its own marked text deletes nothing
    /// on the phone: the marked text was never sent.
    func testReplacingTheMarkedTextDeletesNothing() {
        var machine = composing("にほ", tail: "a")
        let marked = machine.markedRange
        XCTAssertEqual(marked, range(1, 2))
        XCTAssertEqual(machine.handle(.insertText("日本", replacement: marked)), [.hideStrip, .commit("日本")])
        XCTAssertEqual(machine.tail, "a日本")
    }

    /// [WIN-82] unmarkText drops the marked text unsent; the input method
    /// asked, so nothing is discarded back.
    func testComposingUnmarkTextDropsTheMarkedTextUnsent() {
        var machine = composing("にほ")
        XCTAssertEqual(machine.handle(.unmarkText), [.hideStrip])
        XCTAssertEqual(machine.phase, .idle)
    }

    /// [WIN-82] Every cancel — Esc, focus loss, a resize, a frozen picture, a
    /// lost link, a press, a close — drops the marked text unsent and tells
    /// the input method to discard it; none sends Back.
    func testComposingCancelDropsTheMarkedTextForEveryReason() {
        for reason in Machine.CancelReason.allCases {
            var machine = composing("にほ", tail: "x")
            XCTAssertEqual(machine.handle(.cancel(reason)), [.hideStrip, .discardInputMethod], "\(reason)")
            XCTAssertEqual(machine.phase, .idle)
            XCTAssertEqual(machine.tail, "")
            XCTAssertEqual(machine.handle(.cancel(reason)), [], "a second cancel does nothing")
        }
    }

    /// [WIN-82] A direct input while composing (which the routes never make)
    /// keeps the marked text and forgets the tail.
    func testComposingDirectInputKeepsTheMarkedText() {
        var machine = composing("k", tail: "ab")
        XCTAssertEqual(machine.handle(.directInput), [])
        XCTAssertTrue(machine.isComposing)
        XCTAssertEqual(machine.tail, "")
    }

    // MARK: The accent menu's replacement

    /// [WIN-82] Press-and-hold: "a" went to the phone, then the accent menu
    /// replaces it with "à" — one Backspace, then the new letter; no double
    /// "a".
    func testTheAccentMenuReplacesTheLetterJustTyped() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.insertText("a", replacement: nil)), [.commit("a")])
        XCTAssertEqual(machine.selectedRange, range(1, 0))
        XCTAssertEqual(machine.handle(.insertText("à", replacement: range(0, 1))),
                       [.deleteBackward(1), .commit("à")])
        XCTAssertEqual(machine.tail, "à")
    }

    /// [WIN-82] The menu may mark the letter first: the phone's "a" goes at
    /// once and the strip shows it until the pick.
    func testTheAccentMenuMayMarkTheLetterFirst() {
        var machine = Machine()
        _ = machine.handle(.insertText("xa", replacement: nil))
        XCTAssertEqual(machine.handle(.setMarkedText("a", selected: range(1, 0), replacement: range(1, 1))),
                       [.deleteBackward(1), .showStrip(markedText: "a", selectedRange: range(1, 0))])
        XCTAssertEqual(machine.markedRange, range(1, 1))
        XCTAssertEqual(machine.handle(.insertText("á", replacement: nil)), [.hideStrip, .commit("á")])
        XCTAssertEqual(machine.tail, "xá")
    }

    /// [WIN-82] A replacement the Mac cannot vouch for deletes nothing: the
    /// tail was forgotten, the range stops short of the caret, or it splits a
    /// character.
    func testAReplacementOutsideTheKnownTailDeletesNothing() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.insertText("é", replacement: range(0, 1))), [.commit("é")],
                       "nothing is known before the caret")
        var middle = Machine()
        _ = middle.handle(.insertText("abc", replacement: nil))
        XCTAssertEqual(middle.handle(.insertText("x", replacement: range(0, 1))), [.commit("x")],
                       "Backspace cannot reach the middle")
        var pair = Machine()
        _ = pair.handle(.insertText("😀", replacement: nil))
        XCTAssertEqual(pair.handle(.insertText("x", replacement: range(1, 1))), [.commit("x")],
                       "half a surrogate pair is not a character")
    }

    /// [WIN-82] An emoji counts as one character: one Backspace.
    func testAReplacedEmojiIsOneBackspace() {
        var machine = Machine()
        _ = machine.handle(.insertText("a👍🏽", replacement: nil))
        XCTAssertEqual(machine.handle(.insertText("b", replacement: range(1, 4))),
                       [.deleteBackward(1), .commit("b")])
    }

    /// [WIN-82] The tail is bounded: only the last characters are kept.
    func testTheTailKeepsOnlyTheLastCharacters() {
        var machine = Machine()
        _ = machine.handle(.insertText(String(repeating: "a", count: Machine.tailLimit + 10), replacement: nil))
        XCTAssertEqual(machine.tail.count, Machine.tailLimit)
    }

    // MARK: Ranges the input method reads

    /// [WIN-82] markedRange is NSNotFound (nil) while idle and follows the tail
    /// while composing; selectedRange is inside the marked text.
    func testMarkedAndSelectedRanges() {
        var machine = Machine()
        XCTAssertNil(machine.markedRange)
        _ = machine.handle(.insertText("ab", replacement: nil))
        XCTAssertEqual(machine.selectedRange, range(2, 0))
        _ = machine.handle(.setMarkedText("にほん", selected: range(1, 2), replacement: nil))
        XCTAssertEqual(machine.markedRange, range(2, 3))
        XCTAssertEqual(machine.selectedRange, range(3, 2))
        XCTAssertEqual(machine.document, "abにほん")
    }

    // MARK: Names (R-PRIV-1)

    /// [WIN-82] The log's names are closed tokens: no event name carries the
    /// text.
    func testNamesNeverCarryTheText() {
        let secret = "パスワード"
        let events: [Machine.Event] = [
            .setMarkedText(secret, selected: range(0, 0), replacement: nil),
            .setMarkedText("", selected: range(0, 0), replacement: nil),
            .insertText(secret, replacement: nil), .unmarkText, .directInput,
        ] + Machine.CancelReason.allCases.map { .cancel($0) }
        for event in events {
            XCTAssertFalse(Machine.name(of: event).contains(secret))
        }
        XCTAssertEqual(Set(events.map(Machine.name(of:))), [
            "setMarkedText", "setMarkedText.empty", "insertText", "unmarkText", "directInput",
            "cancel.escape", "cancel.focusLost", "cancel.resize", "cancel.frozen", "cancel.offline",
            "cancel.pointer", "cancel.closed",
        ])
        XCTAssertEqual(composing(secret).name, "composing")
    }

    // MARK: Routes

    private func route(_ keyCode: UInt16, _ characters: String?, command: Bool = false,
                       control: Bool = false, mapped: Bool = false,
                       composing: Bool = false) -> InputKeyRoute {
        InputKeyRoute.route(keyCode: keyCode, command: command, control: control, mapped: mapped,
                            characters: characters, composing: composing)
    }

    /// [WIN-82] Esc's precedence: while composing it cancels the marked text;
    /// idle it keeps the direct path (the phone's Back).
    func testEscCancelsWhileComposingAndIsBackWhileIdle() {
        XCTAssertEqual(route(53, "\u{1B}", composing: true), .cancelComposition)
        XCTAssertEqual(route(53, "\u{1B}"), .direct)
    }

    /// [WIN-82] Idle, every key that cannot type text keeps the direct path:
    /// ⌘ and ⌃ chords, the mapped keys (Return, Delete, Tab, arrows, Home, End,
    /// Page Up/Down) and the function keys.
    func testIdleShortcutsMappedAndFunctionKeysTakeTheDirectPath() {
        XCTAssertEqual(route(17, "t", command: true), .direct)
        XCTAssertEqual(route(8, "c", control: true), .direct)
        XCTAssertEqual(route(49, " ", command: true, control: true), .direct, "⌃⌘Space is the Mac's")
        for code: UInt16 in [36, 51, 117, 48, 123, 124, 125, 126, 115, 119, 116, 121] {
            XCTAssertEqual(route(code, "x", mapped: true), .direct, "\(code)")
        }
        XCTAssertEqual(route(122, "\u{F704}"), .direct, "F1")
        XCTAssertEqual(route(96, "\u{F708}"), .direct, "F5")
    }

    /// [WIN-82] Idle, a key that may type goes to the input method: letters,
    /// digits, space, ⌥ characters and a dead key (no characters).
    func testIdleTypingKeysGoToTheInputMethod() {
        XCTAssertEqual(route(0, "a"), .inputMethod)
        XCTAssertEqual(route(18, "1"), .inputMethod)
        XCTAssertEqual(route(49, " "), .inputMethod)
        XCTAssertEqual(route(5, "©"), .inputMethod, "⌥G")
        XCTAssertEqual(route(14, ""), .inputMethod, "⌥E, a dead key, types nothing yet")
        XCTAssertEqual(route(14, nil), .inputMethod)
    }

    /// [WIN-82] While composing, every key but Esc is the input method's: its
    /// Return, Delete, arrows and ⌃ keys edit the marked text.
    func testComposingEveryKeyButEscIsTheInputMethods() {
        XCTAssertEqual(route(36, "\r", mapped: true, composing: true), .inputMethod)
        XCTAssertEqual(route(51, "\u{7F}", mapped: true, composing: true), .inputMethod)
        XCTAssertEqual(route(123, "\u{F702}", mapped: true, composing: true), .inputMethod)
        XCTAssertEqual(route(38, "j", control: true, composing: true), .inputMethod)
        XCTAssertEqual(route(8, "c", command: true, composing: true), .inputMethod)
    }

    // MARK: The key ledger

    /// [WIN-82] A down the input method took never sends its up; a direct
    /// down's up is direct.
    func testTheLedgerPairsEveryUpWithItsDown() {
        var ledger = InputKeyLedger()
        ledger.inputMethodTook(36)
        XCTAssertFalse(ledger.releaseIsDirect(36), "Return committed the marked text: no up")
        XCTAssertTrue(ledger.releaseIsDirect(36), "the next Return's up is the phone's again")
        ledger.directTook(126)
        XCTAssertTrue(ledger.releaseIsDirect(126))
    }

    /// [WIN-82] A key the input method handed back is direct after all.
    func testAHandedBackKeyReleasesDirectly() {
        var ledger = InputKeyLedger()
        ledger.inputMethodTook(36)
        ledger.directTook(36)
        XCTAssertTrue(ledger.releaseIsDirect(36))
    }

    // MARK: Geometry

    /// [WIN-82] The strip sits centred at the picture's bottom edge, inside
    /// it, far from the top bar; a long text is no wider than the picture.
    func testTheStripSitsAtThePicturesBottomEdge() {
        let picture = CGRect(x: 100, y: 40, width: 400, height: 700)
        let strip = InputStripGeometry.strip(in: picture, fittingWidth: 120)
        XCTAssertEqual(strip, CGRect(x: 240, y: 52, width: 120, height: 36))
        XCTAssertTrue(picture.contains(strip))
        XCTAssertLessThan(strip.maxY, picture.midY, "never near the bar at the top")
        let wide = InputStripGeometry.strip(in: picture, fittingWidth: 2000)
        XCTAssertEqual(wide.width, 400 - 2 * InputStripGeometry.inset)
        XCTAssertTrue(picture.contains(wide))
        let empty = InputStripGeometry.strip(in: picture, fittingWidth: 0)
        XCTAssertEqual(empty.width, 2 * InputStripGeometry.padding)
        XCTAssertEqual(empty.midX, picture.midX)
    }

    /// [WIN-82] The candidate window's rect is the asked run on the strip,
    /// after the text before it, kept inside the strip's text area.
    func testTheCharacterRectFollowsTheRunOnTheStrip() {
        let strip = CGRect(x: 240, y: 52, width: 120, height: 36)
        let rect = InputStripGeometry.characterRect(strip: strip, prefixWidth: 20, runWidth: 30, lineHeight: 14)
        XCTAssertEqual(rect, CGRect(x: 274, y: 63, width: 30, height: 14))
        let caret = InputStripGeometry.characterRect(strip: strip, prefixWidth: 0, runWidth: 0, lineHeight: 14)
        XCTAssertEqual(caret.minX, strip.minX + InputStripGeometry.padding)
        XCTAssertEqual(caret.width, 0)
        let clipped = InputStripGeometry.characterRect(strip: strip, prefixWidth: 500, runWidth: 50, lineHeight: 99)
        XCTAssertEqual(clipped.minX, strip.maxX - InputStripGeometry.padding)
        XCTAssertEqual(clipped.width, 0)
        XCTAssertEqual(clipped.height, strip.height)
    }
}
