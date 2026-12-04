import UserNotifications
import XCTest
@testable import Contigua

// NOTIFY-24 (docs/specs/notifications.md): a forwarded banner whose title and
// text hold exactly one allowed web link gets an Open link button while the
// phone's actions and Copy code leave room; pressing it opens the link on the
// Mac only — no `notify.action`, no pasteboard, no URL in a record.

final class NotifyLinkTests: XCTestCase {

    // MARK: the scan

    /// [NOTIFY-24] One http or https link in the text or the title is found,
    /// with the punctuation around it trimmed.
    func testOneWebLinkIsFound() {
        XCTAssertEqual(NotifyLink.find(title: "Your order shipped",
                                       text: "Track it at https://example.com/track?id=42.")?.absoluteString,
                       "https://example.com/track?id=42")
        XCTAssertEqual(NotifyLink.find(title: "http://example.org/a", text: "Read this")?.absoluteString,
                       "http://example.org/a")
        XCTAssertEqual(NotifyLink.find(title: nil, text: "(HTTPS://Example.com/x)")?.absoluteString,
                       "HTTPS://Example.com/x")
    }

    /// [NOTIFY-24] The same link in the title and the text is still one link.
    func testTheSameLinkTwiceIsOneLink() {
        XCTAssertEqual(NotifyLink.find(title: "https://example.com/a",
                                       text: "Open https://example.com/a now")?.absoluteString,
                       "https://example.com/a")
    }

    /// [NOTIFY-24] Two different links, in one field or across both, give none.
    func testTwoLinksGiveNone() {
        XCTAssertNil(NotifyLink.find(title: nil, text: "https://a.example https://b.example"))
        XCTAssertNil(NotifyLink.find(title: "https://a.example", text: "or http://b.example"))
    }

    /// [NOTIFY-24] Only http and https are ever candidates: file:, javascript:,
    /// contigua:, intent: and custom schemes are never opened.
    func testOtherSchemesAreNeverLinks() {
        for text in ["file:///etc/passwd", "javascript:alert(1)", "contigua://open?url=https://a.example",
                     "intent://scan#Intent;scheme=zxing;end", "myapp://open", "mailto:a@example.com",
                     "tel:+15551234", "geo:0,0"] {
            XCTAssertNil(NotifyLink.find(title: nil, text: text), text)
        }
    }

    /// [NOTIFY-24] A web-looking word LinkPolicy refuses (no host, a control
    /// character, over 8 KiB) gives none, as does no text at all.
    func testARefusedOrMissingLinkGivesNone() {
        XCTAssertNil(NotifyLink.find(title: nil, text: "see https:// for more"))
        XCTAssertNil(NotifyLink.find(title: nil, text: "https:///path-only"))
        XCTAssertNil(NotifyLink.find(title: nil, text: "https://example.com/\u{7}bell"))
        XCTAssertNil(NotifyLink.find(title: nil, text: "https://example.com/" + String(repeating: "a", count: 9_000)))
        XCTAssertNil(NotifyLink.find(title: nil, text: nil))
        XCTAssertNil(NotifyLink.find(title: "", text: "No link here"))
    }

    /// [NOTIFY-24] A refused link next to an allowed one still counts: two
    /// web words are never narrowed down to one.
    func testARefusedLinkStillCountsTowardsTwo() {
        XCTAssertNil(NotifyLink.find(title: nil, text: "https:// and https://example.com"))
    }

    // MARK: the plan (exhaustive over 0–3 phone actions, code, link)

    /// [NOTIFY-24] Copy code keeps today's rule; Open link joins only while the
    /// phone's actions plus Copy code stay under three.
    func testThePlanIsExhaustive() {
        for actions in 0...3 {
            for code in [false, true] {
                for link in [false, true] {
                    let plan = NotifyBannerExtras.plan(phoneActions: actions, hasCode: code, hasLink: link)
                    XCTAssertEqual(plan.copyCode, code, "Copy code is never crowded out")
                    let room = actions + (code ? 1 : 0) < NotifyBannerExtras.maxActions
                    XCTAssertEqual(plan.openLink, link && room,
                                   "actions=\(actions) code=\(code) link=\(link)")
                }
            }
        }
    }

    /// [NOTIFY-24] The cap's edges, spelled out.
    func testTheThreeActionCap() {
        XCTAssertEqual(NotifyBannerExtras.plan(phoneActions: 2, hasCode: false, hasLink: true),
                       NotifyBannerExtras(copyCode: false, openLink: true))
        XCTAssertEqual(NotifyBannerExtras.plan(phoneActions: 3, hasCode: false, hasLink: true),
                       NotifyBannerExtras(copyCode: false, openLink: false))
        XCTAssertEqual(NotifyBannerExtras.plan(phoneActions: 1, hasCode: true, hasLink: true),
                       NotifyBannerExtras(copyCode: true, openLink: true))
        XCTAssertEqual(NotifyBannerExtras.plan(phoneActions: 2, hasCode: true, hasLink: true),
                       NotifyBannerExtras(copyCode: true, openLink: false))
    }

