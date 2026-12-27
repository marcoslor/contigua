// The Deck: the one home window. Welcome, Nearby and the phone's app grid are
// states of it, chosen by what this Mac remembers (docs/design/mac-redesign.md §2–3).

import AppKit
import ContiguaCore
import ContiguaWindowHost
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
        .frame(minWidth: 640, minHeight: 420)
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
            DeckDropTarget(isTargeted: controller.deckDragHovering && controller.link.isOnline,
                           phoneName: controller.activePhone.map { controller.displayName(for: $0) } ?? "")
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

/// The Deck's own drop target while a read-able drag hovers (SHARE-11,
/// CONV-MAC-16): a 2 pt accent border inside the window's edge and one glass
/// hint over the bottom, naming the phone the drop would reach. Nothing is
/// drawn while no drag hovers, so the Deck is untouched at rest.
struct DeckDropTarget: View {
    let isTargeted: Bool
    let phoneName: String

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// The hint names the phone; with no name there is nothing to promise.
    private var hint: String? {
        phoneName.isEmpty ? nil : "Drop to send to \(phoneName)."
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
                if let hint {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text(hint).font(.caption)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .glassEffect(.regular, in: .capsule)
                    }
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(6)
        .animation(Motion.animation(.easeOut(duration: 0.15), system: systemReduceMotion), value: isTargeted)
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
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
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
        case nil: break
        }
    }
}

extension Banner {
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

/// The toolbar's status pill. Connected is the green dot alone (the title
/// already names the phone); every other state says what it is. Lock shows
/// only while the phone is locked, which is the state Contigua promises to
/// work in; the battery shows its level in the glyph and the number.
struct StatusChip: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var reduceMotion: Bool { Motion.reduce(system: systemReduceMotion) }

    var body: some View {
        if let chip = controller.link.chip {
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(color(chip.style))
                    // [CONV-MAC-22] Reconnecting keeps its orange dot; the
                    // pulse is decoration and stops under Reduce Motion.
                    .symbolEffect(.pulse, isActive: chip.style == .pulsingOrange && !reduceMotion)
                if chip.style != .green { Text(chip.text) }
                if controller.link.isOnline, let status = controller.status {
                    if status.locked {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary)
                    }
                    if let battery = status.battery {
                        let low = BatterySymbol.isLow(level: battery, charging: status.charging)
                        HStack(spacing: 3) {
                            Image(systemName: BatterySymbol.name(level: battery, charging: status.charging))
                            Text("\(battery)%").monospacedDigit()
                        }
                        .foregroundStyle(low ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                }
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .contentTransition(.opacity)
            .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion), value: chip)
            .help(helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(chip))
        }
    }

    private var helpText: String {
        // DECK-14: online the tag names the connection; away it says when the
        // phone was last seen (the machine's stamp, not a guess).
        if case .offline = controller.link, let seen = controller.lastSeen {
            return LastSeen.line(seen)
        }
        guard controller.link.isOnline, let status = controller.status else { return "" }
        let phone = controller.link.phone.map { controller.displayName(for: $0) } ?? "the phone"
        var parts = ["Connected to \(phone)", status.locked ? "phone locked" : "phone unlocked"]
        if let battery = status.battery { parts.append("battery \(battery)%" + (status.charging ? ", charging" : "")) }
        return parts.joined(separator: ", ")
    }

    private func accessibilityText(_ chip: Chip) -> String {
        chip.style == .green ? helpText : chip.text
    }

    private func color(_ style: ChipStyle) -> Color {
        switch style {
        case .green: return .green
        case .orange, .pulsingOrange: return .orange
        case .grey: return .secondary
        }
    }
}

