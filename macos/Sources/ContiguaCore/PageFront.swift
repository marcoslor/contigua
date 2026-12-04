// Open Page on Mac (docs/specs/app-windows.md WIN-81, menus.md MENU-19,
// PROTOCOL.md "Current webpage"): a browser window's bar capsule and
// Phone ▸ Open Page on Mac ⌥⌘O ask the phone for the page its window shows
// (`page.front`) and open it in the Mac's default browser.
//
// Everything here is pure: the reply as a value, the URL rule that decides
// whether the Mac may open what the phone sent, and the request's state
// machine. The window (StreamWindow.swift) is its shell: the clock, the send,
// the browser and the pill.

import Darwin
import Foundation

// MARK: - The reply

/// One `page.front` reply. `url` is the phone's, never logged; `code` is one
/// of the closed failure codes (`closedCode` folds anything else into one).
public struct PageFrontReply: Equatable, Sendable {
    public var seq: Int
    /// The stream the request named, when the phone echoes it (it need not:
    /// the seq alone is unique per Mac).
    public var stream: UInt32?
    public var ok: Bool
    public var url: String?
    public var exact: Bool
    public var code: String?

    /// The failure codes the phone may send (PROTOCOL.md "Current webpage").
    public static let codes: Set<String> = ["no_window", "no_page", "busy", "disabled", "not_available"]

    public init(seq: Int, stream: UInt32? = nil, ok: Bool, url: String? = nil,
                exact: Bool = false, code: String? = nil) {
        self.seq = seq
        self.stream = stream
        self.ok = ok
        self.url = url
        self.exact = exact
        self.code = code
    }

    /// Nil when the message is not a usable reply (no `seq`, no `ok`): it is
    /// ignored like any unknown message.
    public init?(message: JSONMessage) {
        guard let seq = message.int("seq"), let ok = message.bool("ok") else { return nil }
        self.seq = seq
        self.stream = message.int("stream").flatMap { UInt32(exactly: $0) }
        self.ok = ok
        self.url = ok ? message.string("url") : nil
        self.exact = message.bool("exact") ?? false
        self.code = ok ? nil : message.string("code")
    }

    /// The code as a closed token for the log: a known code, `ok`, or `other`.
    public var closedCode: String {
        if ok { return "ok" }
        guard let code, Self.codes.contains(code) else { return "other" }
        return code
    }
}

// MARK: - What the Mac may open

/// The rule for a URL the phone sent back: the Mac opens only an `http` or
/// `https` URL with a host, at most 8 KiB, with no whitespace or control
/// character, and never a loopback host (`localhost`, `*.localhost`,
/// 127.0.0.0/8, `::1`, `0.0.0.0`) — on the Mac those name the Mac itself, not
/// the page the phone shows. A LAN address or a `.local` name is a page on the
/// person's network and is allowed.
public enum PageFrontURL {
    public static let maxBytes = 8 * 1024

    public static func validate(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.utf8.count <= maxBytes else { return nil }
        if trimmed.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) { return nil }
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let scheme = trimmed[..<colon].lowercased()
        guard scheme == "http" || scheme == "https",
              trimmed[trimmed.index(after: colon)...].hasPrefix("//"),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == scheme,
              let host = url.host, !host.isEmpty,
              !isLoopback(host) else { return nil }
        return url
    }

    /// Whether a host names this machine. A percent-encoded host is refused
    /// outright: a browser decodes it, and the rule would have to as well.
    public static func isLoopback(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.contains("%") { return true }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return true }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host.contains(":") { return isLoopbackIPv6(host) }
        return isLoopbackIPv4(host)
    }

    /// 127.0.0.0/8 and 0.0.0.0 in every form a browser reads as IPv4
    /// (`127.1`, `0x7f.0.0.1`, `2130706433`), by the system's own parser.
    private static func isLoopbackIPv4(_ host: String) -> Bool {
        guard host.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || $0 == "."
                || $0 == "x" || ("a"..."f").contains($0) }),
              host.unicodeScalars.contains(where: { ("0"..."9").contains($0) }) else { return false }
        var address = in_addr()
        guard inet_aton(host, &address) != 0 else { return false }
        let value = UInt32(bigEndian: address.s_addr)
        return value >> 24 == 127 || value == 0
    }

    /// `::1`, `::` and an IPv4-mapped loopback (`::ffff:127.0.0.1`).
    private static func isLoopbackIPv6(_ host: String) -> Bool {
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return true }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) { return bytes[15] <= 1 }
        let mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff
        return mapped && (bytes[12] == 127 || bytes[12...15].allSatisfy({ $0 == 0 }))
    }
}

