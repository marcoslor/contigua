// The phone controls the menu bar panel and the Deck popover share
// (docs/design/mac-redesign.md §3.8, docs/DESIGN.md "Deck"): one view, one
// item model, one copy. A fixed-width card in the state's colours: the mark,
// the state in words and the phone, with the gear that opens the icon's menu,
// one volume line, the four controls (Do Not Disturb, the ringer, Ring Phone, the hotspot) as shapes, what
// the phone plays, its live notifications, the app in front as one read (with
// the browser's page beside it when the person switched that on, PANEL-31) and
// the two window buttons. It never reads the track title, performer or
// artwork: the Mac's own Now Playing already shows those.
//
// The layout is fixed (300 pt wide, three equal controls) so the e2e can drive the
// real controls at their own frames: `PhonePanelProbe` (PanelProbe.swift) walks
// the hosting view's key-view proxies, which follow this view's focus order.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// The panel's content as a value: the controller's connection, media, DND and
/// ring state. Both hosts build it with the same initializer.
struct PhoneControlsState: Equatable {
    enum Connection: Equatable {
        case online, connecting, reconnecting, offline, needsPairing, idle
        case settingUp(SetupNeeds)

        var text: String {
            switch self {
            case .online: return "In touch"
            case .connecting, .reconnecting: return "Reaching…"
            case .offline: return "Out of reach"
            case .needsPairing: return PairAgainCopy.banner
            case .idle: return "No phone paired"
            case .settingUp(let needs): return needs.word
            }
        }

        var isOnline: Bool { self == .online }
    }

    /// One remembered phone in the header's pop-up (PANEL-27).
    struct PanelPhone: Equatable, Identifiable {
        var id: String
        var name: String
        var active: Bool
    }

    var phoneName = "your phone"
    var connection: Connection = .idle
    /// While offline, the link that says why: a pause or a problem has its own
    /// words and colour (one-look.md).
    var offlineLink: ContiguaCore.Link?
    /// The sticky problem the Deck's banner also shows (PAIR-33/35). A
    /// transient notice (a ring, an install) never reaches this row, but a hotspot
    /// that failed does: it was asked for here (CTRL-25).
    var notice: Banner?
    var battery: Int?
    var charging = false
    /// The phone is locked (the header's lock glyph while online).
    var locked = false
    /// When the phone was last reached, for the header's line while away.
    var lastSeen: Date?
    /// Every remembered phone, most recently used first; the header shows a
    /// pop-up only with two or more (PANEL-27).
    var phones: [PanelPhone] = []
    /// The app in front on the phone, from the pulled `task.front` reply; nil
    /// while the phone is away or nothing continuable is in front (PANEL-28).
    var handoff: FrontAppRow?
    /// A fresh foreground reply said the phone's screen has nothing to open;
    /// the Phone menu's always-present item is disabled with that reason.
    var frontFresh = false
    var frontNone = false
    /// The page in front in the phone's browser (PANEL-30/31): only while the
    /// handoff row shows a browser, the phone is unlocked and the person
    /// switched the read on. It upgrades the handoff row to two actions.
    var frontPage: FrontPage?
    /// The phone's browser has pages to show, or may have (DECK-43).
    var showsPages = false

    /// The battery the header draws: none while the phone is away. The last
    /// reading belongs to a phone that isn't there any more, and a stale level
    /// claims something nobody measured.
    var shownBattery: Int? { connection.isOnline ? battery : nil }
    var agentCount = 0
    /// MCP-126: windows a hand-over waits on: the agent row says so.
    var handOversWaiting = 0
    var media: MediaState?
    var sessions: [MediaSessionRow] = []
    var dnd: PhoneDndMode?
    /// The phone's music stream (`state.volume`/`state.volumeMax`); both nil on
    /// a phone that cannot read it, which is not the same as zero.
    var volume: Int?
    var volumeMax: Int?
    var ringing = false
    var live: [NotifyLiveItem] = []
    /// Rows that ended in the last minute: muted, with their end time.
    var liveEnded: [NotifyLiveItem] = []
    var liveTick = Date()
    /// Device audio plays on this Mac (the capture runs): the volume
    /// line's symbol says so.
    var audioOnMac = false
    var installBusy = false
    var installTitle = "Install APK…"
    /// The phone's ringer mode (state.ringer); nil on a phone that cannot set it.
    var ringer: PhoneRingerMode?
    /// The phone's hotspot; nil on a phone that cannot run one.
    var hotspot: HotspotStatus?
    /// Settings lets this Mac use it (SET-DEV-32).
    var hotspotAllowed = false
    /// The trip's own line while it runs ("Joining…").
    var hotspotProgress: String?
    /// The Phone Mirror holds the phone's panel off (state.panel): the check on
    /// Phone ▸ Turn Off Phone Screen.
    var panelOff = false

    var look: CoLook {
        switch connection {
        case .online: return .connected
        case .connecting, .reconnecting, .idle: return .looking
        case .needsPairing: return .needsYou
        case .settingUp(let needs): return needs == .starting ? .looking : .needsYou
        case .offline: return offlineCause?.look ?? .offline
        }
    }

    var headline: String { offlineCause?.headline ?? connection.text }

    /// Nil when the phone is simply out of reach, a path outage included.
    private var offlineCause: ContiguaCore.Link? {
        guard connection == .offline, let offlineLink, case .offline = offlineLink else { return nil }
        return offlineLink
    }

    /// Where the phone's sound plays, for the volume line's symbol and its help.
    /// Only while the Mac captures it (a phone window is open and the link is
    /// up); the slider then sets the phone's own media volume.
    var soundRoute: String? {
        connection.isOnline && audioOnMac ? Self.playsOnMac : nil
    }

    static let playsOnMac = "Plays on this Mac"

    var dndOn: Bool { dnd?.isOn == true }
    var ringerTitle: String { ringer?.displayName ?? "—" }
    var hotspotOn: Bool { hotspot?.on == true }
    var hotspotTitle: String { hotspotProgress ?? hotspot?.title ?? "Off" }
    var hotspotMenu: [HotspotMenuRow] {
        hotspot.map { HotspotMenuRow.rows($0, busy: hotspotProgress != nil, allowed: hotspotAllowed) } ?? []
    }
    var showsPhonePicker: Bool { phones.count > 1 && !inWindow }
    /// The card inside the Mac window: only what the window itself lacks (PANEL-18).
    var inWindow = false

    /// The handoff row and the Phone menu's item: the fresh app while one is
    /// known, else the words the menu must always have (PANEL-28).
    var continueTitle: String {
        if frontFresh, let handoff { return handoff.title }
        return FrontAppRow.fallbackTitle
    }

    var continueEnabled: Bool {
        connection.isOnline && !(frontFresh && frontNone)
    }

    /// Phone ▸ Paste from Phone (SHARE-21): one pull needs the live session.
    var pasteFromPhoneEnabled: Bool { connection.isOnline }

    var continueReason: String? {
        guard connection.isOnline else { return PanelUnavailable.offline.sentence }
        return frontFresh && frontNone ? FrontAppRow.nothingToOpen : nil
    }

    var showsHandoff: Bool { connection.isOnline && handoff != nil }

    /// The handoff row carries the page as its first action (PANEL-31).
    var showsFrontPage: Bool { showsHandoff && frontPage != nil }

    /// [PANEL-6] With no phone at all the card says where the one next step
    /// lives: pairing belongs to the Deck, so the card points there and grows
    /// no pairing control and no Settings page of its own.
    var zeroPhoneHint: String? {
        connection == .idle ? Self.openDeckHint : nil
    }

    static let openDeckHint = "Open the Deck to pair a phone."

    /// The Ringer menu's rows in one place: the mode, its word and whether it is
    /// the phone's current mode (the menu's checkmark).
    struct RingerMenuRow: Identifiable, Equatable {
        let mode: PhoneRingerMode
        var id: PhoneRingerMode { mode }
        var name: String { mode.displayName }
        var checked: Bool
    }

    var ringerMenu: [RingerMenuRow] {
        PhoneRingerMode.allCases.map { RingerMenuRow(mode: $0, checked: ringer == $0) }
    }

