// The catch-up page's rules (DECK-13, DECK-26, DECK-40): what waits, what each
// row's button does, and which apps the row holds.

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class WaitingTests: XCTestCase {

    private let reply = NotifyActionInfo(i: 1, title: "Answer", reply: true)
    private let archive = NotifyActionInfo(i: 0, title: "Archive")

    /// [DECK-40] A code first, then an answer, a link, the phone's own button.
    func testTheRowsButtonIsTheOneThingToDo() {
        XCTAssertEqual(WaitingAction.choose(actions: [archive, reply], hasCode: true, hasLink: true), .copyCode)
        XCTAssertEqual(WaitingAction.choose(actions: [archive, reply], hasCode: false, hasLink: true), .reply(index: 1))
        XCTAssertEqual(WaitingAction.choose(actions: [archive], hasCode: false, hasLink: true), .openLink)
        XCTAssertEqual(WaitingAction.choose(actions: [archive], hasCode: false, hasLink: false),
                       .phone(index: 0, title: "Archive"))
        XCTAssertNil(WaitingAction.choose(actions: [], hasCode: false, hasLink: false))
    }

    /// [DECK-40] Off and no access say so; an absent phone claims nothing.
    func testWhatThePageSaysInEveryState() {
        let item = item(title: "Ana", text: "Hi")
        func content(online: Bool = true, sharing: Bool = true, missing: Bool = false,
                     items: [WaitingItem] = []) -> WaitingContent {
            .of(online: online, sharing: sharing, accessMissing: missing, items: items)
        }
        XCTAssertEqual(content(online: false, items: [item]), .hidden)
        XCTAssertEqual(content(sharing: false, items: [item]), .off)
        XCTAssertEqual(content(missing: true), .noAccess)
        XCTAssertEqual(content(), .caughtUp)
        XCTAssertEqual(content(items: [item]), .rows([item]))
    }

    /// [DECK-40] The words: a code is the title and its app the line under it;
    /// a post with no title is headed by its app.
    func testTheRowsWords() {
        let code = item(title: "Your code", text: "482913", action: .copyCode, code: "482913")
        XCTAssertEqual([code.title, code.detail, code.initial], ["482913", "Bank", "B"])
        let bare = item(title: nil, text: "Backed up")
        XCTAssertEqual([bare.title, bare.detail], ["Bank", "Backed up"])
        XCTAssertEqual(item(title: "Ana", text: "").detail, "Bank")
        XCTAssertNotEqual(code.shape, .circle, "a plain circle means at rest")
        XCTAssertEqual(code.shape, bare.shape, "an app keeps its shape")
    }

    /// [DECK-40] The rows are the phone's notifications now: a post adds one at
    /// the top, a removal, a snapshot and a disconnect take them away.
    func testTheRowsFollowThePhone() {
        let center = NotifyCenter()
        center.log = FileManager.default.temporaryDirectory.appendingPathComponent("waiting-\(UUID().uuidString).log")
        center.hold = 0
        defer { center.log.map { try? FileManager.default.removeItem(at: $0) } }
        var rows: [String] = []
        center.onWaitingChange = { rows = $0.map(\.id) }
        func post(_ id: String, live: NotifyLive? = nil) {
            center.post(PhoneNotification(id: id, pkg: "a.b", when: nil, title: id, text: "x", live: live),
                        phoneId: "p", phoneName: "Phone", phonesPaired: 1, labelFor: { _ in "App" })
        }
        post("one")
        post("two")
        XCTAssertEqual(rows, ["two", "one"])
        post("one")
        XCTAssertEqual(rows, ["one", "two"], "a new message brings its row back to the top")
        center.remove(id: "two", phoneId: "p")
        XCTAssertEqual(rows, ["one"])
        post("timer", live: NotifyLive(progress: 0.4))
        XCTAssertEqual(center.waitingItems.first?.live?.progress, 0.4)
        center.remove(id: "timer", phoneId: "p")
        XCTAssertEqual(rows, ["one"], "an activity that ended is no longer waiting")
        post("three")
        center.snapshot(ids: ["three"], phoneId: "p")
        XCTAssertEqual(rows, ["three"])
        center.clearAll()
        XCTAssertEqual(rows, [])
    }

    /// [DECK-13] A search shows the apps from either page and gives it back.
    func testASearchShowsTheAppsAndClearingItReturns() {
        XCTAssertEqual(DeckPlace.shown(.catchUp, query: ""), .catchUp)
        XCTAssertEqual(DeckPlace.shown(.catchUp, query: "  "), .catchUp)
        XCTAssertEqual(DeckPlace.shown(.catchUp, query: "ma"), .apps)
        XCTAssertEqual(DeckPlace.shown(.apps, query: ""), .apps)
    }

    /// [DECK-26] Pins, then open windows, then names to the end of the line.
    func testTheRowHoldsEveryPinAndOpenAppAndFillsTheLine() {
        let apps = (0..<12).compactMap {
            AppInfo(json: ["pkg": "app.\($0)", "label": "App \(String(format: "%02d", $0))"])
        }
        func row(open: [String], pins: [String], columns: Int) -> [String] {
            DeckPage.row(apps: apps, openPkgs: open, pinnedPkgs: pins, columns: columns).apps.map(\.pkg)
        }
        XCTAssertEqual(row(open: ["app.9", "app.7"], pins: ["app.7", "app.3"], columns: 5),
                       ["app.7", "app.3", "app.9", "app.0", "app.1"])
        XCTAssertEqual(row(open: [], pins: [], columns: 3), ["app.0", "app.1", "app.2"])
        XCTAssertEqual(row(open: [], pins: ["gone", "app.4", "app.5", "app.6"], columns: 3),
                       ["app.4", "app.5", "app.6"], "a full line takes nobody else in")
        XCTAssertEqual(row(open: ["app.1"], pins: ["app.4", "app.5", "app.6"], columns: 3).count, 6,
                       "a second line rather than a hidden pin")
    }

    /// [DECK-14] Every state has its words, its colour and its mark.
    func testEveryStateHasItsWordsColourAndMark() {
        let phone = PhoneRef(id: "p", name: "Phone", model: "M")
        let table: [(ContiguaCore.Link, String, CoLook, CoMarkState)] = [
            (.online(phone), "In touch", .connected, .joined),
            (.connecting(phone), "Reaching…", .looking, .apart),
            (.reconnecting(phone), "Reaching…", .looking, .apart),
            (.needsPairing(phone), PairAgainCopy.banner, .needsYou, .apart),
            (.settingUp(phone, .starting), "Starting…", .looking, .apart),
            (.settingUp(phone, .shizukuStopped), "Needs setup", .needsYou, .apart),
            (.offline(phone, .unreachable), "Out of reach", .offline, .gone),
            (.offline(phone, .busy), "Out of reach", .offline, .gone),
            (.offline(phone, .notFound), "Out of reach", .offline, .gone),
            (.offline(phone, .connectionsOff), "On a break", .paused, .apart),
            (.offline(phone, .localNetworkDenied), "Allow Local Network", .needsYou, .apart),
            (.offline(phone, .versionMismatch), "Update Contigua", .needsYou, .apart),
            (.offline(phone, .pairingsOff), "New Macs are off", .needsYou, .apart),
        ]
        for (link, words, look, mark) in table {
            XCTAssertEqual(link.headline, words)
            XCTAssertEqual(link.look, look, words)
            XCTAssertEqual(link.mark, mark, words)
        }
    }

    private func item(title: String?, text: String?, action: WaitingAction? = nil, code: String? = nil) -> WaitingItem {
        WaitingItem(id: "1", pkg: "a.bank", phoneId: "p", label: "Bank", title: title, text: text,
                    action: action, code: code, live: nil)
    }
}
