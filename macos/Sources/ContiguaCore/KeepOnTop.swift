// Window ▸ Keep on Top (app-windows.md WIN-81, menus.md MENU-19): a stream
// window that stays above the Mac's other windows, remembered per app package
// and for the Phone Mirror.
//
// The level is one explicit machine, a pure `(state, event) -> (state,
// actions)`: the person's choice (or the stored one at open), the e2e's
// `--float-windows` hook, and the window's native full screen decide whether
// the window floats. Full screen always clears the level; leaving it restores
// the window's choice. The store is the profile's defaults, one key per
// package next to the style's (`chrome.style.<package>`).

import Foundation

/// The window level the machine asks for. AppKit's `.normal` and `.floating`;
/// kept AppKit-free so K2 tests it in the core.
public enum KeepOnTopLevel: String, Equatable, Sendable {
    case normal
    case floating
}

/// The help tag and VoiceOver hint of Window ▸ Keep on Top: what it does and
/// what it does not, in one place (WIN-81, MENU-19).
public enum KeepOnTopCopy {
    public static let title = "Keep on Top"
    public static let help = "Keeps this window above your other windows. A full-screen Space still covers it. "
        + "While it stays visible it keeps streaming; hidden or minimised, it pauses."
}

/// The level of one stream window (WIN-81). Two phases — windowed and in
/// native full screen — and the window's choice; the level follows from them
/// and an action is returned only when it changes.
public struct KeepOnTopMachine: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        /// The window sits in a normal Space: its choice decides the level.
        case windowed
        /// From `willEnterFullScreen` until `didExitFullScreen` (or a failed
        /// enter): the level is always `.normal`, so the full-screen Space and
        /// its transition never carry a floating window.
        case fullScreen
    }

    public enum Event: Equatable, Sendable {
        /// The window was made: its stored choice (false where nothing is
        /// stored, or the window knows no app yet).
        case opened(keepOnTop: Bool)
        /// The person's Window ▸ Keep on Top, or a link/handoff window that
        /// learned its package and takes that package's stored choice.
        case setKeepOnTop(Bool)
        case willEnterFullScreen
        case didFailToEnterFullScreen
        case didExitFullScreen
    }

    public enum Action: Equatable, Sendable {
        /// Write this level onto the window.
        case applyLevel(KeepOnTopLevel)
    }

    /// The window's own choice, kept across full screen.
    public private(set) var keepOnTop: Bool
    /// `--float-windows` (the e2e and debug hook): every stream window floats
    /// whatever its choice, and the choice is still the one stored.
    public let forced: Bool
    public private(set) var phase: Phase = .windowed
    /// The level the window has now; a new window is `.normal`.
    public private(set) var applied: KeepOnTopLevel = .normal

    public init(keepOnTop: Bool = false, forced: Bool = false) {
        self.keepOnTop = keepOnTop
        self.forced = forced
    }

    /// The level the window should have in its current phase.
    public var wanted: KeepOnTopLevel {
        phase == .windowed && (keepOnTop || forced) ? .floating : .normal
    }

    /// The state's name for the transition log: closed tokens only.
    public var name: String { "\(phase.rawValue)/\(applied.rawValue)" }

    public static func name(of event: Event) -> String {
        switch event {
        case .opened: "opened"
        case .setKeepOnTop: "setKeepOnTop"
        case .willEnterFullScreen: "willEnterFullScreen"
        case .didFailToEnterFullScreen: "didFailToEnterFullScreen"
        case .didExitFullScreen: "didExitFullScreen"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (phase, event) {
        case (_, .opened(let on)), (_, .setKeepOnTop(let on)):
            // In full screen the choice is kept for the exit; the level stays.
            keepOnTop = on
        case (.windowed, .willEnterFullScreen):
            phase = .fullScreen
        case (.fullScreen, .didFailToEnterFullScreen), (.fullScreen, .didExitFullScreen):
            phase = .windowed
        case (.fullScreen, .willEnterFullScreen),
             (.windowed, .didFailToEnterFullScreen),
             (.windowed, .didExitFullScreen):
            // A repeated or stray notification: nothing moves.
            break
        }
        let next = wanted
        guard next != applied else { return [] }
        applied = next
        return [.applyLevel(next)]
    }
}

/// Where each window's Keep on Top choice is remembered: one key per app
/// package and one for the Phone Mirror, in the profile's defaults (so
/// `--profile` keeps them apart). Only `true` is stored; off removes the key.
public struct KeepOnTopStore {
    public static let prefix = "chrome.onTop."
    public static let phoneKey = "chrome.onTop.phone"

    public let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The key an app package's choice lives under; nil for no package (a
    /// link or handoff window before the phone names the app: nothing is
    /// remembered then).
    public static func key(forPackage package: String?) -> String? {
        guard let package, !package.isEmpty else { return nil }
        return prefix + package
    }

    public func isOn(forKey key: String?) -> Bool {
        guard let key else { return false }
        return defaults.bool(forKey: key)
    }

    public func set(_ on: Bool, forKey key: String?) {
        guard let key else { return }
        if on {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func clearAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