    /// The volume's own line (the modules have their own, per control).
    var reason: String? { PhonePanelItem.volume.reason(in: self) }

    var volumeFraction: Double? {
        guard connection.isOnline, let volume, let max = volumeMax, max > 0 else { return nil }
        return min(Swift.max(Double(volume) / Double(max), 0), 1)
    }

    var showsPicker: Bool { MediaMenu.showsSessionPicker(sessions) }

    var pickerApp: String { MediaMenu.chosenApp(sessions, chosen: media?.key) ?? "your phone" }
    var pickerTitle: String { "Now playing: \(pickerApp)" }

    var ringTitle: String { ringing ? "Stop Ringing" : "Ring Phone" }

    /// [PANEL-8/PANEL-11] The Ring Phone module's second line: the design's
    /// "Plays a sound" at rest, "Ringing" while the phone rings. A timeout is
    /// not a state, so it never appears here.
    var ringSubtitle: String { ringing ? "Ringing" : "Plays a sound" }
}

/// The volume slider's small machine (docs/design/mac-redesign.md §3.8):
/// the phone's echoed value is the truth while idle, but while the person drags
/// the thumb follows the pointer and the phone's old replies are ignored. On
/// release the sent value is shown until the phone echoes it (or one second
/// passes and the phone wins).
struct PhoneVolumeControl: Equatable {
    enum Phase: Equatable {
        case idle
        case dragging
        case settling(sent: Double, since: Date)
    }

    private(set) var phase: Phase = .idle
    private(set) var display: Double = 0
    /// The newest value the phone reported, even when a drag is ignoring it.
    private(set) var phone: Double?
    private var lastSentAt: Date?

    static let throttle: TimeInterval = 0.1
    static let settleTimeout: TimeInterval = 1

    var isDragging: Bool {
        if case .dragging = phase { return true }
        return false
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    init(display: Double = 0) {
        self.display = Self.clamp(display)
    }

    /// A phone value arrived. Idle follows it; a drag ignores it; settling
    /// shows the sent value until the echo matches or the deadline passes.
    mutating func sync(phone value: Double?, tolerance: Double, at now: Date) {
        guard let value else {
            phone = nil
            if case .idle = phase { display = 0 }
            return
        }
        let shown = Self.clamp(value)
        phone = shown
        switch phase {
        case .idle:
            display = shown
        case .dragging:
            break
        case .settling(let sent, let since):
            if abs(shown - sent) <= tolerance || now.timeIntervalSince(since) >= Self.settleTimeout {
                phase = .idle
                display = shown
            } else {
                display = sent
            }
        }
    }

    /// The person put the pointer on the thumb; keep showing what is there.
    mutating func begin(at now: Date) {
        phase = .dragging
        lastSentAt = nil
    }

    /// The thumb moved. Returns true when this value should be sent now: at
    /// most one send per `throttle`, not one per pointer event.
    @discardableResult
    mutating func drag(to value: Double, at now: Date) -> Bool {
        guard case .dragging = phase else { return false }
        display = Self.clamp(value)
        if let lastSentAt, now.timeIntervalSince(lastSentAt) < Self.throttle { return false }
        lastSentAt = now
        return true
    }

    /// The pointer came up: the final value is always sent, even when it was
    /// just sent by the last throttled step.
    mutating func end(at now: Date) -> Double? {
        guard case .dragging = phase else { return nil }
        let sent = display
        phase = .settling(sent: sent, since: now)
        lastSentAt = nil
        return sent
    }

    /// The settle deadline passed: no matching echo, so the phone's value wins.
    @discardableResult
    mutating func expire(at now: Date, phone value: Double?) -> Bool {
        guard case .settling(_, let since) = phase,
              now.timeIntervalSince(since) >= Self.settleTimeout else { return false }
        if let value {
            self.phone = Self.clamp(value)
            display = Self.clamp(value)
        }
        phase = .idle
        return true
    }
}

/// What the volume slider is showing, for the e2e's per-step assertion. The
/// slider's thumb is a SwiftUI KeyViewProxy with no AppKit value, so the probe
/// reads this mirror of the same `PhoneVolumeControl.display` the binding draws.
@MainActor
enum PhoneVolumeDebug {
    private(set) static var display: Double = 0
    private(set) static var phone: Double?
    private(set) static var phase = "idle"

    static func update(_ control: PhoneVolumeControl) {
        display = control.display
        phone = control.phone
        switch control.phase {
        case .idle: phase = "idle"
        case .dragging: phase = "dragging"
        case .settling: phase = "settling"
        }
    }

    static func reset() {
        display = 0
        phone = nil
        phase = "idle"
    }
}

/// The panel's actions. The hosts only supply how to reach the Deck window;
/// everything else is the controller's own route.
struct PhoneControlsActions {
    var setVolume: (Double) -> Void = { _ in }
    var setDnd: (Bool) -> Void = { _ in }
    var setRinger: (PhoneRingerMode) -> Void = { _ in }
    var pickHotspot: (HotspotPick) -> Void = { _ in }
    var ring: () -> Void = {}
    var stopRing: () -> Void = {}
    var chooseSession: (String) -> Void = { _ in }
    var openLive: (String) -> Void = { _ in }
    var openPhoneScreen: () -> Void = {}
    var findApps: () -> Void = {}
    /// The Mac window, as it stands (PANEL-33).
    var openWindow: () -> Void = {}
    /// The Mac window with the browser's pages open (DECK-43).
    var openPages: () -> Void = {}
    var continueOnMac: () -> Void = {}
    /// The handoff row's page button: the browser's page in the Mac's default
    /// browser (PANEL-31).
    var openFrontPage: () -> Void = {}
    var pasteFromPhone: () -> Void = {}
    var installApk: () -> Void = {}
    var disconnectAgent: () -> Void = {}
    var pairAgain: () -> Void = {}
    var usePhone: (String) -> Void = { _ in }

    init() {}

