// The Deck: the one home window. Welcome, Nearby and the phone's app grid are
// states of it, chosen by what this Mac remembers (docs/design/mac-redesign.md §2–3).

import AppKit
import ContiguaCore
import ContiguaWindowHost
import QuickLook
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension DeckSheet: Identifiable {
    var id: String {
        switch self {
        case .code: return "code"
        case .addPhone: return "addPhone"
        }
    }
}

struct DeckRoot: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// Where the app under the drag stands on the last line.
    private var dropAim: CGFloat? {
        guard controller.deckPlace == .catchUp, let pkg = controller.deckDropPkg ?? controller.deckDropTaker else { return nil }
        return controller.deckFoot.firstIndex { $0.pkg == pkg }.map(DeckFootLine.centre)
    }

    var body: some View {
        @Bindable var controller = controller
        ZStack {
            switch controller.deckMode {
            case .welcome: WelcomeView()
            case .nearby: NearbyView()
            case .phone: PhoneDeckView()
            }
        }
        // [CONV-MAC-22] The mode cross-fade is the Deck's one page animation;
        // Reduce Motion swaps the page without the fade.
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.deckMode)
        .frame(minWidth: DeckPlacement.minimum.width, maxWidth: DeckPlacement.maximum.width,
               minHeight: DeckPlacement.minimum.height - DeckPlacement.barHeight,
               maxHeight: DeckPlacement.maximum.height - DeckPlacement.barHeight)
        // The frame the profile remembers (DECK-19): placed once per open from
        // the pure rules in DeckPlacement, saved on every move and resize.
        .background { DeckWindowFrame() }
        // Previews stage the Settings screenshot; nothing else opens
        // the Settings window from here.
        .onChange(of: controller.settingsRequest) { _, _ in openSettings() }
        .onChange(of: controller.deckMode) { _, _ in
            // The toolbar is rebuilt with the mode (the title names the phone),
            // and the search field is SwiftUI's: the Find key goes back on it.
            if let window = DeckWindow.window { DeckSearch.applyFindHelp(in: window) }
        }
        // A link dropped on the Deck opens on the phone (a .webloc file carries one too);
        // an app file (.apk, .apks, .xapk) installs on it; other files transfer
        // (docs/design/dragdrop.md). SHARE-18's image data, promises and links
        // come through the same AppKit destination a stream window uses. While a
        // read-able drag hovers, the Deck lights its own target (SHARE-11).
        .background {
            DeckDropCatcher(onDrop: { drag in controller.dropDeck(drag) },
                            onHoverChanged: { hovering in controller.setDeckDragHover(hovering) })
        }
        .overlay {
            DeckDropTarget(isTargeted: controller.deckDragging,
                           phoneName: controller.activePhone.map { controller.displayName(for: $0) } ?? "",
                           app: controller.deckDropName,
                           photo: controller.deckPhotoDragging,
                           appsInFront: controller.deckPlace == .apps,
                           aim: dropAim,
                           look: controller.link.look, drop: controller.deckDrop,
                           cancel: { controller.cancelDrop() })
        }
        // SwiftUI builds the bar after the window and again as pages change.
        .onReceive(NotificationCenter.default.publisher(for: NSToolbar.willAddItemNotification)) { note in
            guard let bar = note.object as? NSToolbar, bar === DeckWindow.window?.toolbar,
                  let item = note.userInfo?["item"] as? NSSearchToolbarItem
            else { return }
            DeckSearch.holdWidth(of: item)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === DeckWindow.window else { return }
            DeckSearch.applyFindHelp(in: window)
        }
        .task {
            // The menu bar panel is AppKit's and outside this scene; keep the
            // action that brings the Deck back after the window was closed.
            DeckWindow.openAction = { openWindow(id: DeckWindow.id) }
            // ⌘F is not a menu item, so the search field's help has to name it
            // (DECK-9/CONV-MAC-06). SwiftUI builds the toolbar field with the
            // window and again on a mode change: put the help on it now and
            // once more after the first layout pass.
            if let window = DeckWindow.window { DeckSearch.applyFindHelp(in: window) }
            // A launch hook's sheet waits for the window: presented while the
            // window is still being created, SwiftUI sometimes drops it.
            try? await Task.sleep(for: .seconds(0.3))
            if let window = DeckWindow.window { DeckSearch.applyFindHelp(in: window) }
            controller.presentPendingSheet()
        }
        .sheet(item: $controller.sheet, onDismiss: { controller.sheetDismissed() }) { sheet in
            switch sheet {
            case .code: CodeSheet()
            case .addPhone: NearbyView(isSheet: true).frame(width: 480, height: 460)
            }
        }
    }
}

// MARK: - Drop target

