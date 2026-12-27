// The Mac window's first page (DECK-13, DECK-26, DECK-40): how the two devices
// stand, what waits for the person, the photos just taken (photos.md), the app
// open on the phone (DECK-37), and their apps in one row.

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

extension EnvironmentValues {
    /// The state colour the window's content stands on.
    @Entry var coLook: CoLook = .connected
}

extension CoLook {
    /// The scheme that keeps the system's own controls readable on the colour.
    var scheme: ColorScheme { self == .connected || self == .offline ? .dark : .light }
}

/// The window's flat colour, behind the toolbar too.
struct LookBackground: ViewModifier {
    let look: CoLook

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func body(content: Content) -> some View {
        content
            .foregroundStyle(look.inkColor)
            .tint(look.inkColor)
            .environment(\.coLook, look)
            .environment(\.colorScheme, look.scheme)
            .background {
                LookGround(look: look, moves: !Motion.reduce(system: systemReduceMotion)).ignoresSafeArea()
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbarColorScheme(look.scheme, for: .windowToolbar)
    }
}

extension View {
    /// A quiet panel on the state's colour, in its own ink.
    func lookCard() -> some View {
        background(.primary.opacity(0.12), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

struct DeckCatchUp: View {
    @Environment(ConnectionController.self) private var controller

    let navigator: GridNavigator
    @Binding var showPanel: Bool

    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var windowSeen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DeckStateHeader(showPanel: $showPanel)
            HStack(alignment: .top, spacing: 24) {
                WaitingSection(navigator: navigator)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                JustTaken(look: look)
            }
            PickUpRow(look: look)
                .frame(maxWidth: 720)
            DeckAppRow(navigator: navigator)
        }
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion),
                   value: controller.pickUpOffer)
        .pickUpWatch(visible: windowSeen)
        .newPhotosWatch(visible: windowSeen)
        .background { WindowInView { windowSeen = $0 } }
        .padding(.horizontal, DeckWide.margin)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .onGeometryChange(for: Int.self) { DeckAppRow.columns(width: $0.size.width) } action: { columns in
            // The keyboard's copy; no view reads it.
            navigator.columns = columns
        }
    }
}

/// The mark, the state in words and the battery: one button to the phone's controls.
private struct DeckStateHeader: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Binding var showPanel: Bool

    var body: some View {
        Button { showPanel = true } label: {
            HStack(spacing: 18) {
                LiveMark(state: controller.link.mark, height: 52, looks: look == .looking)
                LookHeadline(controller.link.headline, look)
                Spacer(minLength: 12)
                if controller.link.isOnline, let status = controller.status {
                    if status.locked { Image(systemName: "lock.fill").accessibilityLabel("Phone locked") }
                    if let battery = status.battery {
                        HStack(spacing: 6) {
                            Image(systemName: BatterySymbol.name(level: battery, charging: status.charging))
                                .accessibilityHidden(true)
                            Text("\(battery) %").monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Battery")
                        .accessibilityValue("\(battery) %" + (status.charging ? ", charging" : ""))
                    }
                }
            }
            .font(.system(size: 15, weight: .bold))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Phone controls")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the phone's controls")
        .accessibilityIdentifier("deck.statusPill")
        .popover(isPresented: $showPanel, arrowEdge: .bottom) {
            DeckPhonePopover().environment(controller)
        }
    }
}

// MARK: - Waiting for you