    @MainActor
    init(controller: ConnectionController, openDeck: @escaping () -> Void) {
        setVolume = { [weak controller] fraction in controller?.setPhoneVolume(fraction) }
        setDnd = { [weak controller] on in controller?.setPhoneDnd(on: on) }
        setRinger = { [weak controller] mode in controller?.setPhoneRinger(mode) }
        pickHotspot = { [weak controller] pick in controller?.pickHotspot(pick) }
        ring = { [weak controller] in controller?.ringPhone() }
        stopRing = { [weak controller] in controller?.stopRingingPhone() }
        chooseSession = { [weak controller] key in controller?.chooseMediaSession(key) }
        openLive = { [weak controller] id in controller?.openLiveNotification(id) }
        openPhoneScreen = { [weak controller] in controller?.openPhoneWindow() }
        findApps = { [weak controller] in
            openDeck()
            controller?.requestSearchFocus()
        }
        openWindow = openDeck
        openPages = { [weak controller] in
            openDeck()
            controller?.openDeckPages()
        }
        continueOnMac = { [weak controller] in controller?.continueOnMac() }
        openFrontPage = { [weak controller] in controller?.openFrontPage() }
        pasteFromPhone = { [weak controller] in controller?.pasteFromPhone() }
        installApk = { [weak controller] in controller?.chooseApk() }
        disconnectAgent = { [weak controller] in controller?.mcp.disconnectAgents() }
        pairAgain = { [weak controller] in controller?.pairAgain(source: .menubar) }
        usePhone = { [weak controller] id in controller?.usePhone(id: id) }
    }
}

/// The panel's sticky banner (PAIR-33/35): the same sentence the Deck shows for
/// a phone that no longer trusts this Mac, whose connections switch is off, or
/// that cannot be found. Never a code, never a transient line.
enum PhonePanelNotice {
    static func banner(for link: ContiguaCore.Link,
                       naming: (PhoneRef) -> String = \.name,
                       lastSeen: Date? = nil) -> Banner? {
        switch link {
        case .needsPairing, .offline(_, .connectionsOff), .offline(_, .notFound), .settingUp:
            return link.banner(naming: naming, lastSeen: lastSeen)
        default:
            return nil
        }
    }
}

extension PhoneControlsState.Connection {
    /// The panel's connection. A live session with no usable path is not
    /// Connected: it says Reconnecting at once and Offline after the windows'
    /// 15 s, while the session itself keeps its 30 s grace (PATH-6/PATH-17).
    static func resolve(link: ContiguaCore.Link, pathsDown: Bool, pathsOffline: Bool) -> Self {
        switch link {
        case .online: return pathsDown ? (pathsOffline ? .offline : .reconnecting) : .online
        case .connecting, .pairing: return .connecting
        // The controller reports a path outage as Reconnecting; the panel holds
        // it for the windows' 15 s and then says Offline (PANEL-12).
        case .reconnecting: return pathsDown && pathsOffline ? .offline : .reconnecting
        case .offline: return .offline
        case .needsPairing: return .needsPairing
        case .idle: return .idle
        case .settingUp(_, let needs): return .settingUp(needs)
        }
    }
}

extension PhoneControlsState {
    @MainActor
    init(controller: ConnectionController) {
        phoneName = controller.activePhone.map {
            controller.displayName(for: $0, fallback: "your phone")
        } ?? "your phone"
        connection = .resolve(link: controller.link, pathsDown: controller.pathsDown,
                              pathsOffline: controller.pathsOffline)
        offlineLink = connection == .offline ? controller.link : nil
        notice = controller.presentation.panelNotice ?? controller.hotspotFailure.map { Banner(text: $0.line, action: nil) }
        battery = controller.status?.battery
        charging = controller.status?.charging ?? false
        locked = controller.status?.locked ?? false
        lastSeen = controller.lastSeen
        phones = controller.rememberedPhones.map { phone in
            PhoneControlsState.PanelPhone(
                id: phone.id,
                name: controller.displayName(for: phone.ref, fallback: phone.name),
                active: phone.id == controller.currentId)
        }
        handoff = controller.frontAppRow
        frontFresh = controller.frontAppFresh
        frontNone = controller.frontAppNone
        frontPage = controller.frontPage
        showsPages = controller.showsPages
        agentCount = controller.mcp.clientCount
        handOversWaiting = controller.mcp.handOversWaiting
        media = controller.mediaNow
        sessions = controller.mediaSessions
        dnd = controller.phoneDnd
        ringer = controller.phoneRinger
        hotspot = controller.status?.hotspot
        hotspotAllowed = controller.link.phone.map { controller.hotspotAllowed(deviceId: $0.id) } ?? false
        hotspotProgress = controller.hotspot.progress
        panelOff = controller.windows.phoneWindow?.panelOffShown ?? false
        volume = controller.status?.volume
        volumeMax = controller.status?.volumeMax
        ringing = controller.ringing
        live = controller.liveNotifications
        liveEnded = controller.liveClosing
        audioOnMac = controller.audioStarted
        liveTick = controller.liveTick
        installBusy = controller.apkInstaller.isBusy
        installTitle = ApkInstallText.menuTitle(controller.apkInstaller.phase)
    }
}

/// The panel's rows in focus order, top to bottom: what the keyboard tabs
/// through and what `PhonePanelProbe` maps the hosting view's key views to.
enum PhonePanelItem: String, CaseIterable {
    case phonePicker, volume, dnd, ringer, ring, hotspot, sessions, live, liveDismiss,
         openPage, continueOnMac, phoneScreen, findApps, pages, installApk, disconnectAgent, gear

    var id: String { "panel.\(rawValue)" }

    var label: String {
        switch self {
        case .phonePicker: return "Phone"
        case .volume: return "Phone volume"
        case .dnd: return "Do Not Disturb"
        case .ringer: return "Ringer"
        case .ring: return "Ring Phone"
        case .hotspot: return "Personal Hotspot"
        case .sessions: return "Now Playing follows"
        case .live: return "Live notification"
        case .liveDismiss: return "Dismiss notification"
        case .openPage: return "Open Page on Mac"
        case .continueOnMac: return "Open Current App on Mac"
        case .phoneScreen: return "Phone Mirror"
        case .findApps: return "Find Apps"
        case .pages: return "Browser Pages"
        /// Kept for the Phone menu's item; the card does not draw it (PANEL-16).
        case .installApk: return "Install APK…"
        case .disconnectAgent: return "Disconnect the AI agent"
        /// The gear: an icon-only button that opens the icon's menu, named for
        /// VoiceOver after what is behind it.
        case .gear: return "Settings and more"
        }
    }

    /// One entry per focusable control the state renders, in Tab order: the
    /// header's gear first (it is the card's first control, top-right), then
    /// the phone pop-up with 2+ phones, the agent row's Disconnect while an
    /// agent is connected, the Sound slider, the four modules, the picker, the
    /// live rows (each with its Dismiss), the handoff row when shown (its page
    /// button first when it carries the browser's page, PANEL-31), and the
    /// two window buttons (PANEL-20). Install APK… is the Phone menu's, never
    /// a card row.
    static func focusOrder(for state: PhoneControlsState, showsGear: Bool = false) -> [PhonePanelItem] {
        var items: [PhonePanelItem] = []
        if showsGear { items.append(.gear) }
        if state.showsPhonePicker { items.append(.phonePicker) }
        if state.agentCount > 0, !state.inWindow { items.append(.disconnectAgent) }
        items.append(.volume)
        items += [.dnd, .ringer, .ring, .hotspot]
        if state.showsPicker { items.append(.sessions) }
        if state.inWindow { return items }
        for _ in state.live {
            items.append(.live)
            items.append(.liveDismiss)
        }
        if state.showsHandoff {
            if state.showsFrontPage { items.append(.openPage) }
            items.append(.continueOnMac)
        }
        items += [.phoneScreen, .findApps]
        if state.showsPages { items.append(.pages) }
        return items
    }

    /// Where the opening focus lands: the first phone module below the header,
    /// never the gear or the phone pop-up above it (the person's ask,
    /// 2026-10-27) and never a destructive action (ISS-75). The agent row's
    /// Disconnect and the Sound slider sit above the modules, so the card
    /// steps past them too: the keyboard starts on Do Not Disturb with and without an agent.
    static func openingFocus(for state: PhoneControlsState) -> PhonePanelItem {
        .dnd
    }

    /// How many key views the card steps past the gear to reach its opening
    /// focus: the gear heads the key order, and every control between it and
    /// `openingFocus` adds one. The panel and the hosted focus test both step
    /// this many, so the pure rule and the real key loop cannot drift.
    static func openingFocusSteps(for state: PhoneControlsState) -> Int {
        focusOrder(for: state, showsGear: true).firstIndex(of: openingFocus(for: state)) ?? 1
    }
}

/// One grid for the panel: the fixed width, the 28 pt rows, the icon column
/// every row's symbol sits in and one vertical rhythm. The two hosts, the debug
/// probe and the geometry tests read these numbers instead of their own.
enum PhonePanelMetrics {
    static let width: CGFloat = 300
    /// The one side inset every section shares: header, modules, rows, buttons
    /// and the gear. Nothing is indented past it (CONV-MAC-26).
    static let inset: CGFloat = 12
    /// The header's height at the default text size; it grows with the text
    /// (PANEL-4/CONV-MAC-23), never shrinks below this.
    static let headerHeight: CGFloat = 56
    static let markHeight: CGFloat = 36

    /// The gear's button and its top offset from the card's top edge. The
    /// controller reads these to anchor the gear's menu at the button, so the
    /// two never disagree (MenuBarMenuAnchor.gearRect).
    static let gearSize: CGFloat = 22
    static let gearTop: CGFloat = 21
    /// The header's phone name while it is a pop-up: long names truncate
    /// rather than widen the card or run under the battery and the gear
    /// (PANEL-6/PANEL-27).
    static let pickerNameWidth: CGFloat = 130
    static let rowHeight: CGFloat = 28
    static let rowCorner: CGFloat = 6
    static let iconColumn: CGFloat = 18
    /// The rhythm, one scale for the panel: 8 inside a group (one module row to
    /// the next), 12 between sections.
    static let groupGap: CGFloat = 8
    static let sectionGap: CGFloat = 12
    /// The four controls in one row: a 52 pt shape with its word under it.
    static let tileGap: CGFloat = 8
    static let tileWidth = (rowWidth - tileGap * 3) / 4
    static let shapeSide: CGFloat = 52
    static let tileMinHeight: CGFloat = 70
    /// Between a control and its focus ring.
    static let focusGap: CGFloat = 3
    static let tileCorner: CGFloat = 14
    static let tilePadding: CGFloat = 10
    static let volumeMinHeight: CGFloat = 28
    static let nowPlayingMinHeight: CGFloat = 46
    static let handoffMinHeight: CGFloat = 42
    /// The handoff row with the browser's page (PANEL-31): two lines, 8 pt
    /// taller, and the app's own button trailing at 48 pt.
    static let pageHandoffMinHeight: CGFloat = 50
    static let pageAppButtonWidth: CGFloat = 48
    /// The WINDOWS row: two ink pills, 8 pt apart.
    static let windowGap: CGFloat = 8
    static let windowMinHeight: CGFloat = 36
    static let windowCorner: CGFloat = 18
    /// A pill under the pointer.
    static let windowHoverCorner: CGFloat = 11

