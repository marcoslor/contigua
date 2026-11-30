// Export Diagnostics… (docs/specs/settings.md SET-WIN-11, menus.md MENU-1):
// the pure half. A report is a UTF-8 text file a person can read before they
// send it. It carries versions, health states, counts, the last state-machine
// transitions and a redacted slice of this process's own log — never text,
// names, paths or key material (AGENTS.md "Never trade away", CONV-PD-05).
//
// Privacy holds by construction and then by a filter:
// - the snapshot has no field that can hold a person's value: every string is
//   a closed token, a version or a count;
// - every value that reaches the file passes `DiagnosticsToken.clean` (a
//   token alphabet, no spaces, quotes or slashes) or `DiagnosticsRedactor`
//   (keys, addresses, paths, links, emails, codes and quoted text scrubbed).

import Foundation

// MARK: - Tokens

enum DiagnosticsToken {
    /// What a single value may be: a closed token such as `offline(busy)` or
    /// `bind_failed/RemoteException`, a version such as `26.1.0`, or a count —
    /// no spaces or quotes, and nothing the redactor would scrub. Callers pass
    /// closed tokens; this is the net under them, not the guarantee.
    private static let allowed = try? NSRegularExpression(pattern: #"^[A-Za-z0-9_.:()+,/-]{1,64}$"#)

    /// The value itself when it is token-shaped and carries nothing the
    /// redactor would scrub, else `<redacted>`.
    static func clean(_ value: String) -> String {
        let range = NSRange(value.startIndex..., in: value)
        guard let allowed, allowed.firstMatch(in: value, range: range) != nil,
              DiagnosticsRedactor.redact(value) == value
        else { return "<redacted>" }
        return value
    }
}

// MARK: - The transition ring

/// One state-machine step: closed tokens only (the R4 link log's shape).
struct DiagnosticsEntry: Equatable, Sendable {
    /// Milliseconds since this process started recording.
    var elapsedMs: Int64
    var machine: String
    var from: String
    var event: String
    var to: String
    var token: String?

    /// One line, the same for the same entry: `+1234ms link connecting --welcome--> online`.
    var line: String {
        var out = "+\(elapsedMs)ms \(DiagnosticsToken.clean(machine)) \(DiagnosticsToken.clean(from))"
            + " --\(DiagnosticsToken.clean(event))--> \(DiagnosticsToken.clean(to))"
        if let token { out += " [\(DiagnosticsToken.clean(token))]" }
        return out
    }
}

/// The last `capacity` transitions, oldest first; a full ring drops its oldest.
struct DiagnosticsRingBuffer: Equatable, Sendable {
    static let defaultCapacity = 200

    let capacity: Int
    private var storage: [DiagnosticsEntry] = []
    private var head = 0
    /// Every entry ever recorded, so the report can say how many fell out.
    private(set) var recorded = 0

    init(capacity: Int = DiagnosticsRingBuffer.defaultCapacity) {
        self.capacity = max(1, capacity)
        storage.reserveCapacity(self.capacity)
    }

    mutating func record(_ entry: DiagnosticsEntry) {
        recorded += 1
        if storage.count < capacity {
            storage.append(entry)
        } else {
            storage[head] = entry
            head = (head + 1) % capacity
        }
    }

    /// Oldest first.
    var entries: [DiagnosticsEntry] {
        Array(storage[head...] + storage[..<head])
    }

