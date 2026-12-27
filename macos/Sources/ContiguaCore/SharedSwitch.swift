// A switch the phone owns and the Mac mirrors, for what this Mac may use from
// the phone (notification sharing: docs/specs/notifications.md NOTIFY-1). The
// phone's half is `SharedSwitch.kt`. A further shared switch is one more
// `SharedSwitchStore` with its own messages.

import Foundation

/// The Mac's copy of one phone's switch: a pure machine. It never claims a
/// value the phone did not report, and it never turns a switch on by itself.
public struct SharedSwitchMirror: Equatable, Sendable {
    /// What the switch shows: the phone's last word, or before its first one
    /// the choice this Mac stored when the switch was still its own.
    public private(set) var isOn: Bool
    /// This Mac holds an "on" from before the phone owned the switch, and the
    /// phone has not settled it yet (NOTIFY-27).
    public private(set) var owesOldOn: Bool

    public enum Event: Equatable, Sendable {
        /// The phone's reported value; `unset` when nobody has chosen there yet.
        case phoneSaid(on: Bool, unset: Bool)
        /// The person flipped it here. It counts only while the phone can hear it.
        case personFlips(on: Bool, connected: Bool)
        /// This Mac just paired with the phone: nothing older carries over.
        case paired
    }

    public enum Action: Equatable, Sendable {
        /// Tell the phone; with `ifUnset` it counts only if nobody chose there.
        case send(on: Bool, ifUnset: Bool)
        /// Keep the phone's value for when it is away.
        case store(on: Bool)
        /// The old Mac-side choice is settled and goes away for good.
        case dropOld
    }

    public init(reported: Bool?, oldOn: Bool) {
        isOn = reported ?? oldOn
        owesOldOn = oldOn
    }

    public static func step(_ state: Self, _ event: Event) -> (Self, [Action]) {
        var next = state
        switch event {
        case .phoneSaid(_, true) where state.owesOldOn:
            // Offered at every connect until the phone reports a choice of its
            // own; the phone takes it only while it has none.
            return (state, [.send(on: true, ifUnset: true)])
        case .phoneSaid(let on, _):
            next.isOn = on
            next.owesOldOn = false
            return (next, state.owesOldOn ? [.store(on: on), .dropOld] : [.store(on: on)])
        case .personFlips(let on, true):
            // No claim: the switch follows the phone's answer.
            return (state, [.send(on: on, ifUnset: false)])
        case .personFlips(_, false):
            return (state, [])
        case .paired:
            guard state.owesOldOn else { return (state, []) }
            next.isOn = false
            next.owesOldOn = false
            return (next, [.dropOld])
        }
    }
}

/// Where one shared switch lives in the profile's defaults, per phone.
public struct SharedSwitchStore: Sendable {
    /// `<name>.<deviceId>`: the phone's last reported value.
    private let name: String
    /// `<oldName>.<deviceId>`: the choice from when the Mac owned the switch.
    private let oldName: String?

    public init(name: String, oldName: String? = nil) {
        self.name = name
        self.oldName = oldName
    }

    /// "Share notifications and Now Playing" (NOTIFY-1).
    public static let notifications = SharedSwitchStore(name: "notifySharing", oldName: "notify")

    public func key(_ deviceId: String) -> String { "\(name).\(deviceId)" }
    public func oldKey(_ deviceId: String) -> String? { oldName.map { "\($0).\(deviceId)" } }

    public func mirror(from defaults: UserDefaults, deviceId: String) -> SharedSwitchMirror {
        guard !deviceId.isEmpty else { return SharedSwitchMirror(reported: nil, oldOn: false) }
        return SharedSwitchMirror(reported: defaults.object(forKey: key(deviceId)) as? Bool,
                                  oldOn: oldKey(deviceId).map { defaults.bool(forKey: $0) } ?? false)
    }

    public func write(_ on: Bool, for deviceId: String, to defaults: UserDefaults) {
        guard !deviceId.isEmpty else { return }
        defaults.set(on, forKey: key(deviceId))
    }

    public func dropOld(for deviceId: String, from defaults: UserDefaults) {
        guard let old = oldKey(deviceId) else { return }
        defaults.removeObject(forKey: old)
    }

    /// The phone was forgotten: a later pairing starts from the phone's word.
    public func forget(_ deviceId: String, in defaults: UserDefaults) {
        defaults.removeObject(forKey: key(deviceId))
        dropOld(for: deviceId, from: defaults)
    }
}