    // MARK: the category and the response

    /// [NOTIFY-24] Open link is part of the shape's hash and is the banner's
    /// last button, after Copy code.
    func testTheCategoryCarriesOpenLinkLast() throws {
        XCTAssertNotEqual(NotifyCategories.identifier(titles: ["Reply"], reply: true, code: true, link: true),
                          NotifyCategories.identifier(titles: ["Reply"], reply: true, code: true, link: false))
        let registry = NotifyCategoryRegistry()
        let n = PhoneNotification(id: "l1", pkg: "com.chat", when: nil, title: nil, text: nil,
                                  actions: [NotifyActionInfo(i: 0, title: "Mark as read")])
        let id = registry.category(for: n, hasCode: true, hasLink: true)
        let category = try XCTUnwrap(registry.all().first { $0.identifier == id })
        XCTAssertEqual(category.actions.map(\.identifier), ["pd.a.0", "pd.copy", "pd.link"])
        XCTAssertEqual(category.actions.last?.title, "Open link")
        let plain = registry.category(for: n, hasCode: false)
        let plainCategory = try XCTUnwrap(registry.all().first { $0.identifier == plain })
        XCTAssertEqual(plainCategory.actions.map(\.identifier), ["pd.a.0"])
    }

    func testTheOpenLinkResponseParses() {
        XCTAssertEqual(NotifyBannerAction.parse(identifier: "pd.link", text: nil), .openLink)
    }

    // MARK: the press

    private final class FakeCodePasteboard: CodePasteboard {
        var changeCount = 0
        var writes = 0
        func writeConcealed(_ text: String) { writes += 1 }
        func clear() {}
    }

    @MainActor
    private func post(_ center: NotifyCenter, id: String, text: String, actions: Int = 0) {
        let advertised = (0..<actions).map { NotifyActionInfo(i: $0, title: "Action \($0)") }
        center.post(PhoneNotification(id: id, pkg: "com.shop", when: nil, title: "Order",
                                      text: text, actions: advertised),
                    phoneId: "phone-1", phoneName: "Nicky", phonesPaired: 1, labelFor: { _ in nil })
    }

    /// [NOTIFY-24] The press opens the link on the Mac and does nothing else:
    /// no `notify.action`, no pasteboard write, and the record names the id only.
    @MainActor
    func testThePressOpensOnTheMacOnly() throws {
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("notify-link-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let center = NotifyCenter()
        center.log = log
        center.hold = 0
        let pasteboard = FakeCodePasteboard()
        center.copyService = CodeCopy(pasteboard: pasteboard) { _, _ in }
        var opened: [URL] = []
        center.openURL = { opened.append($0) }
        var actions = 0
        center.onAction = { _, _, _ in actions += 1 }
        var clicks = 0
        center.onOpen = { _ in clicks += 1 }

        post(center, id: "o1", text: "Track it at https://example.com/track/secret-token")
        XCTAssertTrue(center.performOpenLink(id: "o1"))
        XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/track/secret-token"])
        XCTAssertEqual(actions, 0, "nothing is sent to the phone")
        XCTAssertEqual(clicks, 0, "it is not the banner's click")
        XCTAssertEqual(pasteboard.writes, 0, "nothing reaches the pasteboard")

        let lines = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(lines.contains("notify post id=o1 "))
        XCTAssertTrue(lines.contains(" link=1"))
        XCTAssertTrue(lines.contains("notify openlink id=o1\n"))
        XCTAssertFalse(lines.contains("example.com"), "no URL in a record")
        XCTAssertFalse(lines.contains("secret-token"))
    }

    /// [NOTIFY-24] No link, two links, or a phone that already used the room:
    /// no Open link, and a press does nothing.
    @MainActor
    func testNoRoomOrNoSingleLinkOffersNothing() throws {
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("notify-link-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let center = NotifyCenter()
        center.log = log
        center.hold = 0
        var opened = 0
        center.openURL = { _ in opened += 1 }

        post(center, id: "n1", text: "See you at noon")
        post(center, id: "n2", text: "https://a.example or https://b.example")
        post(center, id: "n3", text: "https://example.com/x", actions: 3)
        post(center, id: "n4", text: "javascript:alert(1)")
        for id in ["n1", "n2", "n3", "n4", "unknown"] {
            XCTAssertFalse(center.performOpenLink(id: id), id)
        }
        XCTAssertEqual(opened, 0)
        let lines = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(lines.contains(" link=1"))
        XCTAssertFalse(lines.contains("openlink"))
    }
}
