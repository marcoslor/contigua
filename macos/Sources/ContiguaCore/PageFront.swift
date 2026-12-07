// Open Page on Mac (docs/specs/app-windows.md WIN-84, menus.md MENU-21,
// PROTOCOL.md "Current webpage"): a browser window's bar capsule and
// Phone ▸ Open Page on Mac ⌥⌘O ask the phone for the page its window shows
// (`page.front`) and open it in the Mac's default browser.
//
// The menu-bar card reads the same message for Display 0 (PANEL-30/31): while
// it is open and the person switched it on (SET-DEV-27), its handoff row
// offers the page in front in the phone's browser.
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
    /// The page's title on `ok: true` when the phone sends one: trimmed, at
    /// most `maxTitle` characters, nil when blank. Shown on the panel's page
    /// row (PANEL-31), never logged.
    public var title: String?

    /// The failure codes the phone may send (PROTOCOL.md "Current webpage").
    public static let codes: Set<String> = ["no_window", "no_page", "busy", "disabled", "not_available",
                                            "locked", "screen_off"]
    /// The longest title the Mac keeps (PROTOCOL.md "Current webpage").
    public static let maxTitle = 120

    public init(seq: Int, stream: UInt32? = nil, ok: Bool, url: String? = nil,
                exact: Bool = false, code: String? = nil, title: String? = nil) {
        self.seq = seq
        self.stream = stream
        self.ok = ok
        self.url = url
        self.exact = exact
        self.code = code
        self.title = ok ? Self.cleanTitle(title) : nil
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
        self.title = ok ? Self.cleanTitle(message.string("title")) : nil
    }

    /// A title as the Mac shows it: trimmed, capped at `maxTitle` characters,
    /// nil when nothing is left.
    public static func cleanTitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(maxTitle))
    }

    /// The code as a closed token for the log: a known code, `ok`, or `other`.
    public var closedCode: String {
        if ok { return "ok" }
        guard let code, Self.codes.contains(code) else { return "other" }
        return code
    }
}

// MARK: - A page the phone saw (`page.seen`)

/// One `page.seen` push (PROTOCOL.md "Current webpage" item 7, MENU-22): a
/// page the person viewed in a browser on the phone. `url` is the phone's,
/// checked again with `PageFrontURL` before anything keeps it; never logged.
public struct PageSeen: Equatable, Sendable {
    public var url: String
    /// Trimmed and capped like a `page.front` title; nil when blank.
    public var title: String?
    /// The streamed window it was seen in; nil for the phone's own screen.
    public var stream: UInt32?

    public init(url: String, title: String? = nil, stream: UInt32? = nil) {
        self.url = url
        self.title = PageFrontReply.cleanTitle(title)
        self.stream = stream
    }

    /// Nil when the message carries no string `url`: it is ignored like any
    /// unknown message.
    public init?(message: JSONMessage) {
        guard let url = message.string("url") else { return nil }
        self.init(url: url, title: message.string("title"),
                  stream: message.int("stream").flatMap { UInt32(exactly: $0) })
    }

    /// The URL the Mac may keep, or nil (`PageFrontURL`).
    public var validURL: URL? { PageFrontURL.validate(url) }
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

// MARK: - The panel's page (PANEL-30/31)

/// The page in front in the phone's browser, as the panel shows it: the URL
/// `PageFrontURL` let through, its host (verbatim, so `docs.swift.org` reads
/// as itself) and the phone's title when it sent one. Kept only while the
/// card is open; never logged, never stored.
public struct FrontPage: Equatable, Sendable {
    public var url: URL
    public var host: String
    public var title: String?

    public init(url: URL, host: String, title: String? = nil) {
        self.url = url
        self.host = host
        self.title = title
    }

    /// The page a `page.front` reply names, or nil when it names none the Mac
    /// may open: a refusal, or a URL `PageFrontURL` refuses.
    public init?(reply: PageFrontReply) {
        guard reply.ok, let url = PageFrontURL.validate(reply.url),
              let host = url.host, !host.isEmpty else { return nil }
        self.init(url: url, host: host, title: reply.title)
    }

