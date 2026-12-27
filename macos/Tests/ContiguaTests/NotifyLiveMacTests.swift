import SwiftUI
import UserNotifications
import XCTest
@testable import Contigua
@testable import ContiguaCore

// Notification images and Android 16 Live Updates (docs/design/notify.md,
// "Part 2b design"): the store's in-place updates and one-per-second rule, the
// menu bar row text, the Mac's image caps and the recording lines. No real
// picture bytes or hashes appear anywhere here.

final class NotifyLiveMacTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func live(progress: Double? = nil, chip: String? = nil,
                      chrono: Date? = nil, countDown: Bool = false) -> NotifyLive {
        NotifyLive(progress: progress, chip: chip, chrono: chrono, countDown: countDown)
    }

    // MARK: live store

    func testFirstLivePostBannersAndLaterOnesUpdateInPlace() {
        let store = NotifyLiveStore()
        XCTAssertEqual(store.post(id: "l1", pkg: "com.uber", label: "Uber",
                                  live: live(progress: 0.1, chip: "4 min"), now: base), .banner)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.post(id: "l1", pkg: "com.uber", label: "Uber",
                                  live: live(progress: 0.4, chip: "3 min"),
                                  now: base.addingTimeInterval(1.2)), .updated)
        let item = store.item("l1")!
        XCTAssertEqual(item.progress!, 0.4, accuracy: 0.0001)
        XCTAssertEqual(item.chip, "3 min")
        XCTAssertEqual(store.items.count, 1, "an update never adds a row")
    }

    func testUpdatesInsideOneSecondAreCoalescedAndTheNewestWins() {
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: nil, live: live(progress: 0.1), now: base)
        // Four updates within the window: none applies yet.
        for step in 1...4 {
            let when = base.addingTimeInterval(Double(step) * 0.2)
            XCTAssertEqual(store.post(id: "l1", pkg: "com.uber", label: nil,
                                      live: live(progress: 0.1 * Double(step + 1)), now: when),
                           .coalesced)
        }
        XCTAssertEqual(store.item("l1")!.progress!, 0.1, accuracy: 0.0001)
        XCTAssertTrue(store.hasPending)
        // Before the window opens nothing is applied…
        XCTAssertTrue(store.flush(now: base.addingTimeInterval(0.9)).isEmpty)
        // …at the boundary the newest state lands, once.
        let applied = store.flush(now: base.addingTimeInterval(1.0))
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied[0].progress!, 0.5, accuracy: 0.0001)
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.flush(now: base.addingTimeInterval(1.1)).count, 0)
    }

    func testDifferentIdsHaveTheirOwnWindows() {
        let store = NotifyLiveStore()
        _ = store.post(id: "a", pkg: "com.a", label: nil, live: live(progress: 0.1), now: base)
        XCTAssertEqual(store.post(id: "b", pkg: "com.b", label: nil,
                                  live: live(progress: 0.2), now: base.addingTimeInterval(0.1)),
                       .banner)
        XCTAssertEqual(store.items.count, 2)
    }

    func testEndRemovesTheRowAndAPendingUpdate() {
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: nil, live: live(progress: 0.1), now: base)
        _ = store.post(id: "l1", pkg: "com.uber", label: nil, live: live(progress: 0.2),
                       now: base.addingTimeInterval(0.2))
        XCTAssertTrue(store.hasPending)
        XCTAssertTrue(store.end("l1"))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(store.hasPending)
        XCTAssertTrue(store.flush(now: base.addingTimeInterval(5)).isEmpty)
        XCTAssertFalse(store.end("l1"), "ending twice is a no-op")
    }

    func testClearDropsEverything() {
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: nil, live: live(progress: 0.1), now: base)
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(store.post(id: "l1", pkg: "com.uber", label: nil,
                                  live: live(progress: 0.3), now: base), .banner)
    }

    // MARK: Live row text (LIVE-11, PANEL-15)

    /// [LIVE-11] [PANEL-15] The row reads app · state word · relative age; the
    /// progress is drawn, never spelled in characters.
    func testLiveRowReadsAppStateAndAge() {
        let item = NotifyLiveItem(id: "l1", pkg: "com.uber", label: "Uber", chip: "4 min",
                                  progress: 0.6, chrono: nil, countDown: false, updated: base)
        XCTAssertEqual(NotifyLiveText.menuTitle(item, now: base), "Uber · 4 min · now")
        XCTAssertFalse(NotifyLiveText.menuTitle(item, now: base).contains("▮"))
        // No label: the package names the row.
        var bare = item
        bare.label = nil
        XCTAssertEqual(NotifyLiveText.menuTitle(bare, now: base), "com.uber · 4 min · now")
    }

    /// [PANEL-15] A row with no chip, chronometer or progress still has its
    /// state word: never the bare app name.
    func testABareRowStillSaysLive() {
        let item = NotifyLiveItem(id: "l1", pkg: "com.uber", label: "Uber", chip: nil,
                                  progress: nil, chrono: nil, countDown: false, updated: base)
        XCTAssertEqual(NotifyLiveText.menuTitle(item, now: base.addingTimeInterval(125)),
                       "Uber · Live · 2m ago")
        var empty = item
        empty.chip = ""
        XCTAssertEqual(NotifyLiveText.menuTitle(empty, now: base), "Uber · Live · now")
    }

    /// [PANEL-15] The age is the notification centre's words, counted from
    /// the first post, not the latest update.
    func testTheAgeCountsFromTheFirstPost() {
        XCTAssertEqual(NotifyLiveText.age(since: base, now: base.addingTimeInterval(59)), "now")
        XCTAssertEqual(NotifyLiveText.age(since: base, now: base.addingTimeInterval(60)), "1m ago")
        XCTAssertEqual(NotifyLiveText.age(since: base, now: base.addingTimeInterval(3 * 3600)), "3h ago")
        XCTAssertEqual(NotifyLiveText.age(since: base, now: base.addingTimeInterval(2 * 86_400)), "2d ago")
        XCTAssertEqual(NotifyLiveText.age(since: base, now: base.addingTimeInterval(-5)), "now")
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: "Uber", live: live(chip: "4 min"), now: base)
        _ = store.post(id: "l1", pkg: "com.uber", label: "Uber", live: live(chip: "3 min"),
                       now: base.addingTimeInterval(180))
        let item = store.item("l1")!
        XCTAssertEqual(item.started, base)
        XCTAssertEqual(NotifyLiveText.menuTitle(item, now: base.addingTimeInterval(180)),
                       "Uber · 3 min · 3m ago")
        // A coalesced update keeps the first post's time through the flush too.
        _ = store.post(id: "l1", pkg: "com.uber", label: "Uber", live: live(chip: "2 min"),
                       now: base.addingTimeInterval(180.5))
        let flushed = store.flush(now: base.addingTimeInterval(181.5))
        XCTAssertEqual(flushed.first?.started, base)
    }

    /// [LIVE-11] A chronometer is the state word, in its own direction.
    func testAChronometerRunsInItsOwnDirection() {
        let chrono = base.addingTimeInterval(65)
        let down = NotifyLiveItem(id: "l1", pkg: "com.uber", label: "Uber", chip: nil,
                                  progress: nil, chrono: chrono, countDown: true, updated: base)
        XCTAssertEqual(NotifyLiveText.menuTitle(down, now: base), "Uber · 1:05 · now")
        // Countdown passed zero: it stays at 0:00 rather than going negative.
        XCTAssertEqual(NotifyLiveText.clock(chrono, countDown: true,
                                            now: base.addingTimeInterval(120)), "0:00")
        let up = NotifyLiveItem(id: "l1", pkg: "com.uber", label: "Uber", chip: nil,
                                progress: nil, chrono: base, countDown: false, updated: base)
        XCTAssertEqual(NotifyLiveText.state(up, now: base.addingTimeInterval(3723)), "1:02:03")
    }

    /// [LIVE-11] The drawn bar's fill clamps to 0…1 and VoiceOver reads it as
    /// a percentage.
    @MainActor
    func testTheProgressClampsAndReadsAsAPercentage() {
        XCTAssertEqual(NotifyLiveText.fraction(-1), 0)
        XCTAssertEqual(NotifyLiveText.fraction(0.44), 0.44)
        XCTAssertEqual(NotifyLiveText.fraction(2), 1)
        XCTAssertEqual(NotifyLiveText.percent(0.6), "60 %")
        XCTAssertEqual(NotifyLiveText.percent(1.4), "100 %")
        let box = CGRect(x: 0, y: 0, width: 200, height: 10)
        let half = WaveLine(from: 0, to: 0.5, phase: 0, height: 3).path(in: box)
        XCTAssertEqual(half.boundingRect.width, 100, accuracy: 2)
        XCTAssertTrue(WaveLine(from: 0, to: 0, phase: 0, height: 3).path(in: box).isEmpty)
        let over = WaveLine(from: 0, to: NotifyLiveText.fraction(3), phase: 0, height: 3).path(in: box)
        XCTAssertEqual(over.boundingRect.width, 200, accuracy: 2)
    }

    // MARK: ended rows (LIVE-13 slice)

    /// [LIVE-13] An ended row stays, muted, for 60 s with its end time, then
    /// leaves; it is in memory only and leaves the live set at once.
    func testAnEndedRowIsHeldForAMinute() {
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: "Uber", live: live(chip: "Delivered"), now: base)
        let endedAt = base.addingTimeInterval(30)
        XCTAssertTrue(store.end("l1", now: endedAt))
        XCTAssertTrue(store.items.isEmpty, "the live set drops it at once")
        XCTAssertEqual(store.closing.map(\.id), ["l1"])
        XCTAssertEqual(store.closing.first?.ended, endedAt)
        XCTAssertEqual(store.nextClosingDue, endedAt.addingTimeInterval(60))
        XCTAssertFalse(store.pruneClosing(now: endedAt.addingTimeInterval(59)))
        XCTAssertEqual(store.closing.count, 1)
        XCTAssertTrue(store.pruneClosing(now: endedAt.addingTimeInterval(60)))
        XCTAssertTrue(store.closing.isEmpty)
        XCTAssertNil(store.nextClosingDue)
        // Ending what is not live holds nothing.
        XCTAssertFalse(store.end("l9", now: endedAt))
        XCTAssertTrue(store.closing.isEmpty)
    }

    /// [LIVE-13] The same activity posting again is live again, not ended;
    /// clearing (disconnect, switch off) drops the held rows too.
    func testARepostOrAClearDropsTheEndedRow() {
        let store = NotifyLiveStore()
        _ = store.post(id: "l1", pkg: "com.uber", label: "Uber", live: live(chip: "4 min"), now: base)
        store.end("l1", now: base.addingTimeInterval(1))
        XCTAssertEqual(store.post(id: "l1", pkg: "com.uber", label: "Uber",
                                  live: live(chip: "3 min"), now: base.addingTimeInterval(2)), .banner)
        XCTAssertTrue(store.closing.isEmpty)
        store.end("l1", now: base.addingTimeInterval(3))
        XCTAssertEqual(store.closing.count, 1)
        store.clear()
        XCTAssertTrue(store.closing.isEmpty)
    }

    /// [LIVE-13] "Uber · Delivered · ended 12:40": the app, its last chip and
    /// the end time.
    func testTheEndedRowNamesItsEndTime() {
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let ended = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12, minute: 40))!
        let item = NotifyLiveItem(id: "l1", pkg: "com.uber", label: "Uber", chip: "Delivered",
                                  progress: 1, chrono: nil, countDown: false, updated: base,
                                  started: base, ended: ended)
        let locale = Locale(identifier: "en_GB")
        XCTAssertEqual(NotifyLiveText.endedTitle(item, locale: locale, timeZone: utc),
                       "Uber · Delivered · ended 12:40")
        var bare = item
        bare.chip = nil
        bare.label = nil
        XCTAssertEqual(NotifyLiveText.endedTitle(bare, locale: locale, timeZone: utc),
                       "com.uber · ended 12:40")
    }

    /// [PANEL-15] The card's ended rows leave out one dismissed while live and
    /// one that is live again.
    func testTheCardsEndedRowsSkipDismissedAndLiveOnes() {
        let one = NotifyLiveItem(id: "n1", pkg: "a", label: "A", chip: nil, progress: nil,
                                 chrono: nil, countDown: false, updated: base, ended: base)
        let two = NotifyLiveItem(id: "n2", pkg: "b", label: "B", chip: nil, progress: nil,
                                 chrono: nil, countDown: false, updated: base, ended: base)
        var liveTwo = two
        liveTwo.ended = nil
        XCTAssertEqual(PhonePanelLiveRows.ended([one, two], live: [], dismissed: []).map(\.id), ["n1", "n2"])
        XCTAssertEqual(PhonePanelLiveRows.ended([one, two], live: [], dismissed: ["n1"]).map(\.id), ["n2"])
        XCTAssertEqual(PhonePanelLiveRows.ended([one, two], live: [liveTwo], dismissed: []).map(\.id), ["n1"])
    }

    // MARK: the wire's live object

    func testTheWireLiveObjectIsCappedAndClamped() {
        let parsed = NotifyLive(json: ["progress": 1.7, "chip": "  4 min to arrival  ",
                                       "chrono": 1_700_000_000_000, "countDown": true])!
        XCTAssertEqual(parsed.progress!, 1.0, accuracy: 0.0001)
        XCTAssertEqual(parsed.chip, "4 min to arrival")
        XCTAssertNotNil(parsed.chrono)
        XCTAssertTrue(parsed.countDown)

        XCTAssertNil(NotifyLive(json: nil))
        XCTAssertNil(NotifyLive(json: "nope"))
        let empty = NotifyLive(json: [String: Any]())!
        XCTAssertNil(empty.progress)
        XCTAssertNil(empty.chip)
        let negated = NotifyLive(json: ["progress": -3, "chrono": 0])!
        XCTAssertEqual(negated.progress!, 0, accuracy: 0.0001)
        XCTAssertNil(negated.chrono, "a zero chrono is not a time")
    }

    // MARK: image caps and records

    func testImageCapsAcceptOnlyThePhonePromisedShape() {
        XCTAssertNil(NotifyImageCaps.refusal(mime: "image/jpeg", width: 512, height: 384,
                                             decoded: 100_000))
        XCTAssertNil(NotifyImageCaps.refusal(mime: "image/png", width: 1024, height: 1, decoded: 1))
        XCTAssertEqual(NotifyImageCaps.refusal(mime: "image/gif", width: 10, height: 10, decoded: 10),
                       "mime")
        XCTAssertEqual(NotifyImageCaps.refusal(mime: "image/jpeg", width: 1025, height: 10, decoded: 10),
                       "size")
        XCTAssertEqual(NotifyImageCaps.refusal(mime: "image/jpeg", width: 0, height: 10, decoded: 10),
                       "size")
        XCTAssertEqual(NotifyImageCaps.refusal(mime: "image/jpeg", width: 10, height: 10,
                                               decoded: NotifyImageCaps.maxBytes + 1), "bytes")
        XCTAssertEqual(NotifyImageCaps.refusal(mime: "image/jpeg", width: 10, height: 10, decoded: 0),
                       "bytes")
        XCTAssertEqual(NotifyImageCaps.fileExtension("image/png"), "png")
        XCTAssertEqual(NotifyImageCaps.fileExtension("image/jpeg"), "jpg")
    }

    func testImageAndLiveLinesCarryOnlyFacts() {
        let info = NotifyImageInfo(mime: "image/jpeg", width: 512, height: 384, size: 1234,
                                   attachment: "/tmp/p/notify/pd.phone.k1.jpg")
        XCTAssertEqual(NotifyMapping.record(image: "k1", info: info),
                       "notify image id=k1 image=image/jpeg w=512 h=384 size=1234"
                       + " attachment=/tmp/p/notify/pd.phone.k1.jpg")
        XCTAssertEqual(NotifyMapping.record(imageRefused: "k1", reason: "bytes"),
                       "notify image id=k1 refused=bytes")
        XCTAssertEqual(NotifyMapping.record(imageLate: "k1"), "notify image id=k1 late")
        let at = Date(timeIntervalSince1970: 1_700_000_000.5)
        XCTAssertEqual(NotifyMapping.record(live: "l1", progress: 0.62, chip: "4 min",
                                            chrono: false, countDown: false, at: at),
                       "notify live id=l1 progress=6 chip=5 chrono=0 countDown=0 at=1700000000500")
        XCTAssertEqual(NotifyMapping.record(live: "l1", progress: nil, chip: nil,
                                            chrono: true, countDown: true, at: at),
                       "notify live id=l1 progress=- chip=0 chrono=1 countDown=1 at=1700000000500")
        XCTAssertEqual(NotifyMapping.record(liveEnded: "l1"), "notify live id=l1 end")
    }

    func testThePostLineSaysItIsLiveAndCarriesTheImageFacts() {
        let n = PhoneNotification(id: "l1", pkg: "com.uber", when: nil, title: "Ride",
                                  text: "Arriving", live: live(progress: 0.2))
        let facts = NotifyBannerFacts(alert: true, banners: 1, presented: 1, quiet: 0)
        var line = NotifyMapping.record(posted: n, title: "Ride (Nicky)", body: "Arriving",
                                        thread: "phone-1", code: false, category: "pd.n.x",
                                        facts: facts)
        XCTAssertTrue(line.hasSuffix(" live=1"))
        let info = NotifyImageInfo(mime: "image/jpeg", width: 160, height: 120, size: 1615)
        line = NotifyMapping.record(posted: n, title: "Ride (Nicky)", body: "Arriving",
                                    thread: "phone-1", code: false, category: "pd.n.x",
                                    facts: facts, image: info)
        XCTAssertTrue(line.contains(" image=image/jpeg w=160 h=120 size=1615"))
    }

    // MARK: session decode

    func testNotifyImageFrameDecodesToAnEvent() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "t": "notify.image", "id": "k1", "mime": "image/jpeg", "w": 160, "h": 120,
            "data": Data([0xFF, 0xD8, 0xFF]).base64EncodedString(),
        ])
        let frame = JSONFrame.decode(payload: [UInt8](payload))!
        XCTAssertEqual(frame.string("t"), "notify.image")
        XCTAssertEqual(frame.int("w"), 160)
        XCTAssertEqual(frame.data("data"), Data([0xFF, 0xD8, 0xFF]))
    }
}