/// A drop on the window, from the drag to the outcome (SHARE-11, FILES-14):
/// WHILE a drag hovers the page has an edge in the ink around it, and one
/// glass pill says where the drop goes; that same pill then follows the
/// transfer, with the one button that stops it, and says how it ended.
struct DeckDropTarget: View {
    let isTargeted: Bool
    let phoneName: String
    /// The app or the person under the drag, by name (SHARE-27, SHARE-33).
    var app: String?
    /// A photo of this page: only the apps take it, and they say so themselves (PHOTOS-13).
    var photo = false
    /// The list is up: every line of it takes the drop.
    var appsInFront = false
    /// The middle of the app under the drag, from the window's left edge.
    var aim: CGFloat?
    let look: CoLook
    let drop: ConnectionController.DeckDrop?
    let cancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var width: CGFloat = 0
    @State private var pillWidth: CGFloat = 0

    /// How far the pill goes from the middle to stand over the app it names,
    /// whole in the window.
    static func shift(to aim: CGFloat?, width: CGFloat, pill: CGFloat) -> CGFloat {
        guard let aim, width > pill + 24 else { return 0 }
        return min(max(aim, pill / 2 + 12), width - pill / 2 - 12) - width / 2
    }

    /// The last line and the space over it: its own area.
    private static let footHeight: CGFloat = 86

    /// A running transfer keeps the pill; the hint names the phone, and with no
    /// name there is nothing to promise.
    static func line(isTargeted: Bool, phoneName: String, app: String? = nil, drop: ConnectionController.DeckDrop?) -> String? {
        if let drop { return drop.line }
        if isTargeted, let app { return "Drop to share with \(app)" }
        return isTargeted && !phoneName.isEmpty ? "Drop to send to \(phoneName)" : nil
    }

    var body: some View {
        let line = Self.line(isTargeted: isTargeted && !photo, phoneName: phoneName, app: app, drop: drop)
        ZStack(alignment: .bottom) {
            if isTargeted, !photo {
                DropArea(look: look, taking: app == nil)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, appsInFront ? 12 : Self.footHeight)
                    .transition(Motion.reduce(system: systemReduceMotion) ? .opacity : .opacity.combined(with: .scale(scale: 1.03)))
            }
            if let line {
                HStack(spacing: 14) {
                    VStack(spacing: 6) {
                        Text(line)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                        if let fraction = drop?.fraction {
                            WavyProgress(value: fraction).accessibilityHidden(true).transition(.opacity)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
                    if drop?.running == true {
                        Button("Cancel", action: cancel)
                            .buttonStyle(LookButtonStyle(look: look, small: true))
                            .help("Stop sending this file.")
                            .transition(.opacity)
                    }
                }
                .foregroundStyle(look.wordsOnGlass)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.leading, 20)
                .padding(.trailing, drop?.running == true ? 10 : 20)
                .frame(minHeight: 44)
                .glassEffect(.regular.interactive(drop?.running == true), in: .capsule)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
                .offset(x: Self.shift(to: aim, width: width, pill: pillWidth))
                // Above the last line: the apps stay in reach.
                .padding(.bottom, 88)
                .transition(Motion.reduce(system: systemReduceMotion)
                            ? .opacity : .opacity.combined(with: .offset(y: 14)))
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: isTargeted)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: aim)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: line == nil)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: drop?.running)
        .animation(Motion.animation(.smooth(duration: 0.25), system: systemReduceMotion), value: drop?.fraction)
        // Only the transfer's Cancel takes a click; the drag goes through.
        .allowsHitTesting(drop?.running == true && !isTargeted)
    }
}

/// Where a drop lands: a dotted edge around the area, filled a little and drawn
/// whole while the drag is over it.
struct DropArea: View {
    let look: CoLook
    let taking: Bool
    var corner: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape.fill(look.inkColor.opacity(taking ? 0.14 : 0))
            .overlay {
                shape.strokeBorder(look.inkColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.5, 7]))
                    .opacity(taking ? 1 : 0.6)
            }
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: taking)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Welcome


/// [CONV-MAC-22] A banner-like row's entrance: the move is decoration, so
/// Reduce Motion keeps the opacity alone and the row appears where it lands.
private func deckRowTransition(reduceMotion: Bool) -> AnyTransition {
    reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
}

/// The first run: the phone's app first, then the phone itself (DECK-17).
struct WelcomeView: View {
    @Environment(ConnectionController.self) private var controller

    private let look = CoLook.paused

