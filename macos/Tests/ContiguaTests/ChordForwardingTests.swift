// Unmapped ⌘ and ⌃ chords in a stream window (WIN-15, MENU-15): the menu bar
// takes Contigua's own first, the shortcut table's chords stay on the Mac, and
// every other mappable chord reaches the phone's app as a Ctrl chord, down and
// up with the same keycode and meta.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class ChordForwardingTests: XCTestCase {

    private enum Sent: Equatable {
        case key(KeyEvent)
        case nav(String)
        case other
    }

    private let ctrl = InputMapper.metaStateCommand
    private let ctrlShift = InputMapper.metaStateCommand | InputMapper.metaStateShift

    private func keyEvent(_ type: NSEvent.EventType, _ keyCode: UInt16, _ characters: String,
                          flags: NSEvent.ModifierFlags = [], isARepeat: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: keyCode)!
    }

    private func keyEvent(_ keyCode: UInt16, _ characters: String,
                          flags: NSEvent.ModifierFlags = [], isARepeat: Bool = false) -> NSEvent {
        keyEvent(.keyDown, keyCode, characters, flags: flags, isARepeat: isARepeat)
    }

    /// A mapper whose menu takes the chords in `menuTakes` (by the key typed),
    /// with what it sent and how often the menu was asked.
    private final class Probe {
        var sent: [Sent] = []
        var menuAsked: [String] = []
        var frozen = false
    }

    private func mapper(menuTakes: Set<String> = []) -> (InputMapper, Probe) {
        let mapper = InputMapper(stream: 1)
        let probe = Probe()
        mapper.inputSuspended = { probe.frozen }
        mapper.menuKeyEquivalent = { event in
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            probe.menuAsked.append(typed)
            return menuTakes.contains(typed)
        }
        mapper.send = { command in
            switch command {
            case .key(let event): probe.sent.append(.key(event))
            case .nav(let action): probe.sent.append(.nav(action))
            case .touch, .scroll, .hover, .text, .adjustDensity, .resetDensity: probe.sent.append(.other)
            }
        }
        return (mapper, probe)
    }

    private func press(_ map: InputMapper, _ keyCode: UInt16, _ characters: String,
                       flags: NSEvent.ModifierFlags, releaseFlags: NSEvent.ModifierFlags? = nil) {
        map.keyDown(keyEvent(.keyDown, keyCode, characters, flags: flags))
        map.keyUp(keyEvent(.keyUp, keyCode, characters, flags: releaseFlags ?? flags))
    }

    // MARK: The phone's chords

    func testAnUnmappedCommandChordReachesTheAppAsCtrl_WIN15() {
        let (map, probe) = mapper()
        press(map, 17, "t", flags: [.command])  // ⌘T: a browser's new tab
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 48, metaState: ctrl))],
                       "[WIN-15] ⌘T is Ctrl+T on the phone, one down and one up")
    }

    func testControlChordsReachTheTerminalAndTheEditor_WIN15() {
        let (map, probe) = mapper()
        press(map, 8, "c", flags: [.control])   // ⌃C
        press(map, 2, "d", flags: [.control])   // ⌃D
        press(map, 6, "z", flags: [.control])   // ⌃Z
        XCTAssertEqual(probe.sent, [
            .key(KeyEvent(action: 0, keycode: 31, metaState: ctrl)), .key(KeyEvent(action: 1, keycode: 31, metaState: ctrl)),
            .key(KeyEvent(action: 0, keycode: 32, metaState: ctrl)), .key(KeyEvent(action: 1, keycode: 32, metaState: ctrl)),
            .key(KeyEvent(action: 0, keycode: 54, metaState: ctrl)), .key(KeyEvent(action: 1, keycode: 54, metaState: ctrl)),
        ], "[WIN-15] ⌃C, ⌃D and ⌃Z were dropped before; they are the phone's Ctrl chords")
    }

    func testShiftIsKeptOnAForwardedChord_WIN15() {
        let (map, probe) = mapper()
        press(map, 5, "G", flags: [.command, .shift])  // ⇧⌘G
        press(map, 6, "Z", flags: [.control, .shift])  // ⌃⇧Z
        XCTAssertEqual(probe.sent, [
            .key(KeyEvent(action: 0, keycode: 35, metaState: ctrlShift)),
            .key(KeyEvent(action: 1, keycode: 35, metaState: ctrlShift)),
            .key(KeyEvent(action: 0, keycode: 54, metaState: ctrlShift)),
            .key(KeyEvent(action: 1, keycode: 54, metaState: ctrlShift)),
        ])
    }

    func testDigitsPunctuationAndTheNonPrintableKeysForward_WIN15() {
        let (map, probe) = mapper()
        map.keyDown(keyEvent(18, "1", flags: [.command]))           // ⌘1: a browser's first tab
        map.keyDown(keyEvent(44, "/", flags: [.control]))           // ⌃/
        map.keyDown(keyEvent(123, "\u{F702}", flags: [.command]))   // ⌘←
        map.keyDown(keyEvent(51, "\u{7F}", flags: [.command]))      // ⌘Delete
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 8, metaState: ctrl)),
                                    .key(KeyEvent(action: 0, keycode: 76, metaState: ctrl)),
                                    .key(KeyEvent(action: 0, keycode: 21, metaState: ctrl)),
                                    .key(KeyEvent(action: 0, keycode: 67, metaState: ctrl))])
    }

    /// A ⌘← release sends the Ctrl+Left up it pressed, never a bare Left up.
    func testTheReleaseSendsTheSameKeyEvenAfterCommandIsLetGo_WIN15() {
        let (map, probe) = mapper()
        press(map, 123, "\u{F702}", flags: [.command], releaseFlags: [])
        press(map, 17, "t", flags: [.command], releaseFlags: [])
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 21, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 21, metaState: ctrl)),
                                    .key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 48, metaState: ctrl))])
    }

    func testAHeldChordRepeatsItsDownAndAsksTheMenuOnce_WIN15() {
        let (map, probe) = mapper()
        map.keyDown(keyEvent(17, "t", flags: [.command]))
        map.keyDown(keyEvent(17, "t", flags: [.command], isARepeat: true))
        map.keyUp(keyEvent(.keyUp, 17, "t", flags: [.command]))
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 48, metaState: ctrl))])
        XCTAssertEqual(probe.menuAsked, ["t"], "the menu is asked on the press, not on its repeats")
    }

    // MARK: The menu's chords

    func testTheMenuTakesItsChordsFirst_MENU15() {
        let (map, probe) = mapper(menuTakes: ["t", "c"])
        press(map, 17, "t", flags: [.command])   // a menu item with ⌘T
        press(map, 8, "c", flags: [.control])    // a menu item with ⌃C
        XCTAssertEqual(probe.sent, [], "[MENU-15] a chord the menu takes never reaches the phone, down or up")
        XCTAssertEqual(probe.menuAsked, ["t", "c"])
        press(map, 15, "r", flags: [.command])   // no item takes ⌘R
        XCTAssertEqual(probe.menuAsked, ["t", "c", "r"], "[MENU-15] the menu is asked before the phone")
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 46, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 46, metaState: ctrl))])
    }

    // MARK: The Mac's chords

    /// The table's chords stay Contigua's even when no enabled item takes
    /// them (a disabled New Window, a window-scoped key).
    func testTheShortcutTablesChordsStayOnTheMac_WIN15() {
        let (map, probe) = mapper()
        let local: [(UInt16, String, NSEvent.ModifierFlags)] = [
            (13, "w", [.command]), (46, "m", [.command]), (12, "q", [.command]), (43, ",", [.command]),
            (4, "h", [.command]), (45, "n", [.command]), (50, "`", [.command]), (35, "p", [.command]),
            (40, "k", [.command]), (17, "T", [.command, .shift]), (45, "N", [.command, .shift]),
        ]
        for (code, characters, flags) in local {
            press(map, code, characters, flags: flags)
        }
        XCTAssertEqual(probe.sent, [], "[WIN-15] the table's chords send nothing to the phone")
    }

    func testControlTabControlCommandAndOptionChordsStayOnTheMac_WIN15() {
        let (map, probe) = mapper()
        press(map, 48, "\t", flags: [.control])              // ⌃Tab: the bar's key
        press(map, 3, "f", flags: [.control, .command])      // ⌃⌘F: full screen
        press(map, 17, "t", flags: [.option, .command])      // ⌥⌘T
        press(map, 8, "c", flags: [.option, .control])       // ⌃⌥C
        XCTAssertEqual(probe.sent, [], "[WIN-15] ⌃Tab, ⌃⌘ and ⌥ chords never reach the phone")
        XCTAssertTrue(probe.menuAsked.contains("f"), "⌃⌘F is still the menu's to take")
    }

    func testAnUnmappedKeySendsNothing_WIN15() {
        let (map, probe) = mapper()
        press(map, 96, "\u{F708}", flags: [.command])  // ⌘F5
        press(map, 122, "\u{F704}", flags: [.control]) // ⌃F1
        XCTAssertEqual(probe.sent, [])
    }

    // MARK: Unchanged keys

    func testThePhonesEditKeysAndBackAreUnchanged_WIN15() {
        let (map, probe) = mapper()
        press(map, 8, "c", flags: [.command])
        map.keyDown(keyEvent(33, "[", flags: [.command]))
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 31, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 31, metaState: ctrl)),
                                    .nav("back")])
        XCTAssertEqual(probe.menuAsked, [], "the edit keys and Back keep their own path")
    }

    // MARK: Frozen

    /// Entering a frozen mode releases a chord still down (Live Text, a cover),
    /// and a frozen picture forwards nothing.
    func testAFrozenModeReleasesAHeldChordAndForwardsNothing_WIN15() {
        let (map, probe) = mapper()
        map.keyDown(keyEvent(17, "t", flags: [.command]))
        probe.frozen = true
        map.dropPendingInput()
        map.keyUp(keyEvent(.keyUp, 17, "t", flags: [.command]))
        press(map, 8, "c", flags: [.control])
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 48, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 48, metaState: ctrl))],
                       "one release when the mode starts, then nothing")
    }

    // MARK: The pure rule

    func testTheChordRule_WIN15() {
        XCTAssertEqual(InputMapper.chordKey(keyCode: 17, characters: "t", flags: [.command]),
                       KeyEvent(action: 0, keycode: 48, metaState: ctrl))
        XCTAssertEqual(InputMapper.chordKey(keyCode: 17, characters: "t", flags: [.control]),
                       KeyEvent(action: 0, keycode: 48, metaState: ctrl), "⌘T and ⌃T are one chord")
        XCTAssertNil(InputMapper.chordKey(keyCode: 17, characters: "t", flags: []), "no modifier is no chord")
        XCTAssertNil(InputMapper.chordKey(keyCode: 48, characters: "\t", flags: [.control]))
        XCTAssertNil(InputMapper.chordKey(keyCode: 3, characters: "f", flags: [.control, .command]))
        XCTAssertNil(InputMapper.chordKey(keyCode: 29, characters: "0", flags: [.command]), "⌘0 is density")
        XCTAssertEqual(InputMapper.chordKey(keyCode: 29, characters: "0", flags: [.control]),
                       KeyEvent(action: 0, keycode: 7, metaState: ctrl), "⌃0 is the phone's")
        XCTAssertEqual(InputMapper.chordKeyMap.count, 26 + 10 + 8 + InputMapper.keyMap.count)
    }

    // MARK: ⌘C with sharing off (SHARE-27)

    func testCommandCTakenAsAPullSendsNoKeyDownOrUp_SHARE27() {
        let (map, probe) = mapper()
        var asked = 0
        map.onCopy = { asked += 1; return true }
        map.keyDown(keyEvent(.keyDown, 8, "c", flags: [.command]))
        map.keyDown(keyEvent(.keyDown, 8, "c", flags: [.command], isARepeat: true))
        map.keyUp(keyEvent(.keyUp, 8, "c", flags: [.command]))
        XCTAssertEqual(probe.sent, [], "[SHARE-27] the phone presses Ctrl+C itself for a pull")
        XCTAssertEqual(asked, 1, "a held ⌘C asked for one pull")
    }

    func testCommandCNotTakenIsStillCtrlC_WIN15() {
        let (map, probe) = mapper()
        map.onCopy = { false }
        press(map, 8, "c", flags: [.command])
        XCTAssertEqual(probe.sent, [.key(KeyEvent(action: 0, keycode: 31, metaState: ctrl)),
                                    .key(KeyEvent(action: 1, keycode: 31, metaState: ctrl))],
                       "[WIN-15] with sharing on, ⌘C is Ctrl+C and the sync brings the copy")
    }
}