/// The Deck's status pill opens the same phone controls the menu bar panel
/// shows (docs/DESIGN.md "Deck"): one component, one copy.
struct DeckPhonePopover: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        let state = PhoneControlsState(controller: controller)
        PhonePanelView(
            state: state,
            actions: PhoneControlsActions(controller: controller) { DeckWindow.show() },
        )
        .presentationBackground(state.look.groundColor)
        .onAppear { controller.beginPanelFrontWatch() }
        .onDisappear { controller.endPanelFrontWatch() }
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

    /// What the keys move over: the page's own tiles.
    private var pageSections: [DeckSection] {
        place == .apps ? sections : [controller.deckRow(columns: navigator.columns)]
    }

    /// The page's sections (DECK-26). While searching the sections collapse to
    /// the results alone; with no window and no pin this is one All Apps
    /// section without a header, exactly the grid the Deck had before.
    private func sections(for query: String) -> [DeckSection] {
        DeckPage.sections(apps: controller.apps, query: query,
                          openPkgs: controller.deckOpenPkgs,
                          pinnedPkgs: controller.deckPins)
    }

    private var sections: [DeckSection] { sections(for: query) }

    /// What the phone waits for, while there is no page of apps to say it over.
    private var setup: SetupNeeds? {
        guard controller.apps.isEmpty, case .settingUp(_, let needs) = controller.link else { return nil }
        return needs
    }

    var body: some View {
        // [DECK-36] Read once: the section and its animation see one value.
        let agentRows = controller.deckAgentRows
        VStack(spacing: 0) {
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
            // [DECK-36] Above the start page while an agent owns a window;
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
                        .transition(.opacity)
                case .apps:
                    AppGrid(sections: sections, query: query, navigator: navigator)
                        .opacity(controller.presentation.deckInteractive ? 1 : 0.5)
                        .allowsHitTesting(controller.presentation.deckInteractive)
                        .disabled(!controller.presentation.deckInteractive)
                        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                                   value: controller.presentation.deckInteractive)
                        .transition(.opacity)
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
        .searchable(text: $query, placement: .toolbar, prompt: "Search apps")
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
                ToolbarItem(placement: .navigation) {
                    Button { showPanel = true } label: { StatusChip() }
                        .buttonStyle(.plain)
                        .help("Phone controls")
                        .accessibilityLabel("Phone controls")
                        .accessibilityIdentifier("deck.statusPill")
                        .popover(isPresented: $showPanel, arrowEdge: .bottom) {
                            DeckPhonePopover()
                                .environment(controller)
                        }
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
        .onChange(of: controller.searchFocusRequest) { searchFocused = true }
        .onChange(of: controller.deckPanelRequest) { showPanel = true }
        .onChange(of: controller.deckPanelCloseRequest) { showPanel = false }
        .onChange(of: controller.sheet) { _, sheet in if sheet == nil { searchFocused = true } }
        // [DECK-29] Type-to-select: typing filters, and the first match is the
        // selected tile so Return opens it. An empty field clears the
        // selection (today's rule).
        .onChange(of: query) { _, typed in
            let list = DeckPage.cells(sections(for: typed))
            navigator.selection = typed.trimmingCharacters(in: .whitespaces).isEmpty
                ? nil : list.first?.id
        }
        .onChange(of: controller.deckPlace) { navigator.selection = nil }
        .onAppear {
            searchFocused = true
            navigator.install(controller: controller,
                              cells: { DeckPage.cells(self.pageSections) },
                              rows: { columns in DeckPage.rows(self.pageSections, columns: columns) },
                              clearQuery: { query = "" },
                              hasQuery: { !query.isEmpty },
                              goBack: {
                                  guard controller.deckPlace == .apps else { return false }
                                  controller.deckPlace = .catchUp
                                  return true
                              },
                              setZoom: { action in
                                  let store = Profile.active.defaults
                                  let next = DeckZoom.applied(action, to: DeckZoom.stored(in: store))
                                  store.set(Double(next), forKey: DeckZoom.key)
                              })
        }
        .onDisappear { navigator.uninstall() }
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
    /// ⌘+/⌘−/⌘0 on the Deck: the action to apply to the profile's choice.
    @ObservationIgnored private var setZoom: (DeckKeyZoom.Action) -> Void = { _ in }

    func install(controller: ConnectionController, cells: @escaping () -> [DeckPageCell],
                 rows: @escaping (Int) -> [[DeckPageCell]],
                 clearQuery: @escaping () -> Void, hasQuery: @escaping () -> Bool,
                 goBack: @escaping () -> Bool = { false },
                 setZoom: @escaping (DeckKeyZoom.Action) -> Void = { _ in }) {
        self.controller = controller
        self.cells = cells
        self.rows = rows
        self.clearQuery = clearQuery
        self.hasQuery = hasQuery
        self.goBack = goBack
        self.setZoom = setZoom
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let consumed = MainActor.assumeIsolated { self?.handle(keyCode: keyCode, flags: flags) ?? false }
            return consumed ? nil : event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// True when the key was used here and must not reach the search field.
    private func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let controller, controller.sheet == nil else { return false }
        // ⌘+ / ⌘− / ⌘0 set the Deck's icon size, not a stream window's density
        // (DECK-6): the keys are the same, so the key window decides. With a
        // stream window key the press goes on to that window's own handling.
        let deckIsKey = NSApp.keyWindow === DeckWindow.window
        if let action = DeckKeyZoom.action(keyCode: keyCode, flags: flags, deckIsKey: deckIsKey) {
            setZoom(action)
            return true
        }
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
        // [DECK-29] ⌘1–⌘9 open the first nine visible tiles in reading order:
        // the sections count too, so ⌘1 with a window open raises it, and the
        // ones after it are the pins, then All Apps.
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
            guard let target = list.first(where: { $0.id == selection }) ?? list.first else { return false }
            controller.openApp(target.app)
            return true
        case 53: // Esc
            guard hasQuery() else { return goBack() }
            clearQuery()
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

    /// The tile's help tag: the full name when the drawn line truncates it
    /// (DECK-3), plus the key while the tile has one.
    static func help(label: String, truncated: String?, digit: Int?) -> String? {
        guard let digit else { return truncated }
        return "\(truncated ?? label) \(text(digit))"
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

/// One drawn cell: the app and the identity the grid keys it by. Two cells with
/// the same id draw as nothing (the reported empty slot), so the identity lives
/// in `AppInfo.id` and this type is what the grid and its e2e dump share.
struct DeckCell: Identifiable, Equatable {
    let app: AppInfo
    var id: String { app.id }
    var label: String { app.displayLabel }
}

/// The Deck's zoom: ⌘+ / ⌘− / ⌘0 on the Deck scale the whole grid (cell, icon,
/// gaps and the 880 pt block) together. One stored fraction, clamped to the
/// same four steps as the app windows' density.
enum DeckZoom {
    static let key = "deckZoom"
    static let options: [CGFloat] = [0.75, 1.0, 1.25, 1.5]
    static let step: CGFloat = 0.25
    static let range: ClosedRange<CGFloat> = 0.75...1.5
    /// What a profile with no stored choice shows, and what ⌘0 returns to:
    /// 125 %, so a fresh Deck is less dense than 100 %. The only literal for
    /// the default; the stored read, ⌘0, the menu's checkmark and the tests
    /// all use this value.
    static let defaultValue: CGFloat = 1.25

    static func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// One ⌘+/⌘− step, rounded to three places so 0.75 + 0.25 is exactly 1.
    static func stepped(from value: CGFloat, by delta: CGFloat) -> CGFloat {
        clamped((value + delta).rounded(toPlaces: 3))
    }

    /// The profile's next stored choice after one ⌘+ / ⌘− / ⌘0 press: a step
    /// from the current value, or the default when the key returns to it.
    static func applied(_ action: DeckKeyZoom.Action, to value: CGFloat) -> CGFloat {
        switch action {
        case .step(let delta): return stepped(from: value, by: delta)
        case .reset: return defaultValue
        }
    }

    /// The default when the profile has no usable value.
    static func stored(in defaults: UserDefaults) -> CGFloat {
        let value = defaults.double(forKey: key)
        return value > 0 ? clamped(value) : defaultValue
    }
}

/// The Deck's icon-size keys as a value: ⌘+ / ⌘− step and ⌘0 returns to the
/// default, 125 %, but only while the Deck is the key window. A stream window's
/// ⌘+ / ⌘− / ⌘0 belong to that window's density, so the same press there must
/// not move the Deck's stored choice (DECK-6).
enum DeckKeyZoom {
    enum Action: Equatable {
        case step(CGFloat)
        case reset
    }

    static func action(keyCode: UInt16, flags: NSEvent.ModifierFlags, deckIsKey: Bool) -> Action? {
        guard deckIsKey, flags.contains(.command),
              flags.intersection([.control, .option]).isEmpty else { return nil }
        switch keyCode {
        case 24, 69: return .step(DeckZoom.step)       // = / + and keypad +
        case 27, 78: return .step(-DeckZoom.step)      // - and keypad -
        case 29, 82: return .reset                     // 0 and keypad 0
        default: return nil
        }
    }
}

/// The grid's numbers at one icon-size step. Pure, so the layout, the cell
/// views, the probe and the unit tests all read the same arithmetic: 64 pt
/// icons in 96×108 pt cells on a fixed 16 pt pitch, a 24 pt vertical inset, an
/// 8 pt icon-label gap, a 16 pt hover corner and an 880 pt cap — all of them
/// times the person's icon size, and none of them a function of the window's
/// width (DECK-4).
struct DeckGridSize: Equatable {
    let zoom: CGFloat

    init(zoom: CGFloat) {
        self.zoom = DeckZoom.clamped(zoom)
    }

    var cellWidth: CGFloat { 96 * zoom }
    var cellHeight: CGFloat { 108 * zoom }
    var iconSide: CGFloat { 64 * zoom }
    var columnGap: CGFloat { 16 * zoom }
    var rowSpacing: CGFloat { 16 * zoom }
    var verticalInset: CGFloat { 24 * zoom }
    var iconLabelGap: CGFloat { 8 * zoom }
    var cornerRadius: CGFloat { 16 * zoom }
    /// The block stops growing here: 880 pt at the person's icon size. Past it
    /// a wider window only adds margins.
    var maxContentWidth: CGFloat { DeckWide.cap * zoom }
}

/// [DECK-8] What the grid draws when it has no cells: one quiet line over
/// twelve silent grey cells until the first app list arrives, "No apps on this
/// phone." when the phone reported none, and the search's own message when a
/// query filtered them all out. Pure, so the three cases are pinned without a
/// window.
enum DeckGridEmpty: Equatable {
    case placeholders
    case noApps
    case noMatches(String)

    /// The skeleton: twelve cells, one line above them.
    static let placeholderCells = 12
    static let loadingLine = "Loading apps…"
    static let noAppsText = "No apps on this phone."

    static func content(query: String, appsLoaded: Bool, phoneHasApps: Bool) -> DeckGridEmpty {
        if !appsLoaded { return query.isEmpty ? .placeholders : .noMatches(query) }
        guard phoneHasApps else { return .noApps }
        return .noMatches(query)
    }
}

/// [DECK-3] A cell's help tag: the full app name, but only when the drawn line
/// truncates it at the cell's own size. The label is `.caption` (the caption1
/// metrics) inside the cell with 6 pt on each side.
enum DeckLabel {
    static let horizontalPadding: CGFloat = 6

    static func truncationHelp(_ label: String, cellWidth: CGFloat) -> String? {
        let available = cellWidth - 2 * horizontalPadding
        guard available > 0 else { return label }
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        let width = (label as NSString).size(withAttributes: [.font: font]).width
        return width > available ? label : nil
    }
}

/// The grid at 100 %: the D design's numbers, unchanged for callers that carry
/// neither the run's zoom nor its width.
enum GridMetrics {
    static let cellWidth: CGFloat = 96
    static let cellHeight: CGFloat = 108
    static let iconSide: CGFloat = 64
    static let columnGap: CGFloat = 16
    static let rowSpacing: CGFloat = 16
    static let verticalInset: CGFloat = 24
    static let iconLabelGap: CGFloat = 8
    static let cornerRadius: CGFloat = 16
    static let maxContentWidth: CGFloat = DeckWide.cap
}

struct AppGrid: View {
    @Environment(ConnectionController.self) private var controller
    let sections: [DeckSection]
    let query: String
    let navigator: GridNavigator
    /// The zoom step as a state, not @AppStorage: SwiftUI's @AppStorage
    /// re-publishes on every defaults change notification (the system posts
    /// them about twice a second on some Macs), which re-evaluated this body
    /// while nothing about it had changed.
    @State private var zoom = DeckZoom.stored(in: Profile.active.defaults)
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if allApps.isEmpty {
                        switch DeckGridEmpty.content(query: query,
                                                     appsLoaded: controller.appsLoaded,
                                                     phoneHasApps: !controller.apps.isEmpty) {
                        case .placeholders:
                            VStack(spacing: 8) {
                                Text(DeckGridEmpty.loadingLine)
                                    .font(.callout).foregroundStyle(.secondary)
                                DeckGridLayout(zoom: zoom) {
                                    ForEach(0..<DeckGridEmpty.placeholderCells, id: \.self) { _ in
                                        PlaceholderCell(zoom: zoom)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .redacted(reason: .placeholder)
                            }
                        case .noApps:
                            emptyText(DeckGridEmpty.noAppsText)
                        case .noMatches(let query):
                            emptyText("No apps match “\(query)”")
                        }
                    } else {
                        DeckStartLayout(zoom: zoom, sections: sections) {
                            pageSections(digits: shortcutDigits)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            // The drawn icons are part of the id: a tile's ink is only known
            // once its render lands (the flat-icon check reads it).
            .task(id: cells.map(\.id) + ["drawn:\(controller.deckIcons.count)"]) {
                DeckGridProbe.report(cells, icons: controller.icons,
                                     rendered: controller.deckIcons,
                                     missing: controller.missingIcons,
                                     online: controller.link.isOnline)
            }
            // The scroll view's own width: the grid is laid out in it and never
            // sizes itself, so it follows the window instead of holding an old
            // width (the clipped edges during a zoom).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outer in
                DeckGridMetrics.noteViewport(outer)
                // Arrow keys move by the drawn columns. The drawn layout comes
                // from the layout pass itself (DeckGridLayout); this is only
                // the keyboard's copy of the same number and no view reads it.
                let current = DeckGridSize(zoom: zoom)
                navigator.columns = DeckWide.block(width: outer.width, metrics: current).columns
                DeckGridProbe.reportGeometry(zoom: zoom, viewport: outer.width)
            }
            // The notification comes on the writer's thread; the state is the
            // main actor's.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: RunLoop.main)) { _ in
                let stored = DeckZoom.stored(in: Profile.active.defaults)
                if stored != zoom { zoom = stored }
            }
            .onChange(of: navigator.selection) { _, pkg in
                if let pkg {
                    withAnimation(Motion.animation(.smooth(duration: 0.15),
                                                   system: systemReduceMotion)) {
                        proxy.scrollTo(pkg)
                    }
                }
            }
        }
    }

    /// The page's subviews in `DeckStartLayout`'s order: each section's header
    /// (when it draws one), then its cells. One statement per ForEach keeps the
    /// layout's builder small enough for the type checker.
    @ViewBuilder
    private func pageSections(digits: [String: Int]) -> some View {
        ForEach(sections) { section in
            if section.showsHeader {
                DeckSectionHeader(title: section.title)
            }
            ForEach(section.apps, id: \.id) { app in
                DeckPageCellView(section: section.kind, app: app, zoom: zoom,
                                 selection: navigator.selection,
                                 shortcutDigit: digits[DeckPageCell(section: section.kind, app: app).id],
                                 statusValue: DeckTileStatus.value(
                                     openOnMac: controller.deckOpenPkgs.contains(app.pkg),
                                     pinned: controller.deckPins.contains(app.pkg)))
            }
        }
    }

    /// [DECK-29] The digits the first nine visible tiles carry (the sections
    /// included), in the same order the key handler opens. Empty while the
    /// link is not online: an offline page takes no clicks, so it offers no
    /// key for one.
    private var shortcutDigits: [String: Int] {
        DeckShortcutCue.digits(cells: DeckPage.cells(sections), online: controller.link.isOnline)
    }

    /// What All Apps draws: one cell per launch target, never two cells with
    /// the same id (a phone can repeat an entry; SwiftUI draws a repeated id as
    /// an empty slot). The order All Apps carries is by name (DECK-26).
    private var allApps: [AppInfo] { sections.first { $0.kind == .allApps }?.apps ?? [] }

    private var cells: [DeckCell] { AppGrid.entries(allApps) }

    /// The cells the grid draws, one per id. Internal for the tests: a
    /// duplicate id is the person's empty slot.
    static func entries(_ apps: [AppInfo]) -> [DeckCell] {
        var seen = Set<String>()
        return apps.filter { seen.insert($0.id).inserted }.map(DeckCell.init)
    }

    /// The empty states' one line: the place and height the search's message
    /// has always used.
    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 120)
    }
}

/// The grid's placement. Columns and the centred block come from the width this
/// layout is given in the same pass that draws it: a stored width is still the
/// old one while a zoom or a live resize changes the window, and the fixed-width
/// columns past the edge are cut in half (the person's zoom-back frames). Tiles
/// keep 96 pt at 100 % at every width; the pitch stays 16 pt, and a wider window
/// only adds columns up to the 880 pt cap (DeckWide).
struct DeckGridLayout: Layout {
    var zoom: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MainActor.assumeIsolated { DeckGridMetrics.beginLayout() }
        let width = proposal.replacingUnspecifiedDimensions().width
        let metrics = DeckGridSize(zoom: zoom)
        let block = DeckWide.block(width: width, metrics: metrics)
        return CGSize(width: width,
                      height: DeckWide.height(count: subviews.count, block: block, metrics: metrics))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        MainActor.assumeIsolated { DeckGridMetrics.relayouts += 1 }
        let metrics = DeckGridSize(zoom: zoom)
        let block = DeckWide.block(width: bounds.width, metrics: metrics)
        for (index, subview) in subviews.enumerated() {
            let frame = DeckWide.cellFrame(index, in: block, metrics: metrics, origin: bounds.origin)
            subview.place(at: frame.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
        MainActor.assumeIsolated { DeckGridMetrics.endLayout() }
    }

    /// Where cell `index` is drawn in a grid `width` wide at 100 %. Pure, so the
    /// tests pin the design's 96 pt tiles and fixed 16 pt pitch at any width.
    static func frame(of index: Int, in width: CGFloat, origin: CGPoint = .zero) -> CGRect {
        let metrics = DeckGridSize(zoom: 1)
        let block = DeckWide.block(width: width, metrics: metrics)
        return DeckWide.cellFrame(index, in: block, metrics: metrics, origin: origin)
    }

    static func height(for count: Int, width: CGFloat) -> CGFloat {
        let metrics = DeckGridSize(zoom: 1)
        let block = DeckWide.block(width: width, metrics: metrics)
        return DeckWide.height(count: count, block: block, metrics: metrics)
    }
}

/// One grid cell: the icon and its label, sized from the frame the grid gives
/// it. The icon-size step lives in the layout pass, so the tile, the icon, the
/// gap and the corner follow the person's choice without a stored width.
struct DeckCellLayout: Layout {
    var zoom: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let base = DeckGridSize(zoom: zoom)
        return CGSize(width: proposal.width ?? base.cellWidth,
                      height: proposal.height ?? base.cellHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let base = DeckGridSize(zoom: zoom)
        let scale = bounds.width / base.cellWidth
        let iconSide = base.iconSide * scale
        let gap = base.iconLabelGap * scale
        let label = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let top = bounds.midY - (iconSide + gap + label.height) / 2
        subviews[0].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                          proposal: ProposedViewSize(width: iconSide, height: iconSide))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: top + iconSide + gap), anchor: .top,
                          proposal: ProposedViewSize(width: label.width, height: label.height))
    }
}

