// The catch-up page's rules (DECK-13, DECK-26, DECK-40): what waits, what each
// row's button does.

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
        XCTAssertEqual(content(items: [item]), .rows(.of([item])))
        XCTAssertEqual(content(items: [note("1", pkg: "com.android.systemui")]), .caughtUp,
                       "the system's notices about itself are nobody's")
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

    /// [SHARE-33] A file goes to a conversation, not to a code, a call or an app.
    func testWhoseRowTakesAFile() {
        func chat(_ item: WaitingItem) -> String? { WaitingBoard.of([item]).first.first?.chat }
        XCTAssertEqual(chat(note("1", kind: .message, chat: "a1")), "a1", "[SHARE-33]")
        XCTAssertNil(chat(note("1", kind: .message)), "[SHARE-33] the app named no conversation")
        XCTAssertNil(chat(note("1", action: .copyCode, code: "482913", chat: "a1")), "[SHARE-33]")
        XCTAssertNil(chat(note("1", live: true, kind: .message, chat: "a1")), "[SHARE-33]")
        XCTAssertNil(chat(note("1", kind: .call, chat: "a1")), "[SHARE-33]")
        XCTAssertNil(WaitingBoard.of([note("1", chat: "a1")]).more.first?.chat, "[SHARE-33] an app's own row")
        XCTAssertEqual(WaitingBoard.of([note("2", kind: .message, chat: "new"), note("1", kind: .message, chat: "old")]).first.first?.chat,
                       "new", "[SHARE-33] the newest of them")
    }

    /// [NOTIFY-28] Anything but the phone's own shape is no chat.
    func testAChatIdIsReadAsTheWireHasIt() {
        let id = "0f1e2d3c4b5a69788796a5b4c3d2e1f0"
        XCTAssertEqual(ShareChat.id(id), id, "[NOTIFY-28]")
        for bad in ["", String(id.dropLast()), id + "0", id.uppercased(), "+55 11 91234-5678"] {
            XCTAssertNil(ShareChat.id(bad), "[NOTIFY-28]")
        }
    }

    /// [DECK-40] What a person would reach for the phone over, and what not.
    func testWhatNeedsThePerson() {
        XCTAssertTrue(note("1", kind: .message).needsPerson)
        XCTAssertTrue(note("1", kind: .call).needsPerson)
        XCTAssertTrue(note("1", kind: .reminder).needsPerson)
        XCTAssertTrue(note("1", action: .reply(index: 0)).needsPerson, "an answer it takes makes it a message")
        XCTAssertFalse(note("1", action: .reply(index: 0), kind: .mail).needsPerson, "mail can wait")
        XCTAssertFalse(note("1").needsPerson)
        XCTAssertFalse(note("1", kind: .message, quiet: true).needsPerson, "the person silenced it on the phone")
        XCTAssertTrue(note("1", action: .copyCode, code: "123456", quiet: true).needsPerson, "a code runs out")
        XCTAssertTrue(note("1", live: true, quiet: true).needsPerson)
    }

    /// [DECK-40] Four rows at most: a code and a live one first, one row per
    /// conversation, and the rest as one row per app behind the button.
    func testTheBoardIsShortAndLosesNothing() {
        let items = [note("d1", pkg: "files", title: "Done"), note("d2", pkg: "files", title: "Done"),
                     note("ana2", title: "Ana", kind: .message), note("call2", pkg: "phone", title: "Rui", kind: .call),
                     note("ana1", title: "Ana", kind: .message), note("call1", pkg: "phone", title: "Tom", kind: .call),
                     note("tom", title: "Tom", kind: .message), note("eva", title: "Eva", kind: .message),
                     note("code", pkg: "bank", action: .copyCode, code: "123456"), note("run", pkg: "maps", live: true)]
        let board = WaitingBoard.of(items)
        XCTAssertEqual(board.first.map(\.item.id), ["code", "run", "ana2", "call2"])
        XCTAssertEqual(board.first.map(\.count), [1, 1, 2, 2])
        XCTAssertEqual(board.more.map(\.item.id), ["tom", "eva", "d1"])
        XCTAssertEqual(board.moreCount, 4)
        XCTAssertEqual(board.first.map(\.count).reduce(0, +) + board.moreCount, items.count)
        let files = board.more.last
        XCTAssertEqual([files?.title, files?.detail], ["App", "Done"])
        XCTAssertNil(files?.action, "an app's row only opens")
        XCTAssertEqual(Set((board.first + board.more).map(\.id)).count, 7)
    }

    /// [NOTIFY-27] [NOTIFY-28] What the phone says about a post reaches its row:
    /// what it is about, whether it is silent, whose chat it is.
    func testWhatThePhoneSaysOfAPostReachesItsRow() {
        let center = NotifyCenter()
        center.log = FileManager.default.temporaryDirectory.appendingPathComponent("waiting-\(UUID().uuidString).log")
        center.hold = 0
        defer { center.log.map { try? FileManager.default.removeItem(at: $0) } }
        center.post(PhoneNotification(id: "1", pkg: "a.b", when: nil, title: "Ana", text: "x", kind: .message, quiet: true, chat: "a1"),
                    phoneId: "p", phoneName: "Phone", phonesPaired: 1, labelFor: { _ in "App" })
        XCTAssertEqual(center.waitingItems.first?.kind, .message, "[NOTIFY-27]")
        XCTAssertEqual(center.waitingItems.first?.quiet, true, "[NOTIFY-27]")
        XCTAssertEqual(center.waitingItems.first?.chat, "a1", "[NOTIFY-28]")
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
            (.offline(phone, .full(3)), "Out of reach", .offline, .gone),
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

    /// [DECK-45] A stack opens into its own notifications, each with its button.
    func testAStackOpensIntoItsRows() throws {
        let board = WaitingBoard.of([note("1", pkg: "shop", title: "A"), note("2", pkg: "shop", title: "B", action: .openLink),
                                     note("3", kind: .message, chat: "a1")])
        let shop = try XCTUnwrap(board.more.first)
        XCTAssertTrue(shop.isStack)
        XCTAssertEqual(shop.stack.map(\.title), ["A", "B"])
        XCTAssertEqual(shop.stack.map(\.action), [nil, .openLink])
        XCTAssertEqual(Set(shop.stack.map(\.id) + [shop.id]).count, 3)
        XCTAssertTrue(shop.stack.allSatisfy { !$0.isStack && $0.chat == nil })
        XCTAssertEqual(board.first.first?.stack, [], "one notification is no stack")
        let ana = try XCTUnwrap(WaitingBoard.of([note("1", title: "Ana", action: .reply(index: 0), kind: .message),
                                                 note("2", title: "Ana", action: .reply(index: 0), kind: .message)]).first.first)
        XCTAssertEqual(ana.action, .reply(index: 0))
        XCTAssertEqual(ana.stack.map(\.title), ["x", "x"], "their name is on the row above")
        XCTAssertEqual(ana.stack.map(\.action), [nil, nil])
    }

    /// [DECK-46] What runs on the phone is not the row's to clear.
    func testWhatARowClears() throws {
        let stays = WaitingItem(id: "2", pkg: "shop", phoneId: "p", label: nil, title: "B", text: "x", action: nil,
                                code: nil, live: nil, clears: false)
        let board = WaitingBoard.of([note("1", pkg: "shop"), stays, note("3", live: true)])
        XCTAssertEqual(board.more.first?.clearable.map(\.id), ["1"])
        XCTAssertEqual(board.first.first?.clearable, [])
    }

    /// [DECK-46] Every step of two fingers over a row.
    func testASwipeAcrossClearsAndOneUpOrDownScrolls() {
        var row = RowSwipe()
        func move(_ dx: CGFloat, _ dy: CGFloat) -> Bool { row.handle(.moved(dx: dx, dy: dy)) }
        XCTAssertFalse(move(50, 0), "no fingers came down")
        XCTAssertEqual(row.phase, .rest)
        _ = row.handle(.began)
        XCTAssertFalse(move(2, 1))
        XCTAssertFalse(row.takes)
        XCTAssertFalse(move(20, 1))
        XCTAssertTrue(row.takes)
        XCTAssertFalse(row.willClear)
        XCTAssertFalse(row.handle(.ended), "too short: back in its place")
        XCTAssertEqual(row.offset, 0)

        for way: CGFloat in [1, -1] {
            _ = row.handle(.began)
            _ = move(way * 120, 0)
            XCTAssertTrue(row.willClear)
            XCTAssertTrue(row.handle(.ended))
            XCTAssertTrue(row.isGone)
            XCTAssertFalse(row.handle(.began), "a row that left takes nothing")
            XCTAssertTrue(row.isGone)
            _ = row.handle(.kept)
            XCTAssertEqual(row.phase, .rest, "the phone kept it")
        }

        _ = row.handle(.began)
        _ = move(6, 10)
        XCTAssertEqual(row.phase, .scrolling)
        _ = move(200, 0)
        XCTAssertFalse(row.takes, "the list keeps the gesture it has")
        XCTAssertFalse(row.handle(.ended))

        _ = row.handle(.began)
        _ = move(150, 0)
        XCTAssertFalse(row.handle(.cancelled))
        XCTAssertEqual(row.phase, .rest)

        row.clears = false
        _ = row.handle(.began)
        _ = move(400, 0)
        XCTAssertLessThan(row.offset, 24, "a row that stays only gives")
        XCTAssertFalse(row.handle(.ended))
    }

    private func item(title: String?, text: String?, action: WaitingAction? = nil, code: String? = nil) -> WaitingItem {
        WaitingItem(id: "1", pkg: "a.bank", phoneId: "p", label: "Bank", title: title, text: text,
                    action: action, code: code, live: nil)
    }

    private func note(_ id: String, pkg: String = "chat", title: String = "Title", action: WaitingAction? = nil,
                      code: String? = nil, live: Bool = false, kind: NotifyKind? = nil, quiet: Bool = false, chat: String? = nil) -> WaitingItem {
        let item = NotifyLiveItem(id: id, pkg: pkg, label: nil, chip: nil, progress: 0.5, chrono: nil,
                                  countDown: false, updated: Date(timeIntervalSince1970: 0))
        return WaitingItem(id: id, pkg: pkg, phoneId: "p", label: "App", title: title, text: "x", action: action,
                           code: code, live: live ? item : nil, kind: kind, quiet: quiet, chat: chat)
    }
}
