// The connection as the UI sees it: one `Link` value, driven by a pure state
// machine. Nothing here touches sockets, timers or the main queue, so every
// transition (docs/design/mac-redesign.md §4) is unit-tested with a fake clock.
//
// The UI never sees session states or reason strings: transient failures only
// move `Link` (and show nothing), the few failures that need the user become a
// `Banner`.

import Foundation

public struct PhoneRef: Equatable, Hashable {
    public var id: String
    public var name: String
    public var model: String

    public init(id: String, name: String, model: String) {
        self.id = id
        self.name = name
        self.model = model
    }
}

public enum Cause: Equatable {
    case unreachable
    /// The phone serves as many Macs as it can, this many (`full`, PAIR-43).
    case full(Int)
    case versionMismatch
    case localNetworkDenied
    /// The phone's master switch is off: every Mac is refused.
    case connectionsOff
    /// The phone accepts paired Macs but not new pairings.
    case pairingsOff
    /// 30 s with neither an advertisement nor a last welcome address: the Mac
    /// has nothing to dial and says so instead of showing Connecting forever.
    case notFound
}

/// Which kind of trust loss a phone is in (PAIR-31/32). *Told* is the phone's
/// own authenticated word (`forgotten`, or its certificate rejection twice):
/// attempts stop. *Inferred* is the Mac's own pin check with the id advertised:
/// the TXT id is unauthenticated, so it only quiets the retries, never stops
/// them, and a passing pin clears it.
public enum TrustLossKind: String, Codable, Equatable {
    case told
    case inferred

    public var keepsRechecking: Bool { self == .inferred }
    public var keepsAddress: Bool { self == .inferred }
}

/// A pin mismatch is the same phone with a new identity, or a foreign phone at
/// a stale address. Before TLS verifies anything the only same-device proof the
/// protocol carries is the advertised record's TXT `id` (a pin mismatch aborts
/// the handshake before `welcome`): a dial to that phone's own discovery record,
/// or the pinned id advertised when the attempt fails.
public enum TrustLoss {
    public static func sameDevice(dialedService: Bool, advertised: Bool) -> Bool {
        dialedService || advertised
    }
}

public enum Pairing: Equatable {
    /// Connecting; the phone has not shown its code yet.
    case contacting
    /// Both screens show this code; the person compares and taps Allow on the phone.
    case comparing(code: String)
    /// The person tapped Allow; the key and `welcome` are on their way.
    case verifying
    /// The person denied on the phone: its own 30 s window started at that
    /// moment, and the sheet counts it down (R2).
    case denied(until: Date)
    /// The phone is inside its 30 s window after a Deny or a timeout: the next
    /// attempt must wait, and the sheet says so (PAIR-5, R2).
    case coolingDown(until: Date)
    /// The phone refused the pairing itself (its master or pairing switch is off).
    case refused(String)
    /// Nobody answered on the phone within its 120 s.
    case timedOut
    /// The phone could not be reached, or the connection dropped while pairing.
    case unreachable
}

extension Pairing {
    /// The deadline a countdown runs to, when this state has one.
    public var countdownUntil: Date? {
        switch self {
        case .denied(let until), .coolingDown(let until): return until
        default: return nil
        }
    }

    /// Whole seconds left, never negative: the sheet's one number (R2).
    public func remaining(at now: Date) -> Int {
        countdownUntil.map { Self.remaining(until: $0, at: now) } ?? 0
    }

    public static func remaining(until: Date, at now: Date) -> Int {
        max(0, Int(until.timeIntervalSince(now).rounded(.up)))
    }

    /// R2 rule 2: Try Again is offered only at 0; nothing retries by itself.
    public func canTryAgain(at now: Date) -> Bool {
        countdownUntil.map { Self.canTryAgain(until: $0, at: now) } ?? true
    }

    public static func canTryAgain(until: Date, at now: Date) -> Bool { now >= until }

    /// A closed token for the report and the link log (never a date).
    public var token: String {
        switch self {
        case .contacting: return "contacting"
        case .comparing: return "comparing"
        case .verifying: return "verifying"
        case .denied: return "denied"
        case .coolingDown: return "coolingDown"
        case .refused: return "refused"
        case .timedOut: return "timedOut"
        case .unreachable: return "unreachable"
        }
    }
}

/// The pairing sheet's failure lines that are worth pinning in a test (the
/// others name the phone and are built there).
public enum PairingCopy {
    public static let compare = "Same code? Tap Allow on your phone."
    public static let coolingDown = "Wait a moment, then try again."
    public static let denied = "Pairing was denied on the phone."

    /// The countdown's one number (R2): seconds only, no new sentence.
    public static func countdown(_ seconds: Int) -> String { "\(max(0, seconds)) s" }
    /// PAIR-6: a prompt that has waited 20 s may be invisible because the
    /// phone's notifications are off; the Mac names that possibility.
    public static let slowHint = "Check your phone: Contigua's notifications may be turned off."
    public static let slowHintAfter: TimeInterval = 20

