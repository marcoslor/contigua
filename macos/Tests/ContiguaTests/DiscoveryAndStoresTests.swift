// Discovery coalescing, the remembered-phone store, the apps cache and the
// small pure helpers the views use.

import Network
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class DiscoveryCoalesceTests: XCTestCase {
    private func candidate(_ name: String, id: String?, rank: Int = 0, version: String? = "1",
                           model: String = "Pixel") -> DiscoveryCandidate {
        var txt = ["name": name, "model": model]
        if let id { txt["id"] = id }
        if let version { txt["v"] = version }
        return DiscoveryCandidate(serviceName: name, txt: txt, interfaceRank: rank,
                                  endpoint: .service(name: name, type: "_contigua._tcp", domain: "local", interface: nil))
    }

    func testOneRowPerDeviceIdAcrossInterfaces() {
        let phones = Discovery.phones(from: [candidate("Pixel", id: "aaa", rank: 3), candidate("Pixel", id: "aaa", rank: 0),
                                             candidate("Pixel", id: "aaa", rank: 2)])
        XCTAssertEqual(phones.map(\.deviceId), ["aaa"])
    }

    func testResultsWithoutATextIdAreIgnored() {
        XCTAssertTrue(Discovery.phones(from: [candidate("Pixel Walk", id: nil)]).isEmpty)
        XCTAssertTrue(Discovery.phones(from: [candidate("Pixel Walk", id: "")]).isEmpty)
    }

    func testTheDeviceIdIsNeverTheServiceName() {
        let phones = Discovery.phones(from: [candidate("Pixel Walk", id: nil), candidate("Pixel Walk", id: "0b8daa")])
        XCTAssertEqual(phones.map(\.deviceId), ["0b8daa"])
    }

    func testSortedByNameAndOtherVersionsSkipped() {
        let phones = Discovery.phones(from: [candidate("Zed", id: "z"), candidate("alpha", id: "a"),
                                             candidate("Old", id: "o", version: "2")])
        XCTAssertEqual(phones.map(\.name), ["alpha", "Zed"])
    }
}

final class RememberedPhonesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUpWithError() throws {
        defaults = makeIsolatedDefaults("remembered")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pd-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private let phone = PhoneRef(id: "aaa", name: "Pixel 9", model: "Pixel 9")

    func testRememberingKeepsNameAndMakesThePhoneActive() {
        let store = RememberedPhones(defaults: defaults)
        XCTAssertNil(store.active)
        store.remember(phone)
        XCTAssertEqual(store.active?.name, "Pixel 9")
        XCTAssertEqual(store.all.map(\.id), ["aaa"])
    }

    func testTheMostRecentlyUsedPhoneIsActiveUntilOneIsChosen() {
        let store = RememberedPhones(defaults: defaults)
        store.remember(phone, at: Date(timeIntervalSince1970: 100))
        store.remember(PhoneRef(id: "bbb", name: "Galaxy", model: ""), at: Date(timeIntervalSince1970: 200), makeActive: false)
        XCTAssertEqual(store.active?.id, "aaa") // explicit choice from remember()
        defaults.removeObject(forKey: "activePhoneId")
        XCTAssertEqual(store.active?.id, "bbb")
        store.setActive(id: "aaa")
        XCTAssertEqual(store.active?.id, "aaa")
    }

    func testTrustLostSurvivesARelaunchWithItsKind() {
        let store = RememberedPhones(defaults: defaults)
        store.remember(phone, at: Date(timeIntervalSince1970: 100))
        XCTAssertNil(store.phone(id: "aaa")?.trustLost)

        store.setTrustLost(.inferred, id: "aaa")
        let relaunched = RememberedPhones(defaults: defaults)
        XCTAssertEqual(relaunched.phone(id: "aaa")?.trustLost, .inferred,
                       "an inferred trust loss comes back after a relaunch")

        relaunched.setTrustLost(.told, id: "aaa")
        XCTAssertEqual(RememberedPhones(defaults: defaults).phone(id: "aaa")?.trustLost, .told)

        relaunched.clearTrustLost(id: "aaa")
        XCTAssertNil(RememberedPhones(defaults: defaults).phone(id: "aaa")?.trustLost)

        relaunched.setTrustLost(.told, id: "aaa")
        relaunched.forget(id: "aaa")
        XCTAssertNil(RememberedPhones(defaults: defaults).phone(id: "aaa"),
                     "Forget This Phone removes the record and its trust loss")
    }