    /// One row's width inside the panel's inset.
    static let rowWidth = width - inset * 2
}

/// Whether a row's own control can do anything in this state: one mapping for
/// the view, the debug probe and the tests, so a disabled row looks and
/// behaves the same wherever it is read.
extension PhonePanelItem {
    func isEnabled(in state: PhoneControlsState) -> Bool { reason(in: state) == nil }

    /// What a control says besides its name: the phone's state, or nothing while
    /// the control cannot act (its reason is the help tag and the hint).
    func value(in state: PhoneControlsState) -> String {
        guard isEnabled(in: state) else { return "" }
        switch self {
        case .dnd: return state.dndOn ? "On" : "Off"
        case .ringer: return state.ringerTitle
        case .ring: return state.ringSubtitle
        case .hotspot: return state.hotspotTitle
        default: return ""
        }
    }

    /// Whether a module draws as on (its own shape, in solid ink): the phone's own state, but only
    /// while the module can act. A disabled module is a dimmed circle, so it cannot read as a control that is on (CONV-MAC-25).
    func isOn(in state: PhoneControlsState) -> Bool {
        guard isEnabled(in: state) else { return false }
        switch self {
        case .dnd: return state.dndOn
        case .ringer: return state.ringer != .normal && state.ringer != nil
        case .ring: return state.ringing
        case .hotspot: return state.hotspotOn
        default: return false
        }
    }

    /// Why this control cannot work, or nil when it can. Offline comes first,
    /// then the phone's missing capability. A control that cannot work is
    /// disabled with its reason, never hidden (AGENTS "Honest settings").
    func unavailable(in state: PhoneControlsState) -> PanelUnavailable? {
        switch self {
        case .volume:
            guard state.connection.isOnline else { return .offline }
            return state.volumeFraction == nil ? .volumeUnreported : nil
        case .dnd:
            guard state.connection.isOnline else { return .offline }
            return state.dnd == nil ? .dndUnreported : nil
        case .ringer:
            guard state.connection.isOnline else { return .offline }
            if state.ringer == nil { return .ringerUnreported }
            if state.dndOn && state.dnd != nil { return .ringerNeedsDndOff }
            return nil
        case .ring, .phoneScreen, .continueOnMac, .openPage:
            return state.connection.isOnline ? nil : .offline
        case .hotspot:
            guard state.connection.isOnline else { return .offline }
            return state.hotspot == nil ? .hotspotUnreported : nil
        case .installApk:
            guard state.connection.isOnline else { return .offline }
            return state.installBusy ? .installBusy : nil
        case .phonePicker, .sessions, .live, .liveDismiss, .findApps, .pages, .disconnectAgent, .gear:
            return nil
        }
    }

    /// The reason in the person's words: a full sentence, for a help tag and a
    /// VoiceOver hint.
    func reason(in state: PhoneControlsState) -> String? {
        unavailable(in: state)?.sentence
    }

    /// The help tag: the control's name, then its state or why it cannot act.
    func help(in state: PhoneControlsState) -> String {
        let name = self == .ring ? state.ringTitle : label
        let detail = reason(in: state) ?? value(in: state)
        return detail.isEmpty ? name : "\(name) — \(detail)"
    }
}

/// Why a panel control cannot work.
enum PanelUnavailable: Equatable {
    case offline
    case dndUnreported
    case ringerUnreported
    case volumeUnreported
    case ringerNeedsDndOff
    case hotspotUnreported
    case installBusy

    var sentence: String {
        switch self {
        case .offline: return "Connect your phone to use these."
        case .dndUnreported: return "This phone doesn't report Do Not Disturb."
        case .ringerUnreported: return "This phone doesn't report a ringer."
        case .volumeUnreported: return "Your phone hasn't sent a volume."
        case .ringerNeedsDndOff: return "Turn off Do Not Disturb to change the ringer."
        case .hotspotUnreported: return "This phone can't share its connection."
        case .installBusy: return "An install is already running."
        }
    }
}

/// [CONV-MAC-23] The card's words use the system's text styles — `.body`,
/// `.callout`, `.subheadline`, `.caption`, `.caption2` — so they follow the
/// person's text size, while the fixed 300 pt card keeps its width: a longer
/// line truncates (`lineLimit(1)`) or scales down (`minimumScaleFactor`), and
/// the header, rows and controls have minimum heights rather than fixed ones,
/// so the card grows with its text instead of clipping it. Only the decorative
/// symbols keep a drawn point size, which is the one place a font size is
/// fixed.
struct PhonePanelView: View {
    let state: PhoneControlsState
    let actions: PhoneControlsActions
    /// The menu bar panel's gear: an icon-only button that opens the icon's
    /// menu. The Deck's popover passes none — the Deck has its own gear and the
    /// app menu has the same commands.
    let onGear: (() -> Void)?
    /// The menu bar panel reports its card height so the window can follow a
    /// row that arrives or leaves (PANEL-4). The Deck popover and the tests
    /// pass none: their host sizes itself.
    let onSizeChange: ((CGFloat) -> Void)?
    /// The menu bar panel tints its glass with the state's colour.
    let onLookChange: ((CoLook) -> Void)?

    static let width: CGFloat = PhonePanelMetrics.width

    /// The long sentence for the handoff module's help tag and VoiceOver label:
    /// what it does, not "continue" (CONV-PD-09).
    static let handoffHelp = FrontAppRow.genericHelp

    private let inset: CGFloat = PhonePanelMetrics.inset
    private var look: CoLook { state.look }
    @State private var volume: PhoneVolumeControl
    @State private var settleTimeout: Task<Void, Never>?
    @State private var dismissed: Set<String> = []
    /// The control that has the keyboard, by its item's id.
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: PhoneControlsState, actions: PhoneControlsActions,
         onGear: (() -> Void)? = nil,
         onSizeChange: ((CGFloat) -> Void)? = nil,
         onLookChange: ((CoLook) -> Void)? = nil) {
        self.state = state
        self.actions = actions
        self.onGear = onGear
        self.onSizeChange = onSizeChange
        self.onLookChange = onLookChange
        _volume = State(initialValue: PhoneVolumeControl(display: state.volumeFraction ?? 0))
    }