    public static func slowHint(after elapsed: TimeInterval) -> String? {
        elapsed >= slowHintAfter ? slowHint : nil
    }

    /// PAIR-14: the way out of a dial to a remembered phone's last address
    /// that found nothing there (a reinstalled phone has a new id and port).
    public static let addPhone = "Add Phone…"
}

/// PAIR-6: the clock behind the 20 s notifications-off hint. It counts only
/// while a code is up for the person to compare: never while the Mac is still
/// dialling, and afresh for every code a retry puts up.
public struct PairingSlowHintClock: Equatable, Sendable {
    /// The code the clock runs for; a new code starts a new clock.
    public let code: String
    public let since: Date

    public init(code: String, since: Date) {
        self.code = code
        self.since = since
    }

    /// The clock once the sheet's pairing state is `state`: it starts when a
    /// code goes up, keeps running while that same code is up, and stops on
    /// any other state (contacting, a retry, a failure, the end of pairing).
    public static func after(_ clock: PairingSlowHintClock?, state: Pairing?, now: Date) -> PairingSlowHintClock? {
        guard case .comparing(let code)? = state else { return nil }
        if let clock, clock.code == code { return clock }
        return PairingSlowHintClock(code: code, since: now)
    }

    /// The hint the sheet shows for `state` at `now`: only while comparing
    /// this clock's code, and only from the 20 s mark.
    public static func hint(_ clock: PairingSlowHintClock?, state: Pairing?, at now: Date) -> String? {
        guard let clock, case .comparing(let code)? = state, code == clock.code else { return nil }
        return PairingCopy.slowHint(after: now.timeIntervalSince(clock.since))
    }
}

/// Where the pairing sheet's dial was aimed (PAIR-14, PAIR-35).
public enum PairingDial: Equatable, Sendable {
    /// A phone seen on the network now (an mDNS record).
    case discovered
    /// An address dialled directly (`ConnectionController.connectManually`,
    /// the K2 flow tests' entry; no person-facing field since #384).
    case typedAddress
    /// A remembered phone's last welcome address, dialled because the phone
    /// was not seen on the network (Pair again, PAIR-14).
    case lastAddress

    /// PAIR-14/33/34: a dial to a remembered phone's last address that could
    /// not reach anything may be a stale address (the phone was reinstalled
    /// and now has a new id and port), so the sheet offers Add Phone… beside
    /// Cancel and Try again. Every other state and dial keeps its own buttons.
    public static func offersAddPhone(_ dial: PairingDial?, state: Pairing?) -> Bool {
        guard dial == .lastAddress, case .unreachable? = state else { return false }
        return true
    }
}

public enum Link: Equatable {
    /// Nothing remembered and nothing in progress.
    case idle
    /// First attempt(s) this run; never online yet.
    case connecting(PhoneRef)
    case online(PhoneRef)
    /// Was online this run; the link dropped less than 15 s ago.
    case reconnecting(PhoneRef)
    /// No live session for 15 s (or the phone said why it will not talk to us).
    case offline(PhoneRef, Cause)
    /// The key is missing or the phone rejected it.
    case needsPairing(PhoneRef)
    /// A user-driven pairing is in progress; a sheet is up.
    case pairing(PhoneRef, Pairing)
    /// Paired and connected, but the phone cannot serve apps yet and says why
    /// (PAIR-41).
    case settingUp(PhoneRef, SetupNeeds)

    public var phone: PhoneRef? {
        switch self {
        case .idle: return nil
        case .connecting(let p), .online(let p), .reconnecting(let p), .needsPairing(let p): return p
        case .offline(let p, _), .pairing(let p, _), .settingUp(let p, _): return p
        }
    }

    /// True while the window overlays should show a down state. A window can
    /// miss the one-shot online -> offline transition while it is opening, so
    /// the controller reconciles against this value, not only the edge.
    public var isDown: Bool {
        switch self {
        // No app can stream from a phone that is being set up.
        case .reconnecting, .offline, .settingUp: return true
        case .idle, .connecting, .online, .needsPairing, .pairing: return false
        }
    }

    /// The window state this Link demands: down while retrying, up only when a
    /// session is online, unchanged for pairing/idle/first-connect. A pairing
    /// failure must not restore windows: `needsPairing` is not "down", but it
    /// is no live session either (the one-shot linkLost already ran).
    public var windowDesiredDown: Bool? {
        if isDown { return true }
        if isOnline { return false }
        return nil
    }

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    /// The link is down but the Mac keeps trying on its own.
    public var isRecovering: Bool {
        switch self {
        case .connecting, .reconnecting, .offline(_, .unreachable), .offline(_, .full),
             .offline(_, .pairingsOff), .offline(_, .notFound): return true
        case .offline(_, .connectionsOff): return true
        // A hint or Try now dials again: the phone may listen elsewhere by now.
        case .settingUp: return true
        default: return false
        }
    }

