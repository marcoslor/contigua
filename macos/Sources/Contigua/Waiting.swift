// "Waiting for you" (DECK-40): the phone's notifications as rows of the Mac
// window. A row lives exactly as long as the notification does on the phone:
// this is never a history. Pure, so every rule is pinned without a window.

import ContiguaCore
import ContiguaWindowHost
import Foundation

/// The one thing a row's button does.
enum WaitingAction: Equatable {
    case copyCode
    case reply(index: Int)
    case openLink
    /// One of the notification's own buttons, in the phone's words.
    case phone(index: Int, title: String)

    var label: String {
        switch self {
        case .copyCode: "Copy"
        case .reply: "Reply"
        case .openLink: "Open link"
        case .phone(_, let title): title
        }
    }

    /// A code is what the message is for, an answer beats a link, and the
    /// phone's own first button is what is left.
    static func choose(actions: [NotifyActionInfo], hasCode: Bool, hasLink: Bool) -> WaitingAction? {
        if hasCode { return .copyCode }
        if let reply = actions.first(where: \.reply) { return .reply(index: reply.i) }
        if hasLink { return .openLink }
        return actions.first.map { .phone(index: $0.i, title: $0.title) }
    }
}

/// One row. It never reaches a log.
struct WaitingItem: Identifiable, Equatable {
    let id: String
    let pkg: String
    let phoneId: String
    let title: String
    let detail: String
    let action: WaitingAction?
    /// Something still going on: the row draws its progress or its clock.
    let live: NotifyLiveItem?

    init(id: String, pkg: String, phoneId: String, label: String?, title: String?, text: String?,
         action: WaitingAction?, code: String?, live: NotifyLiveItem?) {
        let app = label ?? pkg
        let heading = title.flatMap { $0.isEmpty ? nil : $0 } ?? app
        self.id = id
        self.pkg = pkg
        self.phoneId = phoneId
        self.title = code ?? heading
        self.detail = code != nil ? app : text.flatMap { $0.isEmpty ? nil : $0 } ?? (heading == app ? "" : app)
        self.action = live == nil ? action : nil
        self.live = live
    }

    /// The letter in the row's shape; a code's row wears its app's.
    var initial: String {
        let source = action == .copyCode ? detail : title
        return source.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "•"
    }

    /// Each app keeps one shape, never the circle: that one means at rest.
    var shape: CoShape {
        let alive = CoShape.allCases.filter { $0 != .circle }
        let sum = pkg.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 }
        return alive[sum % alive.count]
    }
}

/// What the "Waiting for you" part of the window says.
enum WaitingContent: Equatable {
    /// The phone is away: nothing can be known, so nothing is claimed.
    case hidden
    /// Notification sharing is off, as it is until a person turns it on.
    case off
    /// The phone has not given Contigua access to its notifications.
    case noAccess
    case caughtUp
    case rows([WaitingItem])

    static func of(online: Bool, sharing: Bool, accessMissing: Bool, items: [WaitingItem]) -> WaitingContent {
        guard online else { return .hidden }
        guard sharing else { return .off }
        guard !accessMissing else { return .noAccess }
        return items.isEmpty ? .caughtUp : .rows(items)
    }
}

/// The window's two pages with a phone (DECK-13). A search always shows the
/// apps; clearing it returns to the page it started from.
enum DeckPlace: String, Equatable {
    case catchUp
    case apps

    static func shown(_ place: DeckPlace, query: String) -> DeckPlace {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? place : .apps
    }
}
