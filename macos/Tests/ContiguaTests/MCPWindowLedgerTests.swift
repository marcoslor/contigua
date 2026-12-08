// MCP-50…53, MCP-124, WIN-90: the windows ledger — who opened and owns each
// window, relative to the asker, why and by whom it closed, and which windows
// close when an agent's connection ends (plan T7).

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class MCPWindowLedgerTests: XCTestCase {
    private let c1 = MCPClientID(1)
    private let c2 = MCPClientID(2)
    private let c3 = MCPClientID(3)

    // [MCP-51]
    func testOpenedByIsRelativeToTheAsker() {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 0)
        ledger.opened(4, kind: .app, package: "com.b", by: .person, now: 1)
        XCTAssertEqual(ledger.openedBy(3, asker: c1), "you")
        XCTAssertEqual(ledger.openedBy(4, asker: c1), "person")
        XCTAssertEqual(ledger.openedBy(3, asker: c2), "another_agent")
        ledger.opened(5, kind: .app, package: "com.c", by: .app, now: 2)
        XCTAssertEqual(ledger.openedBy(5, asker: c1), "app")
    }

    // [MCP-51]
    func testARaiseKeepsTheFirstOpener() {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .app, package: "com.a", by: .person, now: 0)
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 5)
        XCTAssertEqual(ledger.openedBy(3, asker: c1), "person")
        XCTAssertEqual(ledger.row(3, asker: c1, now: 7)?["openedAgoMs"] as? Int, 7000)
    }

    private func closeRecord(_ cause: MCPWindowLedger.Cause, asker: MCPClientID = MCPClientID(1))
        -> MCPWindowLedger.Closed? {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 0)
        ledger.closed(3, cause: cause, now: 10)
        return ledger.closeRecord(3, asker: asker, now: 12)
    }

    // [MCP-52] one assertion per mapping row of design/mcp.md "Windows and who opened them"
    func testEveryCloseKeepsItsReasonAndCloser() {
        typealias C = MCPWindowLedger.Closed
        XCTAssertEqual(closeRecord(.phone("app_exited")), C(reason: "app_exited", closedBy: "phone", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.phone("moved_to_phone")), C(reason: "moved_to_phone", closedBy: "phone", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.phone("requested")), C(reason: "phone_closed", closedBy: "phone", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.phone("error")), C(reason: "phone_closed", closedBy: "phone", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.mac(.client(c1))), C(reason: "closed", closedBy: "you", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.mac(.client(c1)), asker: c2), C(reason: "closed", closedBy: "another_agent", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.mac(.person)), C(reason: "closed", closedBy: "person", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.openFailed), C(reason: "open_failed", closedBy: "phone", closedAgoMs: 2000))
        XCTAssertEqual(closeRecord(.phoneSwitched), C(reason: "phone_switched", closedBy: "person", closedAgoMs: 2000))
    }

    // [MCP-52]
    func testAnAdoptedPackageStaysInRecentlyClosed_MCP52() {
        // S2: a link window learns the package that displays it after it
        // opened (`window.title`); the close record keeps it, not the nil the
        // ledger captured when the window was created.
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .link, package: nil, by: .client(c1), now: 0)
        ledger.setPackage("com.example.browser", for: 3)
        ledger.closed(3, cause: .phone("app_exited"), now: 10)
        let closed = ledger.recentlyClosed(asker: c1, now: 12)
        XCTAssertEqual(closed.first?["package"] as? String, "com.example.browser")
        XCTAssertFalse(closed.first?["package"] is NSNull, "the close record kept the opening nil")
        XCTAssertEqual(ledger.closeRecord(3, asker: c1, now: 12)?.reason, "app_exited")

        // An empty package changes nothing, and a window the ledger does not
        // hold is left alone.
        var untouched = MCPWindowLedger()
        untouched.opened(4, kind: .handoff, package: "com.a", by: .person, now: 0)
        untouched.setPackage("", for: 4)
        untouched.setPackage("com.b", for: 9)
        untouched.closed(4, cause: .mac(.person), now: 10)
        XCTAssertEqual(untouched.recentlyClosed(asker: c1, now: 11).first?["package"] as? String, "com.a")
    }

    // [MCP-52]
    @MainActor
    func testAnAdoptedPackageReachesTheCloseRecordThroughTheWindow_MCP52() throws {
        // The real path (S2): send_link opens a link window with no package,
        // `window.title` adopts the app that displays it, and closing it keeps
        // the adopted package in `recentlyClosed` — not the nil it opened with.
        let fixture = MultiWindowFixture()
        let link = fixture.manager.openLink("https://example.com")
        let stream = link.stream
        XCTAssertNil(link.pkg)
        fixture.manager.handle(.windowTitle(stream: stream, label: "Browser",
                                            pkg: "com.example.browser", title: nil))
        XCTAssertEqual(link.pkg, "com.example.browser", "the window never adopted the package")

        link.window?.close()
        let now = ProcessInfo.processInfo.systemUptime
        let rows = fixture.manager.ledger.recentlyClosed(asker: c1, now: now)
        XCTAssertEqual(rows.first?["id"] as? Int, Int(stream))
        XCTAssertEqual(rows.first?["kind"] as? String, "link")
        XCTAssertEqual(rows.first?["package"] as? String, "com.example.browser")
        XCTAssertFalse(rows.first?["package"] is NSNull, "the close record kept the window's opening nil")
    }

    // [MCP-52]
    func testOnlyTheLast16ForTenMinutesAreKept() {
        var ledger = MCPWindowLedger()
        for id in UInt32(1)...17 {
            ledger.opened(id, kind: .app, package: "p", by: .person, now: 0)
            ledger.closed(id, cause: .mac(.person), now: 0)
        }
        let kept = ledger.recentlyClosed(asker: c1, now: 1)
        XCTAssertEqual(kept.count, 16)
        XCTAssertNil(ledger.closeRecord(1, asker: c1, now: 1))
        XCTAssertNotNil(ledger.closeRecord(17, asker: c1, now: 600))
        XCTAssertNil(ledger.closeRecord(17, asker: c1, now: 600.001))
        XCTAssertEqual(ledger.recentlyClosed(asker: c1, now: 600.001).count, 0)
    }

    // [MCP-50]
    func testRowsCarryKindOriginAgeAndState() {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .link, package: "com.a", by: .client(c1), now: 1)
        ledger.opened(4, kind: .mirror, package: nil, by: .person, now: 2)
        let row = ledger.row(3, asker: c1, now: 3.5)
        XCTAssertEqual(row?["kind"] as? String, "link")
        XCTAssertEqual(row?["openedBy"] as? String, "you")
        XCTAssertEqual(row?["openedAgoMs"] as? Int, 2500)
        XCTAssertEqual(ledger.row(4, asker: c1, now: 3)?["kind"] as? String, "mirror")
        ledger.closed(3, cause: .phone("app_exited"), now: 4)
        XCTAssertNil(ledger.row(3, asker: c1, now: 5))
        let closed = ledger.recentlyClosed(asker: c2, now: 5)
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed.first?["id"] as? Int, 3)
        XCTAssertEqual(closed.first?["kind"] as? String, "link")
        XCTAssertEqual(closed.first?["package"] as? String, "com.a")
        XCTAssertEqual(closed.first?["reason"] as? String, "app_exited")
        XCTAssertEqual(closed.first?["closedBy"] as? String, "phone")
        XCTAssertEqual(closed.first?["closedAgoMs"] as? Int, 1000)
        // A window the Mac never saw open still answers a row with a default
        // origin: the person's.
        XCTAssertEqual(ledger.openedBy(9, asker: c1), "person")
    }

    // [WIN-90] Keep makes an agent's window the person's to every connection;
    // a window no agent owns stays as it was, and a window the ledger never
    // saw is left alone.
    func testWIN90_AKeptWindowIsThePersons() {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 0)
        ledger.opened(4, kind: .app, package: "com.b", by: .app, now: 0)
        XCTAssertTrue(ledger.canKeep(3))
        XCTAssertFalse(ledger.canKeep(4))
        XCTAssertFalse(ledger.canKeep(9))
        ledger.keep(3)
        ledger.keep(4)
        ledger.keep(9)
        XCTAssertEqual(ledger.openedBy(3, asker: c1), "person")
        XCTAssertEqual(ledger.openedBy(3, asker: c2), "person")
        XCTAssertEqual(ledger.row(3, asker: c1, now: 1)?["openedBy"] as? String, "person")
        XCTAssertFalse(ledger.canKeep(3))
        XCTAssertEqual(ledger.openedBy(4, asker: c1), "app")
        XCTAssertNil(ledger.row(9, asker: c1, now: 1))
    }

    // [MCP-124] A connection's end names the windows it opened and still
    // owns, in id order; a kept window, the person's, the app's and another
    // connection's stay. The ledger only names them: the close itself is the
    // window's own (MCP-52's `closed` path), recorded when it happens.
    func testMCP124_AConnectionsEndNamesTheWindowsItStillOwns() {
        var ledger = MCPWindowLedger()
        ledger.opened(5, kind: .link, package: nil, by: .client(c1), now: 0)
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 0)
        ledger.opened(4, kind: .app, package: "com.b", by: .client(c1), now: 0)
        ledger.opened(6, kind: .app, package: "com.c", by: .person, now: 0)
        ledger.opened(7, kind: .app, package: "com.d", by: .app, now: 0)
        ledger.opened(8, kind: .app, package: "com.e", by: .client(c2), now: 0)
        ledger.keep(4)

        XCTAssertEqual(ledger.clientGone(c1), [3, 5])
        XCTAssertEqual(ledger.clientGone(c3), [])
        XCTAssertEqual(ledger.openedBy(8, asker: c1), "another_agent")
        XCTAssertNil(ledger.closeRecord(3, asker: c2, now: 1), "the ledger records a close only when it happens")
        ledger.closed(3, cause: .mac(.client(c1)), now: 2)
        XCTAssertEqual(ledger.closeRecord(3, asker: c2, now: 3)?.reason, "closed")
        XCTAssertEqual(ledger.closeRecord(3, asker: c2, now: 3)?.closedBy, "another_agent")
        XCTAssertEqual(ledger.clientGone(c1), [5], "a closed window is named again")
    }

    // [MCP-126] A connection's end while the person has its window (a
    // hand-over) leaves that window open and makes it the person's; the
    // connection's other windows still close.
    func testMCP126_AConnectionsEndDuringAHandOverKeepsThatWindowAsThePersons() {
        var ledger = MCPWindowLedger()
        ledger.opened(3, kind: .app, package: "com.a", by: .client(c1), now: 0)
        ledger.opened(4, kind: .app, package: "com.b", by: .client(c1), now: 0)
        ledger.opened(5, kind: .app, package: "com.c", by: .client(c2), now: 0)

        XCTAssertEqual(ledger.clientGone(c1, handedOver: [4, 5]), [3])
        XCTAssertEqual(ledger.openedBy(4, asker: c2), "person")
        XCTAssertFalse(ledger.canKeep(4))
        XCTAssertEqual(ledger.openedBy(5, asker: c1), "another_agent", "another agent's window is not the person's")
        XCTAssertEqual(ledger.clientGone(c1), [3], "the person's window never closes with the agent")
    }

    // [MCP-124] Through the window manager: the agent's end closes the window
    // it opened (`closed`, by that agent, one `window.close`), even one the
    // person typed in; the window the person kept, the person's own and
    // another agent's stay open.
    @MainActor
    func testMCP124_ADisconnectClosesTheOwnedWindowsAndKeepsTheKeptAndThePersons() throws {
        let whatsapp = AppInfo(json: ["pkg": "com.whatsapp", "label": "WhatsApp"])!
        let fixture = MultiWindowFixture(apps: [MultiWindowFixture.chrome, MultiWindowFixture.settings, whatsapp])
        defer { fixture.closeAll() }
        let manager = fixture.manager
        let owned = manager.opening(by: .client(c1)) { manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)! }
        owned.noteFirstFrame()  // a window still opening blocks the app's next one (WIN-27)
        let kept = manager.opening(by: .client(c1)) { manager.openOrRaise(pkg: MultiWindowFixture.settings.pkg)! }
        let persons = manager.openOrRaise(pkg: whatsapp.pkg)!
        let others = try XCTUnwrap(manager.opening(by: .client(c2)) {
            manager.openAdditional(pkg: MultiWindowFixture.chrome.pkg)
        })
        for window in [kept, persons, others] as [StreamWindowController] { window.noteFirstFrame() }
        // The person keeps one through the marker's menu (WIN-90) ...
        kept.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        let menu = kept.agentMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Keep"))
        // ... and only types in the other: their input alone changes no owner.
        owned.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        owned.navigateBack(nil)
        fixture.session.clearSent()

        manager.agentGone(c1)

        XCTAssertEqual(Set(manager.openStreams), [kept.stream, persons.stream, others.stream],
                       "[MCP-124] the agent's end closed the wrong windows")
        XCTAssertEqual(fixture.closeRequests.compactMap { $0["stream"] as? Int }, [Int(owned.stream)],
                       "[MCP-124] one window.close for the owned window, none for the rest")
        let now = ProcessInfo.processInfo.systemUptime
        let row = manager.ledger.recentlyClosed(asker: c2, now: now).first
        XCTAssertEqual(row?["id"] as? Int, Int(owned.stream))
        XCTAssertEqual(row?["reason"] as? String, "closed", "[MCP-124] the close is MCP-52's closed")
        XCTAssertEqual(row?["closedBy"] as? String, "another_agent")
        XCTAssertEqual(manager.ledger.closeRecord(owned.stream, asker: c1, now: now)?.closedBy, "you")
        XCTAssertEqual(manager.ledger.openedBy(kept.stream, asker: c2), "person")
    }
}