/// The cell's hover and selection corner: 16 pt in the 108 pt cell, so it grows
/// with the cell the layout draws (the same circular corner the tile has always
/// used).
struct DeckCellShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: rect.height * (16 / 108), style: .circular)
    }
}

/// Reports a drawn cell's frame to the zoom probe (`--debug-deck-zoom`). It is
/// attached only when a measurement was asked for, so a normal run has no
/// geometry observer on the cells at all.
private struct DeckCellGeometry: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        if DeckGridMetrics.recording {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                DeckGridMetrics.noteCell(id, frame)
            }
        } else {
            content
        }
    }
}

/// The zoom probe measures All Apps: its cell ids are the grid's, and a pinned
/// app's copy above must not report under the same id (DECK-5).
private struct DeckGridGeometry: ViewModifier {
    let cell: DeckPageCell

    func body(content: Content) -> some View {
        if cell.section == .allApps {
            content.modifier(DeckCellGeometry(id: cell.app.id))
        } else {
            content
        }
    }
}

private extension View {
    func deckCellGeometry(_ id: String) -> some View { modifier(DeckCellGeometry(id: id)) }
}

/// One tile of the start page: the same `AppCell` All Apps draws, keyed by its
/// section so a pinned app and its All Apps copy are two tiles, never two that
/// light together (DECK-26/28). Only All Apps reports to the zoom probe.
struct DeckPageCellView: View {
    @Environment(ConnectionController.self) private var controller
    let section: DeckSection.Kind
    let app: AppInfo
    let zoom: CGFloat
    let selection: String?
    /// [DECK-29] The tile's ⌘ key, nil past the ninth tile or while offline.
    let shortcutDigit: Int?
    /// [CONV-MAC-21] The tile's sections as VoiceOver words (open, pinned, or
    /// both); nil when it is neither.
    let statusValue: String?