    var body: some View {
        LookStage(look: look) {
            if let page = PhoneDownload.page, let code = PhoneDownload.code {
                SwiftUI.Link(destination: page) {
                    Image(nsImage: code)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 148, height: 148)
                        .padding(14)
                        .background(.white, in: .rect(cornerRadius: 28))
                }
                .accessibilityLabel("Download Contigua for your phone")
                .help(page.absoluteString)
            }
            LookHeadline("Scan with your phone", look)
            Button("Find my phone") { controller.markWelcomeSeen() }
                .buttonStyle(LookButtonStyle(look: look))
                .keyboardShortcut(.defaultAction)
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

// MARK: - Nearby

/// Every phone in range, or the mark looking for one (DECK-17).
struct NearbyView: View {
    @Environment(ConnectionController.self) private var controller
    @State private var showSearching = false
    var isSheet = false

    var body: some View {
        let phones = controller.nearby
        let denied = phones.isEmpty && controller.browseDenied
        let look: CoLook = denied ? .needsYou : .looking
        LookStage(look: look) {
            LiveMark(state: .apart, height: phones.isEmpty ? 96 : 56, looks: !denied)
            if !phones.isEmpty || denied || showSearching {
                LookHeadline(NearbyWords.title(phones: phones.map(\.pairable), denied: denied), look)
                if let target = controller.addPhoneTarget {
                    // PAIR-33: Pair Again for a phone that is not in range opens this
                    // sheet already pointed at it; its row is marked when it appears.
                    Text("Pairing again with \(controller.displayName(for: target)).").font(.body.weight(.medium))
                }
            }
            if denied {
                Button("Open Settings") { Banner.openLocalNetworkSettings() }.buttonStyle(LookButtonStyle(look: look))
                if let advice = Banner.localNetworkSigningAdvice(for: controller.signingCapabilities.signing) {
                    Text(advice)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(SigningFeatureCapabilities.localNetworkTooltip)
                    SigningGuideLink(font: .callout)
                }
            } else if phones.isEmpty, controller.searchedLong {
                Text(NearbyWords.searchedLong).font(.body.weight(.medium))
            }
            if !phones.isEmpty {
                // #384: discovery and the code are the one way to pair; nothing
                // here offers another.
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(phones) { phone in NearbyRow(phone: phone, look: look) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: phones.count < 4)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isSheet {
                Button("Done") { controller.sheet = nil }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .keyboardShortcut(.cancelAction)
                    .padding(16)
            }
        }
        .toolbar(removing: isSheet ? nil : .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task {
            // No flash for a phone that is found at once.
            try? await Task.sleep(for: .seconds(0.4))
            showSearching = true
        }
    }
}

extension NearbyPhone {
    var pairable: Bool { !remembered || needsPairing }
}

struct NearbyRow: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let phone: NearbyPhone
    let look: CoLook

    private var targeted: Bool { controller.addPhoneTarget?.id == phone.id }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(look.groundColor)
                .frame(width: 44, height: 44)
                .background(look.inkColor, in: LookShape(shape: .cookie))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.displayName(for: phone.ref)).font(.title3.weight(.bold))
                if phone.needsPairing {
                    Text(PairAgainCopy.banner).font(.subheadline)
                } else if !phone.ref.model.isEmpty {
                    Text(phone.ref.model).font(.subheadline)
                }
            }
            Spacer()
            if phone.pairable {
                Button(PairAgainCopy.sheetButton(needsPairing: phone.needsPairing)) { controller.pair(phone) }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
            } else {
                Text("Paired").font(.subheadline.weight(.semibold))
            }
        }
        .padding(12)
        .background(look.inkColor.opacity(0.1), in: .rect(cornerRadius: 24))
        .overlay {
            if targeted { RoundedRectangle(cornerRadius: 24).strokeBorder(look.inkColor, lineWidth: 2) }
        }
        .contentShape(.rect(cornerRadius: 24))
        .onTapGesture { if phone.pairable { controller.pair(phone) } }
        .transition(deckRowTransition(reduceMotion: Motion.reduce(system: systemReduceMotion)))
    }
}

/// A paired phone that cannot serve yet, with no app of its to show
/// (PAIR-41): the one step it waits for, in place of an empty page.
struct SetupStage: View {
    let needs: SetupNeeds
    let phoneName: String

    var body: some View {
        let look: CoLook = needs == .starting ? .looking : .needsYou
        LookStage(look: look) {
            LiveMark(state: needs == .starting ? .apart : .joined, height: 96, looks: needs == .starting)
            LookHeadline(needs.line(phone: phoneName) ?? needs.word, look)
        }
    }
}

// MARK: - Phone mode

/// An app install in progress or just finished (docs/design/apk.md).
struct ApkInstallView: View {
    let installer: ApkInstaller
    /// The step that can fix a wait, on the waiting card itself (FILES-16):
    /// "Connect your phone to install apps on it." for a paired phone that is
    /// away, "Pair a phone to install apps on it." with none paired.
    var waitingSentence: String?

