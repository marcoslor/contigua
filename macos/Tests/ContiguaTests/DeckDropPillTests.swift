// The main window's one drop pill: the hint, then the transfer, then how it ended.

import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

@MainActor
final class DeckDropPillTests: XCTestCase {
    /// [SHARE-11][FILES-14] The hint waits for a transfer's pill to go.
    func testOnePillSaysTheHintOrTheTransfer() {
        let sending = ConnectionController.DeckDrop(line: "Sending a.pdf… 43 %", fraction: 0.43, running: true)
        XCTAssertNil(DeckDropTarget.line(isTargeted: false, phoneName: "Pixel 9", drop: nil))
        XCTAssertNil(DeckDropTarget.line(isTargeted: true, phoneName: "", drop: nil), "no phone, no promise")
        XCTAssertEqual(DeckDropTarget.line(isTargeted: true, phoneName: "Pixel 9", drop: nil), "Drop to send to Pixel 9")
        XCTAssertEqual(DeckDropTarget.line(isTargeted: true, phoneName: "Pixel 9", app: "Maps", drop: nil),
                       "Drop to share with Maps", "[SHARE-27]")
        XCTAssertEqual(DeckDropTarget.line(isTargeted: true, phoneName: "Pixel 9", drop: sending), sending.line)
        XCTAssertEqual(DeckDropTarget.line(isTargeted: false, phoneName: "Pixel 9", drop: sending), sending.line)
    }

    /// [FILES-14] A photo dropped on an app, its picker closed with no pick:
    /// nothing runs, so a window opened afterwards says nothing.
    func testAWindowSaysOnlyWhatRunsNow() {
        func pill(_ sender: FileDropSender.Phase, resolving: Bool = false, deck: Bool = false) -> WindowDropPill? {
            WindowDropPill.of(sender: sender, notice: nil, resolving: resolving, deck: deck)
        }
        XCTAssertNil(pill(.idle, resolving: true, deck: true), "the main window says it")
        XCTAssertNil(pill(.idle, deck: true), "the picker was closed")
        XCTAssertEqual(pill(.idle, resolving: true), .sending("Sending…"))
        XCTAssertNil(pill(.idle))
        XCTAssertEqual(pill(.sending("a.png", fraction: 0.5), deck: true), .sending("Sending a.png… 50 %"))
        XCTAssertEqual(pill(.finished("Saved to Downloads", ok: true)), .outcome("Saved to Downloads"))
    }

    /// [FILES-14] The pill wears the look, and its button reads on it.
    func testTheWindowsPillWearsTheLook() throws {
        let pill = GlassPillView(text: "Sending…", showsProgress: true,
                                 button: GlassPillButton(title: "Cancel", help: "", action: {}))
        XCTAssertEqual(pill.tintColor?.withAlphaComponent(1), CoLook.connected.ground)
        let title = try XCTUnwrap(pill.actionButton).attributedTitle
        XCTAssertEqual(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, CoLook.connected.ground)
    }
}
