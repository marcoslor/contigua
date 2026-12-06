// The session's plain values (docs/PROTOCOL.md): its lifecycle state, the
// phone's lock source and one app list entry. They live apart from Session.swift
// so the pure core (dial policy, intents, MCP) can name them without the TLS
// transport.

import Foundation

public enum SessionState: Equatable {
    case idle
    case connecting
    case handshaking
    case ready
    case failed(String)
    case closed
}

/// `state.lockSource` (PROTOCOL.md, MCP-31): which phone source gave `locked`.
public enum PhoneLockSource: String, Equatable {
    case keyguardListener = "keyguard_listener"
    case broadcast
    case appRelay = "app_relay"
    case initialRead = "initial_read"
}

public struct AppInfo: Equatable {
    public var pkg: String
    public var label: String
    public var activity: String?
    /// Whether the phone can run a second instance of the app (WIN-24): the
    /// launcher declares it and the platform allows another task. A phone that
    /// says nothing counts as "one window at a time".
    public var multi = false
    /// Whether the phone counts the app as a web browser (WIN-84): its windows
    /// carry Open Page on Mac. A phone that says nothing counts as "not one".
    public var browser = false

    public init?(json: [String: Any]) {
        guard let pkg = json["pkg"] as? String else { return nil }
        self.pkg = pkg
        label = json["label"] as? String ?? pkg
        activity = json["activity"] as? String
        multi = json["multi"] as? Bool ?? false
        browser = json["browser"] as? Bool ?? false
    }

    /// The identity a list entry is drawn and chosen by. A package can be
    /// launchable through more than one activity (a dual-messenger clone, a
    /// second launcher entry), and two entries with the same package gave the
    /// grid two equal ids: SwiftUI then draws neither of them, which is the
    /// person's empty slot. Launches already go by the activity, so it is the
    /// key here too.
    public var id: String { activity ?? pkg }

    /// The words under the tile. A phone can send a blank label, or none at all
    /// (the decoder then carries the package as the label); the cell must still
    /// say what it opens, so the package's last part stands in for a dotted id.
    public var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || trimmed == pkg else { return trimmed }
        return Self.fallbackLabel(pkg: pkg)
    }

    /// The one stand-in for an app's name when its label is missing or blank:
    /// the package's last part ("aliexpresshd"). Every surface that has to
    /// name an app without a label uses this (WIN-85).
    public static func fallbackLabel(pkg: String) -> String {
        pkg.split(separator: ".").last.map(String.init) ?? pkg
    }
}

/// Whether a dial may pair (`Session.PairingPolicy`, chosen by `DialPolicy`).
public enum SessionPairingPolicy { case never, allowed }
