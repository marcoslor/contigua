// The main window's one drop pill: the hint, then the transfer, then how it ended.

import XCTest
@testable import Contigua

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
        XCTAssertEqual(DeckDropTarget.line(isTargeted: false, phoneName: "Pixel 9", photo: true, drop: nil),
                       "Drop on an app to share", "[PHOTOS-13]")
        XCTAssertEqual(DeckDropTarget.line(isTargeted: true, phoneName: "Pixel 9", app: "Maps", photo: true, drop: nil),
                       "Drop to share with Maps", "[PHOTOS-13]")
        XCTAssertEqual(DeckDropTarget.line(isTargeted: true, phoneName: "Pixel 9", drop: sending), sending.line)
        XCTAssertEqual(DeckDropTarget.line(isTargeted: false, phoneName: "Pixel 9", drop: sending), sending.line)
    }
}