    /// A closed name for the R4 link log: never a person's words, never a
    /// reason string the phone chose.
    public var token: String {
        switch self {
        case .idle: return "idle"
        case .connecting: return "connecting"
        case .online: return "online"
        case .reconnecting: return "reconnecting"
        case .offline(_, let cause): return "offline(\(cause.token))"
        case .needsPairing: return "needsPairing"
        case .pairing(_, let pairing): return "pairing(\(pairing.token))"
        case .settingUp(_, let needs): return "settingUp(\(needs.rawValue))"
        }
    }
}

extension Cause {
    public var token: String {
        switch self {
        case .unreachable: return "unreachable"
        case .full: return "full"
        case .versionMismatch: return "versionMismatch"
        case .localNetworkDenied: return "localNetworkDenied"
        case .connectionsOff: return "connectionsOff"
        case .pairingsOff: return "pairingsOff"
        case .notFound: return "notFound"
        }
    }
}

/// [DECK-14/15] When the phone was last reached, in the person's own words:
/// "Last seen 14:32" while that was today, and the date and the time before
/// today. FormatStyle, so a 12-hour locale and the date's order read its own
/// way.
public enum LastSeen {
    public static func line(_ date: Date, now: Date = Date(),
                     calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style: Date.FormatStyle = calendar.isDate(date, inSameDayAs: now)
            ? .dateTime.hour().minute()
            : .dateTime.day().month(.abbreviated).hour().minute()
        style.locale = locale
        style.timeZone = calendar.timeZone
        return "Last seen \(date.formatted(style))"
    }
}

/// CONV-PD-07: one spelling for the pair-again action on the Mac. A banner or
/// a state word says "Pair again" (sentence case, no ellipsis); a button or
/// menu title that opens the pairing sheet says "Pair Again…" (the Mac's title
/// case, and an action that asks for more).
public enum PairAgainCopy {
    public static let banner = "Pair again"
    public static let sheet = "Pair Again…"

    /// The Deck's Nearby row button: the sheet's spelling for a remembered
    /// phone whose key is gone, plain "Pair" for a phone never paired.
    public static func sheetButton(needsPairing: Bool) -> String {
        needsPairing ? sheet : "Pair"
    }
}

/// [DECK-17] What Nearby says over its rows.
public enum NearbyWords {
    public static let searchedLong = "Is it on the same Wi-Fi?"

    /// `phones`: one entry per phone in range, true when it can be paired.
    public static func title(phones: [Bool], denied: Bool) -> String {
        if denied { return "Allow Local Network" }
        switch phones.count(where: \.self) {
        case 0: return "Open Contigua on your phone"
        case 1: return "Found it"
        default: return "Which one?"
        }
    }
}

/// One line under the toolbar, with at most one button. Derived from `Link`;
/// never raw reason codes.
public struct Banner: Equatable {
    public enum Action: Equatable { case tryNow, pairAgain, openSettings
        /// [DECK-47] Takes back the mute the banner tells of.
        case undoMute(pkg: String, deviceId: String, kind: NotifyChannel? = nil)
    }
    public var text: String
    public var action: Action?
    /// One line under the text, for the step that fixes the state (PAIR-35).
    public var detail: String? = nil
    /// A live countdown the view draws as "23 s" (R2); the deadline lives in
    /// the machine's state, never in a view timer.
    public var countdownUntil: Date? = nil
    /// [DECK-15] The offline banner's last line: when the phone was last
    /// reached. A value from the link machine, drawn through `LastSeen`.
    public var lastSeen: Date? = nil
    /// [DECK-16] The signing guide's link under the text (docs/TRY-IT.md),
    /// for a state only a differently signed copy can fix.
    public var showsSigningGuide = false

    public var actionTitle: String? {
        switch action {
        case .tryNow: return "Try now"
        case .pairAgain: return PairAgainCopy.banner
        case .openSettings: return "Open Settings"
        case .undoMute: return "Undo"
        case nil: return nil
        }
    }

    public init(
        text: String,
        action: Action? = nil,
        detail: String? = nil,
        countdownUntil: Date? = nil,
        lastSeen: Date? = nil,
        showsSigningGuide: Bool = false
    ) {
        self.text = text
        self.action = action
        self.detail = detail
        self.countdownUntil = countdownUntil
        self.lastSeen = lastSeen
        self.showsSigningGuide = showsSigningGuide
    }
}

extension Banner {
    /// The line a Local Network denial adds, above the guide, for a copy whose
    /// signature macOS can't tie an approval to (ad hoc or unsigned): the
    /// approval is lost on every update and System Settings refuses to add it
    /// by hand, so the fix is a local signature. Nil for a certificate
    /// signature, or when the caller doesn't know the signature.
    public static func localNetworkSigningAdvice(for signing: BundleSigningKind?) -> String? {
        guard let signing, !signing.hasStableRequirement else { return nil }
        let copy = signing == .unsigned ? "an unsigned copy" : "a copy signed ad hoc"
        return "macOS doesn't keep this approval for \(copy). Sign Contigua locally (about 5 seconds) so it stays."
    }
}

