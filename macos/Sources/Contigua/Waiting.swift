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

/// What a notification is about, as the phone says it; nil when it says nothing.
enum NotifyKind: String, Equatable {
    case message
    case call
    case mail
    case reminder
}

/// One notification. It never reaches a log.
struct WaitingItem: Identifiable, Equatable {
    let id: String
    let pkg: String
    let phoneId: String
    let title: String
    let detail: String
    let action: WaitingAction?
    /// Something still going on: the row draws its progress or its clock.
    let live: NotifyLiveItem?
    let app: String
    let kind: NotifyKind?
    /// The app put it with the phone's silent ones.
    let quiet: Bool
    /// The conversation it belongs to, as `share.ways` names it (NOTIFY-28).
    let chat: String?

    init(id: String, pkg: String, phoneId: String, label: String?, title: String?, text: String?,
         action: WaitingAction?, code: String?, live: NotifyLiveItem?, kind: NotifyKind? = nil, quiet: Bool = false, chat: String? = nil) {
        let app = label ?? pkg
        let heading = title.flatMap { $0.isEmpty ? nil : $0 } ?? app
        self.id = id
        self.pkg = pkg
        self.phoneId = phoneId
        self.title = code ?? heading
        self.detail = code != nil ? app : text.flatMap { $0.isEmpty ? nil : $0 } ?? (heading == app ? "" : app)
        self.action = live == nil ? action : nil
        self.live = live
        self.app = app
        self.kind = kind
        self.quiet = quiet
        self.chat = chat
    }

    /// Whether a person would reach for the phone over it. The rest is one
    /// click away, never in the way.
    var needsPerson: Bool {
        if live != nil || action == .copyCode { return true }
        if quiet { return false }
        switch kind {
        case .message, .call, .reminder: return true
        case .mail: return false
        case nil:
            if case .reply = action { return true }
            return false
        }
    }

    /// The letter in the row's shape; a code's row wears its app's.
    var initial: String {
        // "3 missed calls" is no name: the app's letter says more.
        Self.initial(of: action == .copyCode || title.first?.isLetter != true ? app : title)
    }

    static func initial(of words: String) -> String {
        words.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "•"
    }

    /// Each app keeps one shape, never the circle: that one means at rest.
    var shape: CoShape { CoShape.standing(for: pkg) }
}

/// One row: a notification and how many more like it stand behind it.
struct WaitingRowItem: Identifiable, Equatable {
    let id: String
    /// The newest of them.
    let item: WaitingItem
    let count: Int
    /// The rest of one app, named by the app.
    let isApp: Bool

    var title: String { isApp ? item.app : item.title }
    var detail: String { isApp && item.title != item.app ? item.title : item.detail }
    var action: WaitingAction? { isApp ? nil : item.action }
    /// The chat a file dropped here goes to (SHARE-33); a code, a live activity
    /// or a missed call is no place for one.
    var chat: String? {
        guard !isApp, item.live == nil, item.action != .copyCode, item.kind != .call else { return nil }
        return item.chat
    }
    var initial: String {
        isApp ? WaitingItem.initial(of: item.app) : item.initial
    }
}

/// The notifications as the window lists them (DECK-40): the few a person
/// would act on first, and every other app as one row behind "N more".
struct WaitingBoard: Equatable {
    static let shown = 4
    /// The system's own notices about itself.
    static let system: Set<String> = ["android", "com.android.systemui"]

    let first: [WaitingRowItem]
    let more: [WaitingRowItem]

    /// How many notifications stand behind the button.
    var moreCount: Int { more.reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { first.isEmpty && more.isEmpty }

    static func of(_ items: [WaitingItem]) -> WaitingBoard {
        let known = items.filter { !system.contains($0.pkg) }
        let people = grouped(known.filter(\.needsPerson), isApp: false) { item in
            if item.live != nil || item.action == .copyCode { return item.id }
            return item.kind == .call ? item.pkg : "\(item.pkg)/\(item.title)"
        }
        // A code runs out and a live one moves: neither waits behind the button.
        let urgent = people.filter { $0.item.live != nil || $0.item.action == .copyCode }
        let ordered = urgent + people.filter { row in !urgent.contains { $0.id == row.id } }
        let rest = grouped(known.filter { !$0.needsPerson }, isApp: true, key: \.pkg)
        return WaitingBoard(first: Array(ordered.prefix(shown)), more: Array(ordered.dropFirst(shown)) + rest)
    }

    private static func grouped(_ items: [WaitingItem], isApp: Bool,
                                key: (WaitingItem) -> String) -> [WaitingRowItem] {
        var order: [String] = []
        var groups: [String: [WaitingItem]] = [:]
        for item in items {
            let key = key(item)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.compactMap { key in
            groups[key].flatMap { group in
                group.first.map { WaitingRowItem(id: (isApp ? "app/" : "") + key, item: $0, count: group.count, isApp: isApp) }
            }
        }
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
    case rows(WaitingBoard)

    static func of(online: Bool, sharing: Bool, accessMissing: Bool, items: [WaitingItem]) -> WaitingContent {
        guard online else { return .hidden }
        guard sharing else { return .off }
        guard !accessMissing else { return .noAccess }
        let board = WaitingBoard.of(items)
        return board.isEmpty ? .caughtUp : .rows(board)
    }
}

/// The window's two pages with a phone (DECK-13): what waits, and every app by
/// name. A search always shows the apps; clearing it returns to its page.
enum DeckPlace: String, Equatable {
    case catchUp
    case apps

    static func shown(_ place: DeckPlace, query: String) -> DeckPlace {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? place : .apps
    }
}