    @Environment(\.coLook) private var look

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                switch installer.phase {
                case .idle:
                    EmptyView()
                case .waiting, .preparing, .installing:
                    ProgressView().controlSize(.small)
                    Text(ApkInstallText.line(installer.phase) ?? "").font(.callout)
                case .sending(_, let fraction):
                    Image(systemName: "arrow.down.app")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ApkInstallText.line(installer.phase) ?? "").font(.callout)
                            .monospacedDigit()
                        ProgressView(value: fraction).progressViewStyle(.linear)
                    }
                case .finished(let text, let ok):
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .transition(Motion.drawn(system: systemReduceMotion))
                    Text(text).font(.callout)
                }
                Spacer(minLength: 8)
                if installer.isBusy {
                    Button("Cancel") { installer.cancel() }.buttonStyle(LookButtonStyle(look: look, small: true))
                } else {
                    Button("Dismiss", systemImage: "xmark") { installer.dismiss() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            // While it waits, the step that can fix it stays on the card
            // rather than in a transient line (FILES-16).
            if case .waiting = installer.phase, let waitingSentence {
                Text(waitingSentence)
                    .font(.caption)
            }
            // A second install's refusal sits in this card's own caption line,
            // so nothing jumps and no second card opens (FILES-15).
            if installer.isBusy, let notice = installer.busyNotice {
                Text(notice)
                    .font(.caption)
            }
        }
        .padding(12)
        .lookCard()
    }
}

struct BannerView: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    let banner: Banner

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isMute ? "bell.slash.fill" : "exclamationmark.circle.fill").accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.text).font(.callout.weight(.semibold))
                if let detail = banner.detail {
                    Text(detail).font(.caption)
                        .help(banner.showsSigningGuide ? SigningFeatureCapabilities.localNetworkTooltip : "")
                }
                if banner.showsSigningGuide {
                    SigningGuideLink(font: .caption)
                }
                if let lastSeen = banner.lastSeen {
                    Text(LastSeen.line(lastSeen)).font(.caption)
                }
                if let until = banner.countdownUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Pairing.remaining(until: until, at: context.date)
                        Text(PairingCopy.countdown(seconds))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
            Spacer(minLength: 8)
            if let title = banner.actionTitle {
                Button(title, action: perform).buttonStyle(LookButtonStyle(look: look, small: true))
            }
        }
        .padding(12)
        .lookCard()
    }

    private func perform() {
        switch banner.action {
        case .tryNow: controller.tryNow()
        case .pairAgain: controller.pairAgain(source: .deck)
        case .openSettings: Banner.openLocalNetworkSettings()
        case .undoMute(let pkg, let deviceId, let kind): controller.undoMute(pkg: pkg, deviceId: deviceId, kind: kind)
        case nil: break
        }
    }
}

extension Banner {
    var isMute: Bool { if case .undoMute = action { true } else { false } }

    static func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Which battery glyph a level gets: the nearest quarter, a bolt while charging.
enum BatterySymbol {
    static func name(level: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    static func isLow(level: Int, charging: Bool) -> Bool { !charging && level < 13 }
}

/// The Deck's status pill opens the same phone controls the menu bar panel
/// shows (docs/DESIGN.md "Deck"): one component, one copy.
struct DeckPhonePopover: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        let state = inWindow(PhoneControlsState(controller: controller))
        PhonePanelView(
            state: state,
            actions: PhoneControlsActions(controller: controller) { DeckWindow.show() },
        )
        .presentationBackground(state.look.panelColor)
        .onAppear { controller.beginPanelFrontWatch() }
        .onDisappear { controller.endPanelFrontWatch() }
    }

    private func inWindow(_ state: PhoneControlsState) -> PhoneControlsState {
        var state = state
        state.inWindow = true
        return state
    }
}