extension Link {
    /// The failure messages, named by the phone's own (reported) name — what
    /// the pure state machine shows. Nicknames enter through `banner(naming:)`.
    public var banner: Banner? { banner(naming: \.name) }

    /// The failure messages. `naming` turns the phone's ref into the name to
    /// show (its nickname, else its own name); every caller that can resolve
    /// nicknames passes it, tests use the default. `lastSeen` is the machine's
    /// stamp, and every offline banner carries it (DECK-15).
    ///
    /// `signing` is this copy's signature when the caller knows it: a copy
    /// whose signature can't keep a Local Network approval says so on the
    /// denial banner and links the signing guide (DECK-16, SET-WIN-10).
    public func banner(naming: (PhoneRef) -> String = \.name, lastSeen: Date? = nil,
                signing: BundleSigningKind? = nil) -> Banner? {
        switch self {
        case .offline(let p, .unreachable):
            return Banner(text: "Can't reach \(naming(p)). Check that it's on the same Wi-Fi.", action: .tryNow,
                          lastSeen: lastSeen)
        case .offline(let p, .full(let max)):
            return Banner(text: ConnectionFailure.full(max, phoneName: naming(p)), action: .tryNow,
                          lastSeen: lastSeen)
        case .offline(let p, .connectionsOff):
            return Banner(text: "Connections are turned off on \(naming(p)).", action: nil,
                          detail: "Open Contigua on your phone and tap Turn on.",
                          lastSeen: lastSeen)
        case .offline(let p, .notFound):
            return Banner(text: "Can't find \(naming(p)) on this network.", action: nil,
                          detail: "Check that the phone is on the same Wi-Fi and Contigua is running.",
                          lastSeen: lastSeen)
        case .offline(let p, .pairingsOff):
            return Banner(text: "\(naming(p)) isn't accepting new pairings.", action: nil,
                          lastSeen: lastSeen)
        case .offline(let p, .versionMismatch):
            return Banner(text: "\(naming(p)) runs an incompatible version of Contigua.", action: nil,
                          lastSeen: lastSeen)
        case .offline(_, .localNetworkDenied):
            let advice = Banner.localNetworkSigningAdvice(for: signing)
            return Banner(text: "Contigua needs Local Network access. Open System Settings → Privacy & Security → Local Network.",
                          action: .openSettings, detail: advice, lastSeen: lastSeen,
                          showsSigningGuide: advice != nil)
        case .needsPairing(let p):
            return Banner(text: "\(naming(p)) no longer trusts this Mac.", action: .pairAgain)
        case .pairing(_, .denied(let until)):
            return Banner(text: PairingCopy.denied, action: nil, countdownUntil: until)
        case .pairing(_, .coolingDown(let until)):
            return Banner(text: PairingCopy.coolingDown, action: nil, countdownUntil: until)
        case .settingUp(let p, let needs):
            return needs.line(phone: naming(p)).map { Banner(text: $0) }
        default:
            return nil
        }
    }
}

public enum ChipStyle: Equatable { case green, orange, pulsingOrange, grey }

public struct Chip: Equatable {
    public var text: String
    public var style: ChipStyle
}

extension Link {
    /// The toolbar chip; nil while a pairing sheet is up or nothing is remembered.
    public var chip: Chip? {
        switch self {
        case .idle, .pairing: return nil
        case .online: return Chip(text: "Connected", style: .green)
        case .connecting: return Chip(text: "Connecting…", style: .grey)
        case .reconnecting: return Chip(text: "Reconnecting…", style: .pulsingOrange)
        case .offline: return Chip(text: "Offline", style: .grey)
        case .needsPairing: return Chip(text: PairAgainCopy.banner, style: .orange)
        case .settingUp(_, let needs): return Chip(text: needs.word, style: needs == .starting ? .grey : .orange)
        }
    }
}

extension Link {
    /// The state as the window's headline (docs/design/one-look.md).
    public var headline: String {
        switch self {
        case .online: return "In touch"
        case .idle, .connecting, .reconnecting, .pairing: return "Reaching…"
        case .settingUp(_, let needs): return needs.word
        case .needsPairing: return PairAgainCopy.banner
        case .offline(_, .connectionsOff): return "On a break"
        case .offline(_, .localNetworkDenied): return "Allow Local Network"
        case .offline(_, .versionMismatch): return "Update Contigua"
        case .offline(_, .pairingsOff): return "New computers are off"
        case .offline: return "Out of reach"
        }
    }
}

// MARK: - Retry schedule

