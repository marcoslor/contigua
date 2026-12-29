// "Remind Me" on a row of Waiting for you (docs/specs/notifications.md NOTIFY-34).

import XCTest
@testable import Contigua

final class RemindMeTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func at(day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }

    /// [NOTIFY-34] After midnight the next morning is this one, not a day later.
    func testTheLengths() throws {
        let noon = RemindLater.choices(now: try at(day: 29, 12), calendar: calendar)
        XCTAssertEqual(noon.map(\.label), ["In 15 Minutes", "In 1 Hour", "Tomorrow Morning"], "[NOTIFY-34]")
        XCTAssertEqual(noon.map(\.back), [try at(day: 29, 12, 15), try at(day: 29, 13), try at(day: 30, 9)], "[NOTIFY-34]")
        let night = RemindLater.choices(now: try at(day: 30, 0, 30), calendar: calendar)
        XCTAssertEqual(night.last, RemindLater(label: "This Morning", back: try at(day: 30, 9)), "[NOTIFY-34]")
        XCTAssertEqual(RemindLater.choices(now: try at(day: 30, 5), calendar: calendar).last?.back, try at(day: 31, 9), "[NOTIFY-34]")
    }

    /// [NOTIFY-34]
    func testTheWords() throws {
        let locale = Locale(identifier: "pt_BR"), now = try at(day: 29, 23, 30)
        XCTAssertEqual(RemindLater.said(back: try at(day: 29, 23, 45), now: now, calendar: calendar, locale: locale), "Back at 23:45")
        XCTAssertEqual(RemindLater.said(back: try at(day: 30, 13, 30), now: now, calendar: calendar, locale: locale), "Back tomorrow at 13:30")
    }

    /// [NOTIFY-34] Every step: nothing is said before the phone did it.
    func testTheMacSaysItOnlyOnceThePhoneDid() {
        let soon = Date(timeIntervalSince1970: 900), later = Date(timeIntervalSince1970: 3600)
        var machine = RemindMachine()
        for event in [RemindMachine.Event.left(id: "a"), .timedOut, .gone, .asked(ids: [], back: soon)] {
            XCTAssertEqual(machine.handle(event), [], "[NOTIFY-34] nothing was asked")
        }
        XCTAssertEqual(machine.handle(.asked(ids: ["a", "b"], back: soon)), [.send(ids: ["a", "b"], back: soon), .startTimer])
        XCTAssertEqual(machine.handle(.asked(ids: [], back: later)), [])
        XCTAssertEqual(machine.handle(.left(id: "z")), [], "[NOTIFY-34] another one left")
        XCTAssertEqual(machine.handle(.left(id: "a")), [])
        XCTAssertEqual(machine.handle(.asked(ids: ["c"], back: later)), [.send(ids: ["c"], back: later), .startTimer])
        XCTAssertEqual(machine.handle(.left(id: "b")), [])
        XCTAssertEqual(machine.handle(.left(id: "c")), [.stopTimer, .sayBack(later)], "[NOTIFY-34]")
        XCTAssertEqual(machine.state, .idle)

        _ = machine.handle(.asked(ids: ["a"], back: soon))
        XCTAssertEqual(machine.handle(.timedOut), [.sayKept], "[NOTIFY-34] the phone kept it")
        XCTAssertEqual(machine.state, .idle)

        _ = machine.handle(.asked(ids: ["a"], back: soon))
        XCTAssertEqual(machine.handle(.gone), [.stopTimer], "[NOTIFY-34] nothing can be known")
        XCTAssertEqual(machine.state, .idle)
    }
}