    var body: some View {
        // The gear is drawn over the card, after it, so the key view loop
        // reaches it in the header's own order and it never takes the opening
        // focus (focusOrder puts it first; openingFocus steps past it).
        ZStack(alignment: .topTrailing) {
            if let onGear {
                gearButton(onGear)
                    .offset(x: -inset, y: PhonePanelMetrics.gearTop)
                    .zIndex(1)
                    // Drawn order is not AX order: VoiceOver reads the gear first (PANEL-7).
                    .accessibilitySortPriority(1)
            }
            card
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    onSizeChange?(height)
                }
        }
        .foregroundStyle(look.wordsOnGlass)
        .tint(look.inkColor)
        .environment(\.coLook, look)
        .environment(\.colorScheme, look.scheme)
        .environment(\.panelFocus, PanelKeyboard.shared.inUse ? focused : nil)
        .focusEffectDisabled()
        .onChange(of: look, initial: true) { _, look in onLookChange?(look) }
        .onAppear { syncVolume() }
        .onChange(of: state.volumeFraction) { _, _ in syncVolume() }
        .onChange(of: state.live.map(\.id)) { _, ids in
            dismissed.formIntersection(Set(ids))
        }
        .onDisappear { settleTimeout?.cancel() }
    }

    /// The card itself: every section starts a sectionGap below the one above,
    /// on the one inset; nothing floats between sections.
    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.inWindow {
                volumeLine
                modules.padding(.top, PhonePanelMetrics.sectionGap)
                if state.showsPicker { nowPlaying.padding(.top, PhonePanelMetrics.sectionGap) }
            } else {
                everything
            }
        }
        .padding(inset)
        .frame(width: Self.width)
        // PANEL-29: a row that comes or goes (the handoff row after the
        // phone's answer, a Live row) changes the card at once. Nothing in
        // the card slides or fades, so the buttons under it never drift.
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var everything: some View {
        header
        if let notice = state.notice {
            noticeRow(notice).padding(.top, PhonePanelMetrics.sectionGap)
        }
        if state.agentCount > 0 || state.handOversWaiting > 0 {
            agentRow.padding(.top, PhonePanelMetrics.sectionGap)
        }
        volumeLine.padding(.top, PhonePanelMetrics.sectionGap)
        modules.padding(.top, PhonePanelMetrics.sectionGap)
        if state.showsPicker { nowPlaying.padding(.top, PhonePanelMetrics.sectionGap) }
        if !visibleLive.isEmpty || !visibleEnded.isEmpty {
            liveSection.padding(.top, PhonePanelMetrics.sectionGap)
        }
        if let handoff = state.handoff, state.connection.isOnline {
            Group {
                if let page = state.frontPage {
                    pageHandoffModule(page, app: handoff)
                } else {
                    handoffModule(handoff)
                }
            }
            .padding(.top, PhonePanelMetrics.sectionGap)
        }
        windowsRow.padding(.top, PhonePanelMetrics.sectionGap)
    }

    /// The Deck's sticky banner in the panel (PAIR-33/35): text, the one line
    /// that names the fix, and at most Pair again. No close control. The words
    /// use the system's text styles, so they follow the person's text size
    /// (CONV-MAC-23); icons take the same style, so none drifts from its line.
    private func noticeRow(_ notice: Banner) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(look.inkColor)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let lastSeen = notice.lastSeen {
                    Text(LastSeen.line(lastSeen))
                        .font(.caption)
                }
            }
            Spacer(minLength: 6)
            if notice.action == .pairAgain {
                Button(PairAgainCopy.banner, action: actions.pairAgain)
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .panelFocus($focused, "panel.pairAgain", corner: PhonePanelMetrics.windowCorner)
                    .accessibilityLabel(PairAgainCopy.banner)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.inkColor.opacity(0.14), in: .rect(cornerRadius: PhonePanelMetrics.tileCorner))
        .accessibilityElement(children: .contain)
    }

    /// The phone's value is the slider's value while idle; a drag or a settle
    /// in progress ignores it (the machine decides).
    private func syncVolume() {
        let tolerance = state.volumeMax.map { 1.0 / Double($0) / 2 } ?? 0.005
        volume.sync(phone: state.volumeFraction, tolerance: tolerance, at: Date())
        PhoneVolumeDebug.update(volume)
    }

    private func finishVolumeDrag() {
        guard let sent = volume.end(at: Date()) else { return }
        PhoneVolumeDebug.update(volume)
        actions.setVolume(sent)
        settleTimeout?.cancel()
        settleTimeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            _ = volume.expire(at: Date(), phone: volume.phone)
            PhoneVolumeDebug.update(volume)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            headerIdentity
            // Room for the overlaid gear, so the battery keeps its distance
            // from it without a second focusable control in the header.
            if onGear != nil {
                Color.clear.frame(width: PhonePanelMetrics.gearSize,
                                  height: PhonePanelMetrics.gearSize)
            }
        }
        .frame(minHeight: PhonePanelMetrics.headerHeight)
    }

    /// The mark, the state in words, then the phone and its battery. With two or
    /// more phones the name is its own pop-up (PANEL-27); the state is one
    /// VoiceOver element, so the name and the gear stay controls of their own.
    private var headerIdentity: some View {
        HStack(spacing: 12) {
            mark
            VStack(alignment: .leading, spacing: 3) {
                Text(state.headline)
                    .font(.title3.weight(look.headline).width(.expanded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(headerLabel)
                if state.connection != .idle { phoneLine }
                if let hint = state.zeroPhoneHint {
                    Text(hint).font(.caption)
                }
                if !state.connection.isOnline, let lastSeen = state.lastSeen {
                    Text(LastSeen.line(lastSeen))
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// In the menu bar's card the mark is the app's own icon: a click opens its
    /// window. The window's own controls have nothing to open.
    @ViewBuilder
    private var mark: some View {
        let mark = LiveMark(state: look.mark, height: PhonePanelMetrics.markHeight, looks: look == .looking)
            .foregroundStyle(look.inkColor)
        if onGear == nil {
            mark
        } else {
            Button { actions.openWindow() } label: { mark.contentShape(.rect) }
                .buttonStyle(MarkPressStyle())
                .focusable(false)
                .help("Open Contigua")
                .accessibilityLabel("Open Contigua")
        }
    }

    private var phoneLine: some View {
        HStack(spacing: 8) {
            nameLine
            if let battery = state.shownBattery {
                HStack(spacing: 3) {
                    Image(systemName: BatterySymbol.name(level: battery, charging: state.charging))
                    Text("\(battery) %").monospacedDigit()
                }
                .fixedSize()
                .accessibilityHidden(true)
            }
            if state.connection.isOnline, state.locked {
                Image(systemName: "lock.fill").accessibilityHidden(true)
            }
        }
        .font(.caption.weight(.semibold))
    }

    /// One phone: the name, plain. Two or more: a short checkmark pop-up that
    /// switches the phone in use through the app's one route (SET-DEV-03), the
    /// macOS way to pick the device the card speaks for.
    @ViewBuilder
    private var nameLine: some View {
        if state.showsPhonePicker {
            Menu {
                ForEach(state.phones) { phone in
                    Button {
                        actions.usePhone(phone.id)
                    } label: {
                        if phone.active {
                            Label(phone.name, systemImage: "checkmark")
                        } else {
                            Text(phone.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(state.phoneName)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .panelFocus($focused, PhonePanelItem.phonePicker.id, corner: PhonePanelMetrics.rowCorner)
            .accessibilityLabel("\(state.phoneName), phone in use")
            .accessibilityIdentifier(PhonePanelItem.phonePicker.id)
            .help("Choose the phone the panel acts on.")
        } else {
            Text(state.phoneName)
                .lineLimit(1)
                .accessibilityLabel(state.phoneName)
        }
    }

    private var headerLabel: String {
        var parts = [state.headline]
        if state.connection.isOnline, state.locked { parts.append("locked") }
        if let battery = state.shownBattery { parts.append("\(battery)% battery") }
        if !state.connection.isOnline, let lastSeen = state.lastSeen {
            parts.append(LastSeen.line(lastSeen))
        }
        return parts.joined(separator: ", ")
    }

    /// The gear, at the panel's top-right: an icon-only button whose help tag
    /// names what is behind it (Settings, About, Quit). The top and trailing
    /// padding put its centre on the header row, on the panel's one inset.
    private func gearButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 13))
                .frame(width: PhonePanelMetrics.gearSize, height: PhonePanelMetrics.gearSize)
                .contentShape(.rect(cornerRadius: PhonePanelMetrics.rowCorner))
        }
        .buttonStyle(PanelControlStyle(kind: .row, corner: PhonePanelMetrics.rowCorner,
                                       hoverID: PhonePanelItem.gear.id))
        .focused($focused, equals: PhonePanelItem.gear.id)
        .accessibilityLabel(PhonePanelItem.gear.label)
        .accessibilityIdentifier(PhonePanelItem.gear.id)
        .help("Settings, About and Quit")
    }

    private var agentRow: some View {
        HStack(spacing: 8) {
            // MCP-126: while a hand-over waits, the row says so (the agent
            // may have gone: then there is nothing to disconnect).
            let waiting = state.handOversWaiting > 0
            Image(systemName: waiting ? HandOverCopy.waitingSymbol : "sparkles").font(.callout)
            Text(waiting ? "An AI agent is waiting for you" : "AI agent connected").font(.callout)
            Spacer(minLength: 6)
            if state.agentCount > 0 {
                Button("Disconnect") { actions.disconnectAgent() }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .panelFocus($focused, PhonePanelItem.disconnectAgent.id, corner: PhonePanelMetrics.windowCorner)
                    .accessibilityLabel("Disconnect the AI agent")
                    .accessibilityIdentifier(PhonePanelItem.disconnectAgent.id)
            }
        }
        .frame(minHeight: 24)
    }

    // MARK: - The four controls

    private var modules: some View {
        HStack(spacing: PhonePanelMetrics.tileGap) {
            dndModule
            ringerModule
            ringModule
            hotspotModule
        }
        // One height for the four, whatever their words need.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var dndModule: some View {
        Button("Do Not Disturb") { actions.setDnd(!state.dndOn) }
            .modifier(PanelModule(item: .dnd, state: state, shape: .flower,
                                  symbol: state.dndOn ? "moon.fill" : "moon", focus: $focused))
    }

    /// The Ringer module opens a menu; its own click never cycles the mode. Its
    /// word and symbol are the current mode's, which is checked in the menu.
    private var ringerModule: some View {
        Menu(state.ringer?.displayName ?? "Ringer") {
            ForEach(state.ringerMenu) { row in
                Button {
                    actions.setRinger(row.mode)
                } label: {
                    if row.checked {
                        Label(row.name, systemImage: "checkmark")
                    } else {
                        Text(row.name)
                    }
                }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .modifier(PanelModule(item: .ringer, state: state, shape: .cookie, symbol: ringerSymbol, focus: $focused))
    }

    private var ringModule: some View {
        Button(state.ringing ? "Stop" : "Ring Phone") {
            state.ringing ? actions.stopRing() : actions.ring()
        }
        .modifier(PanelModule(item: .ring, state: state, shape: .burst, name: state.ringTitle,
                              symbol: state.ringing ? "bell.slash" : "bell.and.waves.left.and.right",
                              focus: $focused))
    }

    /// Personal Hotspot (PANEL-32) opens a menu, as the Ringer does: what to
    /// share, and Turn Off. Its word is the step while the trip runs.
    private var hotspotModule: some View {
        Menu(state.hotspotProgress ?? "Hotspot") {
            HotspotMenuItems(rows: state.hotspotMenu, pick: actions.pickHotspot)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .modifier(PanelModule(item: .hotspot, state: state, shape: .clover, symbol: "personalhotspot",
                              focus: $focused))
    }

    private var ringerSymbol: String {
        switch state.ringer {
        case .vibrate: return "iphone.radiowaves.left.and.right"
        case .silent: return "bell.slash.fill"
        case .normal, nil: return "bell.fill"
        }
    }

    // MARK: - Sound, Now Playing, Live, handoff, windows

    /// The phone's volume on one line. The symbol is this Mac while the sound
    /// plays here. With no volume to set a plain track stands in, its reason the help
    /// tag and the VoiceOver hint (PANEL-13/PANEL-19).
    private var volumeLine: some View {
        let item = PhonePanelItem.volume
        let enabled = item.isEnabled(in: state)
        return HStack(spacing: 10) {
            Image(systemName: state.soundRoute == nil ? "speaker.wave.2.fill" : "laptopcomputer")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 22)
                .accessibilityHidden(true)
            if enabled {
                Slider(value: Binding(
                    get: {
                        PhoneVolumeDebug.update(volume)
                        return volume.display
                    },
                    set: { fraction in
                        let now = Date()
                        if !volume.isDragging { volume.begin(at: now) }
                        if volume.drag(to: fraction, at: now) { actions.setVolume(fraction) }
                        PhoneVolumeDebug.update(volume)
                    },
                ), in: 0...1, onEditingChanged: { editing in
                    if editing {
                        volume.begin(at: Date())
                        PhoneVolumeDebug.update(volume)
                    } else {
                        finishVolumeDrag()
                    }
                })
                .controlSize(.small)
                .panelFocus($focused, item.id, corner: PhonePanelMetrics.rowCorner)
                .accessibilityLabel(item.label)
                .accessibilityValue(volumeText)
                .accessibilityHint(state.soundRoute ?? "")
                .accessibilityIdentifier(item.id)
            } else {
                // No slider at all: a disabled one would still be in the key order.
                Capsule()
                    .fill(.primary.opacity(0.4))
                    .frame(height: 4)
                    .accessibilityElement()
                    .accessibilityLabel(item.label)
                    .accessibilityHint(item.reason(in: state) ?? "")
                    .accessibilityIdentifier("panel.volumeReason")
            }
            Text(volumeText)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 34, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .opacity(enabled ? 1 : PanelFill.disabledOpacity)
        .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.volumeMinHeight)
        .contentShape(.rect)
        .help(item.reason(in: state) ?? state.soundRoute ?? item.label)
    }

    private var volumeText: String {
        guard state.volumeFraction != nil else { return "—" }
        return "\(Int((volume.display * 100).rounded())) %"
    }

    /// The Now Playing module: the chosen app, the session picker behind the chevron (PANEL-14). Only with two or more
    /// sessions, unchanged in behaviour.
    private var nowPlaying: some View {
        Menu {
            ForEach(state.sessions) { row in
                Button {
                    actions.chooseSession(row.key)
                } label: {
                    Text(row.playing ? "\(row.app) — playing" : row.app)
                }
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "music.note")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(look.groundColor)
                    .frame(width: 28, height: 28)
                    .background(look.inkColor, in: LookShape(shape: .clover))
                Text(state.pickerApp)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .padding(PhonePanelMetrics.tilePadding)
            .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.nowPlayingMinHeight,
                   alignment: .leading)
            .contentShape(.rect(cornerRadius: PhonePanelMetrics.tileCorner))
        }
        .menuStyle(.button)
        .buttonStyle(PanelControlStyle(kind: .filled, corner: PhonePanelMetrics.tileCorner,
                                       hoverID: PhonePanelItem.sessions.id))
        .menuIndicator(.hidden)
        .focused($focused, equals: PhonePanelItem.sessions.id)
        .accessibilityLabel(state.pickerTitle)
        .accessibilityIdentifier(PhonePanelItem.sessions.id)
        .help(state.pickerTitle)
    }

    private var visibleLive: [NotifyLiveItem] {
        PhonePanelLiveRows.visible(state.live, dismissed: dismissed)
    }

    private var visibleEnded: [NotifyLiveItem] {
        PhonePanelLiveRows.ended(state.liveEnded, live: state.live, dismissed: dismissed)
    }

    private var liveSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(visibleLive) { item in
                liveRow(item)
            }
            ForEach(visibleEnded) { item in
                endedRow(item)
            }
        }
    }

    /// An ended row: passive, muted, its end time in words; it leaves on its
    /// own a minute after the activity ended (LIVE-13).
    private func endedRow(_ item: NotifyLiveItem) -> some View {
        let title = NotifyLiveText.endedTitle(item)
        return HStack(spacing: 8) {
            Image(systemName: "bell.slash")
                .font(.callout)
                .frame(width: PhonePanelMetrics.iconColumn)
            Text(title)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .opacity(0.7)
        .frame(minHeight: PhonePanelMetrics.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    /// One Live row: the notification's click action, and its own Dismiss
    /// button. Dismissing hides the row on the Mac only; it sends nothing to
    /// the phone and leaves the other rows (PANEL-15).
    private func liveRow(_ item: NotifyLiveItem) -> some View {
        let title = NotifyLiveText.menuTitle(item, now: state.liveTick)
        return HStack(spacing: 0) {
            Button {
                actions.openLive(item.id)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bell.badge")
                        .font(.callout)
                        .frame(width: PhonePanelMetrics.iconColumn)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.callout)
                            .lineLimit(1)
                        if let progress = item.progress {
                            WavyProgress(value: NotifyLiveText.fraction(progress)).accessibilityHidden(true)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: PhonePanelMetrics.rowHeight)
                .contentShape(.rect)
            }
            .buttonStyle(PanelControlStyle(kind: .row, corner: PhonePanelMetrics.rowCorner,
                                           hoverID: PhonePanelItem.live.id, focusID: "panel.live.\(item.id)"))
            .focused($focused, equals: "panel.live.\(item.id)")
            .accessibilityLabel(title)
            .accessibilityValue(item.progress.map(NotifyLiveText.percent) ?? "")
            .accessibilityIdentifier(PhonePanelItem.live.id)
            Button {
                dismissLive(item.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.08), in: .circle)
            }
            .buttonStyle(PanelControlStyle(kind: .row, corner: 9,
                                           hoverID: PhonePanelItem.liveDismiss.id,
                                           focusID: "panel.liveDismiss.\(item.id)"))
            .focused($focused, equals: "panel.liveDismiss.\(item.id)")
            .accessibilityLabel(PhonePanelItem.liveDismiss.label)
            .accessibilityIdentifier(PhonePanelItem.liveDismiss.id)
            .help("Dismiss")
        }
    }

    private func dismissLive(_ id: String) {
        dismissed.insert(id)
    }

    /// The handoff module: the app's icon, "Open <App> on Mac", the arrow. It
    /// exists only while the phone reports an app in front (PANEL-28); a click
    /// opens the handoff window, the same function as the Phone menu's item.
    private func handoffModule(_ handoff: FrontAppRow) -> some View {
        let item = PhonePanelItem.continueOnMac
        return Button {
            actions.continueOnMac()
        } label: {
            HStack(spacing: 9) {
                if let icon = handoff.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 18, height: 18)
                        .clipShape(.rect(cornerRadius: 4, style: .continuous))
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: 13))
                        .frame(width: 18, height: 18)
                }
                Text(handoff.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 9, weight: .semibold))
            }
            .padding(PhonePanelMetrics.tilePadding)
            .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.handoffMinHeight,
                   alignment: .leading)
            .contentShape(.rect(cornerRadius: PhonePanelMetrics.tileCorner))
        }
        .buttonStyle(PanelControlStyle(kind: .filled, corner: PhonePanelMetrics.tileCorner,
                                       hoverID: item.id))
        .focused($focused, equals: item.id)
        .accessibilityLabel(handoff.help)
        .accessibilityHint(handoff.help)
        .accessibilityIdentifier(item.id)
        .help(handoff.help)
    }

    /// PANEL-31: the handoff row with the browser's page. Its first action
    /// opens the page in the Mac's default browser ("Open <host> on Mac", the
    /// page's title under it, never its path); a hairline, then the app's own
    /// 48 pt button opens the app in its Mac window, as PANEL-28's row does.
    /// One fill, two controls, Tab walks them left to right.
    private func pageHandoffModule(_ page: FrontPage, app handoff: FrontAppRow) -> some View {
        HStack(spacing: 0) {
            Button {
                actions.openFrontPage()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "globe")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 18, height: 18)
                        .foregroundStyle(look.inkColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(page.actionTitle)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let title = page.title {
                            Text(title)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, PhonePanelMetrics.tilePadding)
                .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.pageHandoffMinHeight,
                       maxHeight: .infinity, alignment: .leading)
                .contentShape(.rect(cornerRadius: PhonePanelMetrics.tileCorner))
            }
            .buttonStyle(PanelControlStyle(kind: .row, corner: PhonePanelMetrics.tileCorner,
                                           hoverID: PhonePanelItem.openPage.id))
            .focused($focused, equals: PhonePanelItem.openPage.id)
            .accessibilityLabel(page.actionTitle)
            .accessibilityHint(page.title ?? "")
            .accessibilityIdentifier(PhonePanelItem.openPage.id)
            .help("Opens \(page.host) in this Mac's browser")

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1)
                .padding(.vertical, 10)
                .accessibilityHidden(true)

            Button {
                actions.continueOnMac()
            } label: {
                pageAppIcon(handoff)
                    .frame(width: PhonePanelMetrics.pageAppButtonWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect(cornerRadius: PhonePanelMetrics.tileCorner))
            }
            .buttonStyle(PanelControlStyle(kind: .row, corner: PhonePanelMetrics.tileCorner,
                                           hoverID: PhonePanelItem.continueOnMac.id))
            .focused($focused, equals: PhonePanelItem.continueOnMac.id)
            .accessibilityLabel(handoff.title)
            .accessibilityHint(handoff.help)
            .accessibilityIdentifier(PhonePanelItem.continueOnMac.id)
            .help("\(handoff.title) (⇧⌘C)")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.pageHandoffMinHeight)
        .background(Color.primary.opacity(PanelFill.filledRest),
                    in: RoundedRectangle(cornerRadius: PhonePanelMetrics.tileCorner))
        .accessibilityElement(children: .contain)
    }

    /// The browser's icon with a small arrow badge: the app's own button on
    /// the page row (PANEL-31).
    private func pageAppIcon(_ handoff: FrontAppRow) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let icon = handoff.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .clipShape(.rect(cornerRadius: 5, style: .continuous))
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: 16))
                }
            }
            .frame(width: 22, height: 22)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 6, weight: .bold))
                .foregroundStyle(look.groundColor)
                .frame(width: 11, height: 11)
                .background(look.inkColor, in: .circle)
                .offset(x: 3, y: 3)
        }
        .accessibilityHidden(true)
    }

    /// The window buttons, Mirror, Apps and the browser's Pages, as ink pills, each with its
    /// shortcut in the tooltip and the full name to VoiceOver (PANEL-16).
    private var windowsRow: some View {
        HStack(spacing: PhonePanelMetrics.windowGap) {
            windowButton(.phoneScreen, title: "Mirror", symbol: "iphone.gen3",
                         voiceOver: "Phone Mirror", help: "Phone Mirror (⌘P)",
                         action: actions.openPhoneScreen)
            windowButton(.findApps, title: "Apps", symbol: "square.grid.2x2",
                         voiceOver: "Find Apps", help: "Find Apps (⌘K)",
                         action: actions.findApps)
            if state.showsPages {
                windowButton(.pages, title: "Pages", symbol: "globe",
                             voiceOver: PhonePanelItem.pages.label, help: PhonePanelItem.pages.label,
                             action: actions.openPages)
            }
        }
    }

    private func windowButton(_ item: PhonePanelItem, title: String, symbol: String,
                              voiceOver: String, help: String,
                              action: @escaping () -> Void) -> some View {
        let enabled = item.isEnabled(in: state)
        return Button(action: action) {
            Label {
                Text(title)
                    .font(.callout.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } icon: {
                Image(systemName: symbol)
                    .font(.system(size: 13))
            }
            .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.windowMinHeight)
            .contentShape(.rect(cornerRadius: PhonePanelMetrics.windowCorner))
        }
        .buttonStyle(PanelControlStyle(kind: .pill, enabled: enabled, corner: PhonePanelMetrics.windowCorner,
                                       hoverID: item.id))
        .disabled(!enabled)
        .focused($focused, equals: item.id)
        .accessibilityLabel(voiceOver)
        .accessibilityHint(item.reason(in: state) ?? "")
        .accessibilityIdentifier(item.id)
        .help(windowHelp(help, for: item))
    }

    private func windowHelp(_ base: String, for item: PhonePanelItem) -> String {
        guard let reason = item.reason(in: state) else { return base }
        return "\(base) — \(reason)"
    }
}

