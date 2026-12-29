// The phone rows' pure half (docs/specs/settings.md): what a sidebar row says
// and the muted-apps list. No SwiftUI here, so the strings and the ordering are
// unit-tested (K2).

import Foundation

/// What a phone's row says, from `Link` for the phone in use and from what this
/// Mac remembers for the others. Never colour alone: every case has its words.
public enum DevicePresence: Equatable {
    case connected
    case connecting
    case reconnecting
    case offline(Date?)
    case pairAgain
    case settingUp(SetupNeeds)

    public init(_ link: Link) {
        switch link {
        case .online: self = .connected
        case .connecting: self = .connecting
        case .reconnecting: self = .reconnecting
        case .needsPairing: self = .pairAgain
        case .settingUp(_, let needs): self = .settingUp(needs)
        case .offline: self = .offline(nil)
        case .idle, .pairing: self = .offline(nil)
        }
    }

    public var text: String {
        switch self {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .offline: return "Offline"
        case .pairAgain: return PairAgainCopy.banner
        case .settingUp(let needs): return needs.word
        }
    }

    public var isLive: Bool { self == .connected }
}

/// One row of the Phones section. `id` is the phone's device id: every
/// per-phone section is keyed by it, never by "the phone".
public struct DevicePhoneRow: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let model: String
    public let presenceText: String
    public let lastSeenText: String?
    public let inUse: Bool
    /// False for the in-use phone and for one whose key is gone.
    public let canUseThisPhone: Bool
    public let pairAgain: Bool
}

/// An app's two lines: its name and, for a system package without a friendly
/// name of its own, the package name underneath.
public struct AppName: Equatable {
    public let title: String
    public let packageBelow: String?
}

public struct MutedAppRow: Equatable, Identifiable {
    public let pkg: String
    public let title: String
    public let packageBelow: String?
    /// Sent at least one notification this session.
    public let seen: Bool
    public let muted: Bool
    /// Its kinds the person muted, or that posted this session (NOTIFY-33).
    public var kinds: [Kind] = []

    public struct Kind: Equatable, Identifiable {
        public let channel: NotifyChannel
        public let muted: Bool
        public var id: String { channel.id }
    }

    public var id: String { pkg }
}

public enum DevicesTabModel {

    public struct Labels: Sendable {
        public let searchField = "Search apps"
        public let mutedColumn = "Muted"
        public let shareDnd = "Share Do Not Disturb"
        public let focusSettings = "Choose What Each Focus Does…"
        public let inUse = "In use"
        public let addPhone = "Add Phone…"
        public func mute(_ name: String) -> String { "Mute \(name)" }
        public func mute(kind: String, of name: String) -> String { "Mute \(kind) from \(name)" }
        public func details(_ name: String) -> String { "Settings for \(name)" }
        public func sent(_ name: String) -> String { "\(name) sent a notification this session" }
    }

    public static let labels = Labels()

    public static func phoneRow(id: String, name: String, model: String, presence: DevicePresence,
                         lastSeen: String, inUse: Bool) -> DevicePhoneRow {
        DevicePhoneRow(
            id: id, name: name, model: model, presenceText: presence.text,
            lastSeenText: presence.isLive ? nil : lastSeen,
            inUse: inUse,
            // A phone whose key is gone reads Pair again, so it is the one case
            // that can be reached but not used.
            canUseThisPhone: !inUse && presence != .pairAgain,
            pairAgain: presence == .pairAgain)
    }

    public static func mutedCountText(_ count: Int) -> String {
        count == 0 ? "None" : "\(count)"
    }

    /// System packages have no launcher label; the list names them anyway.
    private static let friendlySystemNames: [String: String] = [
        "com.android.systemui": "System UI",
        "com.android.shell": "Shell",
        "android": "Android System",
    ]

    public static func appName(pkg: String, label: String?) -> AppName {
        if let label, !label.isEmpty, label != pkg {
            return AppName(title: label, packageBelow: nil)
        }
        if let friendly = friendlySystemNames[pkg] {
            return AppName(title: friendly, packageBelow: pkg)
        }
        return AppName(title: pkg, packageBelow: nil)
    }

    /// Every app the Mac knows for this phone plus the muted and seen packages,
    /// muted first, then by the name the row shows, filtered by the search text.
    public static func mutedRows(apps: [AppInfo], seen: Set<String>, muted: Set<String>,
                          names: [String: String] = [:], mutedKinds: [String: Set<NotifyChannel>] = [:],
                          seenKinds: [String: Set<NotifyChannel>] = [:], query: String) -> [MutedAppRow] {
        // The launcher's own name first; the rest as their posts named them (NOTIFY-31).
        var labels = names
        for app in apps { labels[app.pkg] = app.label }
        var packages = Set(apps.map(\.pkg))
        packages.formUnion(seen)
        packages.formUnion(muted)
        packages.formUnion(mutedKinds.keys)
        let rows = packages.map { pkg -> MutedAppRow in
            let name = appName(pkg: pkg, label: labels[pkg])
            return MutedAppRow(pkg: pkg, title: name.title, packageBelow: name.packageBelow,
                               seen: seen.contains(pkg), muted: muted.contains(pkg),
                               kinds: kinds(muted: mutedKinds[pkg] ?? [], seen: seenKinds[pkg] ?? []))
        }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let matching = rows.filter { row in
            trimmed.isEmpty
                || row.title.localizedCaseInsensitiveContains(trimmed)
                || row.pkg.localizedCaseInsensitiveContains(trimmed)
                || row.kinds.contains { $0.channel.name.localizedCaseInsensitiveContains(trimmed) }
        }
        return matching.sorted { a, b in
            let mutes = (a.muted || a.kinds.contains(where: \.muted), b.muted || b.kinds.contains(where: \.muted))
            if mutes.0 != mutes.1 { return mutes.0 }
            let order = a.title.localizedStandardCompare(b.title)
            if order != .orderedSame { return order == .orderedAscending }
            return a.pkg < b.pkg
        }
    }

    private static func kinds(muted: Set<NotifyChannel>, seen: Set<NotifyChannel>) -> [MutedAppRow.Kind] {
        // The name as last posted, before the one stored when it was muted.
        seen.union(muted).map { MutedAppRow.Kind(channel: $0, muted: muted.contains($0)) }
            .sorted { $0.channel.name.localizedStandardCompare($1.channel.name) == .orderedAscending }
    }

    /// The Mac's row says why nothing is forwarded even though sharing is on.
    public static func accessHint(noAccess: Bool) -> String? {
        noAccess ? "Allow notification access on the phone." : nil
    }

    /// macOS has Contigua's notifications turned off: the one line under the
    /// switch, with the two controls that can fix or recheck it (NOTIFY-4/17).
    public static let notificationsDeniedHint = "Notifications are turned off for Contigua in System Settings."

    public static func notificationsDeniedHint(denied: Bool) -> String? {
        denied ? notificationsDeniedHint : nil
    }
}
