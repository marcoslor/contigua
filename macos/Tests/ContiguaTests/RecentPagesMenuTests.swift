// Phone ▸ Recent Pages (docs/specs/menus.md MENU-22): the submenu's rows empty
// and populated, the snapshot that carries them (MENU-17), the marks and the
// cleanup on its shape (MENU-11, MENU-S4), and the controller against a fake
// phone: each route that opens a phone page records it, a page the phone saw
// (`page.seen`) records without opening, a pick opens through the same opener
// with nothing sent, and Clear Menu, a session's end and a forget drop the list.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class RecentPagesMenuTests: XCTestCase {
    private func url(_ string: String) -> URL { URL(string: string)! }

    // MARK: - The rows

    func testAnEmptyListReadsNoRecentPagesThenADisabledClearMenu() {
        XCTAssertEqual(MenuModel.recentRows([]), [.empty, .separator, .clear(enabled: false)], "[MENU-22]")
    }

    func testAListReadsItsPagesThenClearMenu() {
        let items = [RecentPageItem(title: "a.com", url: url("https://a.com")),
                     RecentPageItem(title: "b.com", url: url("https://b.com"))]
        XCTAssertEqual(MenuModel.recentRows(items),
                       [.page(items[0]), .page(items[1]), .separator, .clear(enabled: true)], "[MENU-22]")
    }

    func testTheRowsNeverLeaveASeparatorForTheCleanup() {
        for items in [[], [RecentPageItem(title: "a.com", url: url("https://a.com"))]] {
            let rows = MenuModel.recentRows(items).map { row -> MenuCleanup.Item in
                switch row {
                case .page(let item): return MenuCleanup.Item(title: item.title)
                case .empty: return MenuCleanup.Item(title: RecentPages.emptyTitle)
                case .separator: return MenuCleanup.Item(title: "", isSeparator: true)
                case .clear: return MenuCleanup.Item(title: RecentPages.clearTitle)
                }
            }
            let phone = [MenuCleanup.Item(title: "Open Page on Mac"),
                         MenuCleanup.Item(title: RecentPages.menuTitle, children: rows),
                         MenuCleanup.Item(title: "Paste from Phone")]
            XCTAssertEqual(MenuCleanup.removals(menu: "Phone", items: phone), [],
                           "[MENU-22] [MENU-11] a clean submenu has nothing to remove")
            XCTAssertNotEqual(rows.first?.isSeparator, true, "[MENU-11] no leading separator")
            XCTAssertNotEqual(rows.last?.isSeparator, true, "[MENU-11] no trailing separator")
        }
    }

    // MARK: - The snapshot (MENU-17)

    func testTheSnapshotChangesOnlyWhenThePagesDo() {
        var gate = MenuSnapshotGate()
        var snapshot = MenuSnapshot()
        gate.begin(from: snapshot)
        XCTAssertNil(gate.update(snapshot), "[MENU-17] the same pages rebuild nothing")
        snapshot.recentPages = [RecentPageItem(title: "a.com", url: url("https://a.com"))]
        _ = gate.tracking(true)
        XCTAssertNil(gate.update(snapshot), "[MENU-22] [MENU-17] no rebuild while a menu tracks")
        XCTAssertEqual(gate.tracking(false)?.recentPages.map(\.title), ["a.com"],
                       "[MENU-22] [MENU-17] the new page lands when the menu closes")
    }

    // MARK: - The marks (MENU-S4)

    private func phoneItems(_ rows: [String]) -> [MenuMarks.Item] {
        [MenuMarks.Item(title: MenuModel.openPageTitle),
         MenuMarks.Item(title: RecentPages.menuTitle, children: rows.map {
             $0 == "—" ? MenuMarks.Item(title: "", isSeparator: true) : MenuMarks.Item(title: $0)
         }),
         MenuMarks.Item(title: PasteFromPhoneCopy.title)]
    }

    func testTheMarksKeepTheEmptyRowDisabledAndClearMenuFollowingTheList() {
        let empty = MenuMarks.phoneEdits(items: phoneItems([RecentPages.emptyTitle, "—", RecentPages.clearTitle]),
                                         phone: PhoneControlsState(), stream: StreamMenuState())
        XCTAssertTrue(empty.contains(.enable([RecentPages.menuTitle, RecentPages.emptyTitle], false)), "[MENU-22]")
        XCTAssertTrue(empty.contains(.enable([RecentPages.menuTitle, RecentPages.clearTitle], false)),
                      "[MENU-22] [MENU-S4] nothing to clear: disabled, not hidden")
        let full = MenuMarks.phoneEdits(items: phoneItems(["a.com", "—", RecentPages.clearTitle]),
                                        phone: PhoneControlsState(), stream: StreamMenuState())
        XCTAssertTrue(full.contains(.enable([RecentPages.menuTitle, RecentPages.clearTitle], true)), "[MENU-22]")
        let touched = full.contains { edit in
            guard case .enable(let path, _) = edit else { return false }
            return path.last == "a.com"
        }
        XCTAssertFalse(touched, "[MENU-22] a page item is SwiftUI's, enabled")
    }

    // MARK: - The controller against a fake phone

    private var server: FakeServer?
    private var received: [JSONMessage] = []
    private var shareLog: URL?

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func phone(_ json: [String: Any]) {
        server?.accepted.first?.sendJSON(json)
    }

    private func online() throws -> ConnectionController {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-recent")
        // The share opener records instead of launching a browser (e2e's hook).
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("recent-share-\(UUID().uuidString).log")
        shareLog = log
        addTeardownBlock { try? FileManager.default.removeItem(at: log) }
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua", "--share-log", log.path]),
                                              profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        controller.panelPageInterval = 3600
        let server = try FakeServer(trustingClientPem: controller.identity.certPem)
        let brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] _, frame in
            guard frame.messageType == .json,
                  let message = JSONFrame.decode(payload: frame.payload) else { return }
            self?.received.append(message)
        }
        self.server = server
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.shutdown()
                server.stop()
            }
        }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")
        return controller
    }

    func testOpenPageOnMacRecordsAndAPickOpensWithNothingSent() throws {
        let controller = try online()
        var opened: [URL] = []
        controller.windows.openPage = { opened.append($0) }
        XCTAssertTrue(controller.recentPageItems.isEmpty, "[MENU-22] empty until a page opens")

        // The browser window's capsule and ⌥⌘O open through this one route.
        controller.windows.openPhonePage(url("https://example.com/a"))
        controller.windows.openPhonePage(url("https://news.org/"))
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["news.org", "example.com"], "[MENU-22] newest first")

        // A pick opens the page through the same opener, moves it to the top,
        // and sends the phone nothing (MENU-16).
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let sent = received.count
        controller.openRecentPage(url("https://example.com/a"))
        XCTAssertEqual(opened.last, url("https://example.com/a"), "[MENU-22] the pick went to the Mac's browser")
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["example.com", "news.org"], "[MENU-22] to the top")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(received.count, sent, "[MENU-22] [MENU-16] a pick sends nothing to the phone")

        // A URL that is not in the list opens nothing.
        controller.openRecentPage(url("https://elsewhere.net"))
        XCTAssertEqual(opened.count, 3, "[MENU-22] only the list's pages open")

        // Clear Menu empties the phone in use's list.
        controller.clearRecentPages()
        XCTAssertTrue(controller.recentPageItems.isEmpty, "[MENU-22] Clear Menu")
        XCTAssertEqual(received.count, sent, "[MENU-22] Clear Menu sends nothing")
    }

    func testASendToMacLinkRecordsAndAHeldBackOneDoesNot() throws {
        let controller = try online()
        phone(["t": "share.text", "text": "https://shared.example.com/article"])
        XCTAssertTrue(spin { !controller.recentPageItems.isEmpty }, "[MENU-22] [SHARE-4] the link was not recorded")
        XCTAssertEqual(controller.recentPageItems.map(\.url), [url("https://shared.example.com/article")])
        // Inside the open-rate window the link is held back, not opened.
        phone(["t": "share.text", "text": "https://held.example.com/"])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        XCTAssertEqual(controller.recentPageItems.count, 1, "[MENU-22] a held-back link was not opened")
        // Plain text is never a page.
        phone(["t": "share.text", "text": "hello there"])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(controller.recentPageItems.count, 1, "[MENU-22]")
    }

    func testThePanelsPageRowRecords() throws {
        let controller = try online()
        var opened: [URL] = []
        controller.windows.openPage = { opened.append($0) }
        phone(["t": "apps", "apps": [["pkg": "org.example.browser", "label": "Browser", "browser": true]]])
        XCTAssertTrue(spin { controller.apps.count == 1 }, "the app list never arrived")
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.status?.locked == false && controller.pageReadingEnabled })
        controller.beginPanelFrontWatch()
        XCTAssertTrue(spin { self.received.contains { $0.t == "task.front" } }, "the card never asked task.front")
        let front = try XCTUnwrap(received.last { $0.t == "task.front" }?.int("seq"))
        phone(["t": "task.front", "seq": front, "pkg": "org.example.browser"])
        XCTAssertTrue(spin { self.received.contains { $0.t == "page.front" } }, "the card never asked page.front")
        let seq = try XCTUnwrap(received.last { $0.t == "page.front" }?.int("seq"))
        phone(["t": "page.front", "seq": seq, "ok": true, "exact": true,
               "url": "https://www.docs.example.org/guide", "title": "Guide"])
        XCTAssertTrue(spin { controller.frontPage != nil }, "the reply was not taken")
        controller.openFrontPage()
        controller.endPanelFrontWatch()
        XCTAssertEqual(opened, [url("https://www.docs.example.org/guide")], "[PANEL-31]")
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["docs.example.org"], "[MENU-22] [PANEL-30]")
        let id = try XCTUnwrap(controller.currentId)
        XCTAssertEqual(controller.recentPages.entries(for: id).first?.title, "Guide", "[MENU-22] the title is kept")
    }

    func testAPageSeenOnThePhoneRecordsWithNothingOpenedOrSent() throws {
        let controller = try online()
        var opened: [URL] = []
        controller.windows.openPage = { opened.append($0) }
        let id = try XCTUnwrap(controller.currentId)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let sent = received.count
        phone(["t": "page.seen", "url": "https://www.example.org/story", "title": "Story"])
        XCTAssertTrue(spin { !controller.recentPageItems.isEmpty }, "[MENU-22] [SHARE-26] page.seen was not recorded")
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["example.org"], "[MENU-22]")
        XCTAssertEqual(controller.recentPages.entries(for: id).first?.title, "Story", "[MENU-22] the title is kept")
        // A streamed window's page joins the same list, newest first.
        phone(["t": "page.seen", "url": "https://docs.example.net/guide", "stream": 2])
        XCTAssertTrue(spin { controller.recentPageItems.count == 2 }, "[MENU-22] the stream's page was not recorded")
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["docs.example.net", "example.org"], "[MENU-22]")
        // The same page again moves to the top, never twice.
        phone(["t": "page.seen", "url": "https://www.example.org/story"])
        XCTAssertTrue(spin { controller.recentPageItems.first?.title == "example.org" }, "[MENU-22]")
        XCTAssertEqual(controller.recentPageItems.count, 2, "[MENU-22] one item per URL")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(opened.isEmpty, "[MENU-22] a page seen on the phone never opens by itself")
        XCTAssertEqual(received.count, sent, "[MENU-22] recording sends nothing to the phone")
    }

    /// [DECK-43] The Mac window's button and list follow what the phone saw.
    func testTheWindowListsWhatThePhoneSaw() throws {
        let controller = try online()
        var opened: [URL] = []
        controller.windows.openPage = { opened.append($0) }
        XCTAssertFalse(controller.showsPages, "[DECK-43] the switch is off and there is nothing to show")
        phone(["t": "page.seen", "url": "https://docs.example.net/guide"])
        phone(["t": "page.seen", "url": "https://www.example.org/story", "title": "Story"])
        XCTAssertTrue(spin { controller.pageRows.count == 2 }, "[DECK-43]")
        XCTAssertTrue(controller.showsPages, "[DECK-43]")
        XCTAssertEqual(controller.pageRows.map(\.title), ["Story", "guide"], "[DECK-43]")
        controller.openPageRow(controller.pageRows[1])
        XCTAssertEqual(opened.map(\.absoluteString), ["https://docs.example.net/guide"], "[DECK-43]")
        XCTAssertEqual(controller.pageRows.map(\.title), ["guide", "Story"], "[DECK-43] the opened one is the newest")
        controller.clearRecentPages()
        XCTAssertTrue(controller.pageRows.isEmpty, "[DECK-43]")
        XCTAssertFalse(controller.showsPages, "[DECK-43]")
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.showsPages }, "[DECK-43] with the switch on the button stays")
    }

    func testAPageSeenTheMacWouldNotOpenIsNotRecorded() throws {
        let controller = try online()
        controller.windows.openPage = { _ in }
        for url in ["http://localhost:8080/x", "https://127.0.0.1/", "ftp://example.org/file", "not a url"] {
            phone(["t": "page.seen", "url": url])
        }
        phone(["t": "page.seen"])
        phone(["t": "page.seen", "url": "https://ok.example.org/"])
        XCTAssertTrue(spin { !controller.recentPageItems.isEmpty }, "[MENU-22]")
        XCTAssertEqual(controller.recentPageItems.map(\.title), ["ok.example.org"], "[MENU-22] only a page the Mac may open")
    }

    func testPagesSeenGoWithTheSession() throws {
        let controller = try online()
        let id = try XCTUnwrap(controller.currentId)
        phone(["t": "page.seen", "url": "https://example.org/a"])
        XCTAssertTrue(spin { controller.recentPages.entries(for: id).count == 1 }, "[MENU-22]")
        controller.disconnect(deviceId: id)
        XCTAssertTrue(spin { controller.recentPages.entries(for: id).isEmpty },
                      "[MENU-22] a page seen outlived the session")
    }

    func testTheSessionsEndDropsTheList() throws {
        let controller = try online()
        controller.windows.openPage = { _ in }
        let id = try XCTUnwrap(controller.currentId)
        controller.windows.openPhonePage(url("https://example.com"))
        XCTAssertEqual(controller.recentPages.entries(for: id).count, 1)
        controller.disconnect(deviceId: id)
        XCTAssertTrue(spin { controller.recentPages.entries(for: id).isEmpty },
                      "[MENU-22] the list outlived the session")
        XCTAssertTrue(controller.recentPageItems.isEmpty, "[MENU-22] offline: the empty state")
    }

    func testAPhoneThatDropsShowsTheEmptyState() throws {
        let controller = try online()
        controller.windows.openPage = { _ in }
        controller.windows.openPhonePage(url("https://example.com"))
        XCTAssertEqual(controller.recentPageItems.count, 1)
        server?.stop()
        XCTAssertTrue(spin { !controller.link.isOnline }, "the link did not drop: \(controller.link)")
        XCTAssertTrue(controller.recentPageItems.isEmpty, "[MENU-22] the submenu shows only an online phone's pages")
    }

    func testForgettingThePhoneDropsTheList() throws {
        let controller = try online()
        controller.windows.openPage = { _ in }
        let id = try XCTUnwrap(controller.currentId)
        controller.windows.openPhonePage(url("https://example.com"))
        let phone = try XCTUnwrap(controller.rememberedPhones.first { $0.id == id })
        controller.forget(phone)
        XCTAssertTrue(controller.recentPages.entries(for: id).isEmpty, "[MENU-22] a forget drops the list")
    }

    func testNothingIsWrittenToTheProfilesDefaults() throws {
        let controller = try online()
        controller.windows.openPage = { _ in }
        let before = Set(controller.profile.defaults.dictionaryRepresentation().keys)
        controller.windows.openPhonePage(url("https://private.example.com/secret"))
        let after = controller.profile.defaults.dictionaryRepresentation()
        let added = Set(after.keys).subtracting(before)
        XCTAssertFalse(after.values.contains { "\($0)".contains("private.example.com") },
                       "[MENU-22] memory only: the page reached the defaults: \(added)")
    }
}
