// "Waiting for you" (DECK-40): the phone's notifications as rows of the Mac
// window. A row lives exactly as long as the notification does on the phone:
// this is never a history. Pure, so every rule is pinned without a window.

import AppKit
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
    /// Whether the person may take it off the phone; what runs there stays.
    let clears: Bool
    /// The picture its app gave it, in memory only (NOTIFY-30).
    let face: NSImage?
    /// What its app sorts it under (NOTIFY-33).
    let channel: NotifyChannel?
    /// The person marked its conversation as a priority one on the phone (NOTIFY-35).
    let priority: Bool
    /// The phone's own Do Not Disturb kept it silent (NOTIFY-36).
    let held: Bool
    /// When the phone posted it, on the phone's clock.
    let when: Date?

    init(id: String, pkg: String, phoneId: String, label: String?, title: String?, text: String?,
         action: WaitingAction?, code: String?, live: NotifyLiveItem?, kind: NotifyKind? = nil, quiet: Bool = false, chat: String? = nil, clears: Bool = true, face: NSImage? = nil,
         channel: NotifyChannel? = nil, priority: Bool = false, held: Bool = false, when: Date? = nil) {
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
        self.clears = clears && live == nil
        self.face = face
        self.channel = channel
        self.priority = priority
        self.held = held
        self.when = when
    }

    /// Whether a person would reach for the phone over it. The rest is one
    /// click away, never in the way.
    var needsPerson: Bool {
        if live != nil || action == .copyCode { return true }
        return !quiet && isPersonal
    }

    /// Someone, or the person's own reminder, is behind it, silenced or not.
    var isPersonal: Bool {
        if priority { return true }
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
    /// All of them, newest first.
    let items: [WaitingItem]
    /// The rest of one app, named by the app.
    let isApp: Bool
    /// What no person posted and no launcher lists, of several apps (DECK-47).
    var isOther = false
    /// One of those, under its row: named by its app.
    var inOther = false

    /// One of an open stack, under its first row (DECK-45).
    var inStack = false
    /// One of a person's: their name and Reply are on the row above.
    var isMessage = false

    var count: Int { items.count }
    var isStack: Bool { count > 1 }
    /// What clearing the row takes off the phone.
    var clearable: [WaitingItem] { items.filter(\.clears) }

    var title: String { isOther ? "Other" : isApp || inOther ? item.app : isMessage ? item.detail : item.title }
    var detail: String {
        if isOther { return apps.joined(separator: ", ") }
        return isMessage ? "" : (isApp || inOther) && item.title != item.app ? item.title : item.detail
    }

    /// Their names, each once, the newest first.
    private var apps: [String] {
        var seen = Set<String>()
        return items.map(\.app).filter { seen.insert($0).inserted }
    }

    /// Whether the row's menu can mute its app: what still runs keeps its row
    /// until it ends, and several apps have no one name.
    var mutes: Bool { !isOther && item.live == nil }
    /// The kinds its menu can mute alone, the newest first (NOTIFY-33).
    var kinds: [NotifyChannel] {
        guard mutes else { return [] }
        var seen = Set<NotifyChannel>()
        return items.compactMap(\.channel).filter { seen.insert($0).inserted }
    }
    /// What **Remind Me** puts away: a code runs out, and noise has no later (NOTIFY-34).
    var snoozable: [WaitingItem] { isOther || item.action == .copyCode ? [] : clearable }
    /// A circle is at rest: nothing in there waits for anyone.
    var shape: CoShape { isOther ? .circle : item.shape }

    /// The stack's own notifications, each a row, for when it is open.
    var stack: [WaitingRowItem] {
        guard isStack else { return [] }
        return items.map { WaitingRowItem(id: "\(id)#\($0.id)", item: $0, items: [$0], isApp: false, inOther: isOther, inStack: true,
                                          isMessage: !isApp && !isOther && item.kind != .call) }
    }
    var action: WaitingAction? { isApp || isOther || isMessage ? nil : item.action }
    /// The chat a file dropped here goes to (SHARE-33); a code, a live activity
    /// or a missed call is no place for one.
    var chat: String? {
        guard !isApp, !isOther, !inStack, item.live == nil, item.action != .copyCode, item.kind != .call else { return nil }
        return item.chat
    }
    var initial: String {
        isOther ? "•" : isApp ? WaitingItem.initial(of: item.app) : item.initial
    }
}

/// The notifications as the window lists them (DECK-40): the few a person
/// would act on first, then behind "N more" every other app as one row and, last,
/// the phone's own noise as a single one.
struct WaitingBoard: Equatable {
    static let shown = 4
    /// The system's own notices about itself.
    static let system: Set<String> = ["android", "com.android.systemui"]

    let first: [WaitingRowItem]
    let more: [WaitingRowItem]