struct PhoneDeckView: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var query = ""
    @State private var navigator = GridNavigator()
    @State private var showPanel = false
    @FocusState private var searchFocused: Bool

    private var reduceMotion: Bool { Motion.reduce(system: systemReduceMotion) }

    /// The page on screen: a search always shows the apps (DECK-13).
    private var place: DeckPlace { .shown(controller.deckPlace, query: query) }

    /// What the keys move over: the page's own apps.
    private var cells: [DeckPageCell] {
        place == .apps ? DeckPage.cells(listed(query), in: .list) : DeckPage.cells(controller.deckFoot, in: .foot)
    }

    private func listed(_ query: String) -> [AppInfo] { DeckPage.list(apps: controller.apps, query: query) }

    /// What the phone waits for, while there is no page of apps to say it over.
    private var setup: SetupNeeds? {
        guard controller.apps.isEmpty, case .settingUp(_, let needs) = controller.link else { return nil }
        return needs
    }

    var body: some View {
        page
            .onChange(of: controller.searchFocusRequest) {
                searchFocused = true
                controller.deckPlace = .apps
            }
            .onChange(of: controller.deckLeaveAppsRequest) { leaveApps() }
            .onChange(of: controller.deckPanelRequest) {
                // The chip it opens from is on the first page.
                controller.deckPlace = .catchUp
                showPanel = true
            }
            .onChange(of: controller.deckPanelCloseRequest) { showPanel = false }
            .onChange(of: controller.sheet) { _, sheet in if sheet == nil { searchFocused = true } }
            // [DECK-29] Type-to-select: typing filters, and the first match is the
            // selected app so Return opens it. An empty field clears the selection.
            .onChange(of: query) { _, typed in
                let found = DeckPage.cells(listed(typed), in: .list)
                navigator.selection = typed.trimmingCharacters(in: .whitespaces).isEmpty ? nil : found.first?.id
            }
            .onChange(of: controller.deckPlace) { navigator.selection = nil }
            .onAppear {
                searchFocused = true
                installKeys()
            }
            .onDisappear { navigator.uninstall() }
    }

    private func installKeys() {
        navigator.install(controller: controller,
                          cells: { self.cells },
                          rows: { columns in DeckPage.rows(self.cells, columns: columns) },
                          clearQuery: { query = "" },
                          hasQuery: { !query.isEmpty },
                          goBack: {
                              if controller.deckPlace == .apps {
                                  controller.deckPlace = .catchUp
                              } else if !controller.deckOpenStacks.isEmpty {
                                  controller.deckOpenStacks = []
                              } else if controller.deckShowsMore {
                                  controller.deckShowsMore = false
                              } else {
                                  return false
                              }
                              return true
                          },
                          showApps: { controller.deckPlace = .apps })
    }

    private var page: some View {
        // [DECK-36] Read once: the section and its animation see one value.
        let agentRows = DeckAgents.needingYou(controller.deckAgentRows)
        return VStack(spacing: 0) {
            if let banner = controller.banner, setup == nil {
                BannerView(banner: banner)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(deckRowTransition(reduceMotion: reduceMotion))
            }
            if controller.filesDomain.needsSwitch {
                FilesFinderPromptLine()
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(deckRowTransition(reduceMotion: reduceMotion))
            }
            if controller.apkInstaller.phase != .idle {
                ApkInstallView(installer: controller.apkInstaller,
                               waitingSentence: ConnectionController.installWaitingLine(
                                   paired: !controller.rememberedPhones.isEmpty))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(deckRowTransition(reduceMotion: reduceMotion))
            }
            // [DECK-36] Above the start page while an agent needs the person;
            // absent otherwise, and never dimmed with the page.
            if !agentRows.isEmpty {
                DeckAgentsSection(rows: agentRows, icons: controller.icons) { action, stream in
                    controller.deckAgentAct(action, stream: stream)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(deckRowTransition(reduceMotion: reduceMotion))
            }
            if let setup {
                SetupStage(needs: setup, phoneName: controller.activePhone.map { controller.displayName(for: $0) } ?? "your phone")
            } else {
                switch place {
                case .catchUp:
                    DeckCatchUp(navigator: navigator, showPanel: $showPanel)
                        .transition(pageTransition(from: 0.98))
                case .apps:
                    DeckAppList(apps: listed(query), query: query, navigator: navigator)
                        .opacity(controller.presentation.deckInteractive ? 1 : 0.5)
                        .allowsHitTesting(controller.presentation.deckInteractive)
                        .disabled(!controller.presentation.deckInteractive)
                        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                                   value: controller.presentation.deckInteractive)
                        .transition(pageTransition(from: 1.02))
                }
            }
        }
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.banner)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.apkInstaller.phase)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.filesDomain.needsSwitch)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: agentRows)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion), value: place)
        .modifier(LookBackground(look: controller.link.look))
        // On either page, a closing window takes the photos with it (PHOTOS-4).
        .background { WindowInView(onChange: { _ in }, onClose: { controller.newPhotos.windowClosed() }) }
        .navigationTitle(DeckTitle.isMenu(phoneCount: controller.rememberedPhones.count)
                         ? "" : controller.activePhone.map { controller.displayName(for: $0) } ?? "Contigua")
        .quickLookPreview(Bindable(controller.newPhotos).preview)
        .searchable(text: $query, placement: .toolbar, prompt: "Open an app")
        .searchFocused($searchFocused)
        .toolbar {
            // The header packs into two groups at any width: the traffic
            // lights, the connection chip and the title on the left; the
            // actions on the right. .status would float the chip in the
            // middle of the toolbar on macOS (docs/DESIGN.md "Deck").
            // On the catch-up page its own headline is the chip.
            if place == .apps {
                ToolbarItem(placement: .navigation) {
                    Button { leaveApps() } label: { Label("Back", systemImage: "chevron.backward") }
                        .help("Back")
                }
            }
            // [DECK-31] With 2+ remembered phones the title is the phone menu.
            if DeckTitle.isMenu(phoneCount: controller.rememberedPhones.count) {
                ToolbarItem(placement: .navigation) { PhoneTitleMenu() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { controller.openPhoneWindow() } label: { Label("Phone", systemImage: "iphone.gen3") }
                    .disabled(!controller.presentation.deckInteractive)
                    .help("Open Phone Mirror")
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Settings")
            }
            // macOS pins the .toolbar search field at the trailing end of a
            // window toolbar, so it renders after the gear whatever order
            // the toolbar content declares (docs/DESIGN.md "Deck": Phone,
            // gear, search field).
            DefaultToolbarItem(kind: .search, placement: .primaryAction)
        }
    }

    /// The list comes forward over the page, and the page comes back from behind.
    private func pageTransition(from scale: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: scale))
    }

    private func leaveApps() {
        query = ""
        controller.deckPlace = .catchUp
    }
}

