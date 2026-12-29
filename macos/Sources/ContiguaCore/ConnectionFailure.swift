// What the Mac tells the user when a connection fails, and whether retrying on
// its own can help.
//
// A failure is named by a reason: the phone's `error` code when it sent one
// before closing (docs/PROTOCOL.md "Error codes"), or a local reason such as
// "closed-by-peer" or "timeout". Transient reasons have no message and read as
// "Reconnecting…" while the session backs off. Pairing failures stop retrying,
// because each retry would make the phone ask for a new code.

public enum ConnectionFailure {
    /// A cached address now answers as a different phone.
    public static let identityMismatch = "identity-mismatch"

    /// `full` with the phone's own `max` (PAIR-43): the reason a session ends
    /// with, a closed token such as `full:3`.
    public static func fullReason(max: Int?) -> String {
        "full:\(Swift.max(1, max ?? defaultMaxMacs))"
    }

    /// The `max` inside a `full` reason; nil for every other one.
    public static func fullMax(_ reason: String) -> Int? {
        if reason == "full" { return defaultMaxMacs }
        guard reason.hasPrefix("full:") else { return nil }
        return Int(reason.dropFirst("full:".count))
    }

    /// What a phone serves today, for one that sends no `max`.
    public static let defaultMaxMacs = 3

    static func full(_ max: Int, phoneName: String) -> String {
        "\(phoneName) is already connected to \(max) \(max == 1 ? "Mac" : "Macs")."
    }

    /// The sentence shown for a failure; nil for transient failures.
    /// `phoneName` is what the person calls the phone (its nickname or its own
    /// name); the two gate refusals name it because the phone never got as far
    /// as a `welcome`.
    public static func message(for reason: String, phoneName: String = "your phone") -> String? {
        if let max = fullMax(reason) { return full(max, phoneName: phoneName) }
        switch reason {
        case "connections_off": return "Connections are turned off on \(phoneName)."
        case "pairing_off": return "\(phoneName) isn't accepting new pairings."
        case "busy": return "\(phoneName) is pairing with another Mac."
        case "pin-mismatch", "bad_pin":
            return "This phone's identity changed. \(PairAgainCopy.banner)."
        case "no-pin":
            return "Pairing was removed on the phone, pair again"
        case "forgotten":
            return "This phone no longer trusts this Mac. \(PairAgainCopy.banner)."
        case "pair_denied": return "Pairing was denied"
        case "version": return "This phone runs an incompatible version of Contigua"
        case "protocol": return "The phone rejected a message from this Mac"
        case "no_stream": return "That window is no longer open on the phone"
        case "launch_failed": return "The app could not be started on the phone"
        case "pair_timeout": return "Nobody tapped Allow on the phone in time. Try again."
        case "pair_exporter":
            return "This phone's Android version can't make a secure pairing code. Update Android or Contigua."
        case identityMismatch: return "Another phone is using the remembered address."
        default: return nil
        }
    }

    /// Whether the session should back off and connect again by itself.
    public static func retriesAutomatically(_ reason: String) -> Bool {
        switch reason {
        case "pair_denied", "pair_timeout", "pair_cooldown", "pair_exporter", "version",
             identityMismatch, "pin-mismatch", "bad_pin", "not_paired", "forgotten": return false
        default: return true
        }
    }
}
