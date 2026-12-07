// `page.seen` (docs/PROTOCOL.md "Current webpage" item 7, menus.md MENU-22):
// the push as a value, and the URL rule that decides what Recent Pages keeps.

import XCTest
@testable import ContiguaCore

final class PageSeenTests: XCTestCase {
    func testAPushParsesWithItsTitleAndStream() throws {
        let seen = try XCTUnwrap(PageSeen(message: JSONMessage(raw: [
            "t": "page.seen", "url": "https://example.org/story", "title": "  A story  ", "stream": 3,
        ])))
        XCTAssertEqual(seen, PageSeen(url: "https://example.org/story", title: "A story", stream: 3), "[MENU-22]")
        XCTAssertEqual(seen.validURL, URL(string: "https://example.org/story"))
    }

    func testThePhonesOwnScreenHasNoStreamAndABlankTitleIsNone() throws {
        let seen = try XCTUnwrap(PageSeen(message: JSONMessage(raw: [
            "t": "page.seen", "url": "https://example.org/", "title": "   ",
        ])))
        XCTAssertNil(seen.stream, "[MENU-22] display 0 carries no stream")
        XCTAssertNil(seen.title, "[MENU-22]")
    }

    func testAPushWithoutAURLIsIgnored() {
        XCTAssertNil(PageSeen(message: JSONMessage(raw: ["t": "page.seen"])), "[MENU-22]")
        XCTAssertNil(PageSeen(message: JSONMessage(raw: ["t": "page.seen", "url": 7])), "[MENU-22]")
    }

    func testTheTitleIsCappedLikePageFronts() {
        let seen = PageSeen(url: "https://example.org/", title: String(repeating: "x", count: 300))
        XCTAssertEqual(seen.title?.count, PageFrontReply.maxTitle, "[MENU-22]")
    }

    func testAURLTheMacWouldNotOpenIsNotValid() {
        for raw in ["http://localhost/x", "https://127.0.0.1/", "ftp://example.org/", "javascript:alert(1)", "https://"] {
            XCTAssertNil(PageSeen(url: raw).validURL, "[MENU-22] \(raw)")
        }
        XCTAssertNotNil(PageSeen(url: "http://192.168.1.4/admin").validURL, "[MENU-22] a LAN page is the person's own")
    }
}
