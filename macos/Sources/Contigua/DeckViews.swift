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

struct WelcomeView: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        VStack(spacing: 24) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 8) {
                Text("Contigua").font(.largeTitle.bold())
                Text("Your Android apps, on your Mac.").font(.title3).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                step("iphone.and.arrow.forward") { Text("Install Contigua on your phone") }
                step("bolt.badge.checkmark") {
                    HStack(spacing: 8) {
                        Text("Start Shizuku")
                        SwiftUI.Link("How?", destination: URL(string: "https://shizuku.rikka.app/guide/setup/")!)
                            .font(.callout)
                    }
                }
                step("wifi") { Text("Be on the same Wi-Fi") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                controller.markWelcomeSeen()
            } label: {
                Text("Find my phone").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(32)
        .frame(width: 440)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step<Content: View>(_ symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        Label {
            content().font(.body)
        } icon: {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
        }
    }
}

// MARK: - Nearby

struct NearbyView: View {
    @Environment(ConnectionController.self) private var controller
    @State private var showSearching = false
    var isSheet = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Nearby").font(.headline)
                Spacer()
                if isSheet {
                    Button("Done") { controller.sheet = nil }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(16)
            // #384: discovery and the code are the one way to pair; no
            // footer offers another.
            content
                .padding(.bottom, 16)
        }
        .task {
            try? await Task.sleep(for: .seconds(0.4))
            showSearching = true
        }
    }