public enum ReconnectPolicy {
    /// 1, 2, 4, 8, 15 s, then every 15 s for as long as it takes.
    public static let backoff: [TimeInterval] = [1, 2, 4, 8, 15]

    /// Delay before the attempt that follows `failures` consecutive failures.
    public static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return backoff[min(failures - 1, backoff.count - 1)]
    }
}

// MARK: - State machine

public enum LinkEvent: Equatable {
    /// App launch. `phone` is the remembered active phone, if any.
    case launch(PhoneRef?)
    /// A different phone becomes the active one and is connected to now
    /// (Settings → Use).
    case activate(PhoneRef)
    /// A session reached `welcome` (a pairing session included).
    case welcome(PhoneRef)
    /// The phone answered `setup` where `welcome` goes, or its needs changed
    /// (a pairing that ends there included).
    case setup(PhoneRef, SetupNeeds)
    /// An attempt ended. `reason` is a `ConnectionFailure` reason or a phone error code.
    case attemptFailed(reason: String)
    /// The remembered phone was (re)discovered, the network changed, the Mac woke.
    case reachabilityHint
    /// The advertised record for this phone now (PAIR-31/35): whether it is on
    /// the air, whether a last welcome address is dialable, and whether the
    /// record appeared or changed since the last report.
    case reachability(advertised: Bool, hasAddress: Bool, changed: Bool)
    /// Launch a phone whose record already says trust was lost (PAIR-32).
    case restoreTrustLost(PhoneRef, TrustLossKind)
    case tryNow
    case beginPairing(PhoneRef)
    /// The phone showed a code (`pair.code_shown`) in a session that is allowed to pair.
    case codeShown(PhoneRef, code: String)
    /// The phone sent `pair.ok`: the person tapped Allow.
    case pairApproved
    case cancelPairing
    case forget(deviceId: String)
    case localNetworkDenied
    case tick

    /// A closed name for the R4 link log (a failure keeps its reason code:
    /// those are the protocol's, and the log is what names the bug).
    public var token: String {
        switch self {
        case .launch: return "launch"
        case .activate: return "activate"
        case .welcome: return "welcome"
        case .setup(_, let needs): return "setup:\(needs.rawValue)"
        case .attemptFailed(let reason): return "fail:\(reason)"
        case .reachabilityHint: return "reachabilityHint"
        case .reachability: return "reachability"
        case .restoreTrustLost: return "restoreTrustLost"
        case .tryNow: return "tryNow"
        case .beginPairing: return "beginPairing"
        case .codeShown: return "codeShown"
        case .pairApproved: return "pairApproved"
        case .cancelPairing: return "cancelPairing"
        case .forget: return "forget"
        case .localNetworkDenied: return "localNetworkDenied"
        case .tick: return "tick"
        }
    }
}

public enum LinkAction: Equatable {
    /// Start the next attempt after `delay` (replaces any scheduled attempt).
    case attempt(after: TimeInterval)
    /// No attempt may run or be scheduled.
    case stopAttempts
    /// Open a user-driven pairing session with this phone.
    case startPairing(PhoneRef)
}

/// PAIR-36: the `--connect` launch's first pairing, its own pure machine
/// beside the link. It opens at a launch with a remembered phone and settles
/// at that launch's first pairing outcome: the link first reaching online,
/// pairing or needs-pairing, or another activation, a person's pairing (begun
/// or cancelled), a forget, or a launch into trust lost. It has no actions:
/// `ConnectionController.runAttempt` reads it to choose the dial's policy.
public enum LaunchPairing: Equatable {
    /// The launch's first pairing is unresolved: its retries may pair.
    case open
    /// Resolved, or never opened: retries are pin-only.
    case settled

    /// The state after `event`, given the link the event left. Every event
    /// and every link case is listed: a new one must say what it does here.
    public func handle(_ event: LinkEvent, reaching link: Link) -> LaunchPairing {
        let afterEvent: LaunchPairing
        switch event {
        case .launch(let phone):
            afterEvent = phone == nil ? .settled : .open
        case .activate, .beginPairing, .cancelPairing, .forget, .restoreTrustLost:
            afterEvent = .settled
        case .welcome, .setup, .attemptFailed, .reachabilityHint, .reachability, .tryNow,
             .codeShown, .pairApproved, .localNetworkDenied, .tick:
            afterEvent = self
        }
        switch link {
        case .online, .pairing, .needsPairing, .settingUp:
            return .settled
        case .idle, .connecting, .reconnecting, .offline:
            return afterEvent
        }
    }
}

public struct LinkMachine {
    public static let offlineAfter: TimeInterval = 15
    /// The inferred trust loss's quiet re-check (PAIR-31).
    public static let trustRecheck: TimeInterval = 60
    /// Nothing advertised and no last address: say so instead of Connecting (PAIR-35).
    public static let notFoundAfter: TimeInterval = 30
    /// The connections-off refusal's own cadence (PAIR-35).
    public static let connectionsOffRetry: TimeInterval = 30
    /// The phone's post-deny window (Session.kt PairCooldown): the sheet counts
    /// from the deny or from the first `pair_cooldown` it hears (R2).
    public static let cooldownWindow: TimeInterval = 30

