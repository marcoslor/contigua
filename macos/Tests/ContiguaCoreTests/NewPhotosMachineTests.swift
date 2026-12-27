// "Just taken" (NewPhotos.swift): every phase × event of the machine, which
// pictures count, and the per-phone switch's storage.

import XCTest
@testable import ContiguaCore

final class NewPhotosMachineTests: XCTestCase {
    private typealias Machine = NewPhotosMachine

    private static let one = NewPhoto(path: "DCIM/Camera/1.jpg", etag: "a", size: 1,
                                      takenAt: Date(timeIntervalSince1970: 1), kind: .photo)
    private static let two = NewPhoto(path: "DCIM/Camera/2.jpg", etag: "b", size: 2,
                                      takenAt: Date(timeIntervalSince1970: 2), kind: .photo)

    /// The phases in which the phone is there to ask.
    private let live: [Machine.Phase] = [.loading, .empty, .showing([NewPhotosMachineTests.one]), .denied]
    private var all: [Machine.Phase] { [.off, .offline] + live }
    private let looks: [Machine.Look] = [.idle, .running, .runningAgain]

    private func state(_ phase: Machine.Phase, _ look: Machine.Look = .idle, seen: Bool = true) -> Machine.State {
        Machine.State(phase: phase, look: look, seen: seen, phone: "a")
    }

    private func check(_ before: Machine.State, _ event: Machine.Event, _ after: Machine.State,
                       _ actions: [Machine.Action], _ id: String, line: UInt = #line) {
        let got = Machine.handle(before, event)
        XCTAssertEqual(got.state, after, "[\(id)] \(event)", line: line)
        XCTAssertEqual(got.actions, actions, "[\(id)] \(event)", line: line)
    }

    // MARK: - The switch and the link

    func testOffAsksNothingWhateverHappens() {
        let events: [Machine.Event] = [.seen(true), .seen(false), .windowClosed, .changed, .found([Self.one]),
                                       .refused, .failed, .stands(phone: "a", .off)]
        for event in events {
            let got = Machine.handle(state(.off, seen: false), event)
            XCTAssertEqual(got.state.phase, .off, "[PHOTOS-1] \(event)")
            XCTAssertEqual(got.actions, [], "[PHOTOS-1] \(event)")
        }
    }

    func testTurningItOnLooksOnlyWithAPhoneAndAPageInView() {
        check(state(.off), .stands(phone: "a", .online), state(.loading, .running), [.look], "PHOTOS-3")
        check(state(.off, seen: false), .stands(phone: "a", .online), state(.loading, seen: false), [], "PHOTOS-3")
        check(state(.off), .stands(phone: "a", .offline), state(.offline), [], "PHOTOS-3")
    }

    func testTurningItOffDropsEverything() {
        for phase in [.offline] + live {
            check(state(phase), .stands(phone: "a", .off), state(.off), [.stop, .dropThumbs, .dropReads], "PHOTOS-4")
        }
    }

    func testALostPhoneKeepsTheThumbnailsAndAReturnLooksAgain() {
        for phase in live {
            for look in looks {
                check(state(phase, look), .stands(phone: "a", .offline), state(.offline), [.stop], "PHOTOS-9")
            }
        }
        check(state(.offline), .stands(phone: "a", .offline), state(.offline), [], "PHOTOS-9")
        check(state(.offline), .stands(phone: "a", .online), state(.loading, .running), [.look], "PHOTOS-9")
        check(state(.offline, seen: false), .stands(phone: "a", .online), state(.loading, seen: false), [],
              "PHOTOS-3")
    }

    func testAPhoneThatStaysOnlineChangesNothing() {
        for phase in live {
            for look in looks {
                check(state(phase, look), .stands(phone: "a", .online), state(phase, look), [], "PHOTOS-3")
            }
        }
    }

    func testAnotherPhoneStartsFromNothing() {
        let drop: [Machine.Action] = [.stop, .dropThumbs, .dropReads]
        for phase in [.offline] + live {
            var next = Machine.State(phase: .off, seen: true, phone: "b")
            check(state(phase, .idle), .stands(phone: "b", .off), next, drop, "PHOTOS-4")
            next.phase = .offline
            check(state(phase, .idle), .stands(phone: "b", .offline), next, drop, "PHOTOS-4")
            next.phase = .loading
            next.look = .running
            check(state(phase, .idle), .stands(phone: "b", .online), next, drop + [.look], "PHOTOS-4")
        }
        check(state(.showing([Self.one]), .running), .stands(phone: nil, .off),
              Machine.State(phase: .off, seen: true, phone: nil), drop, "PHOTOS-4")
        check(state(.off), .stands(phone: "b", .online),
              Machine.State(phase: .loading, look: .running, seen: true, phone: "b"), [.look], "PHOTOS-3")
    }

