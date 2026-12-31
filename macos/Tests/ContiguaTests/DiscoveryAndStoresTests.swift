// Discovery coalescing, the remembered-phone store, the apps cache and the
// small pure helpers the views use.

import CoreImage
import Network
import XCTest
@testable import Contigua
@testable import ContiguaCore
import ContiguaWindowHost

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

final class PairingCodeShapeTests: XCTestCase {
    /// The same table as the phone's `a digit wears the same shape as on the Mac`.
    func testADigitWearsTheSameShapeAsOnThePhone_PAIR4() {
        XCTAssertEqual("0123456789".map(CoShape.of),
                       [.circle, .cookie, .clover, .burst, .flower, .puff, .circle, .cookie, .clover, .burst])
    }

    /// The phone's `PairingMovesTest` and the page's `shapes.test.ts` read the same file.
    func testTheDigitsMoveAsOnThePhoneAndThePage_PAIR4() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("protocol/vectors/pairing_code.json"))
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let shapes = try XCTUnwrap(all["shapes"] as? [String])
        XCTAssertEqual("0123456789".map { "\(CoShape.of($0))" }, shapes)

        let times = try ["arriveStepMs", "firstMs", "stepMs", "moveMs", "cycleMs"].map { try XCTUnwrap(all[$0] as? Double) }
        let ours = [PairingMoves.arriveStep, PairingMoves.first, PairingMoves.step, PairingMoves.move, PairingMoves.cycle]
        for (want, got) in zip(times, ours) { XCTAssertEqual(want, got * 1000, accuracy: 0.001) }
        XCTAssertEqual(all["arriveScale"] as? Double, PairingMoves.arriveScale)

        let moves = try XCTUnwrap(all["moves"] as? [String: [[Double]]])
        XCTAssertEqual(moves.count, CoShape.allCases.count)
        for shape in CoShape.allCases {
            XCTAssertEqual(moves["\(shape)"],
                           PairingMoves.moves[shape]?.map { [$0.at, $0.x, $0.y, $0.scaleX, $0.scaleY, $0.turn] })
        }

        for sample in try XCTUnwrap(all["samples"] as? [[String: Any]]) {
            let digit = try XCTUnwrap((sample["digit"] as? String)?.first)
            let pose = PairingMoves.pose(.of(digit), index: try XCTUnwrap(sample["index"] as? Int),
                                         time: try XCTUnwrap(sample["ms"] as? Double) / 1000)
            let want = try XCTUnwrap(sample["pose"] as? [Double])
            for (want, got) in zip(want, [pose.x, pose.y, pose.scaleX, pose.scaleY, pose.turn]) {
                XCTAssertEqual(want, got, accuracy: abs(want) > 2 ? 0.1 : 0.002, "\(sample)")
            }
        }
    }

    func testTheSheetAsksForTheSameCode_PAIR4() {
        XCTAssertEqual(PairingCopy.compare, "Same code? Tap Allow on your phone.")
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
        let cells = DeckPage.cells(apps, in: .list)
        return (cells, DeckPage.rows(cells, columns: columns))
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

/// [DECK-17] The headline over Nearby's rows.
final class NearbyWordsTests: XCTestCase {
    func testTheHeadlineCountsThePhonesToPair_DECK17() {
        XCTAssertEqual(NearbyWords.title(phones: [], denied: false), "Open Contigua on your phone")
        XCTAssertEqual(NearbyWords.title(phones: [true], denied: false), "Found it")
        XCTAssertEqual(NearbyWords.title(phones: [true, true], denied: false), "Which one?")
        // A phone that is already paired is nothing to pair.
        XCTAssertEqual(NearbyWords.title(phones: [false], denied: false), "Open Contigua on your phone")
        XCTAssertEqual(NearbyWords.title(phones: [false, true], denied: false), "Found it")
        XCTAssertEqual(NearbyWords.title(phones: [], denied: true), "Allow Local Network")
    }
}

/// [DECK-17] Welcome's QR code.
final class PhoneDownloadTests: XCTestCase {
    /// Scanned back, it is the download page and nothing about this Mac.
    @MainActor
    func testTheCodeReadsAsTheDownloadPage_DECK17() throws {
        let page = try XCTUnwrap(PhoneDownload.page)
        XCTAssertEqual(page.absoluteString, "https://github.com/marcoslor/contigua/releases/latest")
        let code = try XCTUnwrap(PhoneDownload.code?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let read = CIImage(cgImage: code)
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let messages = detector.features(in: read).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(messages, [page.absoluteString])
    }
}