    public private(set) var link: Link = .idle
    private var outageStart: Date?
    private var failures = 0
    /// Consecutive closes right after TLS, before any `welcome` (PAIR-23): one
    /// may be a phone restarting, two in a row mean it refuses this Mac.
    private var earlyCloses = 0
    /// The phone rejected this Mac's certificate after our pin passed (PAIR-31),
    /// two in a row mean trust lost rather than a blip.
    private var certRejections = 0
    /// The trust-lost kind and when the inferred kind last rechecked.
    public private(set) var trustLossKind: TrustLossKind?
    private var trustLastAttempt: Date?
    /// True from a trust re-check's attempt until its failure or welcome: the
    /// inferred state must never start a second dial over one in flight.
    private var trustAttemptPending = false
    /// What the controller last said about the advertised record (PAIR-31/35).
    private var advertised = false
    private var hasAddress = false
    /// Where to go back to when a pairing is cancelled.
    private var resume: Link = .idle
    /// [DECK-14/15] When this phone was last reached: the chip's help tag and
    /// the offline banner say it. Stamped by a welcome and by every tick of a
    /// live session, seeded at launch from the remembered record, and never
    /// inferred from a counter, a timer or another flag.
    public private(set) var lastSeen: Date?

    public init(link: Link = .idle, lastSeen: Date? = nil) {
        self.link = link
        self.lastSeen = lastSeen
    }

    /// Launch: seed the sighting this Mac remembered, so a phone that is away
    /// from the first second still says when it was here. A record with no
    /// stamp leaves it nil (the banner then says nothing).
    public mutating func seedLastSeen(_ date: Date?) {
        guard lastSeen == nil, let date else { return }
        lastSeen = date
    }

    public var consecutiveFailures: Int { failures }

    /// PAIR-36: whether the `--connect` launch's first pairing is still
    /// unresolved (`LaunchPairing`), moved with every event in `handle`.
    public private(set) var launchPairingState: LaunchPairing = .settled

    /// While true the test entry point's retries may pair (a first dial that
    /// met `busy`, a phone not yet listening); after it only the person's
    /// Pair Again pairs, so a cancelled sheet never leaves a quiet pairing dial.
    public var launchPairing: Bool { launchPairingState == .open }

    @discardableResult
    public mutating func handle(_ event: LinkEvent, at now: Date) -> [LinkAction] {
        let actions = step(event, at: now)
        launchPairingState = launchPairingState.handle(event, reaching: link)
        return actions
    }