    /// The row's first line: "Open <host> on Mac" (PANEL-31).
    public var actionTitle: String { "Open \(host) on Mac" }
}

/// The panel's read of Display 0's browser page (PANEL-30) as a pure machine,
/// alongside the foreground machine it depends on.
///
/// States: Idle (not reading), Asking(seq, shown), Known(page), None.
/// Events and what they do:
/// - `activate(seq)` (the card is open, the phone online and unlocked, the
///   switch on and a browser in front): from Idle, Asking(seq, nil) and one
///   `send`; while already reading it changes nothing.
/// - `tick(seq)` (the 2 s cadence while reading): Asking(seq) keeping the page
///   on show (PANEL-29: the row never blinks between a question and its
///   answer) and one `send`; in Idle it changes nothing.
/// - `reply` for the newest request: Known(page) for a URL the Mac may open;
///   `busy` keeps the page on show (Known, or None with nothing shown); every
///   other refusal (`no_page`, `locked`, `screen_off`, `disabled`,
///   `not_available`, anything unknown) and a refused URL is None. A reply for
///   any other seq, or with nothing asked, is stale and changes nothing.
/// - `deactivate` (the card closed) and `reset` (the phone away or switched,
///   locked, the switch off, the front app no longer a browser): Idle, and the
///   page is dropped — nothing outlives the open card.
public struct PanelPageMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case asking(seq: Int, shown: FrontPage?)
        case known(FrontPage)
        case none
    }

    public enum Event: Equatable, Sendable {
        case activate(seq: Int)
        case tick(seq: Int)
        case reply(PageFrontReply)
        case deactivate
        case reset
    }

    public enum Action: Equatable, Sendable {
        case send(seq: Int)
    }

    /// The cadence while the card is open.
    public static let interval: Duration = .seconds(2)

    public private(set) var state: State = .idle

    public init() {}

    /// Whether the panel is reading: anything but Idle.
    public var isActive: Bool { state != .idle }

    /// The page on show: the newest answer, or the one before it while the
    /// next request is out.
    public var page: FrontPage? {
        switch state {
        case .idle, .none: return nil
        case .asking(_, let shown): return shown
        case .known(let page): return page
        }
    }

    public static func step(_ machine: PanelPageMachine, _ event: Event) -> (PanelPageMachine, [Action]) {
        var next = machine
        switch (machine.state, event) {
        case (.idle, .activate(let seq)):
            next.state = .asking(seq: seq, shown: nil)
            return (next, [.send(seq: seq)])
        case (.asking, .activate), (.known, .activate), (.none, .activate):
            return (machine, [])
        case (.asking(_, let shown), .tick(let seq)):
            next.state = .asking(seq: seq, shown: shown)
            return (next, [.send(seq: seq)])
        case (.known(let page), .tick(let seq)):
            next.state = .asking(seq: seq, shown: page)
            return (next, [.send(seq: seq)])
        case (.none, .tick(let seq)):
            next.state = .asking(seq: seq, shown: nil)
            return (next, [.send(seq: seq)])
        case (.idle, .tick):
            return (machine, [])
        case (.asking(let out, let shown), .reply(let reply)):
            guard reply.seq == out else { return (machine, []) }
            if let page = FrontPage(reply: reply) {
                next.state = .known(page)
            } else if !reply.ok, reply.code == "busy", let shown {
                next.state = .known(shown)
            } else {
                next.state = .none
            }
            return (next, [])
        case (.idle, .reply), (.known, .reply), (.none, .reply):
            return (machine, [])
        case (_, .deactivate), (_, .reset):
            next.state = .idle
            return (next, [])
        }
    }

    /// The step as a mutation, returning the actions to run.
    public mutating func handle(_ event: Event) -> [Action] {
        let (next, actions) = Self.step(self, event)
        self = next
        return actions
    }
}

// MARK: - Settings ▸ <Phone> ▸ Browser (SET-DEV-27)

/// The Mac's copy of one phone's "Read the page open in the phone's browser"
/// switch: per phone, off by default, in the profile's defaults under
/// `pageRead.<deviceId>`. The phone owns the switch; the Mac stores the last
/// value it reported (`page.state`) so an offline page shows it.
public enum PageReadSetting {
    public static func key(_ deviceId: String) -> String { "pageRead.\(deviceId)" }

    public static func read(from defaults: UserDefaults, deviceId: String) -> Bool {
        guard !deviceId.isEmpty else { return false }
        return defaults.bool(forKey: key(deviceId))
    }

    public static func write(_ on: Bool, for deviceId: String, to defaults: UserDefaults) {
        guard !deviceId.isEmpty else { return }
        if on { defaults.set(true, forKey: key(deviceId)) } else { defaults.removeObject(forKey: key(deviceId)) }
    }
}

/// The Browser section's switch as a value (SET-DEV-27): its position, whether
/// it can be changed (only while that phone is connected, since the phone
/// holds the switch), and the words under it.
public struct PageSettingState: Equatable, Sendable {
    public var isOn: Bool
    /// That phone is connected and in use, so a change reaches it now.
    public var connected: Bool

    public init(isOn: Bool, connected: Bool) {
        self.isOn = isOn
        self.connected = connected
    }

    public static let label = "Read the page open in the phone's browser"
    public static let offlineHint = "Connect this phone to change this setting."

    public var isEnabled: Bool { connected }

    /// The line under a disabled switch; nil while it can be changed.
    public var hint: String? { connected ? nil : Self.offlineHint }

    public var footer: String { Self.footerText(isOn: isOn, connected: connected) }

    public static func footerText(isOn: Bool, connected: Bool) -> String {
        let what = "While this is on and the phone is connected and unlocked, the Mac reads the address of the page in front in the phone's browser: the menu-bar card can offer to open it here, and Phone ▸ Recent Pages keeps the pages you view in memory until the phone disconnects. Private tabs are never read, and nothing is saved."
        let state = isOn
            ? "The phone shows the same switch; turning it off on either side stops the reads."
            : "Off: no page on the phone's own screen is read. The phone shows the same switch."
        return "\(what) \(state)"
    }
}