    private var cell: DeckPageCell { DeckPageCell(section: section, app: app) }

    var body: some View {
        AppCell(app: app,
                rendered: controller.deckIcons[app.pkg],
                iconIsMissing: controller.missingIcons.contains(app.pkg) || !controller.link.isOnline,
                zoom: zoom,
                selected: selection == cell.id,
                openMark: section == .openWindows
                    || (section == .row && controller.deckOpenPkgs.contains(app.pkg)),
                shortcutDigit: shortcutDigit,
                statusValue: statusValue) {
            controller.openApp(app)
        }
        .id(cell.id)
        .modifier(DeckGridGeometry(cell: cell))
        .contextMenu { DockMenuItems(app: app) }
    }
}

struct AppCell: View {
    let app: AppInfo
    /// The shared renderer's icon for the tile (docs/design/dock.md §Icons).
    let rendered: NSImage?
    let iconIsMissing: Bool
    /// The grid's icon-size step; the cell's own size comes from the frame the
    /// grid gives it.
    let zoom: CGFloat
    let selected: Bool
    /// [DECK-27] The small Mac-window mark: this app has a window open on this
    /// Mac, drawn by the "Open on this Mac" row.
    var openMark = false
    /// [DECK-29] The ⌘1–⌘9 key this tile answers to, nil past the ninth tile
    /// or while the link is not online.
    var shortcutDigit: Int? = nil
    /// [CONV-MAC-21] "Open on this Mac", "Pinned", both, or nil.
    var statusValue: String? = nil
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.coLook) private var look
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            DeckCellLayout(zoom: zoom) {
                icon
                Text(app.displayLabel)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
            }
            .background(selected ? AnyShapeStyle(HierarchicalShapeStyle.primary.opacity(0.26))
                                 : hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                        in: DeckCellShape())
            .contentShape(DeckCellShape())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.animation(.smooth(duration: 0.15), system: systemReduceMotion),
                   value: selected)
        .animation(Motion.animation(.smooth(duration: 0.2), system: systemReduceMotion),
                   value: hovering)
        // [CONV-MAC-21] The selected tile says so to VoiceOver, and its section
        // status is a value, never the tint alone (CONV-MAC-23).
        .accessibilityLabel(app.label)
        .accessibilityValue(statusValue ?? "")
        .accessibilityHint(DeckShortcutCue.voiceOverHint(shortcutDigit) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
        // [DECK-29][CONV-MAC-06] The key has no menu item, so the tile's help
        // tag names it (plus the full name when the line truncates, DECK-3).
        .modifier(DeckCellHelp(help: DeckShortcutCue.help(
            label: app.displayLabel,
            truncated: DeckLabel.truncationHelp(app.displayLabel,
                                                cellWidth: DeckGridSize(zoom: zoom).cellWidth),
            digit: shortcutDigit)))
    }

    /// The icon, with the open-window mark on its bottom-trailing corner. The
    /// mark is a status dot, not part of the icon: it repeats what the section
    /// says in one word.
    @ViewBuilder
    private var icon: some View {
        if openMark {
            ZStack(alignment: .bottomTrailing) {
                AppIconView(app: app, rendered: rendered, isMissing: iconIsMissing,
                            hovering: hovering, baseSide: DeckGridSize(zoom: zoom).iconSide)
                Image(systemName: "macwindow")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(look.groundColor)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(look.inkColor))
                    .offset(x: 3, y: 3)
                    .accessibilityHidden(true)
            }
        } else {
            AppIconView(app: app, rendered: rendered, isMissing: iconIsMissing,
                        hovering: hovering, baseSide: DeckGridSize(zoom: zoom).iconSide)
        }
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

/// One grey cell of the loading skeleton: no words of its own — the one
/// "Loading apps…" line sits above the grid (DECK-8).
struct PlaceholderCell: View {
    var zoom: CGFloat = 1

    var body: some View {
        DeckCellLayout(zoom: zoom) {
            RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.quaternary)
            Color.clear
        }
    }
}

/// A help tag only when there is one to show (a truncated app name, DECK-3):
/// `.help("")` would still arm an empty tooltip.
private struct DeckCellHelp: ViewModifier {
    let help: String?

    func body(content: Content) -> some View {
        if let help {
            content.help(help)
        } else {
            content
        }
    }
}

/// The same rule for a menu item: the ninth pin's disabled row carries the
/// reason as its help tag and VoiceOver hint (DECK-28); every other row has
/// none.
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
