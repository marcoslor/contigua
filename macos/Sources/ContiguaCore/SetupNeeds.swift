// What a paired phone still needs before it can serve apps (docs/PROTOCOL.md
// "Setup", PAIR-40). The phone names it with one closed token; the Mac owns the
// words.

import Foundation

public enum SetupNeeds: String, CaseIterable, Equatable, Sendable {
    case shizukuMissing = "shizuku_missing"
    case shizukuStopped = "shizuku_stopped"
    case shizukuPermission = "shizuku_permission"
    /// Nothing for the person to do: the phone's service is on its way.
    case starting
    case shellFailed = "shell_failed"

    /// A token this Mac does not know is still something only the phone's own
    /// screen can explain.
    public init(token: String?) {
        self = token.flatMap(SetupNeeds.init(rawValue:)) ?? .shellFailed
    }

    /// The one line that says what to do; nil when there is nothing to do.
    public func line(phone: String) -> String? {
        switch self {
        case .shizukuMissing: return "Install Shizuku on \(phone)."
        case .shizukuStopped: return "Start Shizuku on \(phone)."
        case .shizukuPermission: return "Allow Contigua in Shizuku on \(phone)."
        case .starting: return nil
        case .shellFailed: return "Contigua couldn't start on \(phone). Open it there."
        }
    }

    /// The state beside the phone's name, on every surface.
    public var word: String { self == .starting ? "Starting…" : "Needs setup" }
}