    @ViewBuilder
    private var content: some View {
        let phones = controller.nearby
        if let target = controller.addPhoneTarget {
            // PAIR-33: Pair Again for a phone that is not in range opens this
            // sheet already pointed at it; its row is marked when it appears.
            Text("Pairing again with \(controller.displayName(for: target)).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if phones.isEmpty {
            VStack(spacing: 8) {
                if controller.browseDenied {
                    Image(systemName: "network.slash").font(.title).foregroundStyle(.secondary)
                    Text("Contigua needs Local Network access.").font(.body).foregroundStyle(.secondary)
                    Text("Open System Settings → Privacy & Security → Local Network.")
                        .font(.callout).foregroundStyle(.tertiary)
                    Button("Open Settings") { Banner.openLocalNetworkSettings() }.buttonStyle(.glass)
                    if let advice = Banner.localNetworkSigningAdvice(for: controller.signingCapabilities.signing) {
                        Text(advice)
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(SigningFeatureCapabilities.localNetworkTooltip)
                        SigningGuideLink(font: .callout)
                    }
                } else if showSearching {
                    ProgressView().controlSize(.small)
                    Text("Looking for phones on this network…").font(.body).foregroundStyle(.secondary)
                    Text(controller.searchedLong ? "Still nothing? Check that your phone is on the same Wi-Fi."
                                                 : "Make sure Contigua is open on your phone.")
                        .font(.callout).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .multilineTextAlignment(.center)
            .transition(.opacity)
        } else {
            ScrollView {
                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        ForEach(phones) { phone in NearbyRow(phone: phone) }
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct NearbyRow: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let phone: NearbyPhone

    private var pairable: Bool { !phone.remembered || phone.needsPairing }
    private var targeted: Bool { controller.addPhoneTarget?.id == phone.id }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone.gen3").font(.system(size: 22)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(controller.displayName(for: phone.ref)).font(.body)
                if !phone.ref.model.isEmpty { Text(phone.ref.model).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer()
            if pairable {
                if phone.needsPairing { Text(PairAgainCopy.banner).font(.subheadline).foregroundStyle(.orange) }
                Button(PairAgainCopy.sheetButton(needsPairing: phone.needsPairing)) { controller.pair(phone) }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
            } else {
                Text("Paired").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(minHeight: 52)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(targeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator),
                          lineWidth: targeted ? 2 : 1))
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { if pairable { controller.pair(phone) } }
        .transition(deckRowTransition(reduceMotion: Motion.reduce(system: systemReduceMotion)))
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
                    Image(systemName: "arrow.down.app").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ApkInstallText.line(installer.phase) ?? "").font(.callout)
                            .monospacedDigit()
                        ProgressView(value: fraction).progressViewStyle(.linear)
                    }
                case .finished(let text, let ok):
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(ok ? .green : .orange)
                    Text(text).font(.callout)
                }
                Spacer(minLength: 8)
                if installer.isBusy {
                    Button("Cancel") { installer.cancel() }.buttonStyle(.glass).controlSize(.small)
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
                    .foregroundStyle(.secondary)
            }
            // A second install's refusal sits in this card's own caption line,
            // so nothing jumps and no second card opens (FILES-15).
            if installer.isBusy, let notice = installer.busyNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

struct BannerView: View {
    @Environment(ConnectionController.self) private var controller
    let banner: Banner

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.text).font(.callout)
                if let detail = banner.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .help(banner.showsSigningGuide ? SigningFeatureCapabilities.localNetworkTooltip : "")
                }
                if banner.showsSigningGuide {
                    SigningGuideLink(font: .caption)
                }
                if let lastSeen = banner.lastSeen {
                    Text(LastSeen.line(lastSeen)).font(.caption).foregroundStyle(.secondary)
                }
                if let until = banner.countdownUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Pairing.remaining(until: until, at: context.date)
                        Text(PairingCopy.countdown(seconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            if let title = banner.actionTitle {
                if banner.action == .pairAgain {
                    Button(title, action: perform).buttonStyle(.glassProminent).controlSize(.small)
                } else {
                    Button(title, action: perform).buttonStyle(.glass).controlSize(.small)
                }
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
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
        PhonePanelView(
            state: PhoneControlsState(controller: controller),
            actions: PhoneControlsActions(controller: controller) { DeckWindow.show() },
        )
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

    /// The page's sections (DECK-26). While searching the sections collapse to
    /// the results alone; with no window and no pin this is one All Apps
    /// section without a header, exactly the grid the Deck had before.
    private func sections(for query: String) -> [DeckSection] {
        DeckPage.sections(apps: controller.apps, query: query,
                          openPkgs: controller.deckOpenPkgs,
                          pinnedPkgs: controller.deckPins)
    }

    private var sections: [DeckSection] { sections(for: query) }

    var body: some View {
        // [DECK-36] Read once: the section and its animation see one value.
        let agentRows = controller.deckAgentRows
        VStack(spacing: 0) {
            if let banner = controller.banner {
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
            AppGrid(sections: sections, query: query, navigator: navigator)
                .opacity(controller.presentation.deckInteractive ? 1 : 0.5)
                .allowsHitTesting(controller.presentation.deckInteractive)
                .disabled(!controller.presentation.deckInteractive)
                .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                           value: controller.presentation.deckInteractive)
        }
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.banner)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.apkInstaller.phase)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.filesDomain.needsSwitch)
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: agentRows)
        .navigationTitle(DeckTitle.isMenu(phoneCount: controller.rememberedPhones.count)
                         ? "" : controller.activePhone.map { controller.displayName(for: $0) } ?? "Contigua")
        .searchable(text: $query, placement: .toolbar, prompt: "Search apps")
        .searchFocused($searchFocused)
        .toolbar {
            // The header packs into two groups at any width: the traffic
            // lights, the connection chip and the title on the left; the
            // actions on the right. .status would float the chip in the
            // middle of the toolbar on macOS (docs/DESIGN.md "Deck").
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
        .onAppear {
            searchFocused = true
            navigator.install(controller: controller,
                              cells: { DeckPage.cells(self.sections) },
                              rows: { columns in DeckPage.rows(self.sections, columns: columns) },
                              clearQuery: { query = "" },
                              hasQuery: { !query.isEmpty },
                              setZoom: { action in
                                  let store = Profile.active.defaults
                                  let next = DeckZoom.applied(action, to: DeckZoom.stored(in: store))
                                  store.set(Double(next), forKey: DeckZoom.key)
                              })
        }
        .onDisappear { navigator.uninstall() }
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

/// The A–Z rail on the Deck's trailing edge (docs/design/mac-redesign.md
/// §3.3): one letter per app section, `#` for digits and symbols, and the
/// letter at the top of the grid in the accent colour. Pure, so the tests pin
/// the first index per letter and the letter a scroll offset lands on.
enum DeckRail {
    static let minimumApps = 30
    static let letters: [String] = (65...90).map { String(UnicodeScalar($0)!) } + ["#"]
    /// R1's one letter's hit target: 20 pt, the AGENTS minimum.
    static let pitch: CGFloat = 20
    /// The rail's full height at R1's pitch; shorter windows condense it
    /// (every other or every third letter) rather than shrink the targets.
    static let minimumHeight = CGFloat(letters.count) * pitch
    /// The condensed heights: 14 slots (every other letter) and 9 (every
    /// third). Both keep 20 pt targets.
    static let compactTwoHeight = CGFloat((letters.count + 1) / 2) * pitch
    static let compactThreeHeight = CGFloat((letters.count + 2) / 3) * pitch

    /// One rail slot: the first letter's index and how many letters it covers.
    struct Slot: Equatable {
        let first: Int
        let count: Int
    }

    struct Entry: Equatable {
        let letter: String
        /// The first app under this letter; nil draws the letter dimmed.
        let index: Int?
    }

    /// The letter a label files under: its first letter A–Z (accents fold),
    /// or `#` for a digit or symbol.
    static func letter(for label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "#" }
        let folded = String(first)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .uppercased()
        return folded.count == 1 && folded >= "A" && folded <= "Z" ? folded : "#"
    }

    /// One entry per drawn letter, in rail order, with its first app's index.
    static func entries(for apps: [AppInfo]) -> [Entry] {
        var first: [String: Int] = [:]
        for (index, app) in apps.enumerated() {
            let letter = letter(for: app.displayLabel)
            if first[letter] == nil { first[letter] = index }
        }
        return letters.map { Entry(letter: $0, index: first[$0]) }
    }

    /// The app a click on `letter` scrolls to: its own first app, or the next
    /// letter that has apps (dimmed letters skip forward).
    static func target(for letter: String, in entries: [Entry]) -> Int? {
        guard let start = entries.firstIndex(where: { $0.letter == letter }) else { return nil }
        return entries[start...].first { $0.index != nil }?.index
    }

    /// The first app in the row at the viewport's top. The row above may still
    /// reach into the viewport across the gutter: that makes it the current one.
    static func topIndex(offset: CGFloat?, apps: [AppInfo], zoom: CGFloat, width: CGFloat) -> Int? {
        guard !apps.isEmpty else { return nil }
        let metrics = DeckGridSize(zoom: zoom)
        let columns = DeckWide.block(width: width, metrics: metrics).columns
        let pitch = metrics.cellHeight + metrics.rowSpacing
        let top = max(offset ?? 0, 0)
        let row = max(0, Int(floor((top - metrics.verticalInset - metrics.cellHeight) / pitch)) + 1)
        return min(row * columns, apps.count - 1)
    }

    /// The letter the scroll position is in.
    static func currentLetter(offset: CGFloat?, apps: [AppInfo], zoom: CGFloat,
                              width: CGFloat) -> String? {
        guard let index = topIndex(offset: offset, apps: apps, zoom: zoom, width: width) else {
            return nil
        }
        let columns = DeckWide.block(width: width, metrics: DeckGridSize(zoom: zoom)).columns
        return rowLetter(rowStart: index, apps: apps, columns: columns)
    }

    /// The rail is only useful on a full grid, and it gives way to search. A
    /// window too short for `minimumHeight` hides it through `ViewThatFits`,
    /// so a letter's 20 pt target is never shrunk or clipped.
    static func shows(count: Int, query: String) -> Bool {
        query.isEmpty && count >= minimumApps
    }

    /// The first app in the row that holds `index`.
    static func rowStart(containing index: Int, columns: Int) -> Int {
        guard columns > 0 else { return 0 }
        return max(index, 0) / columns * columns
    }

    /// The letter the rail accents for the row that starts at `rowStart`: the
    /// last section start inside that row, else the row's first tile. A row
    /// that flows from Slack into Telegram accents Telegram, so a jump to T
    /// reads T even though S fills most of the row (round 2).
    static func rowLetter(rowStart: Int, apps: [AppInfo], columns: Int) -> String? {
        guard apps.indices.contains(rowStart) else { return nil }
        let width = max(columns, 1)
        let end = min(rowStart + width, apps.count)
        var last: String?
        for index in rowStart..<end {
            let current = letter(for: apps[index].displayLabel)
            if index == rowStart || current != letter(for: apps[index - 1].displayLabel) {
                last = current
            }
        }
        return last
    }

    /// The letter a rail pick lands on: the clicked letter's own first app, or
    /// the letter it skips forward to when the clicked letter has no apps.
    ///
    /// The accent, not the row the app sits in: rows do not start at letter
    /// boundaries, so the row's letter is often another letter (an I app can
    /// share a row that starts with H and holds J).
    static func pick(_ letter: String, in apps: [AppInfo]) -> Pick? {
        let entries = entries(for: apps)
        guard let index = target(for: letter, in: entries), apps.indices.contains(index) else {
            return nil
        }
        return Pick(letter: self.letter(for: apps[index].displayLabel), index: index)
    }

    /// The letter a pointer on `letter` lights in All Apps (DECK-32): its own,
    /// or the next letter with apps — the same letter its jump lands on, so an
    /// empty letter never lights nothing while the accent moves forward. nil
    /// when no letter from here on has an app (the jump goes nowhere).
    static func landedLetter(for letter: String, in entries: [Entry]) -> String? {
        guard let start = entries.firstIndex(where: { $0.letter == letter }) else { return nil }
        return entries[start...].first { $0.index != nil }?.letter
    }

    struct Pick: Equatable {
        /// The letter the jump lands on; an empty click forwards to this one.
        let letter: String
        /// The app the jump scrolls to.
        let index: Int
    }

    /// The letter at `y` in a column `height` tall; the letters share it evenly.
    static func letter(atY y: CGFloat, height: CGFloat, entries: [Entry]) -> String? {
        guard height > 0, !entries.isEmpty else { return nil }
        let fraction = min(max(y / height, 0), 0.999_999)
        return entries[Int(fraction * CGFloat(entries.count))].letter
    }

    /// The rail's slots at `height`: all 27 at 540 pt, every other letter at
    /// 280 pt, every third at 180 pt, and nothing below 8 slots. A slot's
    /// letters split its 20 pt row evenly, so a click at any y still lands on
    /// a real letter.
    static func slots(forHeight height: CGFloat) -> [Slot]? {
        guard height > 0 else { return nil }
        let capacity = Int((height / pitch).rounded(.down))
        guard capacity >= 8 else { return nil }
        let stride = max(1, (letters.count + capacity - 1) / capacity)
        guard (letters.count + stride - 1) / stride >= 8 else { return nil }
        var slots: [Slot] = []
        var first = 0
        while first < letters.count {
            let count = min(stride, letters.count - first)
            slots.append(Slot(first: first, count: count))
            first += count
        }
        return slots
    }

    /// The real letter under `y` in the condensed column.
    static func letter(atY y: CGFloat, slots: [Slot]) -> String? {
        guard !slots.isEmpty else { return nil }
        let top = CGFloat(slots.count) * pitch
        let clamped = min(max(y, 0), top - 0.0001)
        let slotIndex = min(Int(clamped / pitch), slots.count - 1)
        let slot = slots[slotIndex]
        let within = clamped - CGFloat(slotIndex) * pitch
        let band = min(slot.count - 1, max(0, Int(within / pitch * CGFloat(slot.count))))
        return letters[slot.first + band]
    }
}

/// DECK-7's accent state: which letter the rail lights. At rest it is the top
/// row's letter. A rail click or drag holds the letter the jump lands on —
/// rows do not start at letter boundaries, and the grid's last screenful
/// cannot bring its row to the top, so the row's letter is often not the
/// clicked one. The pick lasts until the grid scrolls by other means (the
/// wheel, the trackpad, the scroll bar or the keys), or another pick replaces
/// it; then the top row's letter is back.
///
/// The machine is pure: the view feeds it the pick and every scroll position
/// and draws the letter it returns. The jump's own animated scroll is
/// `jumping` — it settles only when the target's row is the top one, or the
/// grid reaches its end with the target row still below (the last
/// screenful) — so it never reads as the person's own scroll.
enum RailAccent: Equatable {
    /// No pick: the accent follows the row at the top.
    case topRow
    /// A pick's jump is running toward the app at `target`, from the top row
    /// `fromTop` (nil before the grid reported a position); the accent is the
    /// `letter` it will land on. `landing` is the offset the scroll will
    /// settle at, so a frame that merely crosses the target row's gutter is
    /// not mistaken for the landing.
    case jumping(letter: String, target: Int, fromTop: Int?, landing: CGFloat)
    /// The jump landed at `landingOffset`; the accent stays `letter` until the
    /// grid moves away from that offset.
    case picked(letter: String, landingOffset: CGFloat)

    enum Event: Equatable {
        /// A rail click or drag: the letter it picks, the app it aims at, the
        /// top row the jump starts from and the offset it will settle at.
        case pick(letter: String, target: Int, fromTop: Int?, landing: CGFloat)
        /// A scroll position: the first app of the top row, the content
        /// offset, the drawn columns and the furthest offset the grid reaches.
        case scroll(top: Int, offset: CGFloat, columns: Int, maxOffset: CGFloat)
    }

    /// The jump's last animated frame lands within this many points of the
    /// recorded offset; a person's scroll moves further than this.
    static let landingTolerance: CGFloat = 1

    static func reduce(_ state: RailAccent, _ event: Event) -> RailAccent {
        switch (state, event) {
        case (_, .pick(let letter, let target, let fromTop, let landing)):
            return .jumping(letter: letter, target: target, fromTop: fromTop,
                            landing: landing)
        case (.topRow, .scroll):
            return .topRow
        case (.jumping(let letter, let target, let fromTop, let landing),
              .scroll(let top, let offset, let columns, let maxOffset)):
            let row = DeckRail.rowStart(containing: target, columns: columns)
            // The landing is where the scroll settles: the target row's top,
            // or the grid's end when that row cannot reach it. The gutter
            // makes `top == row` true a few points early (the row above still
            // shows), so the row alone is not the landing.
            if abs(offset - landing) <= landingTolerance {
                return .picked(letter: letter, landingOffset: landing)
            }
            if maxOffset > 0, landing > maxOffset - landingTolerance,
               offset >= maxOffset - landingTolerance {
                return .picked(letter: letter, landingOffset: maxOffset)
            }
            // A frame past the landing inside the target's row is the
            // animation's own overshoot; past the row, it is the person's.
            // The direction is the offset's, not the row index's: a pick on
            // the top row whose landing is below the sections still animates
            // down, and its start offset is not an overshoot.
            if top == row {
                let downward = offset < landing
                if downward ? offset > landing + landingTolerance
                    : offset < landing - landingTolerance {
                    return .picked(letter: letter, landingOffset: landing)
                }
            }
            if let fromTop, fromTop != row {
                if fromTop < row {
                    // Off the jump's path (above where it started, or past
                    // the target's row): the person scrolled instead.
                    if top < fromTop || top > row { return .topRow }
                } else if top > fromTop || top < row {
                    // An upward jump: the person scrolled below where it
                    // started, or above the target's row.
                    return .topRow
                }
            }
            return state
        case (.picked(let letter, let landingOffset), .scroll(_, let offset, _, _)):
            // The jump's own last frames stay within the tolerance; anything
            // further is the person's wheel, trackpad, scroll bar or keys.
            return abs(offset - landingOffset) <= landingTolerance
                ? state : .topRow
        }
    }

    /// The letter to draw: a held pick, else the top row's.
    func letter(topRow: String?) -> String? {
        switch self {
        case .topRow: return topRow
        case .jumping(let letter, _, _, _), .picked(let letter, _): return letter
        }
    }

    /// The state's name, for the transition log.
    var name: String {
        switch self {
        case .topRow: return "topRow"
        case .jumping: return "jumping"
        case .picked: return "picked"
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

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var controller: ConnectionController?
    @ObservationIgnored private var cells: () -> [DeckPageCell] = { [] }
    @ObservationIgnored private var rows: (Int) -> [[DeckPageCell]] = { _ in [] }
    @ObservationIgnored private var clearQuery: () -> Void = {}
    @ObservationIgnored private var hasQuery: () -> Bool = { false }
    /// ⌘+/⌘−/⌘0 on the Deck: the action to apply to the profile's choice.
    @ObservationIgnored private var setZoom: (DeckKeyZoom.Action) -> Void = { _ in }

    func install(controller: ConnectionController, cells: @escaping () -> [DeckPageCell],
                 rows: @escaping (Int) -> [[DeckPageCell]],
                 clearQuery: @escaping () -> Void, hasQuery: @escaping () -> Bool,
                 setZoom: @escaping (DeckKeyZoom.Action) -> Void = { _ in }) {
        self.controller = controller
        self.cells = cells
        self.rows = rows
        self.clearQuery = clearQuery
        self.hasQuery = hasQuery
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
        guard flags.intersection([.command, .control, .option]).isEmpty else { return false }
        let list = cells()
        switch keyCode {
        case 36, 76: // Return
            guard let target = list.first(where: { $0.id == selection }) ?? list.first else { return false }
            controller.openApp(target.app)
            return true
        case 53: // Esc
            guard hasQuery() else { return false }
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
    /// Effective Reduce Motion: the system's, unless `--debug-motion full` (a
    /// test hook) turns it off; Motion holds the one rule.
    private var reduceMotion: Bool { Motion.reduce(system: systemReduceMotion) }
    /// The letter at the top of the grid, and the last scroll position that
    /// produced it (the rail's accent and the e2e's landing proof).
    @State private var currentLetter: String?
    @State private var scrollBox = RailScrollBox()
    /// DECK-7's accent, and the pending rail jump inside it: a pick holds its
    /// landed letter until the grid scrolls by other means.
    @State private var railAccent: RailAccent = .topRow

    var body: some View {
        #if PD_TEST_HOOKS
        // The e2e's pointer-move proof counts grid bodies (deckbodycount); a
        // count that moves is the regression, so the call sits here, not in a
        // child the pointer could invalidate. PD_GRID_CHANGES names what
        // changed, for the one run that has to explain a count.
        if ProcessInfo.processInfo.environment["PD_GRID_CHANGES"] != nil {
            let _ = Self._printChanges()
        }
        DeckGridProbe.noteBody()
        #endif
        return ScrollViewReader { proxy in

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
                // The hover is measured from the rail's leading edge, at a y
                // in the rail's own space, so a hover point needs the
                // container's size. Written only on a change, and only the
                // rail reads it.
                RailPointerModel.shared.noteContainerSize(outer.size)
                RailPointerModel.shared.noteZoom(zoom)
                // Arrow keys move by the drawn columns. The drawn layout comes
                // from the layout pass itself (DeckGridLayout); this is only
                // the keyboard's copy of the same number and no view reads it.
                let current = DeckGridSize(zoom: zoom)
                navigator.columns = DeckWide.block(width: outer.width, metrics: current).columns
                DeckGridProbe.reportGeometry(zoom: zoom, viewport: outer.width)
            }
            // The rail's current letter follows the scroll position. Only a
            // scroll is read here; the grid's layout never sees this value.
            // The notification comes on the writer's thread; the state is the
            // main actor's.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: RunLoop.main)) { _ in
                let stored = DeckZoom.stored(in: Profile.active.defaults)
                if stored != zoom { zoom = stored }
            }
            // The rail's room follows the zoom: ⌘+ moves the last column right.
            .onChange(of: zoom, initial: true) { _, zoom in
                RailPointerModel.shared.noteZoom(zoom)
            }
            // [DECK-32] A person's wheel or trackpad scroll ends a click's
            // emphasis at once. The jump's own `scrollTo` animation reports
            // `.animating`, never a person's scroll, so the press that starts
            // a jump keeps its emphasis; the accent's frames are not consulted.
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating {
                    RailEmphasisModel.shared.end(reduceMotion: reduceMotion)
                }
            }
            .onScrollGeometryChange(for: RailScroll.self) { geometry in
                RailScroll(offset: geometry.visibleRect.minY + geometry.contentInsets.top,
                           width: geometry.containerSize.width,
                           // The grid's end is its content height minus the
                           // viewport: what the scroll bar stops at, and the
                           // offset a jump to the last screenful lands on.
                           maxOffset: max(0, geometry.contentSize.height
                                              + geometry.contentInsets.bottom
                                              - geometry.containerSize.height))
            } action: { _, scroll in
                follow(scroll)
            }
            .overlay {
                if railShown {
                    // R1 sits inside the content inset, left of the scroller,
                    // beside the grid's right edge: the block's own place, from
                    // the width this pass draws (a stored one would lag a
                    // resize and sit over the last column).
                    DeckRailLayout(zoom: zoom) {
                        DeckIndexRail(entries: railEntries, counts: railCounts,
                                      current: currentLetter ?? firstRailLetter,
                                      pointerRequest: controller.deckRailPointerRequest) { letter in
                            scroll(to: letter, proxy: proxy)
                        }
                    }
                    // The magnified rail may draw past its rest rows (the
                    // ends extend from the pointer); the clip is the content
                    // inset, so nothing lands under the toolbar or over the
                    // grid.
                    .clipped()
                }
            }
            // The pointer is tracked on the grid's container, so the approach
            // zone covers the grid plus the rail. Tracking only: the zone never
            // takes a click or a hover from the last icon column.
            .onContinuousHover { phase in trackRail(phase) }
            // [DECK-32] The rail disappearing (a search, a short grid) ends the
            // emphasis even if the pointer's leave never arrives; the results
            // are never drawn dimmed. A zoom change and the page going offline
            // end it the same way, and a person's wheel/trackpad scroll ends it
            // in `onScrollPhaseChange`.
            .onChange(of: railShown) { _, shown in
                if !shown { RailEmphasisModel.shared.end(reduceMotion: reduceMotion) }
            }
            .onChange(of: zoom) { _, _ in
                RailEmphasisModel.shared.end(reduceMotion: reduceMotion)
            }
            .onChange(of: controller.presentation.deckInteractive) { _, interactive in
                if !interactive { RailEmphasisModel.shared.end(reduceMotion: reduceMotion) }
            }
            .onChange(of: navigator.selection) { _, pkg in
                if let pkg {
                    withAnimation(Motion.animation(.smooth(duration: 0.15),
                                                   system: systemReduceMotion)) {
                        proxy.scrollTo(pkg)
                    }
                }
            }
            // The e2e cannot point in a quiet run: its `deck-rail` verb asks
            // for the same scroll the rail's own click runs.
            .onChange(of: controller.deckRailRequest) { _, request in
                if let request { scroll(to: request.letter, proxy: proxy) }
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
                                 railShown: railShown,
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

    /// The rail's own condition (DECK-7): empty search and a full grid. The
    /// emphasis follows it, so a search never shows a dimmed result (DECK-32).
    private var railShown: Bool { DeckRail.shows(count: cells.count, query: query) }

    /// What All Apps draws: one cell per launch target, never two cells with
    /// the same id (a phone can repeat an entry; SwiftUI draws a repeated id as
    /// an empty slot). The order All Apps carries is by name (DECK-26).
    private var allApps: [AppInfo] { sections.first { $0.kind == .allApps }?.apps ?? [] }

    private var cells: [DeckCell] { AppGrid.entries(allApps) }

    /// The rail follows All Apps, so its indexes are that section's.
    private var cellApps: [AppInfo] { cells.map(\.app) }
    private var railEntries: [DeckRail.Entry] { DeckRail.entries(for: cellApps) }
    private var firstRailLetter: String? { railEntries.first { $0.index != nil }?.letter }

    /// Apps per letter, for R1's hover tag.
    private var railCounts: [String: Int] {
        cellApps.reduce(into: [:]) { counts, app in
            counts[DeckRail.letter(for: app.displayLabel), default: 0] += 1
        }
    }

    /// Where the All Apps grid's own coordinate space begins, from the page the
    /// width draws: the rail's row mapping counts from the grid's 24 pt inset,
    /// so the scroll offset is reduced by this (DECK-7/26). Zero when All Apps
    /// is the only section — today's grid.
    private func gridOrigin(width: CGFloat) -> CGFloat {
        DeckPageLayout(width: width, metrics: DeckGridSize(zoom: zoom),
                       sections: sections).gridOrigin
    }

    /// Scroll to a rail letter: its own first app, or the next letter with apps
    /// when the letter itself is empty. The accent takes the landed letter at
    /// once, so a jump whose row shares another letter's apps lights the
    /// clicked one.
    private func scroll(to letter: String, proxy: ScrollViewProxy) {
        guard let pick = DeckRail.pick(letter, in: cellApps),
              cells.indices.contains(pick.index) else { return }
        let fromTop = scrollBox.lastTop ?? currentTop
        let landing = landingOffset(forAllApps: pick.index)
        let picked = RailAccent.reduce(railAccent, .pick(letter: pick.letter, target: pick.index,
                                                         fromTop: fromTop, landing: landing))
        if picked != railAccent {
            Log.app.debug("rail accent: \(railAccent.name, privacy: .public) --pick--> \(picked.name, privacy: .public)") // log-ok: the machine's closed state names, never a value
        }
        railAccent = picked
        DeckGridProbe.reportRailPick(letter: letter, index: pick.index)
        // [CONV-MAC-22] The jump's scroll is a move; Reduce Motion lands at
        // once, and the accent's own landing rule is the same either way.
        withAnimation(Motion.animation(.smooth(duration: 0.15), system: systemReduceMotion)) {
            proxy.scrollTo(DeckPageCell(section: .allApps, app: cellApps[pick.index]).id, anchor: .top)
        }
        // A target already on screen scrolls nowhere, so no geometry change
        // follows: report the landing from the position we have.
        if let last = scrollBox.last { follow(last) }
    }

    /// Where a jump to All Apps `index` settles: the cell's top in the grid's
    /// own offset space, or the grid's end when that row cannot reach the top
    /// (the last screenful). The page layout is the same one the width draws,
    /// so the offset matches the scroll's own.
    private func landingOffset(forAllApps index: Int) -> CGFloat {
        guard let last = scrollBox.last else { return 0 }
        let page = DeckPageLayout(width: last.width, metrics: DeckGridSize(zoom: zoom),
                                  sections: sections)
        guard let section = sections.firstIndex(where: { $0.kind == .allApps }),
              page.cells.indices.contains(section),
              page.cells[section].indices.contains(index) else { return 0 }
        let cellTop = page.cells[section][index].minY - page.gridOrigin
        let maxOffset = max(0, last.maxOffset - page.gridOrigin)
        return min(cellTop, maxOffset)
    }

    /// The first app of the row at the last scroll position.
    private var currentTop: Int? {
        guard let last = scrollBox.last else { return nil }
        return DeckRail.topIndex(offset: last.offset - gridOrigin(width: last.width),
                                 apps: cellApps, zoom: zoom, width: last.width)
    }

    /// The accent and the pending jump at a scroll position. A jump is in
    /// flight until its row is the top one (or, for a jump down, the grid
    /// reaches its end with the row still below); then the accent holds the
    /// pick until a scroll by other means moves away from where it landed.
    private func follow(_ scroll: RailScroll) {
        scrollBox.last = scroll
        let apps = cellApps
        let origin = gridOrigin(width: scroll.width)
        let offset = scroll.offset - origin
        let maxOffset = max(0, scroll.maxOffset - origin)
        guard let top = DeckRail.topIndex(offset: offset, apps: apps,
                                          zoom: zoom, width: scroll.width) else {
            railAccent = .topRow
            if currentLetter != nil { currentLetter = nil }
            return
        }
        let columns = DeckWide.block(width: scroll.width,
                                     metrics: DeckGridSize(zoom: zoom)).columns
        let before = railAccent
        railAccent = RailAccent.reduce(before, .scroll(top: top, offset: offset,
                                                       columns: columns,
                                                       maxOffset: maxOffset))
        if railAccent != before {
            Log.app.debug("rail accent: \(before.name, privacy: .public) --scroll--> \(railAccent.name, privacy: .public)") // log-ok: the machine's closed state names, never a value
        }
        if case .jumping = before, case .picked = railAccent {
            DeckGridProbe.reportRailTop(
                letter: DeckRail.letter(for: apps[top].displayLabel), index: top)
        }
        let topLetter = DeckRail.rowLetter(rowStart: top, apps: apps, columns: columns)
        let letter = railAccent.letter(topRow: topLetter)
        let topMoved = scrollBox.lastTop != top
        scrollBox.lastTop = top
        if letter != currentLetter || railAccent != before || topMoved {
            currentLetter = letter
            DeckGridProbe.reportRailAccent(letter: letter, topRow: topLetter, top: top,
                                           columns: columns, state: railAccent.name,
                                           offset: offset, maxOffset: maxOffset)
        }
    }

    /// The container hover, reduced to where the pointer is relative to the
    /// rail: a signed `x` from its leading edge, and its y in the rail.
    private func trackRail(_ phase: HoverPhase) {
        let model = RailPointerModel.shared
        guard DeckRail.shows(count: cells.count, query: query) else {
            model.leave(reduceMotion: reduceMotion)
            return
        }
        switch phase {
        case .active(let point):
            // Before the first layout there is no container size to measure
            // against; the next hover point corrects it.
            guard model.containerSize.width > 0 else { return }
            // The rail is centred vertically in the container and drawn at the
            // fitted pitch, so the hover's point is reduced to its own space in
            // one place (RailHover.point), not with the nominal 20 pt.
            let fit = model.railFit ?? (count: model.slots.count, pitch: DeckRail.pitch)
            let width = model.containerSize.width
            let block = DeckWide.block(width: width,
                                       metrics: DeckGridSize(zoom: zoom))
            let rail = RailHover.point(hover: point, container: model.containerSize, fit: fit,
                                       trailing: block.railTrailingSpace)
            model.track(x: rail.x, y: rail.y, reduceMotion: reduceMotion)
        case .ended:
            model.leave(reduceMotion: reduceMotion)
        }
    }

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

/// The scroll position the rail reads: the content's visible top (the scroll
/// view has a toolbar inset above the grid) and the viewport width the letter
/// mapping needs. A value type so `onScrollGeometryChange` only calls back when
/// one of them changes.
private struct RailScroll: Equatable {
    var offset: CGFloat
    var width: CGFloat
    /// The furthest `offset` the grid reaches: the last screenful cannot bring
    /// its row to the top, so a jump there lands at this end.
    var maxOffset: CGFloat
}

/// The last scroll position for the rail's already-visible case. A reference
/// box, not @State: a resize changes the geometry every frame and must not
/// invalidate the grid's body (the e2e drag p95 is measured on exactly that).
private final class RailScrollBox {
    var last: RailScroll?
    /// The first app of the row at `last`: a pick's jump starts from here.
    var lastTop: Int?
}

/// Dock-style magnification (R1): the letter under the pointer swells to
/// about 2× and its neighbours taper to 1× over three letters. It depends on
/// the vertical distance only; Reduce Motion keeps every letter at its rest
/// size (CONV-MAC-22).
enum RailFisheye {
    static let maxScale: CGFloat = 2.2
    static let reach: CGFloat = 3

    /// `distance` is in letters from the pointer.
    static func scale(distance: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 1 }
        let t = max(0, 1 - abs(distance) / reach)
        return 1 + (maxScale - 1) * t * t * (3 - 2 * t)
    }
}

/// Where the rail is on screen, for a visible VM run's real pointer
/// (`control deckrailpoint LETTER PATH`). The anchor is a zero-size view at the
/// rail's top-left; its window position plus the 20 pt pitch gives each letter's
/// centre in Quartz coordinates.
@MainActor
enum DeckRailPoint {
    static weak var anchor: NSView?

    /// The rail's top-left in window points, in Quartz screen points, and the
    /// window's backing scale (`deckrailanchor`): a visible run puts the pointer
    /// on the drawn slot's centre (`deckrailslots`) and crops the shot at the
    /// same place without assuming the display's scale.
    static func anchorPoint(to path: String) -> Bool {
        guard let anchor, let window = anchor.window else { return false }
        let local = anchor.convert(anchor.bounds, to: nil)
        let screen = window.convertPoint(toScreen: NSPoint(x: local.minX, y: local.maxY))
        let top = window.screen?.frame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0
        let text = "\(local.minX) \(window.frame.height - local.maxY)"
            + " \(screen.x) \(top - screen.y) \(window.backingScaleFactor)\n"
        return (try? text.write(toFile: path, atomically: true, encoding: .utf8)) != nil
    }

    static func point(letter: String, to path: String, dx: CGFloat = 0) -> Bool {
        guard let anchor, let window = anchor.window,
              let index = DeckRail.letters.firstIndex(of: letter) else { return false }
        let pitch = RailPointerModel.shared.railFit?.pitch ?? DeckRail.pitch
        let local = anchor.convert(anchor.bounds, to: nil)
        // On the rail (dx 0) the letter's own column; otherwise dx points left
        // of the rail's leading edge, for the real pointer's approach.
        let x = local.minX + (dx == 0 ? CGFloat(13) : -dx)
        let y = local.minY - (CGFloat(index) * pitch + pitch / 2)
        let screen = window.convertPoint(toScreen: NSPoint(x: x, y: y))
        let top = window.screen?.frame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0
        let text = "\(screen.x) \(top - screen.y)\n"
        return (try? text.write(toFile: path, atomically: true, encoding: .utf8)) != nil
    }

    /// The drawn band's centre of `letter` in the rail's own coordinates, for
    /// a synthetic click (`deckrailclick`) that takes the window's own route.
    static func bandCentre(letter: String) -> CGFloat? {
        let model = RailPointerModel.shared
        guard let index = DeckRail.letters.firstIndex(of: letter),
              let slot = model.slots.firstIndex(where: {
                  index >= $0.first && index < $0.first + $0.count
              }) else { return nil }
        let pitch = model.railFit?.pitch ?? DeckRail.pitch
        let band = CGFloat(index - model.slots[slot].first)
        return CGFloat(slot) * pitch
            + (band + 0.5) / CGFloat(model.slots[slot].count) * pitch
    }

    /// A point in the rail's own coordinates (0,0 = its top-left) as a window
    /// point: the anchor's window place plus x right and y down.
    static func windowPoint(x: CGFloat, y: CGFloat) -> NSPoint? {
        guard let anchor, anchor.window != nil else { return nil }
        let local = anchor.convert(anchor.bounds, to: nil)
        return NSPoint(x: local.minX + x, y: local.minY - y)
    }
}

/// A zero-size AppKit anchor in the rail, so the debug route can read the
/// rail's real position (a SwiftUI view has no NSView of its own to ask).
private struct DeckRailAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DeckRailPoint.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DeckRailPoint.anchor = view
    }
}

/// A letter whose size follows the fisheye. A font is not itself animatable, so
/// the size is the animation's interpolated number: the ease back to rest runs
/// through this value frame by frame instead of swapping the glyph.
private struct RailLetterSize: ViewModifier, Animatable {
    var size: CGFloat
    let weight: Font.Weight

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

/// R1: the A–Z rail on the Deck's trailing edge, inside the content inset and
/// clear of the scroller. When the pointer enters the rail's column the letters
/// magnify around it, the span frozen until the pointer leaves; on the rail it
/// names its app count; clicking or dragging a letter jumps the grid; the
/// letter at the top of the grid is the accent one, and a letter with no apps
/// is dimmed.
private struct DeckIndexRail: View {
    private static let width: CGFloat = DeckWide.railWidth
    private static let tagHeight: CGFloat = 22

    let entries: [DeckRail.Entry]
    let counts: [String: Int]
    let current: String?
    /// The quiet e2e's pointer phases (`deckrailclickat` and friends): the
    /// same handler the rail's own gesture calls. A background app's SwiftUI
    /// gesture does not take a synthetic NSEvent.
    let pointerRequest: ConnectionController.DeckRailPointerRequest?
    let pick: (String) -> Void

    @State private var lastPicked: String?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { Motion.reduce(system: systemReduceMotion) }

    /// The rail this window draws, from the container height: 27 letters at the
    /// largest pitch that keeps room for the magnified end extension, 14 or 9
    /// when it condenses. Static per window size, so the pitch never jitters.
    private var fit: (count: Int, pitch: CGFloat)? { RailPointerModel.shared.railFit }
    private var pitch: CGFloat { fit?.pitch ?? DeckRail.pitch }
    /// The rail's slots: 27 at full height, 14 or 9 when the window is short.
    private var slots: [DeckRail.Slot] {
        guard let fit else { return [] }
        return DeckRail.slots(forHeight: CGFloat(fit.count) * DeckRail.pitch) ?? []
    }
    private var height: CGFloat { CGFloat(slots.count) * pitch }
    private var currentIndex: Int? { current.flatMap(DeckRail.letters.firstIndex(of:)) }
    private var currentLetter: String? { currentIndex.map { DeckRail.letters[$0] } }
    /// The one pointer state; only the rail reads it, so a pointer over the
    /// grid never invalidates the grid's body.
    private var pointer: RailPointer { RailPointerModel.shared.state }
    /// The frozen span and the pointer inside it, while the pointer is on the
    /// rail.
    private var frozen: (span: RailLayout.Span, y: CGFloat)? { pointer.frozen }

    /// The window's room for the arc: how far a magnified letter may reach left
    /// before it comes within the clearance to the last column's cell.
    private var arcRoom: CGFloat { RailPointerModel.shared.arcRoom }
    /// The drawn letter's leftward offset: only a magnified letter reaches.
    private func arcOffset(_ scale: CGFloat) -> CGFloat {
        RailArc.offset(scale: scale, reduceMotion: reduceMotion, room: arcRoom)
    }
    /// How far the rail's hit area grows left while it is magnified: the room,
    /// which keeps the clearance to the last icon column's cell at the Deck's
    /// zoom.
    private var hitGrowth: CGFloat {
        guard frozen != nil, !reduceMotion else { return 0 }
        return RailPointerModel.shared.room
    }

    /// The fisheye centre: solve `Y(u) = y` inside the frozen span, so the
    /// drawn slot under the pointer is the centre (hit = highlight).
    private var centre: CGFloat? {
        guard let frozen else { return nil }
        return RailLayout.frozenCentre(atY: frozen.y, span: frozen.span, count: slots.count)
    }

    /// The fisheye's scale per slot: the taper around the solved centre. At
    /// rest every letter is 1, and Reduce Motion magnifies nothing.
    private var scales: [CGFloat] {
        guard let centre else { return Array(repeating: 1, count: slots.count) }
        return RailLayout.scales(count: slots.count, centre: centre,
                                 reduceMotion: reduceMotion)
    }

    /// The drawn slots: the natural rest layout, or the frozen span with its
    /// equal gaps, whose ends do not depend on the pointer.
    private var layout: [RailLayout.Slot] {
        guard let frozen else {
            return slots.indices.map { RailLayout.Slot(y: CGFloat($0) * pitch, height: pitch) }
        }
        return RailLayout.frozenSlots(scales: scales, span: frozen.span)
    }

    /// The letter drawn under `y`: hit-testing follows the drawn layout.
    private func letter(atY y: CGFloat) -> String? {
        RailLayout.letter(atY: y, in: layout, slots: slots)
    }

    /// The slot and real letter level with the pointer (the letter the drawn
    /// slot under the pointer names).
    private var hovered: (slot: Int, letter: String)? {
        guard let frozen,
              let letter = letter(atY: frozen.y),
              let letterIndex = DeckRail.letters.firstIndex(of: letter),
              let slot = slotIndex(containing: letterIndex) else { return nil }
        return (slot, letter)
    }

    var body: some View { rail }

    private var rail: some View {
        // One layout and one set of scales per body: the bisection per slot
        // would repeat the solve 27 times a frame.
        let drawn = layout
        let drawnScales = scales
        let hoveredSlot = hovered
        return ZStack(alignment: .topLeading) {
            ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
                slotView(index: index, slot: slot, box: drawn[index],
                         scale: drawnScales[index], hovered: hoveredSlot)
            }
        }
        .frame(width: Self.width, height: height, alignment: .topLeading)
        .background(alignment: .topLeading) {
            DeckRailAnchor().frame(width: 1, height: 1)
        }
        // DECK-34: the rail's letters draw in the 26 pt column, but only the
        // letters' column plus 4 pt each side takes the pointer (and the
        // arc's room left of it while magnified). The strip right of the
        // letters belongs to the grid, so the wheel and the scroller work
        // there.
        .allowsHitTesting(false)
        .overlay(alignment: .topLeading) { hitStrip }
        .overlay(alignment: .topTrailing) { helpTag }
        .onChange(of: slots, initial: true) { _, slots in
            // The forced e2e position (`deckrailenter`) resolves a letter to
            // its band with the layout the rail is actually drawing.
            RailPointerModel.shared.slots = slots
        }
        .onChange(of: pointerRequest) { _, request in
            if let request { handlePointer(request) }
        }
        // [DECK-32] The emphasis follows the button, never the hover: the
        // gesture below presses, drags and releases it. Leaving the rail with
        // the pointer does not cut a click's linger short; the model's own
        // clock ends it.
        .onDisappear {
            RailEmphasisModel.shared.end(reduceMotion: reduceMotion)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App index")
        .accessibilityValue(currentLetter ?? "")
        .accessibilityHint("Click or drag a letter to scroll to it")
    }

    private func slotIndex(containing letterIndex: Int) -> Int? {
        slots.firstIndex { letterIndex >= $0.first && letterIndex < $0.first + $0.count }
    }

    /// Feed the emphasis machine the letter a pointer on `letter` lights: the
    /// letter itself, or the next one with apps. No letter here to land on
    /// (an empty tail) lights nothing. `dragging` is the button's second and
    /// later moves: the machine sets its moved flag, so the release is a drag.
    private func pressEmphasis(_ letter: String?, dragging: Bool) {
        let model = RailEmphasisModel.shared
        guard let letter,
              let landed = DeckRail.landedLetter(for: letter, in: entries) else {
            model.end(reduceMotion: reduceMotion)
            return
        }
        if dragging {
            model.drag(pointer: letter, landed: landed, reduceMotion: reduceMotion)
        } else {
            model.press(pointer: letter, landed: landed, reduceMotion: reduceMotion)
        }
    }

    private func slotView(index: Int, slot: DeckRail.Slot, box: RailLayout.Slot,
                          scale: CGFloat, hovered: (slot: Int, letter: String)?) -> some View {
        let hoveredHere = hovered?.slot == index
        let range = slot.first..<(slot.first + slot.count)
        let containsCurrent = currentIndex.map(range.contains) ?? false
        let shown = hoveredHere ? (hovered?.letter ?? DeckRail.letters[slot.first])
            : containsCurrent ? (currentLetter ?? DeckRail.letters[slot.first])
            : DeckRail.letters[slot.first]
        let highlighted = reduceMotion && pointer.showsHelpTag && hoveredHere
        let isCurrent = shown == currentLetter
        let hasApps = range.contains { entries[$0].index != nil }
        return HStack(spacing: 0) {
            Text(shown)
                .modifier(RailLetterSize(size: 9 * scale,
                                         weight: isCurrent || highlighted ? .semibold : .regular))
            if !hoveredHere && slot.count > 1 {
                // A bullet for each skipped letter in this slot, so the
                // condensed rail still reads as the whole alphabet.
                Text(String(repeating: "•", count: slot.count - 1))
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor)
                                   : AnyShapeStyle(.secondary))
        .opacity(hasApps ? 1 : 0.35)
        // The letters stay centred in the column; only a magnified one reaches
        // left, out of the column, toward the grid.
        .frame(width: Self.width, height: box.height, alignment: .center)
        .offset(x: arcOffset(scale))
        .background(RoundedRectangle(cornerRadius: 4)
            .fill(Color.primary.opacity(highlighted ? 0.12 : 0)))
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(slot))
        .accessibilityHint("Scrolls to \(DeckRail.letters[slot.first])")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pick(DeckRail.letters[slot.first]) }
        .offset(y: box.y)
    }

    /// The hovered real letter's tag, left of the rail and centred on its slot.
    /// Hovering and dragging only: a pointer away from the rail shows no tag.
    @ViewBuilder
    private var helpTag: some View {
        if pointer.showsHelpTag, let hovered, layout.indices.contains(hovered.slot) {
            let count = counts[hovered.letter] ?? 0
            let box = layout[hovered.slot]
            // Left of the widest drawn letter (the one under the pointer), so
            // the tag never covers the arc.
            let reach = RailArc.reach(scale: scales[hovered.slot],
                                      reduceMotion: reduceMotion, room: arcRoom)
            let tagRight = Self.width - RailArc.centredLead + reach
            Text(count == 0 ? "\(hovered.letter) · no apps"
                            : "\(hovered.letter) · \(count) \(count == 1 ? "app" : "apps")")
                .font(.caption)
                .padding(.horizontal, 8)
                .frame(height: Self.tagHeight)
                .background(.regularMaterial, in: .capsule)
                .fixedSize()
                .offset(x: -(tagRight + 6),
                        y: box.y + (box.height - Self.tagHeight) / 2)
                .allowsHitTesting(false)
        }
    }

    /// "M, 3 apps" for one letter; "A to B, 12 apps" for a condensed slot.
    private func accessibilityLabel(_ slot: DeckRail.Slot) -> String {
        let letters = Array(DeckRail.letters[slot.first..<(slot.first + slot.count)])
        let count = letters.reduce(0) { $0 + (counts[$1] ?? 0) }
        let name = letters.count == 1 ? letters[0] : "\(letters[0]) to \(letters[letters.count - 1])"
        return count == 0 ? "\(name), no apps" : "\(name), \(count) apps"
    }

    /// The strip that takes the pointer (DECK-34): the letters' column plus
    /// 4 pt each side, the arc's room left while magnified, and the drawn
    /// letters' vertical span (the frozen span while magnified).
    private var hitColumn: ClosedRange<CGFloat> {
        RailHit.column(magnified: hitGrowth)
    }

    private var hitVertical: ClosedRange<CGFloat> {
        RailHit.vertical(count: slots.count, pitch: pitch, span: frozen?.span)
    }

    private var hitStrip: some View {
        Color.clear
            .frame(width: hitColumn.upperBound - hitColumn.lowerBound,
                   height: hitVertical.upperBound - hitVertical.lowerBound)
            .contentShape(.rect)
            .gesture(drag)
            .offset(x: hitColumn.lowerBound, y: hitVertical.lowerBound)
            .accessibilityHidden(true)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let model = RailPointerModel.shared
                let y = value.location.y + hitVertical.lowerBound
                let wasDragging = model.state.isDragging
                if wasDragging {
                    model.drag(y: y, reduceMotion: reduceMotion)
                } else {
                    model.press(y: y, reduceMotion: reduceMotion)
                }
                pickIfNeeded(atY: y)
                if model.state.isDragging {
                    pressEmphasis(letter(atY: y), dragging: wasDragging)
                }
            }
            .onEnded { value in
                let y = value.location.y + hitVertical.lowerBound
                // The release inside the frozen span is a click or a held
                // press; past its ends the rail is left, so the emphasis ends
                // at once rather than lingering on a letter nobody released.
                let inside = frozen.map { y >= $0.span.top && y <= $0.span.bottom } ?? false
                lastPicked = nil
                RailPointerModel.shared.release(y: y, reduceMotion: reduceMotion)
                if inside {
                    RailEmphasisModel.shared.release(reduceMotion: reduceMotion)
                } else {
                    RailEmphasisModel.shared.end(reduceMotion: reduceMotion)
                }
            }
    }

    /// The click or drag's pick, once per letter (a drag sweeps several).
    private func pickIfNeeded(atY y: CGFloat) {
        guard let letter = letter(atY: y), letter != lastPicked else { return }
        lastPicked = letter
        pick(letter)
    }

    /// One of the quiet e2e's pointer phases, through the same press, drag,
    /// release and pick the gesture runs. The hit column is the rail's own
    /// (DECK-34): a point right of the letters is not the rail's.
    private func handlePointer(_ request: ConnectionController.DeckRailPointerRequest) {
        let model = RailPointerModel.shared
        switch request.phase {
        case .hover:
            model.track(x: request.x, y: request.y, reduceMotion: reduceMotion)
        case .down:
            guard RailHit.contains(x: request.x, y: request.y,
                                   railWidth: Self.width, count: slots.count,
                                   pitch: pitch, magnified: hitGrowth,
                                   span: frozen?.span) else { return }
            model.press(y: request.y, reduceMotion: reduceMotion)
            pickIfNeeded(atY: request.y)
            if model.state.isDragging {
                pressEmphasis(letter(atY: request.y), dragging: false)
            }
        case .drag:
            model.drag(y: request.y, reduceMotion: reduceMotion)
            pickIfNeeded(atY: request.y)
            if model.state.isDragging {
                pressEmphasis(letter(atY: request.y), dragging: true)
            }
        case .up:
            let inside = frozen.map {
                request.y >= $0.span.top && request.y <= $0.span.bottom
            } ?? false
            lastPicked = nil
            model.release(y: request.y, reduceMotion: reduceMotion)
            if inside {
                RailEmphasisModel.shared.release(reduceMotion: reduceMotion)
            } else {
                RailEmphasisModel.shared.end(reduceMotion: reduceMotion)
            }
        }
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

/// The rail's place beside the grid: the block's rail column, from the width
/// the overlay is given in this pass. Placed by its trailing edge so the
/// magnified hit area's leading padding grows left without moving the letters.
struct DeckRailLayout: Layout {
    var zoom: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let block = DeckWide.block(width: bounds.width,
                                   metrics: DeckGridSize(zoom: zoom))
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.minX + block.railLeading + DeckWide.railWidth,
                                      y: bounds.midY),
                          anchor: .trailing,
                          proposal: ProposedViewSize(width: DeckWide.railWidth, height: bounds.height))
        }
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

/// [DECK-32] The rail's emphasis on one tile: the lift is a transform (the
/// neighbours and the layout never move), the dim is one opacity, and both
/// animate with the one duration the emphasis machine chose. Reduce Motion
/// draws no scale and no animation: the opacity changes at once.
private struct DeckCellEmphasisModifier: ViewModifier {
    let emphasis: DeckCellEmphasis
    let duration: TimeInterval
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(emphasis.scale(reduceMotion: reduceMotion))
            .opacity(emphasis.opacity)
            .animation(duration > 0 ? .easeOut(duration: duration) : nil, value: emphasis)
    }
}

/// One tile of the start page: the same `AppCell` All Apps draws, keyed by its
/// section so a pinned app and its All Apps copy are two tiles, never two that
/// light together (DECK-26/28). Only All Apps reports to the zoom probe.
private struct DeckPageCellView: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let section: DeckSection.Kind
    let app: AppInfo
    let zoom: CGFloat
    let selection: String?
    /// [DECK-32] The rail's own condition: while it is hidden (searching, a
    /// short grid) the tiles never take the emphasis, so a result is never
    /// drawn faded.
    let railShown: Bool
    /// [DECK-29] The tile's ⌘ key, nil past the ninth tile or while offline.
    let shortcutDigit: Int?
    /// [CONV-MAC-21] The tile's sections as VoiceOver words (open, pinned, or
    /// both); nil when it is neither.
    let statusValue: String?

    private var cell: DeckPageCell { DeckPageCell(section: section, app: app) }
    private var reduceMotion: Bool { Motion.reduce(system: systemReduceMotion) }

    /// [DECK-32] Only All Apps reads the rail's emphasis: the sections and the
    /// headers above them never dim or lift, and while the page is not
    /// interactive its one dim (DECK-31) is left alone.
    private var emphasis: DeckCellEmphasis {
        guard section == .allApps, railShown else { return .rest }
        return RailEmphasisModel.shared.emphasis(
            for: app.displayLabel,
            interactive: controller.presentation.deckInteractive)
    }

    /// The one duration the emphasis machine chose; the sections never read it.
    private var emphasisDuration: TimeInterval {
        section == .allApps && railShown ? RailEmphasisModel.shared.duration : 0
    }

    var body: some View {
        let emphasis = self.emphasis
        // What this tile drew, for e2e `deckrail` `[DECK-32]` (a no-op unless
        // the launch carried `--debug-deck-emphasis`).
        let _ = RailEmphasisProbe.note(cell, emphasis: emphasis, reduceMotion: reduceMotion)
        AppCell(app: app,
                rendered: controller.deckIcons[app.pkg],
                iconIsMissing: controller.missingIcons.contains(app.pkg) || !controller.link.isOnline,
                zoom: zoom,
                selected: selection == cell.id,
                openMark: section == .openWindows,
                emphasis: emphasis,
                shortcutDigit: shortcutDigit,
                statusValue: statusValue) {
            controller.openApp(app)
        }
        .id(cell.id)
        .modifier(DeckGridGeometry(cell: cell))
        .modifier(DeckCellEmphasisModifier(emphasis: emphasis,
                                           duration: emphasisDuration,
                                           reduceMotion: reduceMotion))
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
    /// [DECK-32] The rail's emphasis on this tile: `.rest` for the sections and
    /// for an All Apps tile the rail is not naming.
    var emphasis: DeckCellEmphasis = .rest
    /// [DECK-29] The ⌘1–⌘9 key this tile answers to, nil past the ninth tile
    /// or while the link is not online.
    var shortcutDigit: Int? = nil
    /// [CONV-MAC-21] "Open on this Mac", "Pinned", both, or nil.
    var statusValue: String? = nil
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            DeckCellLayout(zoom: zoom) {
                icon
                Text(app.displayLabel)
                    .font(.caption)
                    .fontWeight(emphasis.labelWeight)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.22))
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
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.accentColor))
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