/// [DECK-31] The title with 2+ phones: a short menu of the remembered phones,
/// the one in use checked. Picking one makes it the phone in use, the same
/// transition Settings ▸ Phones ▸ Use This Phone runs; Phone Settings… opens
/// that phone's Settings page.
struct PhoneTitleMenu: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        let rows = DeckTitle.rows(controller.rememberedPhones.map {
            (id: $0.id, name: controller.displayName(for: $0.ref))
        }, inUse: controller.activePhone?.id)
        Menu {
            ForEach(rows, id: \.id) { row in
                Button {
                    if let phone = controller.rememberedPhones.first(where: { $0.id == row.id }) {
                        controller.use(phone)
                    }
                } label: {
                    if row.checked {
                        Label(row.name, systemImage: "checkmark")
                    } else {
                        Text(row.name)
                    }
                }
            }
            Divider()
            Button("Phone Settings…") {
                controller.openSettingsWindow(selecting: controller.activePhone.map { .phone($0.id) })
            }
        } label: {
            HStack(spacing: 4) {
                Text(controller.activePhone.map { controller.displayName(for: $0) } ?? "Contigua")
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            // The toolbar's capsule hugs a plain button: the room is ours.
            .padding(.horizontal, 10)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Phones")
        .accessibilityLabel("Phones")
    }
}

// MARK: - App grid

enum GridDirection { case left, right, up, down }

enum GridNavigation {
    /// [DECK-8] The words on the tile and the package the phone launched by:
    /// a label-less app draws its package's last part (DECK-3), so matching the
    /// package too finds what the person reads on the grid, as Spotlight does.
    static func filter(_ apps: [AppInfo], query: String) -> [AppInfo] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return apps }
        return apps.filter {
            $0.displayLabel.localizedCaseInsensitiveContains(query)
                || $0.pkg.localizedCaseInsensitiveContains(query)
        }
    }
}

/// Arrow keys, Return and Esc for the grid. The search field owns the keyboard
/// (it is focused whenever the Deck shows), so these are caught with a local
/// monitor rather than SwiftUI focus.
@MainActor
@Observable
final class GridNavigator {
    var selection: String?
    var columns = 6
    /// A field in the page has the keys (a reply): only the window's own
    /// shortcuts are taken from it.
    @ObservationIgnored var isTypingElsewhere = false

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var controller: ConnectionController?
    @ObservationIgnored private var cells: () -> [DeckPageCell] = { [] }
    @ObservationIgnored private var rows: (Int) -> [[DeckPageCell]] = { _ in [] }
    @ObservationIgnored private var clearQuery: () -> Void = {}
    @ObservationIgnored private var hasQuery: () -> Bool = { false }
    /// Leaves All Apps; false when the catch-up page already shows.
    @ObservationIgnored private var goBack: () -> Bool = { false }
    /// A click in the search field opens the list before a letter is typed.
    @ObservationIgnored private var showApps: () -> Void = {}
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored private var barPress: NSPoint?