    private mutating func step(_ event: LinkEvent, at now: Date) -> [LinkAction] {
        switch event {
        case .launch(let phone):
            guard let phone else {
                link = .idle
                return []
            }
            link = .connecting(phone)
            outageStart = now
            failures = 0
            earlyCloses = 0
            certRejections = 0
            trustLossKind = nil
            trustAttemptPending = false
            advertised = false
            hasAddress = false
            return [.attempt(after: 0)]

        case .activate(let phone):
            // A trust-lost phone keeps its state when it becomes the phone in
            // use: only a pairing or a passing pin ends it (PAIR-32).
            if case .needsPairing = link, link.phone?.id == phone.id {
                if trustLossKind == .inferred {
                    trustLastAttempt = now
                    trustAttemptPending = true
                    return [.attempt(after: 0)]
                }
                return [.stopAttempts]
            }
            link = .connecting(phone)
            outageStart = now
            failures = 0
            earlyCloses = 0
            certRejections = 0
            trustLossKind = nil
            trustAttemptPending = false
            advertised = false
            hasAddress = false
            return [.attempt(after: 0)]

        case .restoreTrustLost(let phone, let kind):
            link = .needsPairing(phone)
            trustLossKind = kind
            trustLastAttempt = now
            trustAttemptPending = false
            outageStart = now
            failures = 0
            earlyCloses = 0
            certRejections = 0
            return kind == .told ? [.stopAttempts] : []

        case .welcome(let phone):
            link = .online(phone)
            reached(at: now)
            return []

        case .setup(let phone, let needs):
            link = .settingUp(phone, needs)
            reached(at: now)
            return []

        case .attemptFailed(let reason):
            return failed(reason, at: now)

        case .reachability(let advertised, let hasAddress, let changed):
            self.advertised = advertised
            self.hasAddress = hasAddress
            if trustLossKind == .inferred, case .needsPairing = link,
               advertised, changed, !trustAttemptPending {
                trustLastAttempt = now
                trustAttemptPending = true
                return [.attempt(after: 0)]
            }
            if case .offline(_, .connectionsOff) = link, advertised, changed {
                failures = 0
                return [.attempt(after: 0)]
            }
            if case .offline(_, .notFound) = link, advertised {
                // The phone is back on the air: the "Can't find" sentence is no
                // longer true, so the attempt starts from a connecting link and
                // a failure follows the usual 15 s sentence.
                if case .offline(let p, _) = link { link = .connecting(p) }
                outageStart = now
                failures = 0
                trustLastAttempt = now
                return [.attempt(after: 0)]
            }
            return []

        case .reachabilityHint, .tryNow:
            guard link.isRecovering || isRetryable(event) else { return [] }
            failures = 0
            earlyCloses = 0
            return [.attempt(after: 0)]

        case .beginPairing(let phone):
            trustAttemptPending = false
            // A re-pair forgets the old pin, so the inferred premise (our pin
            // did not match) is gone: the person is now in control, and a
            // cancelled sheet must not leave a quiet dial that could re-pin
            // without the code flow. Keep the state as the sticky kind.
            if trustLossKind == .inferred { trustLossKind = .told }
            resume = pairingIsActive ? resume : link
            link = .pairing(phone, .contacting)
            return [.stopAttempts, .startPairing(phone)]

        case .codeShown(let phone, let code):
            if !pairingIsActive { resume = link }
            link = .pairing(phone, .comparing(code: code))
            return [.stopAttempts]

        case .pairApproved:
            guard case .pairing(let p, _) = link else { return [] }
            link = .pairing(p, .verifying)
            return []

        case .cancelPairing:
            guard pairingIsActive else { return [] }
            link = resume
            if case .idle = resume { return [] }
            if case .needsPairing = resume { return [] }
            failures = 0
            outageStart = now
            return [.attempt(after: 0)]

        case .forget(let deviceId):
            guard link.phone?.id == deviceId else { return [] }
            link = .idle
            outageStart = nil
            trustLossKind = nil
            trustAttemptPending = false
            return [.stopAttempts]

        case .localNetworkDenied:
            guard let phone = link.phone else { return [] }
            link = .offline(phone, .localNetworkDenied)
            return [.stopAttempts]

        case .tick:
            // A live session is a sighting: the stamp is the last contact, not
            // the moment it dropped (DECK-14/15).
            switch link {
            case .online, .settingUp: lastSeen = now
            default: break
            }
            // The inferred kind's quiet re-check (PAIR-31): the advertisement
            // may be a spoof, so this never becomes a permanent stop. While it
            // is advertised, one attempt per 60 s; while it is not, the kept
            // last address gets the normal backoff, and with neither there is
            // nothing to dial until the record appears.
            if trustLossKind == .inferred, case .needsPairing = link {
                let last = trustLastAttempt ?? outageStart
                if advertised {
                    if !trustAttemptPending, let last,
                       now.timeIntervalSince(last) >= Self.trustRecheck {
                        trustLastAttempt = now
                        trustAttemptPending = true
                        return [.attempt(after: 0)]
                    }
                } else if hasAddress {
                    let delay = ReconnectPolicy.delay(afterFailures: failures)
                    if !trustAttemptPending, let last, now.timeIntervalSince(last) >= delay {
                        trustLastAttempt = now
                        trustAttemptPending = true
                        return [.attempt(after: 0)]
                    }
                } else {
                    return []
                }
            }
            switch link {
            case .connecting(let p), .reconnecting(let p), .offline(let p, .unreachable):
                if let start = outageStart, now.timeIntervalSince(start) >= Self.notFoundAfter,
                   !advertised, !hasAddress {
                    link = .offline(p, .notFound)
                } else if let start = outageStart, now.timeIntervalSince(start) >= Self.offlineAfter,
                          advertised || hasAddress {
                    // With neither an advertisement nor an address there is
                    // nothing to reach yet; PAIR-35 says so at 30 s instead.
                    link = .offline(p, .unreachable)
                }
            default:
                break
            }
            return []
        }
    }

    /// The phone authenticated and answered: every doubt about it is over.
    private mutating func reached(at now: Date) {
        lastSeen = now
        outageStart = nil
        failures = 0
        earlyCloses = 0
        certRejections = 0
        trustLossKind = nil
        trustAttemptPending = false
    }

    private var pairingIsActive: Bool {
        if case .pairing = link { return true }
        return false
    }

    /// "Try now" also restarts a phone that was waiting for the user.
    private func isRetryable(_ event: LinkEvent) -> Bool {
        guard event == .tryNow else { return false }
        if case .offline(_, .versionMismatch) = link { return true }
        return false
    }