    var count: Int { storage.count }
    var dropped: Int { recorded - storage.count }
}

// MARK: - The redactor

/// Scrubs a free-text line (an os_log message) of everything that could name
/// or locate a person: key material, addresses, paths, links, emails, pairing
/// codes and quoted text. The rules run in this order; each replaces its match
/// with a placeholder that no later rule matches.
enum DiagnosticsRedactor {
    private static let rules: [(NSRegularExpression, String)] = [
        // Links before paths and emails: a URL carries both.
        (#"\b[A-Za-z][A-Za-z0-9+.-]*://[^\s"'<>]+"#, "<url>"),
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#, "<email>"),
        // Key material, fingerprints and nonces: any long hex run (64-hex keys included).
        (#"(?i)\b[0-9a-f]{32,}\b"#, "<hex>"),
        // Home folders, temp folders, volumes and Android storage.
        (#"~/[^\s"'<>]*|/(?:Users|home|var|private|tmp|Volumes|Library|storage|sdcard|data|mnt)(?:/[^\s"'<>]*)?(?!\w)"#,
         "<path>"),
        // A hardware address before IPv6, which it resembles.
        (#"(?i)\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b"#, "<mac>"),
        // IPv6: a "::" or at least four groups, so a time such as 12:34:56 stays.
        (#"(?i)(?<![\w:.])(?=[0-9a-f:]*::|(?:[0-9a-f]{1,4}:){4})[0-9a-f:]{3,}(?:%[\w.]+)?(?![\w:])"#, "<ip>"),
        (#"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"#, "<ip>"),
        // Pairing codes: "123 456", "123-456" or "123456".
        (#"\b\d{3}[ -]\d{3}\b|\b\d{6}\b"#, "<code>"),
        // Wi-Fi names written as key=value.
        (#"(?i)\b(?:ssid|wifi|wi-fi)\s*[:=]\s*\S+"#, "ssid=<ssid>"),
        // Quoted text: a name, a title or a message body.
        (#""[^"\n]*[^"\n\s][^"\n]*""#, "\"<text>\""),
        (#"'[^'\n]*[^'\n\s][^'\n]*'"#, "'<text>'"),
        (#"“[^”\n]*”"#, "“<text>”"),
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    /// The longest a redacted line may be: a log line, not a document.
    static let maxLineLength = 300

    static func redact(_ text: String) -> String {
        var out = text
        for (regex, replacement) in rules {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                                 withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        out = out.replacingOccurrences(of: "\n", with: " ")
        if out.count > maxLineLength { out = String(out.prefix(maxLineLength)) + "…" }
        return out
    }
}

// MARK: - The report

extension BundleSigningKind {
    /// The report's token for this copy's signature (BundleSigning.swift):
    /// the kind only, never a team or certificate name.
    var diagnosticsToken: String {
        switch self {
        case .developerID: return "developer_id"
        case .localCertificate: return "local_certificate"
        case .adHoc: return "ad_hoc"
        case .unsigned: return "unsigned"
        }
    }
}

/// Everything the Mac reports about itself. No field can hold a name, a path
/// or a person's text: each is a version, a closed token, a flag or a count.
struct MacDiagnosticsSnapshot: Equatable, Sendable {
    var appVersion: String
    var buildNumber: String
    var osVersion: String
    var arch: String
    var wireProtocol: Int
    var mcpProtocol: String
    var codeSigning: BundleSigningKind
    var filesExtension: Bool
    var appGroup: Bool
    var localNetworkDenied: Bool
    var discoveredPhones: Int
    var mcpEnabled: Bool
    var mcpClients: Int
    var pairedPhones: Int
    var link: String
    var openWindows: Int
    var namedProfile: Bool
}

/// The os_log slice's outcome: its lines, or why there are none.
enum DiagnosticsLogSlice: Equatable, Sendable {
    /// One line per entry: seconds before the report, category, level, message.
    case lines([String])
    /// OSLogStore refused (sandbox, test host): the error's code only.
    case unavailable(code: Int)
}

enum DiagnosticsReport {
    static let format = 1
    static let logWindow: TimeInterval = 15 * 60
    static let maxLogEntries = 200
    static let caption = "Includes versions, health status, recent state transitions and redacted logs. "
        + "Never includes text, names, paths or keys."

    /// `contigua-diagnostics-20261130T123456Z.txt`, in UTC.
    static func fileName(at date: Date) -> String {
        "contigua-diagnostics-\(stamp(date)).txt"
    }

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// One os_log entry as a report line; the message is redacted here, so no
    /// caller can forget to.
    static func logLine(secondsBefore: TimeInterval, category: String, level: String, message: String) -> String {
        String(format: "-%.1fs ", max(0, secondsBefore))
            + "\(DiagnosticsToken.clean(category)) \(DiagnosticsToken.clean(level)): "
            + DiagnosticsRedactor.redact(message)
    }

    static func render(snapshot s: MacDiagnosticsSnapshot, ring: DiagnosticsRingBuffer,
                       log: DiagnosticsLogSlice, at date: Date) -> String {
        func t(_ value: String) -> String { DiagnosticsToken.clean(value) }
        func flag(_ on: Bool) -> String { on ? "true" : "false" }
        var lines = [
            "Contigua diagnostics (Mac)",
            "format: \(format)",
            "generated_utc: \(stamp(date))",
            "privacy: versions, health states, counts, state transitions and redacted logs only; "
                + "never text, names, paths or keys",
            "",
            "[versions]",
            "app_version: \(t(s.appVersion))",
            "build: \(t(s.buildNumber))",
            "os_version: \(t(s.osVersion))",
            "arch: \(t(s.arch))",
            "wire_protocol: \(s.wireProtocol)",
            "mcp_protocol: \(t(s.mcpProtocol))",
            "",
            "[health]",
            "code_signing: \(s.codeSigning.diagnosticsToken)",
            "files_extension: \(flag(s.filesExtension))",
            "app_group: \(flag(s.appGroup))",
            "local_network: \(s.localNetworkDenied ? "denied" : "allowed")",
            "discovered_phones: \(s.discoveredPhones)",
            "mcp_enabled: \(flag(s.mcpEnabled))",
            "mcp_clients: \(s.mcpClients)",
            "paired_phones: \(s.pairedPhones)",
            "link: \(t(s.link))",
            "open_windows: \(s.openWindows)",
            "profile: \(s.namedProfile ? "named" : "default")",
            "",
            "[transitions] \(ring.count) of max \(ring.capacity), \(ring.dropped) dropped",
        ]
        lines += ring.entries.map(\.line)
        lines.append("")
        switch log {
        case .lines(let entries):
            lines.append("[os_log] last \(Int(logWindow / 60)) min, \(entries.count) entries (max \(maxLogEntries))")
            // A line that did not come through `logLine` is redacted again here.
            lines += entries.suffix(maxLogEntries).map { DiagnosticsRedactor.redact($0) }
        case .unavailable(let code):
            lines.append("[os_log]")
            lines.append("os_log: unavailable (\(code))")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }
}