/// PANEL-15: a Live row's local dismissal. The filter is the card's own: the
/// phone learns nothing, and the row leaves only this open card.
enum PhonePanelLiveRows {
    static func visible(_ rows: [NotifyLiveItem], dismissed: Set<String>) -> [NotifyLiveItem] {
        rows.filter { !dismissed.contains($0.id) }
    }

    /// The ended rows still held, minus one the person dismissed while it was
    /// live and one that is live again.
    static func ended(_ rows: [NotifyLiveItem], live: [NotifyLiveItem],
                      dismissed: Set<String>) -> [NotifyLiveItem] {
        let liveIds = Set(live.map(\.id))
        return rows.filter { !dismissed.contains($0.id) && !liveIds.contains($0.id) }
    }
}

/// The fill levels of a card's row or button, as opacities of black or white. A
/// button rests on a fill, lifts on hover and deepens pressed; a row rests clear.
enum PanelFill {
    static let filledRest = 0.12
    static let filledHover = 0.25
    static let filledPressed = 0.34
    static let rowHover = 0.14
    static let rowPressed = 0.22
    /// A control that cannot act.
    static let disabledOpacity = 0.4
}

/// A clickable row or button (CONV-MAC-25): it lights on hover and deepens while
/// pressed, and a pill squares its corners. A disabled one is dimmed and never
/// lights up. Reduce Motion drops the press scale and the fade (CONV-MAC-22).
struct PanelControlStyle: ButtonStyle {
    enum Kind: Equatable {
        case filled
        case row
        /// The card's own way out, in solid ink.
        case pill
    }