    private mutating func failed(_ reason: String, at now: Date) -> [LinkAction] {
        let max = ConnectionFailure.fullMax(reason)
        if case .pairing(let phone, _) = link {
            if max != nil {
                // Every place is taken: nothing was asked on the phone, or the
                // places filled while it was (PAIR-45).
                link = .pairing(phone, .refused(reason))
                return []
            }
            switch reason {
            case "pair_denied":
                link = .pairing(phone, .denied(until: now.addingTimeInterval(Self.cooldownWindow)))
            case "pair_cooldown":
                link = .pairing(phone, .coolingDown(until: now.addingTimeInterval(Self.cooldownWindow)))
            case "pair_timeout": link = .pairing(phone, .timedOut)
            case "connections_off", "pairing_off", "pair_exporter", "busy":
                // `busy` to a Mac that asked to pair: another one is pairing now.
                link = .pairing(phone, .refused(reason))
            default: link = .pairing(phone, .unreachable)
            }
            return []
        }
        guard let phone = link.phone else { return [] }
        trustAttemptPending = false
        // The phone closes a setup connection to hand over to its service: the
        // next dial starts as a first one does, with nothing said about it.
        if case .settingUp = link {
            link = .connecting(phone)
            outageStart = now
        }
        if let max {
            // A place comes free when a Mac leaves: the normal backoff finds it.
            failures += 1
            link = .offline(phone, .full(max))
            return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
        }
        switch reason {
        case "pair_cooldown":
            // A launch that meets a phone inside its 30 s window: the person
            // is pairing (or just tried to), so the sheet says to wait rather
            // than leaving a silent offline link (PAIR-5). The deadline is the
            // upper bound: the Mac did not see the deny that opened it (R2).
            link = .pairing(phone, .coolingDown(until: now.addingTimeInterval(Self.cooldownWindow)))
            return [.stopAttempts]
        case "forgotten":
            // The phone's own authenticated word (PAIR-30): no attempt can fix
            // it and the person must re-pair.
            trustLossKind = .told
            link = .needsPairing(phone)
            return [.stopAttempts]
        case "pin-mismatch":
            // Our pin did not match a phone that is the same device (the
            // controller resolved the advertisement): inferred trust lost. The
            // TXT id is unauthenticated, so quiet re-checks continue (PAIR-31).
            trustLossKind = .inferred
            trustLastAttempt = now
            link = .needsPairing(phone)
            // While the record is advertised the 60 s tick is the re-check;
            // with no advertisement the kept last address still gets the
            // normal backoff (PAIR-31/35), never a tight loop.
            if !advertised, hasAddress {
                failures += 1
                trustAttemptPending = true
                return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
            }
            return []
        case "bad_pin", "no-pin", "not_paired":
            // v2: the TLS-level pairing state died, or the phone no longer pins
            // this Mac at all (PAIR-23); retries never fix it, the re-pair hint
            // handles the person's next step.
            //
            // A retry to a phone whose pairing switch is off cannot present a
            // pin at all, so its `no-pin` is that same refusal, not a lost key:
            // the sentence and the backoff stay (PAIR-13).
            if reason == "no-pin", case .offline(_, .pairingsOff) = link {
                failures += 1
                return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
            }
            trustLossKind = .told
            link = .needsPairing(phone)
            return [.stopAttempts]
        case "certificate_unknown", "bad_certificate":
            // The phone rejected this Mac's certificate after our own pin
            // passed (a Mac identity it does not know): one may be a restart,
            // two in a row is a refusal (PAIR-31, PAIR-23's rule).
            certRejections += 1
            if certRejections >= 2 {
                trustLossKind = .told
                link = .needsPairing(phone)
                return [.stopAttempts]
            }
            failures += 1
            if case .online = link {
                link = .reconnecting(phone)
                outageStart = now
            }
            return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
        case "closed-early":
            // A phone that pins nothing for this Mac closes right after TLS
            // without a word when its pairings are off (PAIR-23). One such
            // close may be the phone restarting; twice in a row is a refusal.
            earlyCloses += 1
            if earlyCloses >= 2 {
                link = .needsPairing(phone)
                return [.stopAttempts]
            }
            failures += 1
            if case .online = link {
                link = .reconnecting(phone)
                outageStart = now
            }
            return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
        case "version":
            link = .offline(phone, .versionMismatch)
            return [.stopAttempts]
        case "pair_denied":
            return []
        case "connections_off":
            // The phone's switch may come back: one attempt per 30 s (plus one
            // on a new advertisement, in `.reachability`), never a loop.
            failures += 1
            link = .offline(phone, .connectionsOff)
            return [.attempt(after: Self.connectionsOffRetry)]
        case "pairing_off":
            failures += 1
            link = .offline(phone, .pairingsOff)
            return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
        default:
            // `busy` to a paired Mac is here too: its own older session is
            // still ending, and the next attempt gets in (PAIR-13, PAIR-21).
            failures += 1
            switch link {
            case .online:
                link = .reconnecting(phone)
                outageStart = now
            case .offline(_, .full):
                link = .offline(phone, .unreachable)
            default:
                break
            }
            return [.attempt(after: ReconnectPolicy.delay(afterFailures: failures))]
        }
    }
}
