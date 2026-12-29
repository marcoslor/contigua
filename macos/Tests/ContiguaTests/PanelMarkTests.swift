import XCTest
@testable import Contigua

/// [PANEL-33] The mark of the menu bar's card opens the window and closes the card.
@MainActor
final class PanelMarkTests: XCTestCase {
    func testTheMarkOpensTheWindowThenClosesTheCard() {
        var did: [String] = []
        var base = PhoneControlsActions()
        base.openWindow = { did.append("window") }
        base.findApps = { did.append("search") }
        MenuBarContent.wrap(base, onOpenWindow: { did.append("close") }).openWindow()
        XCTAssertEqual(did, ["window", "close"], "and no search takes the keyboard")
    }
}