    func testRememberingAgainKeepsTheTrustLostKind() {
        let store = RememberedPhones(defaults: defaults)
        store.remember(phone, at: Date(timeIntervalSince1970: 100))
        store.setTrustLost(.told, id: "aaa")
        store.remember(phone, at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(store.phone(id: "aaa")?.trustLost, .told)
    }

    func testAPhoneWithoutAPinIsStillRemembered() {
        // The pin lives in the pin store; losing it must not erase the phone.
        let store = RememberedPhones(defaults: defaults)
        store.remember(phone)
        XCTAssertTrue(store.active?.id == "aaa")
    }

    func testForgetRemovesThePhoneAndTheActiveChoice() {
        let store = RememberedPhones(defaults: defaults)
        store.remember(phone)
        store.forget(id: "aaa")
        XCTAssertTrue(store.all.isEmpty)
        XCTAssertNil(store.active)
    }

    func testProfilesDoNotShareMemory() {
        let other = makeIsolatedDefaults("remembered-other")
        RememberedPhones(defaults: defaults).remember(phone)
        XCTAssertTrue(RememberedPhones(defaults: other).all.isEmpty)
    }

    func testAppsCacheRoundTripsPerPhone() {
        let cache = AppsCache(directory: directory)
        let apps = [AppInfo(json: ["pkg": "a.b", "label": "Camera", "activity": "a.b/.Main"])!,
                    AppInfo(json: ["pkg": "c.d", "label": "Maps"])!]
        cache.store(apps, deviceId: "aaa")
        XCTAssertEqual(cache.load(deviceId: "aaa"), apps)
        XCTAssertTrue(cache.load(deviceId: "bbb").isEmpty)
        cache.remove(deviceId: "aaa")
        XCTAssertTrue(cache.load(deviceId: "aaa").isEmpty)
    }
}

final class PairingCodeFormatTests: XCTestCase {
    func testSixDigitsAreGroupedThreeAndThree() {
        XCTAssertEqual(groupedPairingCode("482913"), "482 913")
        XCTAssertEqual(groupedPairingCode("000007"), "000 007")
    }

    func testAnythingElseIsShownAsIs() {
        XCTAssertEqual(groupedPairingCode("4829"), "4829")
        XCTAssertEqual(groupedPairingCode(""), "")
    }
}

final class QRProbePlannerTests: XCTestCase {
    private func phone(_ id: String) -> DiscoveredPhone {
        DiscoveredPhone(serviceName: id, deviceId: id, name: id, model: "", version: "1",
                        endpoint: .service(name: id, type: "_contigua._tcp", domain: "local", interface: nil))
    }

    private let now = Date(timeIntervalSince1970: 1000)

    private func ids(paired: Set<String> = [], active: Set<String> = [], last: [String: Date] = [:],
                     busy: [String: Date] = [:]) -> [String] {
        QRProbePlanner.candidates(phones: [phone("a"), phone("b")], paired: paired, active: active,
                                  lastProbe: last, busyUntil: busy, now: now).map(\.deviceId)
    }

    func testProbesEveryUnpairedPhone() { XCTAssertEqual(ids(), ["a", "b"]) }
    func testSkipsPhonesAlreadyPairedWithThisMac() { XCTAssertEqual(ids(paired: ["a"]), ["b"]) }
    func testSkipsPhonesBeingProbed() { XCTAssertEqual(ids(active: ["b"]), ["a"]) }

    func testProbesEachPhoneAtMostEveryFourSeconds() {
        XCTAssertEqual(ids(last: ["a": now.addingTimeInterval(-3.9)]), ["b"])
        XCTAssertEqual(ids(last: ["a": now.addingTimeInterval(-4)]), ["a", "b"])
    }

