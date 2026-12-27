// The list of the browser's pages in the Mac window (docs/specs/deck.md DECK-43).

import ContiguaCore
import ContiguaWindowHost
import XCTest
@testable import Contigua

final class PageRowTests: XCTestCase {
    private func url(_ string: String) -> URL { URL(string: string)! }

    func testTheFrontPageLeadsAndNoPageComesTwice() {
        let recent = [RecentPage(url: url("https://a.example/1"), title: "One"), RecentPage(url: url("https://b.example/2"), title: "Two")]
        let front = FrontPage(url: url("https://b.example/2"), host: "b.example", title: "Two")
        XCTAssertEqual(PageRow.rows(front: front, recent: recent).map(\.title), ["Two", "One"], "[DECK-43]")
        XCTAssertEqual(PageRow.rows(front: front, recent: recent).map(\.now), [true, false], "[DECK-43]")
        XCTAssertEqual(PageRow.rows(front: nil, recent: recent).map(\.now), [false, false], "[DECK-43]")
        XCTAssertEqual(PageRow.rows(front: nil, recent: []), [], "[DECK-43]")
    }

    func testAPageWithoutATitleIsNamedByWhereItIs() {
        XCTAssertEqual(PageRow(url: url("https://www.example.org/maps/lisbon"), title: nil, now: false).title, "maps/lisbon", "[DECK-43]")
        XCTAssertEqual(PageRow(url: url("https://www.example.org/"), title: nil, now: false).title, "example.org", "[DECK-43]")
        XCTAssertEqual(PageRow(url: url("https://www.example.org/"), title: nil, now: false).host, "example.org", "[DECK-43]")
    }

    func testASiteKeepsItsShapeAndNeverTheCircle() {
        for index in 0..<40 {
            let one = PageRow(url: url("https://site\(index).example/a"), title: nil, now: false)
            let two = PageRow(url: url("https://site\(index).example/b"), title: "B", now: true)
            XCTAssertEqual(one.shape, two.shape, "[DECK-43]")
            XCTAssertNotEqual(one.shape, .circle, "[DECK-43]")
        }
    }
}
