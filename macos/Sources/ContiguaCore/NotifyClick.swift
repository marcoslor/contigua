// What a click on a phone notification does (ROADMAP D2, docs/design/notify.md).
//
// The setting lives next to the per-phone `notify.<deviceId>` toggle and is
// stored as `notify.click.<deviceId>`. The default opens the app on the Mac and
// runs the notification's own action on that window's virtual display; the
// other choices run it on the phone's screen or only dismiss the banner.

import Foundation

/// The three choices of "When I click a phone notification".
public enum NotifyClickTarget: String, CaseIterable, Identifiable {
    case mac
    case phone
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .mac: return "Open on Mac"
        case .phone: return "Open on phone"
        case .none: return "Do nothing"
        }
    }

    /// Stored per phone, beside the notification toggle.
    public static func key(deviceId: String) -> String { "notify.click.\(deviceId)" }

    /// A phone with no stored value opens on the Mac.
    public static func stored(deviceId: String, defaults: UserDefaults) -> NotifyClickTarget {
        defaults.string(forKey: key(deviceId: deviceId))
            .flatMap(NotifyClickTarget.init(rawValue:)) ?? .mac
    }

    /// What the click does. Kept separate from the view so the mapping is
    /// unit-tested and "Do nothing" can never reach the open path.
    public var action: NotifyClickAction {
        switch self {
        case .mac: return .openOnMac
        case .phone: return .openOnPhone
        case .none: return .dismiss
        }
    }
}

public enum NotifyClickAction: Equatable {
    case openOnMac
    case openOnPhone
    case dismiss
}

/// The ordered steps of one click. The Mac window opens *before* `notify.open`
/// is sent, so a phone that does not know the message still ends up with
/// today's behaviour (the app's window at its launcher activity).
public enum NotifyClickStep: Equatable {
    case openWindow
    case send(NotifyOpenTarget)
}

public enum NotifyClickPlan {
    public static func steps(for target: NotifyClickTarget) -> [NotifyClickStep] {
        switch target.action {
        case .openOnMac: return [.openWindow, .send(.window)]
        case .openOnPhone: return [.send(.phone)]
        case .dismiss: return []
        }
    }
}

/// The wire message (docs/PROTOCOL.md): the forwarded id and where to run it.
/// The action itself never crosses the wire.
public enum NotifyOpenTarget: String {
    case window
    case phone
}

public enum NotifyOpenMessage {
    public static func make(id: String, target: NotifyOpenTarget, stream: UInt32? = nil) -> [String: Any] {
        var message: [String: Any] = ["t": "notify.open", "id": id, "target": target.rawValue]
        if target == .window, let stream {
            message["stream"] = Int(stream)
        }
        return message
    }
}

/// Per-app mute (docs/design/notify.md, part 2): a package the person muted on
/// this phone is dropped before the Mac posts it. Stored per phone in the
/// profile's defaults as a sorted array of package names (never any text).
public enum NotifyMute {

    public static func key(deviceId: String) -> String { "notify.mute.\(deviceId)" }

    public static func muted(deviceId: String, defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: key(deviceId: deviceId)) ?? [])
    }

    public static func isMuted(_ pkg: String, deviceId: String, defaults: UserDefaults) -> Bool {
        muted(deviceId: deviceId, defaults: defaults).contains(pkg)
    }

    public static func setMuted(_ muted: Bool, pkg: String, deviceId: String, defaults: UserDefaults) {
        var set = self.muted(deviceId: deviceId, defaults: defaults)
        if muted { set.insert(pkg) } else { set.remove(pkg) }
        defaults.set(set.sorted(), forKey: key(deviceId: deviceId))
    }

    // MARK: One kind (NOTIFY-33)

    public static func kindsKey(deviceId: String) -> String { "notify.muteKinds.\(deviceId)" }

    /// The muted kinds of each app. Their names are kept, for the list in
    /// Settings; only a kind the person muted is ever stored.
    public static func kinds(deviceId: String, defaults: UserDefaults) -> [String: Set<NotifyChannel>] {
        let stored = defaults.dictionary(forKey: kindsKey(deviceId: deviceId)) as? [String: [String: String]] ?? [:]
        return stored.mapValues { Set($0.map { NotifyChannel(id: $0.key, name: $0.value) }) }
    }

    public static func setMuted(_ muted: Bool, kind: NotifyChannel, pkg: String, deviceId: String, defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: kindsKey(deviceId: deviceId)) as? [String: [String: String]] ?? [:]
        all[pkg, default: [:]][kind.id] = muted ? kind.name : nil
        if all[pkg]?.isEmpty == true { all[pkg] = nil }
        defaults.set(all, forKey: kindsKey(deviceId: deviceId))
    }

    public static func forgetKinds(deviceId: String, defaults: UserDefaults) {
        defaults.removeObject(forKey: kindsKey(deviceId: deviceId))
    }
}

/// What an app sorts a notification under: its Android channel, as the phone
/// names it. The id is one way and says nothing of the app's own (NOTIFY-33).
public struct NotifyChannel: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The wire's pair; nil unless both parts have their shape.
    public init?(id: String?, name: String?) {
        guard let id, id.count == 16, id.allSatisfy({ "0123456789abcdef".contains($0) }),
              let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        self.init(id: id, name: String(name.prefix(64)))
    }

    /// The same kind under a new name is the same kind.
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Whether what the phone's Do Not Disturb holds back stays quiet here too
/// (NOTIFY-36): per phone, on until the person says otherwise.
public enum NotifyDnd {
    public static func key(deviceId: String) -> String { "notify.followDnd.\(deviceId)" }

    public static func follows(deviceId: String, defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key(deviceId: deviceId)) as? Bool ?? true
    }

    public static func alerts(alert: Bool, held: Bool, follows: Bool) -> Bool { alert && !(held && follows) }
}