private struct WaitingSection: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let navigator: GridNavigator

    var body: some View {
        let content = controller.waitingContent
        VStack(alignment: .leading, spacing: 8) {
            switch content {
            case .hidden:
                EmptyView()
            case .off:
                title
                Button("Show notifications…") {
                    controller.openSettingsWindow(selecting: controller.activePhone.map { .phone($0.id) })
                }
                .buttonStyle(LookButtonStyle(look: look, small: true))
            case .noAccess:
                title
                Text("Allow notification access on the phone.").font(.callout)
            case .caughtUp:
                LookHeadline("All caught up", .paused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .rows(let items):
                title
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { item in
                            WaitingRow(item: item, navigator: navigator)
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .animation(Motion.animation(.smooth(duration: 0.3), system: systemReduceMotion), value: content)
    }

    private var title: some View {
        Text("Waiting for you")
            .font(.system(size: 13, weight: .bold))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WaitingRow: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    let item: WaitingItem
    let navigator: GridNavigator

    @State private var replying = false
    @State private var reply = ""
    @FocusState private var replyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { controller.openWaiting(item) } label: {
                    HStack(spacing: 12) {
                        badge
                        words
                        Spacer(minLength: 8)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                if let action = item.action, !replying {
                    Button(action.label) { act(action) }
                        .buttonStyle(LookButtonStyle(look: look, small: true))
                        .lineLimit(1)
                }
            }
            if replying, case .reply(let index)? = item.action { field(index) }
        }
        .padding(.vertical, 5)
        .onChange(of: replyFocused) { _, focused in navigator.isTypingElsewhere = focused }
        // The phone can take the row away in the middle of an answer.
        .onDisappear { if replying { navigator.isTypingElsewhere = false } }
    }

    private var badge: some View {
        Text(item.initial)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(look.groundColor)
            .frame(width: 44, height: 44)
            .background(look.inkColor, in: LookShape(shape: item.shape))
            .overlay(alignment: .bottomTrailing) {
                if let icon = controller.deckIcons[item.pkg] {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                }
            }
            .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
            if let live = item.live {
                Text(NotifyLiveText.state(live, now: controller.liveTick)).font(.system(size: 13)).monospacedDigit()
                if let progress = live.progress {
                    WavyProgress(value: NotifyLiveText.fraction(progress))
                        .frame(maxWidth: 240)
                        .accessibilityLabel("Progress")
                        .accessibilityValue(NotifyLiveText.percent(progress))
                }
            } else if !item.detail.isEmpty {
                Text(item.detail).font(.system(size: 13)).lineLimit(1)
            }
        }
    }

    private func field(_ index: Int) -> some View {
        HStack(spacing: 8) {
            TextField("Reply", text: $reply)
                .textFieldStyle(.plain)
                .focused($replyFocused)
                .onSubmit { send(index) }
                .onExitCommand { close() }
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(.primary.opacity(0.14), in: .capsule)
                .accessibilityLabel("Reply to \(item.title)")
            Button("Send") { send(index) }
                .buttonStyle(LookButtonStyle(look: look, small: true))
                .disabled(reply.isEmpty)
        }
        .padding(.leading, 56)
        .onAppear { replyFocused = true }
    }

    private func act(_ action: WaitingAction) {
        if case .reply = action { replying = true } else { controller.actOnWaiting(item, action) }
    }

    private func send(_ index: Int) {
        guard !reply.isEmpty else { return }
        // A refused answer keeps its words in the field.
        if controller.actOnWaiting(item, .reply(index: index), text: reply) { close() }
    }

    private func close() {
        reply = ""
        replyFocused = false
        replying = false
        navigator.isTypingElsewhere = false
    }
}

/// Progress as a line that waves up to where it is, then runs flat.
struct WavyProgress: View {
    let value: Double

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Motion.reduce(system: systemReduceMotion))) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            ZStack {
                WaveLine(from: value, to: 1, phase: 0, height: 0).stroke(.primary.opacity(0.3), style: Self.line)
                WaveLine(from: 0, to: value, phase: phase, height: 3).stroke(.primary, style: Self.line)
            }
        }
        .frame(height: 10)
        .accessibilityElement(children: .ignore)
    }

    private static let line = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
}

struct WaveLine: Shape {
    let from: Double
    let to: Double
    let phase: Double
    let height: CGFloat

    static let length: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = rect.minX + rect.width * from
        let end = rect.minX + rect.width * to
        guard end > start else { return path }
        for x in stride(from: start, through: end, by: 1.5) {
            let turn = ((x - rect.minX) / Self.length - phase) * 2 * .pi
            let point = CGPoint(x: x, y: rect.midY + height * sin(turn))
            if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

// MARK: - The row of apps

private struct DeckAppRow: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    let navigator: GridNavigator

    /// The row keeps one size: the icon size setting belongs to All Apps.
    static let zoom: CGFloat = 1

    static func columns(width: CGFloat) -> Int {
        DeckWide.block(width: width, metrics: DeckGridSize(zoom: zoom)).columns
    }

    private static let mostColumns = 8

    var body: some View {
        let live = controller.presentation.deckInteractive
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Apps").font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("All apps") { controller.deckPlace = .apps }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .accessibilityIdentifier("deck.allApps")
            }
            // The widest line the window holds, from the width being drawn.
            ViewThatFits(in: .horizontal) {
                ForEach((1...Self.mostColumns).reversed(), id: \.self) { tiles(columns: $0) }
            }
            .frame(maxWidth: .infinity)
            .opacity(live ? 1 : 0.5)
            .disabled(!live)
        }
    }

    private func tiles(columns: Int) -> some View {
        let section = controller.deckRow(columns: columns)
        let digits = DeckShortcutCue.digits(cells: DeckPage.cells([section]), online: controller.link.isOnline)
        let open = controller.deckOpenPkgs
        let pins = controller.deckPins
        let column = GridItem(.fixed(GridMetrics.cellWidth), spacing: GridMetrics.columnGap)
        return LazyVGrid(columns: Array(repeating: column, count: columns), spacing: 8) {
            ForEach(section.apps, id: \.id) { app in
                DeckPageCellView(section: section.kind, app: app, zoom: Self.zoom,
                                 selection: navigator.selection,
                                 shortcutDigit: digits[DeckPageCell(section: section.kind, app: app).id],
                                 statusValue: DeckTileStatus.value(openOnMac: open.contains(app.pkg),
                                                                   pinned: pins.contains(app.pkg)))
                    .frame(width: GridMetrics.cellWidth, height: GridMetrics.cellHeight)
            }
        }
        .frame(width: CGFloat(columns) * GridMetrics.cellWidth + CGFloat(columns - 1) * GridMetrics.columnGap)
    }
}
