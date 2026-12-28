// The glass over the catch-up page's last line: the one name (DECK-26) and where
// the drop's pill stands (SHARE-27).

import AppKit
import ContiguaCore
import XCTest

@testable import Contigua
@testable import ContiguaWindowHost

@MainActor
final class DeckFootLineTests: XCTestCase {
    private let apps = ["a", "b", "c"].compactMap { AppInfo(json: ["pkg": $0, "label": $0]) }

    /// [DECK-26] One name at a time: the drag's app, then the pointer's, then the keyboard's.
    func testOneAppHasItsNameUp() {
        func named(_ dropped: String?, _ pointed: String?, _ selected: String?) -> Int? {
            DeckFootLine.named(in: apps, dropped: dropped, pointed: pointed) { $0.pkg == selected }
        }
        XCTAssertNil(named(nil, nil, nil))
        XCTAssertEqual(named(nil, nil, "c"), 2)
        XCTAssertEqual(named(nil, "b", "c"), 1)
        XCTAssertEqual(named("a", "b", "c"), 0)
        XCTAssertEqual(named(nil, "gone", "c"), 2, "an app that left the line gives its name up")
        XCTAssertNil(named(nil, "gone", nil))
    }

    /// [SHARE-27] The drop's pill stands over the app it names, whole in the window.
    func testTheDropsPillStandsOverItsApp() {
        func middle(_ aim: CGFloat?, width: CGFloat = 760, pill: CGFloat = 240) -> CGFloat {
            width / 2 + DeckDropTarget.shift(to: aim, width: width, pill: pill)
        }
        XCTAssertEqual(middle(nil), 380)
        XCTAssertEqual(middle(DeckFootLine.centre(of: 4)), DeckFootLine.centre(of: 4))
        XCTAssertEqual(middle(DeckFootLine.centre(of: 0)), 132, "its left edge stays 12 pt inside")
        XCTAssertEqual(middle(750), 628)
        XCTAssertEqual(middle(50, width: 250), 125, "a pill as wide as the window stays in the middle")
    }

    /// [FILES-14] The pill's glass answers the pointer only while it has a button.
    func testAPillWithAButtonAnswersThePointer() {
        let button = GlassPillButton(title: "Cancel", help: "", action: {})
        let pill = GlassPillView(text: "Sending…", showsProgress: true, button: button)
        XCTAssertTrue(pill.answersPointer)
        if #available(macOS 27, *) {
            XCTAssertEqual(pill.value(forKey: "effectIsInteractive") as? Bool, true, "the system still has the property")
        }
        pill.setText("Sent", showsProgress: false)
        XCTAssertFalse(pill.answersPointer)
    }
}
