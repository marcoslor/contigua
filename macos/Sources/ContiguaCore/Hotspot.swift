// Personal Hotspot (docs/specs/controls.md CTRL-18…CTRL-25, docs/PROTOCOL.md
// "Personal Hotspot"): the Mac asks the phone for its own hotspot, joins it, and
// waits for the phone to be reachable over it.
//
// The phone often leaves the shared Wi-Fi as its hotspot comes up, so the
// session is expected to drop half-way. The whole trip is one explicit machine,
// a pure `(state, event) -> (state, actions)`; the controller runs the actions
// and owns the network's name and password, which the machine never sees.

import Foundation

/// `hotspot.join`: the phone's saved hotspot. The name is raw bytes (an SSID
/// need not be UTF-8); no passphrase means an open network. It describes itself
/// with no value, so neither can reach a log (R-PRIV-1, R-KEY-2).
public struct HotspotNetwork: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public let ssid: Data
    public let passphrase: String?

    public init?(ssidHex: String?, passphrase: String?) {
        guard let digits = ssidHex.map({ Array($0.utf8) }), !digits.isEmpty, digits.count <= 64,
              digits.count.isMultiple(of: 2) else { return nil }
        var bytes = Data()
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Self.nibble(digits[index]), let low = Self.nibble(digits[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        ssid = bytes
        self.passphrase = passphrase
    }

    private static func nibble(_ digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return digit - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return digit - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    public var description: String { "HotspotNetwork" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the hotspot shares: the Wi-Fi the phone stays on, or its mobile data.
public enum HotspotShare: String, Codable, Equatable, Sendable, CaseIterable {
    case wifi, mobile
}

/// Why the phone's mobile data cannot be shared now (`state.hotspotMobile`).
public enum HotspotMobileIssue: String, Codable, Equatable, Sendable, CaseIterable {
    case noSIM = "no_sim"
    case off
    case noSignal = "no_signal"

    public var line: String {
        switch self {
        case .noSIM: return "This phone has no SIM ready."
        case .off: return "Mobile data is off on your phone."
        case .noSignal: return "Your phone has no signal."
        }
    }
}

/// The phone's own report (`state.hotspot`, `hotspotShare`, `hotspotShares`, `hotspotMobile`).
public struct HotspotStatus: Equatable, Sendable {
    public var on: Bool
    /// What Contigua made it share; nil while it is off, or on by the person's own hand.
    public var share: HotspotShare?
    /// What this phone can share now.
    public var shares: Set<HotspotShare>
    public var mobileIssue: HotspotMobileIssue?

    public init(on: Bool, share: HotspotShare? = nil, shares: Set<HotspotShare> = Set(HotspotShare.allCases),
                mobileIssue: HotspotMobileIssue? = nil) {
        self.on = on
        self.share = share
        self.shares = shares
        self.mobileIssue = mobileIssue
    }

    /// Nil on a phone that reports no hotspot. An unknown share is left out.
    public init?(on: String?, share: String?, shares: [String], mobile: String? = nil) {
        guard let on else { return nil }
        self.init(on: on == "on", share: share.flatMap(HotspotShare.init(rawValue:)),
                  shares: Set(shares.compactMap(HotspotShare.init(rawValue:))),
                  mobileIssue: mobile.flatMap(HotspotMobileIssue.init(rawValue:)))
    }

    /// The control's line: "Off", "On", or what it shares.
    public var title: String {
        guard on else { return "Off" }
        switch share {
        case .wifi: return "On, sharing Wi-Fi"
        case .mobile: return "On, sharing mobile data"
        case nil: return "On"
        }
    }
}

/// One choice in the hotspot's menu.
public enum HotspotPick: String, Codable, Equatable, Sendable, CaseIterable {
    case wifi, mobile
    /// Join a hotspot the person turned on by hand; what it shares is theirs.
    case join
    case off
    /// The switch is off: open the page that has it (SET-DEV-32).
    case settings
}

/// The hotspot's menu, the same in the panel and both menu bars (PANEL-32). What
/// a choice does to the connection is said in the row, so no dialog asks.
public struct HotspotMenuRow: Codable, Equatable, Sendable, Identifiable {
    public var pick: HotspotPick
    public var title: String
    public var detail: String?
    public var checked: Bool
    public var enabled: Bool
    public var id: HotspotPick { pick }

    public static func rows(_ status: HotspotStatus, busy: Bool, allowed: Bool = true) -> [HotspotMenuRow] {
        guard allowed else {
            return [HotspotMenuRow(pick: .settings, title: "Turn On in Settings…", detail: nil, checked: false, enabled: true)]
        }
        var rows: [HotspotMenuRow]
        if status.on, status.share == nil, !busy {
            rows = [HotspotMenuRow(pick: .join, title: "Join Hotspot",
                                   detail: "It's already on. Your Mac switches to it.", checked: false, enabled: true)]
        } else {
            let wifi = status.shares.contains(.wifi), mobile = status.shares.contains(.mobile)
            rows = [
                HotspotMenuRow(pick: .wifi, title: "Keep Phone on Wi-Fi",
                               detail: wifi ? "Shares the phone's Wi-Fi."
                                   : "This phone can't use Wi-Fi and a hotspot at once.",
                               checked: status.on && status.share == .wifi, enabled: wifi),
                HotspotMenuRow(pick: .mobile, title: "Use Mobile Data",
                               detail: mobile ? "Your Mac disconnects briefly, then rejoins."
                                   : status.mobileIssue?.line ?? "This phone can't share mobile data now.",
                               checked: status.on && status.share == .mobile, enabled: mobile),
            ]
        }
        if status.on || busy {
            rows.append(HotspotMenuRow(pick: .off, title: "Turn Off", detail: nil, checked: false, enabled: true))
        }
        return rows
    }
}

/// Why the trip ended early, with the one line the Deck shows for it.
public enum HotspotFailure: Equatable, Sendable, CaseIterable {
    /// The phone said no: its carrier, a policy or the radio.
    case refused
    /// Mobile data was asked for and reaches nothing; the phone changed nothing.
    case noInternet
    case noAnswer
    /// macOS does not let Contigua see the network's name, so it cannot join it.
    case noLocation
    /// The Mac has no Wi-Fi hardware, or it is switched off.
    case wifiOff
    /// The network never showed up in a scan.
    case notFound
    /// The network is there and would not take the Mac.
    case joinFailed
    /// The Mac joined, and the phone did not answer over it.
    case phoneNotBack

    public var line: String {
        switch self {
        case .refused: return "Your phone couldn't turn on its hotspot."
        case .noInternet: return "Your phone's mobile data has no internet."
        case .noAnswer: return "Your phone didn't answer in time."
        case .noLocation: return "Allow Contigua in System Settings ▸ Privacy & Security ▸ Location Services to join your phone's hotspot."
        case .wifiOff: return "Turn on Wi-Fi on this Mac to use your phone's hotspot."
        case .notFound: return "This Mac couldn't find your phone's hotspot."
        case .joinFailed: return "This Mac couldn't join your phone's hotspot."
        case .phoneNotBack: return "Joined the hotspot, but your phone isn't answering."
        }
    }
}

public struct HotspotMachine: Equatable, Sendable {
    /// `phone.hotspot` to `hotspot.join`: the phone can first wait 10 s for its
    /// radio to go down, then 10 s for its mobile data to show it has internet.
    public static let askTimeout: Double = 30
    /// The scan and the join: a phone's access point can take 20 s to show up.
    public static let joinTimeout: Double = 60
    /// Joined: how long the phone has to come back.
    public static let returnTimeout: Double = 60
    public static let stopTimeout: Double = 30

    public enum State: String, Equatable, Sendable, CaseIterable {
        case idle, asking, joining, returning, stopping
    }

    public enum Event: Equatable, Sendable {
        case turnOn(HotspotShare)
        case turnOff
        /// `hotspot.join` arrived.
        case network
        /// The Mac is on the hotspot.
        case joined
        case joinFailed(HotspotFailure)
        /// `error` `hotspot_failed` or `hotspot_no_internet`.
        case phoneRefused(HotspotFailure)
        /// `state.hotspot` says off.
        case phoneReportedOff
        case online
        case offline
        case timeout(token: Int)
        /// Another phone is in use, or the app is quitting.
        case cancel
    }

    public enum Action: Equatable, Sendable {
        case askOn(HotspotShare)
        case askOff
        /// Undo a request that was never answered: it can still be on its way, and
        /// nobody would be there for the hotspot it starts.
        case takeBack
        case join
        /// Stop a join in flight and forget the network.
        case dropNetwork
        case arm(token: Int, seconds: Double)
        /// Drop the connection made on the old network, which can look alive for
        /// most of a minute, and look for the phone at its new address.
        case redial
        case show(HotspotFailure)
    }

    public private(set) var state: State = .idle
    private var token = 0
    /// This Mac made the trip and the phone's hotspot has not gone since.
    public private(set) var joined = false

    public init() {}

    public var isBusy: Bool { state != .idle }

    /// The control's line while the trip runs; nil when the phone's own report is it.
    public var progress: String? {
        switch state {
        case .idle: return nil
        case .asking: return "Turning on…"
        case .joining: return "Joining…"
        case .returning: return "Finding phone…"
        case .stopping: return "Turning off…"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        if case .timeout(let fired) = event, fired != token { return [] }
        switch event {
        case .turnOff, .phoneReportedOff, .cancel: joined = false
        case .joined where state == .joining: joined = true
        case .timeout where state == .returning: joined = false
        // A drop outside a trip: the Mac may be on another network when it is back.
        case .offline where state == .idle: joined = false
        default: break
        }
        switch (state, event) {
        case (.idle, .turnOn(let share)), (.stopping, .turnOn(let share)):
            // On it already: only what the phone shares changes, nothing to join.
            if state == .idle, joined { return [.askOn(share)] }
            return enter(.asking, [.askOn(share)], timeout: Self.askTimeout)
        case (_, .turnOn):
            return []

        case (.joining, .turnOff):
            return enter(.stopping, [.dropNetwork, .askOff], timeout: Self.stopTimeout)
        case (.stopping, .turnOff):
            return []
        case (_, .turnOff):
            return enter(.stopping, [.askOff], timeout: Self.stopTimeout)

        case (.asking, .network):
            return enter(.joining, [.join], timeout: Self.joinTimeout)
        case (_, .network):
            // Late or unasked for: this Mac joins only what its person just asked for.
            return state == .joining ? [] : [.dropNetwork]

        case (.joining, .joined):
            return enter(.returning, [.dropNetwork, .redial], timeout: Self.returnTimeout)
        case (.joining, .joinFailed(let failure)):
            return end([.dropNetwork, .show(failure)])
        case (_, .joined), (_, .joinFailed):
            return []

        case (.joining, .phoneRefused(let failure)):
            return end([.dropNetwork, .show(failure)])
        case (.asking, .phoneRefused(let failure)):
            return end([.show(failure)])
        case (.idle, .phoneRefused(let failure)):
            // The answer to a change of what is shared; the hotspot stays as it was.
            return joined ? [.show(failure)] : []
        case (_, .phoneRefused):
            return []

        case (_, .offline):
            return []
        case (.returning, .online), (.stopping, .online):
            return end([])
        case (_, .online):
            return []
        case (.stopping, .phoneReportedOff):
            return end([])
        case (_, .phoneReportedOff):
            // An early report is the state from before the start.
            return []

        case (.idle, .timeout):
            return []
        case (.asking, .timeout):
            return end([.takeBack, .show(.noAnswer)])
        case (.joining, .timeout):
            return end([.dropNetwork, .show(.notFound)])
        case (.stopping, .timeout):
            return end([])
        case (.returning, .timeout):
            return end([.show(.phoneNotBack)])

        case (.idle, .cancel):
            return []
        case (_, .cancel):
            return end([.dropNetwork])
        }
    }

    private mutating func enter(_ next: State, _ actions: [Action], timeout: Double) -> [Action] {
        state = next
        token += 1
        return actions + [.arm(token: token, seconds: timeout)]
    }

    private mutating func end(_ actions: [Action]) -> [Action] {
        state = .idle
        token += 1
        return actions
    }
}

/// Settings ▸ <Phone> ▸ Hotspot (SET-DEV-32): whether this Mac may turn on this
/// phone's hotspot and be sent its password. Off until a person turns it on.
public enum HotspotSetting {
    public static let label = "Let this Mac use the phone's hotspot"
    public static let denied = "macOS needs Location Services on for Contigua before it can join a hotspot."
    public static let help = "Turn it on from Contigua in the menu bar. This Mac then joins it by itself."

    public static func key(_ deviceId: String) -> String { "hotspot.\(deviceId)" }

    public static func read(from defaults: UserDefaults, deviceId: String) -> Bool {
        guard !deviceId.isEmpty else { return false }
        return defaults.bool(forKey: key(deviceId))
    }

    public static func write(_ on: Bool, for deviceId: String, to defaults: UserDefaults) {
        guard !deviceId.isEmpty else { return }
        if on { defaults.set(true, forKey: key(deviceId)) } else { defaults.removeObject(forKey: key(deviceId)) }
    }
}
