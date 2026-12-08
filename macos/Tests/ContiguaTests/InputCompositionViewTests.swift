// The stream view as an input-method client (VideoLayerView+TextInput.swift):
// what reaches the phone while the person composes, Esc's precedence, the
// direct path the shortcuts and the mapped keys keep, the cancels, and the
// candidate window's anchor on the strip [WIN-82].

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class InputCompositionViewTests: XCTestCase {
    private enum Sent: Equatable {
        case key(KeyEvent)
        case text(String)
        case nav(String)
        case other
    }

    private final class Probe {
        var sent: [Sent] = []
    }

    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    /// A stream view in a window of its own, with a mapper that records what
    /// it sends.
    private func makeView() -> (VideoLayerView, InputMapper, Probe) {
        let view = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 700))
        let window = NSWindow(contentRect: NSRect(x: 200, y: 100, width: 400, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        windows.append(window)
        let mapper = InputMapper(stream: 1)
        let probe = Probe()
        mapper.send = { command in
            switch command {
            case .key(let event): probe.sent.append(.key(event))
            case .text(let text): probe.sent.append(.text(text))
            case .nav(let action): probe.sent.append(.nav(action))
            case .touch, .scroll, .hover, .adjustDensity, .resetDensity: probe.sent.append(.other)
            }
        }
        view.inputMapper = mapper
        return (view, mapper, probe)
    }

    private func key(_ type: NSEvent.EventType, _ keyCode: UInt16, _ characters: String,
                     flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    private func press(_ view: VideoLayerView, _ keyCode: UInt16, _ characters: String,
                       flags: NSEvent.ModifierFlags = []) {
        view.keyDown(with: key(.keyDown, keyCode, characters, flags: flags))
        view.keyUp(with: key(.keyUp, keyCode, characters, flags: flags))
    }

    private func mark(_ view: VideoLayerView, _ text: String) {
        view.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private let notFound = NSRange(location: NSNotFound, length: 0)

    // MARK: Commit

    /// [WIN-82] Marked text shows the strip and sends nothing; the input
    /// method's final text reaches the phone once, by `text` (WIN-80).
    func testTheFinalTextIsCommittedByTheTextMessage() {
        let (view, mapper, probe) = makeView()
        mark(view, "にほんご")
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.preeditText, "にほんご")
        XCTAssertNotNil(view.preeditStrip.superview, "the strip is up")
        mapper.flushText()
        XCTAssertEqual(probe.sent, [], "marked text never reaches the phone")
        view.insertText("日本語", replacementRange: notFound)
        mapper.flushText()
        XCTAssertEqual(probe.sent, [.text("日本語")])
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(view.preeditText)
        XCTAssertNil(view.preeditStrip.superview, "the strip is gone")
    }

    /// [WIN-82] The emoji picker and dictation insert with no key: the text is
    /// committed all the same.
    func testAnInsertWithNoKeyIsCommitted() {
        let (view, mapper, probe) = makeView()
        view.insertText(NSAttributedString(string: "😀"), replacementRange: notFound)
        mapper.flushText()
        XCTAssertEqual(probe.sent, [.text("😀")])
    }

    /// [WIN-82] A plain key types through the input method: its character
    /// reaches the phone once, never twice.
    func testAPlainKeyTypesOnce() {
        let (view, mapper, probe) = makeView()
        press(view, 0, "a")
        mapper.flushText()
        XCTAssertEqual(probe.sent, [.text("a")])
    }

    /// [WIN-82] Press-and-hold: the accent menu replaces the "a" already sent
    /// with one Backspace, then "à".
    func testTheAccentMenuReplacesTheLetterOnThePhone() {
        let (view, mapper, probe) = makeView()
        view.insertText("a", replacementRange: notFound)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
        view.insertText("à", replacementRange: NSRange(location: 0, length: 1))
        mapper.flushText()
        XCTAssertEqual(probe.sent, [.text("a"),
                                    .key(KeyEvent(action: 0, keycode: 67)),
                                    .key(KeyEvent(action: 1, keycode: 67)),
                                    .text("à")])
    }

    // MARK: Esc

    /// [WIN-82] Esc while composing drops the marked text and sends no Back.
    func testEscWhileComposingCancelsAndSendsNoBack() {
        let (view, mapper, probe) = makeView()
        mark(view, "´")
        press(view, 53, "\u{1B}")
        mapper.flushText()
        XCTAssertEqual(probe.sent, [], "no Back, no text")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(view.preeditText)
    }

    /// [WIN-82] Esc while idle is still the phone's Back.
    func testEscWhileIdleIsStillBack() {
        let (view, _, probe) = makeView()
        press(view, 53, "\u{1B}")
        XCTAssertEqual(probe.sent, [.nav("back")])
    }

    // MARK: The direct path

    /// [WIN-82] Idle, the arrows and ⌘ chords keep the direct path: one down
    /// and one up, as before.
    func testShortcutsAndArrowsKeepTheDirectPath() {
        let (view, _, probe) = makeView()
        press(view, 123, "\u{F702}")
        press(view, 17, "t", flags: [.command])
        let ctrl = InputMapper.metaStateCommand
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 21)),
                                    .key(KeyEvent(action: 1, keycode: 21)),
                                    .key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 48, metaState: ctrl))])
    }

    /// [WIN-82] While composing, Return and Delete are the input method's: the
    /// phone gets neither their down nor their up.
    func testAKeyTheInputMethodTookSendsNoDownAndNoUp() {
        let (view, mapper, probe) = makeView()
        mark(view, "にほ")
        press(view, 36, "\r")
        press(view, 51, "\u{7F}")
        mapper.flushText()
        XCTAssertFalse(probe.sent.contains { if case .key = $0 { return true } else { return false } },
                       "no key event: \(probe.sent)")
    }

    /// [WIN-82] A key the input method hands back while idle takes the direct
    /// path once, and its up follows it.
    func testAKeyHandedBackWhileIdleTakesTheDirectPath() {
        let (view, _, probe) = makeView()
        view.inputMethodKey = key(.keyDown, 36, "\r")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.keyUp(with: key(.keyUp, 36, "\r"))
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 66)),
                                    .key(KeyEvent(action: 1, keycode: 66))],
                       "one Return down, once, and its up")
    }

    /// [WIN-82] A key handed back while composing is dropped.
    func testAKeyHandedBackWhileComposingIsDropped() {
        let (view, _, probe) = makeView()
        mark(view, "k")
        view.inputMethodKey = key(.keyDown, 36, "\r")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(probe.sent, [])
        XCTAssertTrue(view.hasMarkedText())
    }

    // MARK: Cancels

    /// [WIN-82] Focus loss drops the marked text unsent.
    func testFocusLossDropsTheMarkedText() {
        let (view, mapper, probe) = makeView()
        mark(view, "にほ")
        view.windowResignedKey()
        mapper.flushText()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(view.preeditText)
        XCTAssertEqual(probe.sent.filter { if case .text = $0 { return true } else { return false } }, [])
    }

    /// [WIN-82] A resize drops the marked text unsent; the same size does not.
    func testAResizeDropsTheMarkedText() {
        let (view, mapper, probe) = makeView()
        mark(view, "にほ")
        view.setFrameSize(view.frame.size)
        XCTAssertTrue(view.hasMarkedText(), "no change of size, no cancel")
        view.setFrameSize(NSSize(width: 500, height: 700))
        mapper.flushText()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(probe.sent, [])
    }

    /// [WIN-82] A close drops it too.
    func testACloseDropsTheMarkedText() {
        let (view, _, probe) = makeView()
        mark(view, "にほ")
        view.releasePicture()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(probe.sent, [])
    }

    /// [WIN-82] A frozen picture (here the link going down) drops the marked
    /// text in a real stream window.
    func testALostLinkDropsTheMarkedText() {
        let fixture = MultiWindowFixture()
        defer { fixture.closeAll() }
        let window = fixture.open()
        let view = window.videoView
        mark(view, "にほ")
        XCTAssertTrue(view.hasMarkedText())
        fixture.manager.linkLost()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(view.preeditText)
        XCTAssertEqual(fixture.session.sent("text").count, 0, "nothing typed into a dead link")
    }

    // MARK: The candidate window's anchor

    /// [WIN-82] The first rect of the marked text lies on the strip, in screen
    /// coordinates, at the picture's bottom edge.
    func testTheFirstRectLiesOnTheStrip() throws {
        let (view, _, _) = makeView()
        let window = try XCTUnwrap(view.window)
        mark(view, "にほん")
        let strip = window.convertToScreen(view.convert(view.preeditStrip.frame, to: nil))
        var actual = NSRange(location: 0, length: 0)
        let rect = view.firstRect(forCharacterRange: NSRange(location: 1, length: 1), actualRange: &actual)
        XCTAssertEqual(actual, NSRange(location: 1, length: 1))
        XCTAssertTrue(strip.insetBy(dx: -0.5, dy: -0.5).contains(rect), "\(rect) on \(strip)")
        XCTAssertGreaterThan(rect.width, 0)
        let picture = window.convertToScreen(view.convert(view.videoRect(), to: nil))
        XCTAssertLessThan(rect.midY, picture.midY, "the strip is at the bottom, never by the bar")
    }
}