    func install(controller: ConnectionController, cells: @escaping () -> [DeckPageCell],
                 rows: @escaping (Int) -> [[DeckPageCell]],
                 clearQuery: @escaping () -> Void, hasQuery: @escaping () -> Bool,
                 goBack: @escaping () -> Bool = { false },
                 showApps: @escaping () -> Void = {}) {
        self.controller = controller
        self.cells = cells
        self.rows = rows
        self.clearQuery = clearQuery
        self.hasQuery = hasQuery
        self.goBack = goBack
        self.showApps = showApps
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let consumed = MainActor.assumeIsolated { self?.handle(keyCode: keyCode, flags: flags) ?? false }
            return consumed ? nil : event
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.click(event) }
            return event
        }
    }

    func uninstall() {
        for monitor in [monitor, clickMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        monitor = nil
        clickMonitor = nil
    }

    /// A click in the field opens the list; one on the bar beside it, with
    /// nothing typed, is the way back (DECK-13). A drag of the bar moves the
    /// window and is no click.
    private func click(_ event: NSEvent) {
        guard let window = event.window, window === DeckWindow.window else { return }
        let point = event.locationInWindow
        if event.type == .leftMouseDown {
            barPress = DeckSearch.isBar(at: point, in: window) ? NSEvent.mouseLocation : nil
            if DeckSearch.isField(at: point, in: window) { showApps() }
        } else if let press = barPress {
            barPress = nil
            let moved = hypot(NSEvent.mouseLocation.x - press.x, NSEvent.mouseLocation.y - press.y)
            guard moved < DragSourceView.threshold, !hasQuery() else { return }
            window.makeFirstResponder(nil)
            _ = goBack()
        }
    }

    /// True when the key was used here and must not reach the search field.
    private func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let controller, controller.sheet == nil else { return false }
        let deckIsKey = NSApp.keyWindow === DeckWindow.window
        guard deckIsKey else { return false }
        // ⌘F is the Deck's Find: focus the search field and select what is
        // already typed, like ⌘F in any Mac window. It is not a menu item — a
        // menu item would eat ⌘F in a stream window, where the key belongs to
        // the phone's app (InputMapper forwards it). This monitor is the Deck's
        // only, so a stream window never reaches it.
        if keyCode == 3, flags.intersection([.command, .control, .option, .shift]) == .command {
            guard let deck = DeckWindow.window else { return false }
            DeckSearch.focusAndSelect(in: deck) { controller.requestSearchFocus() }
            return true
        }
        // [DECK-29] ⌘1–⌘9 open the page's first nine apps in reading order.
        if flags.intersection([.command, .control, .option, .shift]) == .command,
           let digit = DeckKeyOpen.digit(keyCode: keyCode) {
            let list = cells()
            guard list.indices.contains(digit - 1) else { return false }
            controller.openApp(list[digit - 1].app)
            return true
        }
        guard !isTypingElsewhere, flags.intersection([.command, .control, .option]).isEmpty else { return false }
        let list = cells()
        switch keyCode {
        case 36, 76: // Return
            if let photo = controller.newPhotos.focused, controller.deckPlace == .catchUp {
                controller.newPhotos.run(.open, on: photo)
                return true
            }
            // On the first page Return opens only what the arrows chose.
            guard let target = list.first(where: { $0.id == selection })
                ?? (list.first?.section == .list ? list.first : nil) else { return false }
            controller.openApp(target.app)
            return true
        case 53: // Esc
            guard hasQuery() else { return goBack() }
            clearQuery()
            return true
        case 49: // Space, as in the Finder
            guard let photo = controller.newPhotos.underHand, controller.deckPlace == .catchUp,
                  !(DeckWindow.window?.firstResponder is NSText) else { return false }
            controller.newPhotos.run(.quickLook, on: photo)
            return true
        case 123, 124, 125, 126:
            let vertical = keyCode == 125 || keyCode == 126
            // Left/right belong to the text caret while there is text.
            guard vertical || !hasQuery() else { return false }
            let direction: GridDirection = [123: .left, 124: .right, 125: .down, 126: .up][keyCode]!
            if let next = DeckPage.move(selection: selection, cells: list,
                                        rows: rows(columns), direction) {
                selection = next
            }
            return true
        default:
            return false
        }
    }
}

/// [DECK-29] The digit a ⌘1–⌘9 press names, from its key code (the digit row's,
/// not the keypad's: the keypad's ⌘1 is the system's own).
enum DeckKeyOpen {
    static func digit(keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 1
        case 19: return 2
        case 20: return 3
        case 21: return 4
        case 23: return 5
        case 22: return 6
        case 26: return 7
        case 28: return 8
        case 25: return 9
        default: return nil
        }
    }
}

/// [DECK-29][CONV-MAC-06] The ⌘1–⌘9 cue on the first nine visible tiles: the
/// keys have no menu item (a menu item would eat them in every stream window),
/// so each tile's help tag and VoiceOver hint names its own key. Pure, so the
/// range and the online rule are pinned without a window.
enum DeckShortcutCue {
    /// ⌘1–⌘9 name at most nine tiles.
    static let count = 9

