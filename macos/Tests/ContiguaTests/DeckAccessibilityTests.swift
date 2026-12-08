// The Deck's accessibility and keyboard conventions (CONV-MAC-06, CONV-MAC-21,
// CONV-MAC-22, CONV-MAC-23; DECK-29): Reduce Motion reaches every animation and
// the menu-bar card's fade, a tile says whether it is selected and what its
// section means, a banner is spoken once, and the ⌘1–⌘9 keys are discoverable
// from the tiles themselves.

import SwiftUI
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class DeckAccessibilityTests: XCTestCase {
    override func tearDown() {
        Motion.overrideFull = false
        super.tearDown()
    }

    /// [CONV-MAC-22] One rule removes every animation: a SwiftUI animation
    /// becomes nil, the menu-bar card's 0.12 s fade becomes 0 s, and the test
    /// hook (`--debug-motion full`) turns the shortened motion back on.
    func testReduceMotionMakesEveryAnimationInstant() {
        Motion.overrideFull = false
        XCTAssertTrue(Motion.reduce(system: true))
        XCTAssertFalse(Motion.reduce(system: false))
        XCTAssertNil(Motion.animation(.smooth(duration: 0.3), system: true))
        XCTAssertNotNil(Motion.animation(.smooth(duration: 0.3), system: false))

        XCTAssertEqual(MenuBarController.panelFadeDuration, 0.12, accuracy: 0.0001)
        XCTAssertEqual(Motion.duration(MenuBarController.panelFadeDuration, system: true), 0)
        XCTAssertEqual(Motion.duration(MenuBarController.panelFadeDuration, system: false),
                       MenuBarController.panelFadeDuration)

        Motion.overrideFull = true
        XCTAssertNotNil(Motion.animation(.smooth(duration: 0.3), system: true),
                        "the test hook keeps the motion the VM's guest setting shortens")
        XCTAssertEqual(Motion.duration(MenuBarController.panelFadeDuration, system: true),
                       MenuBarController.panelFadeDuration)
    }

    /// [CONV-MAC-21][CONV-MAC-23] A tile's section is words, never colour
    /// alone, and the view attaches the selected trait and that value.
    func testTheDeckTilesSayTheirSelectionAndStatus() throws {
        XCTAssertNil(DeckTileStatus.value(openOnMac: false, pinned: false))
        XCTAssertEqual(DeckTileStatus.value(openOnMac: true, pinned: false), "Open on this Mac")
        XCTAssertEqual(DeckTileStatus.value(openOnMac: false, pinned: true), "Pinned")
        XCTAssertEqual(DeckTileStatus.value(openOnMac: true, pinned: true),
                       "Open on this Mac, Pinned",
                       "an app with a window open and a pin says both, in section order")

        let source = try deckViewsSource()
        XCTAssertTrue(source.contains(".accessibilityAddTraits(selected ? .isSelected"),
                      "the selected tile does not carry the selected trait")
        XCTAssertTrue(source.contains(".accessibilityValue(statusValue"),
                      "the tile does not carry its section as a VoiceOver value")
    }

    /// [CONV-MAC-23] The Deck's banner is announced once, carries its detail,
    /// is not repeated inside the throttle's window, and is said again when the
    /// same problem comes back after the banner left.
    func testTheDeckBannerIsAnnouncedOnceAndThrottled() {
        var clock = Date(timeIntervalSince1970: 1_000)
        var spoken: [String] = []
        let announcer = BannerAnnouncer(post: { spoken.append($0) }, now: { clock })

        let offline = Banner(text: "Offline.", detail: "Last seen 14:32.")
        XCTAssertEqual(BannerAnnouncer.announcement(for: offline), "Offline. Last seen 14:32.")
        XCTAssertEqual(announcer.update(offline), "Offline. Last seen 14:32.")
        XCTAssertEqual(spoken, ["Offline. Last seen 14:32."])

        clock = clock.addingTimeInterval(0.5)
        XCTAssertNil(announcer.update(offline), "the same words talked twice inside the throttle")
        XCTAssertEqual(spoken.count, 1)

        // A different banner is news and is said at once.
        let busy = Banner(text: "The phone is still taking a file.")
        XCTAssertEqual(announcer.update(busy), Optional(busy.text))
        XCTAssertEqual(spoken, ["Offline. Last seen 14:32.", busy.text])

        // The banner leaving re-arms the same words.
        XCTAssertNil(announcer.update(nil))
        XCTAssertEqual(announcer.update(offline), "Offline. Last seen 14:32.")
        XCTAssertEqual(spoken.count, 3)

        // Identical words are allowed again once the window has passed.
        clock = clock.addingTimeInterval(BannerAnnouncer.minimumInterval)
        XCTAssertEqual(announcer.update(offline), "Offline. Last seen 14:32.")
        XCTAssertEqual(spoken.count, 4)
    }

    /// [DECK-29][CONV-MAC-06] The first nine visible tiles in reading order
    /// name their key in the help tag and the VoiceOver hint; the tenth tile
    /// and every tile while the Deck is offline name none.
    func testTheShortcutCueNamesOnlyTheFirstNineOnlineTiles() throws {
        var apps: [AppInfo] = []
        for index in 0..<12 {
            apps.append(try XCTUnwrap(AppInfo(json: ["pkg": "com.example.app\(index)",
                                                     "label": "App \(index)"])))
        }
        let cells = apps.map { DeckPageCell(section: .allApps, app: $0) }

        let online = DeckShortcutCue.digits(cells: cells, online: true)
        XCTAssertEqual(online.count, DeckShortcutCue.count)
        for index in 0..<DeckShortcutCue.count {
            XCTAssertEqual(online[cells[index].id], Optional(index + 1))
        }
        XCTAssertNil(online[cells[DeckShortcutCue.count].id], "the tenth tile named a key")
        XCTAssertNil(DeckShortcutCue.digit(index: DeckShortcutCue.count, online: true))

        XCTAssertTrue(DeckShortcutCue.digits(cells: cells, online: false).isEmpty,
                      "an offline page offered a key")
        XCTAssertNil(DeckShortcutCue.digit(index: 0, online: false))

        XCTAssertEqual(DeckShortcutCue.help(label: "Maps", truncated: nil, digit: 1),
                       "Maps · ⌘1")
        XCTAssertEqual(DeckShortcutCue.help(label: "Maps", truncated: "Google Maps", digit: 2),
                       "Google Maps · ⌘2",
                       "a truncated name keeps its full name before the key (DECK-3)")
        XCTAssertEqual(DeckShortcutCue.help(label: "Maps", truncated: "Google Maps", digit: nil),
                       "Google Maps")
        XCTAssertNil(DeckShortcutCue.help(label: "Maps", truncated: nil, digit: nil))
        XCTAssertEqual(DeckShortcutCue.voiceOverHint(9), "Press ⌘9 to open this app.")
        XCTAssertNil(DeckShortcutCue.voiceOverHint(nil))
    }

    private func deckViewsSource() throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Contigua/DeckViews.swift"), encoding: .utf8)
    }
}