    func testLeavesBusyPhonesAloneUntilTheyAreFree() {
        XCTAssertEqual(ids(busy: ["a": now.addingTimeInterval(10)]), ["b"])
        XCTAssertEqual(ids(busy: ["a": now.addingTimeInterval(-1)]), ["a", "b"])
    }
}

final class GridNavigationTests: XCTestCase {
    /// The grid as the page model sees it with no sections: ten apps, four
    /// columns, one All Apps row set. The page does the movement now, across
    /// its sections; this pins the uniform grid's old arrows (DECK-11/29).
    private func page(count: Int = 10, columns: Int = 4) -> (cells: [DeckPageCell], rows: [[DeckPageCell]]) {
        let apps = (0..<count).compactMap {
            AppInfo(json: ["pkg": "com.example.app\($0)", "label": "App \($0)"])
        }
        let sections = DeckPage.sections(apps: apps, query: "", openPkgs: [], pinnedPkgs: [])
        return (DeckPage.cells(sections), DeckPage.rows(sections, columns: columns))
    }

    private func move(_ index: Int?, _ direction: GridDirection,
                      count: Int = 10, columns: Int = 4) -> Int? {
        let page = page(count: count, columns: columns)
        let selection = index.flatMap { page.cells.indices.contains($0) ? page.cells[$0].id : nil }
        return DeckPage.move(selection: selection, cells: page.cells,
                             rows: page.rows, direction)
            .flatMap { key in page.cells.firstIndex { $0.id == key } }
    }

    func testFirstArrowSelectsTheFirstCell() {
        XCTAssertEqual(move(nil, .down), 0)
        XCTAssertNil(move(nil, .down, count: 0))
    }

    func testMovesWithinTheGridAndStopsAtTheEdges() {
        XCTAssertEqual(move(0, .right), 1)
        XCTAssertEqual(move(0, .left), 0)
        XCTAssertEqual(move(1, .down), 5)
        XCTAssertEqual(move(5, .up), 1)
        XCTAssertEqual(move(1, .up), 1)
        XCTAssertEqual(move(9, .right), 9)
        XCTAssertEqual(move(7, .down), 7)
    }

    func testFilterMatchesLabelsCaseInsensitively() {
        let apps = [AppInfo(json: ["pkg": "a", "label": "Camera"])!, AppInfo(json: ["pkg": "b", "label": "Maps"])!]
        XCTAssertEqual(GridNavigation.filter(apps, query: "cam").map(\.pkg), ["a"])
        XCTAssertEqual(GridNavigation.filter(apps, query: "  ").count, 2)
        XCTAssertTrue(GridNavigation.filter(apps, query: "zzz").isEmpty)
    }

    /// [DECK-8] What the tile draws is what search finds: a label-less app is
    /// drawn with its package's last part (DECK-3), so typing that name must
    /// match it, as the Spotlight index already does by package.
    func testFilterMatchesADrawnLabellessAppByItsPackageTail() {
        let notes = AppInfo(json: ["pkg": "com.example.notes", "label": ""])!
        XCTAssertEqual(notes.displayLabel, "notes", "the tile draws the package's last part")
        XCTAssertEqual(GridNavigation.filter([notes], query: "notes").map(\.pkg), ["com.example.notes"])
        XCTAssertEqual(GridNavigation.filter([notes], query: "NOTES").map(\.pkg), ["com.example.notes"],
                       "the drawn label matches case-insensitively")
    }

    /// [DECK-8] A package name finds its app, with or without dots, whatever
    /// its label says — the same words Spotlight indexes.
    func testFilterMatchesAPackageName() {
        let apps = [AppInfo(json: ["pkg": "com.example.notes", "label": "Notes"])!,
                    AppInfo(json: ["pkg": "com.example.maps", "label": "Maps"])!]
        XCTAssertEqual(GridNavigation.filter(apps, query: "example").count, 2)
        XCTAssertEqual(GridNavigation.filter(apps, query: "com.example.maps").map(\.pkg),
                       ["com.example.maps"])
        XCTAssertEqual(GridNavigation.filter(apps, query: "extraordinary").count, 0,
                       "a query matching no label and no package says nothing matches")
    }
}
