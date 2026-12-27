// The one warning for a phone that is running out (docs/specs/notifications.md
// NOTIFY-26): at 15 % while not charging the Mac says so once, and says it
// again only after the phone charged or passed 25 %.
//
// One explicit machine per phone, a pure `(state, event) -> (state, actions)`.
// Only a live `state` report is an event, so a phone that is away never warns
// from a stored value. The state is kept in the profile's defaults, so neither
// a reconnect nor a relaunch repeats a warning.

import Foundation

public enum LowBatteryMachine {
    /// A level at or under this warns.
    public static let warnAt = 15
    /// A level over this arms the warning again.
    public static let rearmAbove = 25

    public enum State: String, CaseIterable, Equatable, Sendable {
        /// The next low report warns.
        case armed
        /// This discharge had its warning.
        case warned
    }

    public enum Event: Equatable, Sendable {
        /// The connected phone's `state`. `enabled` is that phone's switch
        /// (SET-DEV-28).
        case reported(level: Int, charging: Bool, enabled: Bool)
        /// The person turned that phone's switch off.
        case switchedOff
        /// The person forgot the phone.
        case forgotten
    }

    public enum Action: Equatable, Sendable {
        case warn(level: Int)
        case withdraw
    }

    public static func handle(_ state: State, _ event: Event) -> (state: State, actions: [Action]) {
        switch (state, event) {
        case (.armed, .reported(let level, let charging, let enabled)):
            // A phone sends 0 until its first battery reading, so 0 is no level.
            guard enabled, !charging, (1...warnAt).contains(level) else { return (.armed, []) }
            return (.warned, [.warn(level: level)])
        case (.warned, .reported(let level, let charging, _)):
            guard charging || level > rearmAbove else { return (.warned, []) }
            return (.armed, [.withdraw])
        case (.armed, .switchedOff), (.armed, .forgotten):
            return (.armed, [])
        case (.warned, .switchedOff):
            // Still this discharge's one warning: on again does not repeat it.
            return (.warned, [.withdraw])
        case (.warned, .forgotten):
            return (.armed, [.withdraw])
        }
    }
}

/// Each phone's switch and machine state, in the profile's defaults.
public struct LowBatteryStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public static func switchKey(_ deviceId: String) -> String { "lowBattery.\(deviceId)" }
    public static func warnedKey(_ deviceId: String) -> String { "lowBattery.warned.\(deviceId)" }

    /// On until the person turns it off (SET-DEV-28).
    public func isOn(deviceId: String) -> Bool {
        guard defaults.object(forKey: Self.switchKey(deviceId)) != nil else { return true }
        return defaults.bool(forKey: Self.switchKey(deviceId))
    }

    public func setOn(_ on: Bool, deviceId: String) {
        guard !deviceId.isEmpty else { return }
        defaults.set(on, forKey: Self.switchKey(deviceId))
    }

    public func state(deviceId: String) -> LowBatteryMachine.State {
        defaults.bool(forKey: Self.warnedKey(deviceId)) ? .warned : .armed
    }

    /// Runs one event through that phone's machine and keeps the new state.
    public func apply(_ event: LowBatteryMachine.Event, deviceId: String) -> [LowBatteryMachine.Action] {
        guard !deviceId.isEmpty else { return [] }
        let before = state(deviceId: deviceId)
        let (after, actions) = LowBatteryMachine.handle(before, event)
        if after != before {
            switch after {
            case .warned: defaults.set(true, forKey: Self.warnedKey(deviceId))
            case .armed: defaults.removeObject(forKey: Self.warnedKey(deviceId))
            }
        }
        return actions
    }

    /// A forgotten phone leaves neither key.
    public func forget(deviceId: String) -> [LowBatteryMachine.Action] {
        let actions = apply(.forgotten, deviceId: deviceId)
        defaults.removeObject(forKey: Self.switchKey(deviceId))
        return actions
    }
}