    // MARK: - The page

    func testThePageInViewLooksAndOutOfViewStops() {
        for phase in live {
            check(state(phase, seen: false), .seen(true), state(phase, .running), [.look], "PHOTOS-3")
            for look in looks {
                check(state(phase, look), .seen(false), state(phase, seen: false), [.stop], "PHOTOS-3")
                check(state(phase, look), .seen(true), state(phase, look), [], "PHOTOS-3")
            }
        }
        for phase in [Machine.Phase.off, .offline] {
            check(state(phase, seen: false), .seen(true), state(phase), [], "PHOTOS-3")
            check(state(phase), .seen(false), state(phase, seen: false), [], "PHOTOS-3")
        }
    }

    /// An original on its way is not stopped: a drag can outlive the window.
    func testAClosedWindowForgetsThePhotos() {
        for phase in live {
            for look in looks {
                check(state(phase, look), .windowClosed, state(.loading, seen: false), [.stop, .dropThumbs], "PHOTOS-4")
            }
        }
        check(state(.offline), .windowClosed, state(.offline, seen: false), [.dropThumbs], "PHOTOS-4")
        check(state(.off), .windowClosed, state(.off, seen: false), [], "PHOTOS-4")
    }

    // MARK: - A look

    func testOneLookAtATimeAndAChangeMeanwhileIsOneMore() {
        for phase in live {
            check(state(phase), .changed, state(phase, .running), [.look], "PHOTOS-8")
            check(state(phase, .running), .changed, state(phase, .runningAgain), [], "PHOTOS-8")
            check(state(phase, .runningAgain), .changed, state(phase, .runningAgain), [], "PHOTOS-8")
            check(state(phase, seen: false), .changed, state(phase, seen: false), [], "PHOTOS-3")
        }
        for phase in [Machine.Phase.off, .offline] {
            check(state(phase), .changed, state(phase), [], "PHOTOS-3")
        }
    }

    func testALookEndsInWhatThePhoneSaid() {
        let photos = [Self.two, Self.one]
        for phase in live {
            check(state(phase, .running), .found(photos), state(.showing(photos)), [.showThumbs(photos)], "PHOTOS-2")
            check(state(phase, .running), .found([]), state(.empty), [.showThumbs([])], "PHOTOS-9")
            check(state(phase, .running), .refused, state(.denied), [.dropThumbs], "PHOTOS-9")
            check(state(phase, .running), .failed, state(phase), [], "PHOTOS-9")

            check(state(phase, .runningAgain), .found(photos), state(.showing(photos), .running),
                  [.showThumbs(photos), .look], "PHOTOS-8")
            check(state(phase, .runningAgain), .found([]), state(.empty, .running), [.showThumbs([]), .look], "PHOTOS-8")
            check(state(phase, .runningAgain), .refused, state(.denied, .running), [.dropThumbs, .look], "PHOTOS-8")
            check(state(phase, .runningAgain), .failed, state(phase, .running), [.look], "PHOTOS-8")
        }
    }

    func testTheEndOfADroppedLookChangesNothing() {
        for phase in all {
            for event in [Machine.Event.found([Self.two]), .refused, .failed] {
                check(state(phase), event, state(phase), [], "PHOTOS-4")
            }
        }
    }

    // MARK: - Which pictures

    func testOnlyTheNewestTwelveOfTheLastSevenDays() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        func photo(_ index: Int, age: TimeInterval) -> NewPhoto {
            NewPhoto(path: "DCIM/Camera/\(index).jpg", etag: "\(index)", size: 1,
                     takenAt: now.addingTimeInterval(-age), kind: .photo)
        }
        let week = NewPhotosRule.maxAge
        XCTAssertEqual(week, 7 * 86_400, "[PHOTOS-2]")
        XCTAssertEqual(NewPhotosRule.shown([photo(1, age: week + 1), photo(2, age: week), photo(3, age: 0)], now: now)
            .map(\.path), ["DCIM/Camera/3.jpg", "DCIM/Camera/2.jpg"], "[PHOTOS-2] seven days, newest first")
        let many = (0..<30).map { photo($0, age: Double($0)) }
        XCTAssertEqual(NewPhotosRule.shown(many.shuffled(), now: now), Array(many.prefix(12)), "[PHOTOS-2] twelve")
        XCTAssertEqual(NewPhotosRule.shown([], now: now), [], "[PHOTOS-2]")
    }

    func testOnlyTheCameraAndTheScreenshots() {
        XCTAssertEqual(NewPhotosRule.folders.map(\.path),
                       ["DCIM/Camera", "Pictures/Screenshots", "DCIM/Screenshots"], "[PHOTOS-2]")
    }
}
