// The decisions behind Focus sync (docs/design/focus.md): what a Focus filter
// asks for, what a connection reconciles, and what a menu click sends. No
// AppIntents or AppKit import: the filter, the menu and the unit tests share
// this core.

import Foundation

/// The phone's Do Not Disturb mode, named as `phone.dnd` and `state.dnd` do.
public enum PhoneDndMode: String, CaseIterable, Equatable {
    case off
    case priority
    case alarms
    case none

    public var isOn: Bool { self != .off }
}

/// The Focus filter's "Allow" parameter (docs/design/focus.md).
public enum FocusAllow: String, CaseIterable, Equatable {
    case priority
    case alarms
    case nothing

    public var dnd: PhoneDndMode {
        switch self {
        case .priority: return .priority
        case .alarms: return .alarms
        case .nothing: return .none
        }
    }
}

/// What the system last told Contigua about its Focus filter.
public struct FocusFilterValues: Equatable {
    /// A Focus runs perform() with the filter.
    public var enabled = false
    /// "Silence my phone"; off is the person turning the filter's action off.
    public var silence = true
    public var allow: FocusAllow = .priority

    /// nil = not wanted, which the phone treats as the restore rule.
    public var wanted: PhoneDndMode? {
        guard enabled, silence else { return nil }
        return allow.dnd
    }

    public init(enabled: Bool = false, silence: Bool = true, allow: FocusAllow = .priority) {
        self.enabled = enabled
        self.silence = silence
        self.allow = allow
    }
}

/// The stored filter values, in the profile's defaults (never the phone's).
public final class FocusStore {
    private enum Key {
        static let enabled = "focusFilterEnabled"
        static let silence = "focusFilterSilence"
        static let allow = "focusFilterAllow"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public convenience init(profile: Profile) { self.init(defaults: profile.defaults) }

    public func load() -> FocusFilterValues {
        var values = FocusFilterValues()
        values.enabled = defaults.bool(forKey: Key.enabled)
        // A profile with no stored value keeps the filter's documented default.
        values.silence = defaults.object(forKey: Key.silence) as? Bool ?? true
        values.allow = (defaults.string(forKey: Key.allow)).flatMap(FocusAllow.init(rawValue:)) ?? .priority
        return values
    }

    public func save(_ values: FocusFilterValues) {
        defaults.set(values.enabled, forKey: Key.enabled)
        defaults.set(values.silence, forKey: Key.silence)
        defaults.set(values.allow.rawValue, forKey: Key.allow)
    }

    public func clear() {
        defaults.removeObject(forKey: Key.enabled)
        defaults.removeObject(forKey: Key.silence)
        defaults.removeObject(forKey: Key.allow)
    }
}

public enum FocusReconciler {
    /// A menu click: on becomes priority, on becomes off; nil (no phone or no
    /// DND support) does nothing.
    public static func menuCommand(current: PhoneDndMode?) -> PhoneDndMode? {
        guard let current else { return nil }
        return current.isOn ? .off : .priority
    }

    /// The Shortcuts intent: on uses the chosen mode (off means priority), off
    /// always sends off and lets the phone's restore rule decide.
    public static func intentCommand(on: Bool, mode: PhoneDndMode) -> PhoneDndMode {
        guard on else { return .off }
        return mode == .off ? .priority : mode
    }
}

/// The hidden e2e hooks (PD_TEST_HOOKS only). They parse the flag values and
/// feed the same controller methods the filter and the menu use.
public enum FocusDebugCommand {
    /// `"on"` or `"on priority|alarms|none"` or `"off"`; nil for anything else.
    public static func parseFilter(_ raw: String) -> FocusFilterValues? {
        let words = raw.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard let first = words.first else { return nil }
        switch first {
        case "off":
            guard words.count == 1 else { return nil }
            return FocusFilterValues(enabled: false, silence: true, allow: .priority)
        case "on":
            guard words.count <= 2 else { return nil }
            let allow: FocusAllow
            switch words.count == 2 ? words[1] : "priority" {
            case "priority": allow = .priority
            case "alarms": allow = .alarms
            case "none", "nothing": allow = .nothing
            default: return nil
            }
            return FocusFilterValues(enabled: true, silence: true, allow: allow)
        default:
            return nil
        }
    }

    /// `"on"` or `"off"` for the menu item's action.
    public static func parseDnd(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }
}

/// One JSON line per hidden focus command, on stderr (the harness keeps it in
/// app.log). Values are mode names and booleans only.
public enum FocusDebugLog {
    public static func write(focus: String, ok: Bool, fields: [String: Any] = [:]) {
        var object: [String: Any] = ["focus": focus, "ok": ok]
        for (key, value) in fields { object[key] = value }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}

/// One switch per phone, on until the person says otherwise: a Do Not Disturb
/// they turn on at either device holds on the other (CTRL-37, NOTIFY-36).
public enum DndSharing {
    public static func key(deviceId: String) -> String { "dnd.share.\(deviceId)" }

    public static func isOn(deviceId: String, defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key(deviceId: deviceId)) as? Bool ?? true
    }

    /// Phone to Mac: a post the phone's own Do Not Disturb held shows no banner.
    public static func alerts(alert: Bool, held: Bool, shared: Bool) -> Bool { alert && !(held && shared) }

    /// Mac to phone: what this Mac's Focus wants of one phone.
    public static func wanted(_ values: FocusFilterValues, shared: Bool) -> PhoneDndMode {
        shared ? values.wanted ?? .off : .off
    }

    /// What the switch itself sends: only a Focus that is silencing right now
    /// has anything to give back or to take up.
    public static func onSwitch(_ values: FocusFilterValues, shared: Bool) -> PhoneDndMode? {
        values.wanted == nil ? nil : wanted(values, shared: shared)
    }
}
