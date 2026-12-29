// "Remind Me" on a row of Waiting for you (NOTIFY-34): the phone puts the
// notification away and posts it again itself, so the Mac keeps no timer and no
// list. Pure, so every step is a test.

import ContiguaCore
import Foundation

/// The lengths the menu offers.
struct RemindLater: Equatable, Identifiable {
    let label: String
    let back: Date

    var id: String { label }

    static let morning = 9
    /// Until then the night still belongs to the day before.
    static let nightEnds = 5

    static func choices(now: Date, calendar: Calendar = .current) -> [RemindLater] {
        var all = [RemindLater(label: "In 15 Minutes", back: now.addingTimeInterval(15 * 60)),
                   RemindLater(label: "In 1 Hour", back: now.addingTimeInterval(60 * 60))]
        let night = calendar.component(.hour, from: now) < nightEnds
        if let day = night ? now : calendar.date(byAdding: .day, value: 1, to: now),
           let nine = calendar.date(bySettingHour: morning, minute: 0, second: 0, of: day) {
            all.append(RemindLater(label: night ? "This Morning" : "Tomorrow Morning", back: nine))
        }
        return all
    }

    /// "Back at 15:30", "Back tomorrow at 9:00".
    static func said(back: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        let time = back.formatted(style)
        return calendar.isDate(back, inSameDayAs: now) ? "Back at \(time)" : "Back tomorrow at \(time)"
    }
}

/// The Mac says it is done only once the phone has taken them away.
struct RemindMachine: Equatable {
    enum State: Equatable {
        case idle
        case waiting(ids: Set<String>, back: Date)
    }

    enum Event: Equatable {
        case asked(ids: [String], back: Date)
        case left(id: String)
        case timedOut
        /// The phone went away: nothing can be known.
        case gone
    }

    enum Action: Equatable {
        case send(ids: [String], back: Date)
        case startTimer
        case stopTimer
        case sayBack(Date)
        case sayKept
    }

    static let patience: TimeInterval = 3

    private(set) var state = State.idle

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .asked(let ids, _)) where ids.isEmpty:
            return []
        case (.idle, .asked(let ids, let back)):
            state = .waiting(ids: Set(ids), back: back)
            return [.send(ids: ids, back: back), .startTimer]
        case (.waiting(let before, _), .asked(let ids, let back)):
            // The newest ask is the one the words are about.
            state = .waiting(ids: before.union(ids), back: back)
            return [.send(ids: ids, back: back), .startTimer]
        case (.waiting(let ids, let back), .left(let id)):
            guard ids.contains(id) else { return [] }
            let left = ids.subtracting([id])
            guard left.isEmpty else {
                state = .waiting(ids: left, back: back)
                return []
            }
            state = .idle
            return [.stopTimer, .sayBack(back)]
        case (.waiting, .timedOut):
            state = .idle
            return [.sayKept]
        case (.waiting, .gone):
            state = .idle
            return [.stopTimer]
        case (.idle, .left), (.idle, .timedOut), (.idle, .gone):
            return []
        }
    }
}

extension ConnectionController {
    /// A row's **Remind Me**.
    func remind(_ items: [WaitingItem], back: Date) {
        guard link.isOnline else { return }
        remindStep(.asked(ids: items.filter(\.clears).map(\.id), back: back))
    }

    func remindStep(_ event: RemindMachine.Event) {
        for action in remindMachine.handle(event) {
            switch action {
            case .send(let ids, let back):
                let seconds = max(60, back.timeIntervalSinceNow)
                for id in ids { snoozeOnPhone(id: id, seconds: seconds) }
            case .startTimer:
                remindTimer?.cancel()
                remindTimer = Task { [weak self] in
                    guard (try? await Task.sleep(for: .seconds(RemindMachine.patience))) != nil else { return }
                    self?.remindStep(.timedOut)
                }
            case .stopTimer:
                remindTimer?.cancel()
                remindTimer = nil
            case .sayBack(let back): sayInPill(RemindLater.said(back: back, now: Date()))
            case .sayKept: sayInPill("Your phone kept it")
            }
        }
    }
}
