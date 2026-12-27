// Phone ▸ Recent Pages' store and titles (docs/specs/menus.md MENU-22): newest
// first, one item per URL, at most 8 per phone, per-phone lists, the clears,
// only URLs the Mac may open, and titles no two the same (MENU-11).

import ContiguaCore
import XCTest

final class RecentPagesTests: XCTestCase {
    private func url(_ string: String) -> URL { URL(string: string)! }

    func testNewestFirstAndOneItemPerURL() {
        var pages = RecentPages()
        XCTAssertTrue(pages.record(url: url("https://a.com/1"), for: "p1"))
        XCTAssertTrue(pages.record(url: url("https://b.com/"), title: "  B  ", for: "p1"))
        XCTAssertTrue(pages.record(url: url("https://a.com/1"), for: "p1"))
        XCTAssertEqual(pages.entries(for: "p1").map(\.url.absoluteString), ["https://a.com/1", "https://b.com/"],
                       "[MENU-22] a URL opened again moves to the top, once")
        XCTAssertEqual(pages.entries(for: "p1").last?.title, "B", "[MENU-22] the title is trimmed")
        pages.record(url: url("https://b.com/"), for: "p1")
        XCTAssertEqual(pages.entries(for: "p1").first?.title, "B", "[MENU-22] a page seen again keeps its name")
    }

    func testTheListIsCappedAndTheMenuShowsItsFirstEight() {
        var pages = RecentPages()
        for n in 1...32 { pages.record(url: url("https://site\(n).com"), for: "p1") }
        let hosts = pages.entries(for: "p1").map { $0.url.host ?? "" }
        XCTAssertEqual(hosts.count, RecentPages.cap, "[MENU-22]")
        XCTAssertEqual(RecentPages.cap, 30, "[MENU-22]")
        XCTAssertEqual(pages.items(for: "p1").map(\.title), hosts.prefix(8).map { $0 }, "[MENU-22] the menu stays short")
        XCTAssertEqual(hosts.first, "site32.com", "[MENU-22] newest first")
        XCTAssertEqual(hosts.last, "site3.com", "[MENU-22] the oldest fell off")
    }

    func testEachPhoneHasItsOwnList() {
        var pages = RecentPages()
        pages.record(url: url("https://a.com"), for: "p1")
        pages.record(url: url("https://b.com"), for: "p2")
        XCTAssertEqual(pages.entries(for: "p1").map(\.url.host), ["a.com"], "[MENU-22]")
        XCTAssertEqual(pages.entries(for: "p2").map(\.url.host), ["b.com"], "[MENU-22]")
        XCTAssertTrue(pages.entries(for: "p3").isEmpty, "[MENU-22]")
    }

    func testClearDropsOnePhoneAndClearAllEveryPhone() {
        var pages = RecentPages()
        pages.record(url: url("https://a.com"), for: "p1")
        pages.record(url: url("https://b.com"), for: "p2")
        pages.clear(for: "p1")
        XCTAssertTrue(pages.entries(for: "p1").isEmpty, "[MENU-22] a disconnect, a forget or Clear Menu")
        XCTAssertEqual(pages.entries(for: "p2").count, 1, "[MENU-22] the other phone keeps its list")
        pages.clearAll()
        XCTAssertEqual(pages, RecentPages(), "[MENU-22]")
    }

    func testOnlyAPageTheMacMayOpenIsKept() {
        var pages = RecentPages()
        for refused in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/x", "mailto:a@b.com",
                        "http://localhost/admin", "http://127.0.0.1:8080/", "https://[::1]/", "contigua://open"] {
            XCTAssertFalse(pages.record(url: url(refused), for: "p1"), "[MENU-22] \(refused)")
        }
        XCTAssertFalse(pages.record(url: url("https://a.com"), for: ""), "[MENU-22] no phone, no list")
        XCTAssertEqual(pages, RecentPages(), "[MENU-22] nothing was kept")
        XCTAssertTrue(pages.record(url: url("http://192.168.1.4/"), for: "p1"), "[MENU-22] a LAN page is fine")
    }

    func testTitlesAreTheHostAndNeverTwoTheSame() {
        XCTAssertEqual(RecentPages.titles(for: [url("https://www.Example.com/a"), url("https://news.org/b")]),
                       ["example.com", "news.org"], "[MENU-22] host-first, lowercased, no www.")
        let sameHost = RecentPages.titles(for: [url("https://example.com/news/today"),
                                                url("https://example.com/"),
                                                url("https://other.org/x")])
        XCTAssertEqual(sameHost, ["example.com/news/today", "example.com", "other.org"],
                       "[MENU-22] [MENU-11] one host: the path tells them apart")
        let samePath = RecentPages.titles(for: [url("https://example.com/s?q=1"), url("https://example.com/s?q=2")])
        XCTAssertEqual(samePath, ["example.com/s?q=1", "example.com/s?q=2"], "[MENU-22] [MENU-11] then the query")
        let sameEverything = RecentPages.titles(for: [url("https://example.com/s"), url("https://example.com/s#a")])
        XCTAssertEqual(sameEverything, ["example.com/s", "example.com/s (2)"], "[MENU-22] [MENU-11] then a number")
    }

    func testLongTitlesAreCappedAndStayUnique() {
        let long = String(repeating: "segment/", count: 12)
        let titles = RecentPages.titles(for: [url("https://example.com/\(long)a"),
                                              url("https://example.com/\(long)b"),
                                              url("https://example.com/\(long)a#x")])
        XCTAssertEqual(Set(titles).count, 3, "[MENU-22] [MENU-11] \(titles)")
        for title in titles {
            XCTAssertLessThanOrEqual(title.count, RecentPages.maxTitle, "[MENU-22] \(title)")
            XCTAssertTrue(title.hasPrefix("example.com/"), "[MENU-22] host-first: \(title)")
        }
        XCTAssertTrue(titles[0].contains("…"), "[MENU-22] a middle ellipsis")
        XCTAssertTrue(titles[2].hasSuffix(" (2)"), "[MENU-22] \(titles[2])")
    }

    func testADecodedLineBreakStaysOneLine() {
        let titles = RecentPages.titles(for: [url("https://example.com/a%0Ab"), url("https://example.com/c")])
        XCTAssertEqual(titles.first, "example.com/a b", "[MENU-22]")
    }

    func testItemsCarryTheTitleAndTheURL() {
        var pages = RecentPages()
        pages.record(url: url("https://a.com/x"), for: "p1")
        XCTAssertEqual(pages.items(for: "p1"), [RecentPageItem(title: "a.com", url: url("https://a.com/x"))],
                       "[MENU-22]")
        XCTAssertTrue(pages.items(for: "p2").isEmpty, "[MENU-22]")
    }
}