    /// The digit a tile at `index` (reading order, sections included) carries,
    /// or nil past the ninth tile or while the Deck cannot open it.
    static func digit(index: Int, online: Bool) -> Int? {
        guard online, index >= 0, index < count else { return nil }
        return index + 1
    }

    /// The per-cell digits for the page, keyed by `DeckPageCell.id` — the same
    /// order the key handler opens (DeckPage.cells).
    static func digits(cells: [DeckPageCell], online: Bool) -> [String: Int] {
        guard online else { return [:] }
        var digits: [String: Int] = [:]
        for (index, cell) in cells.prefix(count).enumerated() {
            digits[cell.id] = index + 1
        }
        return digits
    }

    static func text(_ digit: Int) -> String { "· ⌘\(digit)" }

    /// The app's help tag: its whole name, and its key while it has one.
    static func help(label: String, digit: Int?) -> String {
        digit.map { "\(label) \(text($0))" } ?? label
    }

    /// The VoiceOver hint that names the key, so the shortcut is discoverable
    /// without a pointer.
    static func voiceOverHint(_ digit: Int?) -> String? {
        guard let digit else { return nil }
        return "Press ⌘\(digit) to open this app."
    }
}

/// [CONV-MAC-21][CONV-MAC-23] What a grid tile says beyond its name: the
/// sections it belongs to as words, so its state is never colour alone. A tile
/// can be both open on this Mac and pinned (the page lists it twice), and then
/// it says both, in the page's section order.
enum DeckTileStatus {
    static let openOnMacWord = "Open on this Mac"
    static let pinnedWord = "Pinned"

    static func value(openOnMac: Bool, pinned: Bool) -> String? {
        var parts: [String] = []
        if openOnMac { parts.append(openOnMacWord) }
        if pinned { parts.append(pinnedWord) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The Deck cell's secondary-click menu (docs/design/dock.md, WIN-26): New
/// <App> Window and the app's open windows, then the cell's own "Add to Dock".
/// The rows come from the same rule the Dock shim renders, so the two menus
/// cannot disagree.
struct DockMenuItems: View {
    @Environment(ConnectionController.self) private var controller
    let app: AppInfo

    var body: some View {
        let rows = controller.windowMenuRows(for: app.pkg)
        let pinned = controller.pins(app)
        let canPin = controller.canPin(app)
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
            if index == 1 { Divider() }
            windowRow(row)
        }
        Divider()
        // [DECK-28] The pin lives on this Mac, per phone; the phone is never
        // asked or written to. The ninth pin's item is disabled and says why.
        Button(pinned ? "Unpin" : "Pin") { controller.togglePin(app) }
            .disabled(!pinned && !canPin)
            .modifier(DeckMenuHelp(help: pinned || canPin ? nil : DeckPage.pinFullHelp))
        Divider()
        if controller.isInDock(app) {
            Button("Remove from Dock App") { controller.removeFromDock(app) }
                .help("Stop this app having its own icon in the Dock. The shortcut in Applications stays.")
        } else {
            Button("Add to Dock") { controller.addToDock(app) }
                .disabled(!controller.canAddToDock)
                .help("Give this app its own Dock icon and window identity.")
        }
        if controller.hasManualShortcut(app) {
            Button("Remove from Applications") { controller.removeFromApplications(app) }
                .help("Remove this app's shortcut from Applications. A copy Save all or the Dock keeps stays.")
        } else {
            Button("Add to Applications") { controller.addToApplications(app) }
                .disabled(!controller.canAddToApplications)
                .help("Add this app as a real Mac app in Applications, listed by Launchpad, Spotlight and other launchers.")
        }
    }

    /// One row: the New item carries ⌘N while it may act; a window row is
    /// checked when it is the front one. A disabled row says why in its help
    /// tag and accessibility hint and sends nothing (WIN-27).
    @ViewBuilder
    private func windowRow(_ row: AppWindowMenuRow) -> some View {
        switch row.action {
        case .newWindow:
            Button(row.title) { controller.pickWindowMenuRow(row, pkg: app.pkg) }
                .keyboardShortcut("n")
                .disabled(!row.enabled)
                .help(row.help ?? "Open another window of this app on your phone.")
                .accessibilityHint(row.help ?? "")
        case .raise:
            Toggle(row.title, isOn: Binding(get: { row.checked },
                                            set: { _ in controller.pickWindowMenuRow(row, pkg: app.pkg) }))
        }
    }
}

/// The ninth pin's disabled row carries the reason as its help tag and
/// VoiceOver hint (DECK-28); every other row has none, because `.help("")`
/// would still arm an empty tooltip.
private struct DeckMenuHelp: ViewModifier {
    let help: String?

    func body(content: Content) -> some View {
        if let help {
            content.help(help).accessibilityHint(help)
        } else {
            content
        }
    }
}