    var kind: Kind = .filled
    var enabled = true
    var corner: CGFloat = PhonePanelMetrics.tileCorner
    /// The item this control is, for the e2e's forced hover (PanelHoverDebug).
    var hoverID: String?
    /// The control's own name for the keyboard, where rows share a `hoverID`.
    var focusID: String?

    func makeBody(configuration: Configuration) -> some View {
        PanelControlSurface(style: self, isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

/// The surface behind a PanelControlStyle. It owns the hover state, so each
/// control lights up on its own pointer, not the panel's.
private struct PanelControlSurface<Content: View>: View {
    let style: PanelControlStyle
    let isPressed: Bool
    @ViewBuilder var content: Content
    @State private var hovering = false
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The pointer's hover, or the e2e's forced hover on this control.
    private var isHovered: Bool {
        style.enabled && (hovering || (style.hoverID != nil && PanelHoverDebug.shared.itemID == style.hoverID))
    }

    private var pressed: Bool { style.enabled && isPressed }

    private var fill: Color {
        switch style.kind {
        case .pill: look.inkColor
        case .filled:
            .primary.opacity(pressed ? PanelFill.filledPressed : isHovered ? PanelFill.filledHover : PanelFill.filledRest)
        case .row: .primary.opacity(pressed ? PanelFill.rowPressed : isHovered ? PanelFill.rowHover : 0)
        }
    }

    private var corner: CGFloat {
        style.kind == .pill && (isHovered || pressed) ? PhonePanelMetrics.windowHoverCorner : style.corner
    }

    var body: some View {
        content
            .foregroundStyle(style.kind == .pill ? look.groundColor : look.wordsOnGlass)
            .background(fill, in: RoundedRectangle(cornerRadius: corner))
            .modifier(PanelFocusRing(id: style.focusID ?? style.hoverID, outline: RoundedRectangle(
                cornerRadius: corner + PhonePanelMetrics.focusGap)))
            .opacity(style.enabled ? 1 : PanelFill.disabledOpacity)
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isPressed)
            .onHover { hovering = $0 }
    }
}

/// One of the four controls: its look, its state for VoiceOver and why it cannot
/// act, all from the item.
private struct PanelModule: ViewModifier {
    let item: PhonePanelItem
    let state: PhoneControlsState
    let shape: CoShape
    /// The name in full, where it is not the item's own.
    var name: String?
    let symbol: String
    var focus: FocusState<String?>.Binding

    func body(content: Content) -> some View {
        let enabled = item.isEnabled(in: state)
        content
            .focused(focus, equals: item.id)
            .buttonStyle(PanelShapeStyle(symbol: symbol, shape: shape, isOn: item.isOn(in: state),
                                         enabled: enabled, hoverID: item.id))
            .disabled(!enabled)
            .accessibilityLabel(name ?? item.label)
            .accessibilityValue(item.value(in: state))
            .accessibilityHint(item.reason(in: state) ?? "")
            .accessibilityIdentifier(item.id)
            .help(item.help(in: state))
    }
}

extension EnvironmentValues {
    /// The control that shows the focus ring, while the keyboard is in use.
    @Entry fileprivate var panelFocus: String?
}

/// Where the keyboard is, in the control's own outline. The system's ring is a
/// blue square around the whole control, on a blue card.
private struct PanelFocusRing<Outline: Shape>: ViewModifier {
    let id: String?
    let outline: Outline
    @Environment(\.panelFocus) private var focus
    @Environment(\.coLook) private var look

    func body(content: Content) -> some View {
        content.overlay {
            if let id, id == focus {
                outline.stroke(look.wordsOnGlass, lineWidth: 2)
                    .padding(-PhonePanelMetrics.focusGap)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// A control without one of the card's own button styles.
    fileprivate func panelFocus(_ focus: FocusState<String?>.Binding, _ id: String, corner: CGFloat) -> some View {
        focused(focus, equals: id)
            .modifier(PanelFocusRing(id: id, outline: RoundedRectangle(cornerRadius: corner)))
    }
}

/// A symbol on a shape over its word: a plain circle at rest, its own shape in
/// solid ink when on, and part of the way between under the pointer.
private struct PanelShapeStyle: ButtonStyle {
    let symbol: String
    let shape: CoShape
    let isOn: Bool
    let enabled: Bool
    let hoverID: String

    func makeBody(configuration: Configuration) -> some View {
        PanelShapeSurface(style: self, isPressed: configuration.isPressed && enabled) { configuration.label }
    }
}

private struct PanelShapeSurface<Word: View>: View {
    let style: PanelShapeStyle
    let isPressed: Bool
    @ViewBuilder var word: Word
    @State private var hovering = false
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var isHovered: Bool {
        style.enabled && (hovering || PanelHoverDebug.shared.itemID == style.hoverID)
    }

    private var swell: CGFloat {
        PanelShape.swell(isOn: style.isOn, hovered: isHovered, pressed: isPressed)
    }

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: style.symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(style.isOn ? look.groundColor : look.wordsOnGlass)
                .frame(width: PhonePanelMetrics.shapeSide, height: PhonePanelMetrics.shapeSide)
                .background(look.inkColor.opacity(style.isOn ? 1 : isHovered ? 0.36 : 0.22),
                            in: PanelShape(shape: style.shape, swell: swell))
                .modifier(PanelFocusRing(id: style.hoverID, outline: PanelShape(shape: style.shape, swell: swell)))
            word
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(look.wordsOnGlass)
        }
        .frame(maxWidth: .infinity, minHeight: PhonePanelMetrics.tileMinHeight, maxHeight: .infinity, alignment: .top)
        .contentShape(.rect)
        .opacity(style.enabled ? 1 : PanelFill.disabledOpacity)
        .animation(Motion.animation(.spring(duration: 0.35, bounce: 0.15), system: systemReduceMotion), value: swell)
        .onHover { hovering = $0 }
    }
}

/// A look's shape on its way from the circle: 0 is the circle, 1 the shape.
struct PanelShape: Shape {
    let shape: CoShape
    var swell: CGFloat

    var animatableData: CGFloat {
        get { swell }
        set { swell = newValue }
    }

    static func swell(isOn: Bool, hovered: Bool, pressed: Bool) -> CGFloat {
        if pressed { return isOn ? 0.35 : 0.65 }
        return isOn ? 1 : hovered ? 0.3 : 0
    }

    func path(in rect: CGRect) -> Path {
        Path(shape.path(centre: CGPoint(x: rect.midX, y: rect.midY),
                        radius: min(rect.width, rect.height) / 2, swell: swell))
    }
}

/// The hotspot's rows, in the card's menu and the Phone menu alike.
struct HotspotMenuItems: View {
    let rows: [HotspotMenuRow]
    let pick: (HotspotPick) -> Void

    var body: some View {
        ForEach(rows) { row in
            if row.pick == .off { Divider() }
            if row.pick == .settings {
                Button(row.title) { pick(row.pick) }
            } else {
                Toggle(row.title, isOn: Binding(get: { row.checked }, set: { _ in pick(row.pick) }))
                    .disabled(!row.enabled)
                    .help(row.reason ?? "")
            }
        }
    }
}

/// The mark gives under a press and grows a little under the pointer.
private struct MarkPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration) }

    private struct Pressed: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @State private var hovering = false

        var body: some View {
            let still = Motion.reduce(system: systemReduceMotion)
            configuration.label
                .scaleEffect(still ? 1 : configuration.isPressed ? 0.92 : hovering ? 1.06 : 1)
                .opacity(still && configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
                .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: configuration.isPressed)
                .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: hovering)
        }
    }
}