    /// How many notifications stand behind the button.
    var moreCount: Int { more.reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { first.isEmpty && more.isEmpty }

    /// `iconless`: the packages the phone's launcher does not list.
    static func of(_ items: [WaitingItem], iconless: Set<String> = []) -> WaitingBoard {
        let known = items.filter { !system.contains($0.pkg) }
        let people = grouped(known.filter(\.needsPerson), isApp: false) { item in
            if item.live != nil || item.action == .copyCode { return item.id }
            return item.kind == .call ? item.pkg : "\(item.pkg)/\(item.title)"
        }
        // A code runs out and a live one moves: neither waits behind the button.
        let urgent = people.filter { $0.item.live != nil || $0.item.action == .copyCode }
        let others = people.filter { row in !urgent.contains { $0.id == row.id } }
        // The phone's own mark, never a list of the Mac's (NOTIFY-35).
        let ordered = urgent + others.filter(\.item.priority) + others.filter { !$0.item.priority }
        // DECK-47: a tool of the phone's or a silent post is not worth a row of
        // its own; one app's still is, under its name, and so is a silenced chat.
        let left = known.filter { !$0.needsPerson }
        let noise = left.filter { !$0.isPersonal && ($0.quiet || iconless.contains($0.pkg)) }
        let folds = Set(noise.map(\.pkg)).count > 1
        var rest = grouped(folds ? left.filter { !noise.contains($0) } : left, isApp: true, key: \.pkg)
        if folds { rest.append(WaitingRowItem(id: "other", item: noise[0], items: noise, isApp: false, isOther: true)) }
        return WaitingBoard(first: Array(ordered.prefix(shown)), more: Array(ordered.dropFirst(shown)) + rest)
    }

    /// The phone's "screenshot saved" says again what **Just taken** shows
    /// (DECK-48). Told by no words: a tool no launcher lists posted a picture
    /// right after one of those screenshots was taken.
    static func withoutShownScreenshots(_ items: [WaitingItem], iconless: Set<String>, photos: [NewPhoto]) -> [WaitingItem] {
        let taken = photos.filter { $0.kind == .screenshot }.map(\.takenAt)
        guard !taken.isEmpty else { return items }
        return items.filter { item in
            guard let when = item.when, item.face != nil, item.live == nil, !item.isPersonal, iconless.contains(item.pkg)
            else { return true }
            return !taken.contains { (-2...Self.screenshotNotice).contains(when.timeIntervalSince($0)) }
        }
    }

    /// How long after the picture its notice can still be about it.
    static let screenshotNotice: TimeInterval = 15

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
                group.first.map { WaitingRowItem(id: (isApp ? "app/" : "") + key, item: $0, items: group, isApp: isApp) }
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

    static func of(online: Bool, sharing: Bool, accessMissing: Bool, items: [WaitingItem],
                   iconless: Set<String> = []) -> WaitingContent {
        guard online else { return .hidden }
        guard sharing else { return .off }
        guard !accessMissing else { return .noAccess }
        let board = WaitingBoard.of(items, iconless: iconless)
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

/// Two fingers across a row take it off the list, as in both systems' own
/// notification lists (DECK-46). Pure, so every step is a test.
struct RowSwipe: Equatable {
    enum Phase: Equatable {
        case rest
        /// The fingers are down and nothing says yet which way they mean.
        case deciding(dx: CGFloat, dy: CGFloat)
        case following(CGFloat)
        /// Up and down: the list's own scroll.
        case scrolling
        case gone(right: Bool)
    }

    enum Event: Equatable {
        case began
        case moved(dx: CGFloat, dy: CGFloat)
        case ended
        case cancelled
        /// The phone kept it: the row comes back.
        case kept
    }

    static let decides: CGFloat = 4
    /// How far lets go of the row.
    static let clearsAt: CGFloat = 96

    private(set) var phase = Phase.rest
    var clears = true

    var offset: CGFloat {
        switch phase {
        case .rest, .deciding, .scrolling: 0
        // A row that stays gives a little and no more.
        case .following(let x): clears ? x : x / (1 + abs(x) / 24)
        case .gone(let right): right ? 900 : -900
        }
    }
    /// Past the point where letting go clears it.
    var willClear: Bool { if case .following(let x) = phase { clears && abs(x) >= Self.clearsAt } else { false } }
    /// Whether the fingers move this row and not the list.
    var takes: Bool { if case .following = phase { true } else { false } }
    var isGone: Bool { if case .gone = phase { true } else { false } }

    /// True when the row is to be cleared.
    mutating func handle(_ event: Event) -> Bool {
        switch (phase, event) {
        case (.gone, .kept): phase = .rest
        case (.gone, _), (_, .kept): break
        case (_, .began): phase = .deciding(dx: 0, dy: 0)
        case (.deciding(let x, let y), .moved(let dx, let dy)):
            let now = CGSize(width: x + dx, height: y + dy)
            if max(abs(now.width), abs(now.height)) < Self.decides {
                phase = .deciding(dx: now.width, dy: now.height)
            } else {
                phase = abs(now.width) > abs(now.height) * 1.5 ? .following(now.width) : .scrolling
            }
        case (.following(let x), .moved(let dx, _)): phase = .following(x + dx)
        case (.following(let x), .ended):
            if willClear {
                phase = .gone(right: x > 0)
                return true
            }
            phase = .rest
        case (.deciding, .ended), (.scrolling, .ended), (_, .cancelled): phase = .rest
        case (.rest, .moved), (.rest, .ended), (.scrolling, .moved): break
        }
        return false
    }

    /// The hover button and the menu: gone without fingers.
    mutating func clear() { phase = .gone(right: true) }
}
