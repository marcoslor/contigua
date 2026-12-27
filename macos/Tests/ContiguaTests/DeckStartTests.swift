// The apps in the Mac window: the first page's last line, the list a search
// opens, the pins this Mac keeps and the page's keyboard (DECK-8, DECK-26…31).

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class DeckStartTests: XCTestCase {

    private func apps(_ labels: [String]) -> [AppInfo] {
        labels.enumerated().compactMap { index, label in
            AppInfo(json: ["pkg": "com.example.app\(index)", "label": label])
        }
    }

    private func numbered(_ count: Int) -> [AppInfo] {
        apps((1...count).map { "App \(String(format: "%02d", $0))" })
    }

    // MARK: The last line (DECK-26)

    /// [DECK-26] Every pin first, then the apps opened last, and nobody the
    /// person never asked for.
    func testTheLineHoldsThePinsThenTheAppsOpenedLast() {
        let list = numbered(12)
        func foot(pins: [Int] = [], recent: [Int] = []) -> [String] {
            DeckPage.foot(apps: list, pinnedPkgs: pins.map { "com.example.app\($0)" },
                          recentPkgs: recent.map { "com.example.app\($0)" }).map(\.displayLabel)
        }
        XCTAssertEqual(foot(), [], "no app stands there by its name alone")
        XCTAssertEqual(foot(pins: [4, 2], recent: [7, 4, 1]), ["App 05", "App 03", "App 08", "App 02"],
                       "an app that is both stands once, as a pin")
        XCTAssertEqual(foot(recent: Array(0..<9)).count, DeckPage.footCount)
        XCTAssertEqual(foot(pins: Array(0..<8), recent: [9]).count, 8, "a pin is never cut")
        XCTAssertEqual(foot(pins: [99], recent: [98, 3]), ["App 04"], "an app the phone no longer has is left out")
    }

    /// [DECK-26] The newest first, once each, a short list, one per phone.
    func testTheAppsOpenedLastAreShortAndPerPhone() {
        let defaults = makeIsolatedDefaults("deckrecents")
        for app in ["a", "b", "a", "c"] { _ = DeckRecents.note(app, deviceId: "one", in: defaults) }
        XCTAssertEqual(DeckRecents.load(deviceId: "one", from: defaults), ["c", "a", "b"])
        XCTAssertFalse(DeckRecents.note("c", deviceId: "one", in: defaults), "the same app again changes nothing")
        XCTAssertEqual(DeckRecents.load(deviceId: "two", from: defaults), [])
        XCTAssertFalse(DeckRecents.note("a", deviceId: "", in: defaults), "no phone, no list")
        XCTAssertEqual((0..<20).reduce([]) { DeckRecents.adding("app\($1)", to: $0) }.count, DeckRecents.limit)
        DeckRecents.forget(deviceId: "one", in: defaults)
        XCTAssertEqual(DeckRecents.load(deviceId: "one", from: defaults), [])
    }

    // MARK: The list (DECK-8)

    /// [DECK-8] Every app by name; a search puts the names that begin with it first.
    func testTheListIsByNameAndASearchPutsBeginningsFirst() {
        let list = apps(["Gmail", "App 10", "Maps", "App 2", "Mail", "Hotmail"])
        XCTAssertEqual(DeckPage.list(apps: list, query: "").map(\.displayLabel),
                       ["App 2", "App 10", "Gmail", "Hotmail", "Mail", "Maps"])
        XCTAssertEqual(DeckPage.list(apps: list, query: "ma").map(\.displayLabel), ["Mail", "Maps", "Gmail", "Hotmail"])
        XCTAssertEqual(DeckPage.list(apps: list, query: "zzz").count, 0)
        XCTAssertEqual(DeckPage.list(apps: list + list, query: "").count, list.count, "a repeated entry is one line")
    }

    /// [DECK-8] A search reads down; every app takes the width it has.
    func testTheListsColumns() {
        XCTAssertEqual(DeckAppList.columns(wide: false, searching: false), 2)
        XCTAssertEqual(DeckAppList.columns(wide: true, searching: false), 3)
        XCTAssertEqual(DeckAppList.columns(wide: true, searching: true), 1)
    }

    /// [DECK-8] An empty list says why.
    func testAnEmptyListSaysWhy() {
        XCTAssertEqual(DeckListEmpty.words(query: "ma", appsLoaded: false, phoneHasApps: false), "Loading apps…")
        XCTAssertEqual(DeckListEmpty.words(query: "ma", appsLoaded: true, phoneHasApps: false), "No apps on this phone")
        XCTAssertEqual(DeckListEmpty.words(query: "ma", appsLoaded: true, phoneHasApps: true), "No apps match “ma”")
    }

    // MARK: The pins (DECK-28)

    func testPinsKeepTheOrderAndTheNinthIsRefused() {
        var pins = DeckPins()
        for index in 1...9 {
            pins = pins.pinning("com.example.app\(index)")
        }
        XCTAssertEqual(pins.pkgs, (1...8).map { "com.example.app\($0)" })
        XCTAssertTrue(pins.isFull)
        XCTAssertEqual(pins.pinning("com.example.app9"), pins,
                       "a full list takes no ninth pin")
        XCTAssertEqual(pins.pinning("com.example.app1"), pins, "a pin appears once")
        let unpinned = pins.unpinning("com.example.app3")
        XCTAssertEqual(unpinned.pkgs,
                       ["com.example.app1", "com.example.app2", "com.example.app4",
                        "com.example.app5", "com.example.app6", "com.example.app7",
                        "com.example.app8"])
        XCTAssertEqual(DeckPins(["a", "a", "b"]).pkgs, ["a", "b"])
        XCTAssertEqual(DeckPins((1...10).map { "app\($0)" }).pkgs.count, 8,
                       "a stored list longer than eight keeps the first eight")
    }

    func testAPinDisappearsWhenThePhoneNoLongerListsTheApp() {
        let pins = DeckPins(["a", "gone", "b"])
        XCTAssertEqual(pins.pruning(["a", "b"]).pkgs, ["a", "b"])
        XCTAssertEqual(pins.pruning(["a", "b"]), DeckPins(["a", "b"]),
                       "nothing to drop is not a change the Deck re-reads")
    }

    /// The pins survive a relaunch (they are defaults) and belong to one phone.
    func testPinsSurviveARelaunchAndArePerPhone() throws {
        let defaults = makeIsolatedDefaults("deckpins")

        DeckPinStore.save(DeckPins(["a", "b"]), deviceId: "phone-a", to: defaults)
        XCTAssertEqual(DeckPinStore.load(deviceId: "phone-a", from: defaults).pkgs, ["a", "b"],
                       "a new launch reads the same list")
        XCTAssertEqual(DeckPinStore.load(deviceId: "phone-b", from: defaults).pkgs, [],
                       "another phone has its own list")
        XCTAssertEqual(DeckPinStore.load(deviceId: "", from: defaults).pkgs, [])
        DeckPinStore.save(DeckPins(["c"]), deviceId: "", to: defaults)
        XCTAssertNil(defaults.object(forKey: DeckPinStore.key(deviceId: "")),
                     "no phone writes no list")
    }

    // MARK: The keyboard (DECK-29)

    /// Left and right follow the reading order; up and down keep the column,
    /// and a short last row keeps the selection where it is.
    func testArrowsMoveOverTheList() {
        let cells = DeckPage.cells(numbered(8), in: .list)
        let rows = DeckPage.rows(cells, columns: 3)
        XCTAssertEqual(rows.map(\.count), [3, 3, 2])
        func move(_ selection: String?, _ direction: GridDirection) -> String? {
            DeckPage.move(selection: selection, cells: cells, rows: rows, direction)
        }
        XCTAssertEqual(move(nil, .down), cells[0].id, "the first arrow selects the first app")
        XCTAssertEqual(move(cells[0].id, .down), cells[3].id)
        XCTAssertEqual(move(cells[3].id, .left), cells[2].id, "left crosses to the row above")
        XCTAssertEqual(move(cells[5].id, .down), cells[5].id, "the last row has no third column")
        XCTAssertEqual(move(cells[7].id, .right), cells[7].id)
        XCTAssertEqual(move(cells[0].id, .up), cells[0].id)
        XCTAssertNil(DeckPage.move(selection: nil, cells: [], rows: [], .down))
    }

    /// ⌘1–⌘9 name the page's first nine apps in reading order.
    func testCommandDigitsNameTheFirstNineApps() {
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 18), 1)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 19), 2)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 20), 3)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 21), 4)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 23), 5)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 22), 6)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 26), 7)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 28), 8)
        XCTAssertEqual(DeckKeyOpen.digit(keyCode: 25), 9)
        XCTAssertNil(DeckKeyOpen.digit(keyCode: 29), "⌘0 names no app")
        XCTAssertNil(DeckKeyOpen.digit(keyCode: 36), "Return is not a digit")
    }

    // MARK: The title (DECK-31)

    func testTheTitleIsAPhoneMenuOnlyWithTwoPhones() {
        XCTAssertFalse(DeckTitle.isMenu(phoneCount: 0))
        XCTAssertFalse(DeckTitle.isMenu(phoneCount: 1))
        XCTAssertTrue(DeckTitle.isMenu(phoneCount: 2))
        let rows = DeckTitle.rows([(id: "a", name: "Pixel 9"), (id: "b", name: "Galaxy S25+")],
                                  inUse: "b")
        XCTAssertEqual(rows, [DeckTitle.Row(id: "a", name: "Pixel 9", checked: false),
                              DeckTitle.Row(id: "b", name: "Galaxy S25+", checked: true)])
    }
}