// MARK: - What the person reads

/// The window's transient pill after a request that opened nothing.
public enum PageFrontNotice: Equatable, Sendable {
    /// The phone answered `no_page`: the tab shows no web page.
    case noPage
    /// Any other failure: a refusal, a URL the Mac will not open, or no answer.
    case failed

    public var text: String {
        switch self {
        case .noPage: return "This tab has no page to open."
        case .failed: return "Couldn't read this page."
        }
    }
}

// MARK: - The request

/// One window's Open Page on Mac request as a pure machine.
///
/// States: Idle, Requesting(seq). Events and what they do:
/// - `trigger(seq)` from Idle: Requesting(seq), `send` and `startTimer`; while
///   Requesting it is a duplicate and does nothing.
/// - `reply(seq, url, code)` for the request out: Idle, then `openURL` when the
///   URL passes `PageFrontURL`, the no-page notice for `no_page`, the failed
///   notice otherwise; `clearBusy` either way. Any other seq is stale.
/// - `timeout(seq)` for the request out: Idle, the failed notice, `clearBusy`.
/// - `disconnected` / `windowClosed` while Requesting: Idle and `clearBusy`,
///   no notice (nobody is waiting for one).
/// In Idle every event but `trigger` changes nothing.
public struct PageFrontMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case requesting(seq: Int)
    }

    public enum Event: Equatable, Sendable {
        case trigger(seq: Int)
        /// `url` is the phone's on `ok: true`; `code` its failure code
        /// otherwise (nil for an `ok: false` that names none).
        case reply(seq: Int, url: String?, code: String?)
        case timeout(seq: Int)
        case disconnected
        case windowClosed
    }

    public enum Action: Equatable, Sendable {
        case send(seq: Int)
        case startTimer(seq: Int)
        case openURL(URL)
        case showNotice(PageFrontNotice)
        case clearBusy
    }

    /// The reply's deadline.
    public static let timeout: Duration = .seconds(3)

    public private(set) var state: State = .idle

    public init() {}

    public var isRequesting: Bool { state != .idle }

    public static func step(_ machine: PageFrontMachine, _ event: Event) -> (PageFrontMachine, [Action]) {
        var next = machine
        switch (machine.state, event) {
        case (.idle, .trigger(let seq)):
            next.state = .requesting(seq: seq)
            return (next, [.send(seq: seq), .startTimer(seq: seq)])
        case (.requesting, .trigger):
            return (machine, [])
        case (.requesting(let out), .reply(let seq, let url, let code)):
            guard seq == out else { return (machine, []) }
            next.state = .idle
            if code == nil, let valid = PageFrontURL.validate(url) {
                return (next, [.openURL(valid), .clearBusy])
            }
            return (next, [.showNotice(code == "no_page" ? .noPage : .failed), .clearBusy])
        case (.requesting(let out), .timeout(let seq)):
            guard seq == out else { return (machine, []) }
            next.state = .idle
            return (next, [.showNotice(.failed), .clearBusy])
        case (.requesting, .disconnected), (.requesting, .windowClosed):
            next.state = .idle
            return (next, [.clearBusy])
        case (.idle, .reply), (.idle, .timeout), (.idle, .disconnected), (.idle, .windowClosed):
            return (machine, [])
        }
    }

    /// The step as a mutation, returning the actions to run.
    public mutating func handle(_ event: Event) -> [Action] {
        let (next, actions) = Self.step(self, event)
        self = next
        return actions
    }
}
