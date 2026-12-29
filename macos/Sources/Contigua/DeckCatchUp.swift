// The Mac window's first page (DECK-13, DECK-26, DECK-40): how the two devices
// stand, what waits for the person, the photos just taken (photos.md), and one
// line with their apps and the app open on the phone (DECK-37).

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

extension EnvironmentValues {
    /// The state colour the window's content stands on.
    @Entry var coLook: CoLook = .connected
    /// Whether the row or tile around this view is under a press.
    @Entry fileprivate var rowPressed = false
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
            // The colour is the same in light and in dark. The toolbar's glass follows
            // the window, not the environment: in dark mode it was dark over a light colour.
            .preferredColorScheme(look.scheme)
    }
}

extension View {
    /// A quiet panel on the state's colour, in its own ink.
    func lookCard() -> some View {
        background(.primary.opacity(0.12), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

/// The window's few motions (docs/DESIGN.md "Motion"): nothing bounces.
enum DeckMotion {
    /// Things that change place, come or go.
    static let move = Animation.smooth(duration: 0.34)
    /// What answers the pointer.
    static let touch = Animation.smooth(duration: 0.16)
    /// How much stays of what takes no file while one is over the window.
    static let steppedBack = 0.28

    /// A row or a tile: it grows from where it stands and fades where it stood.
    static func arrival(reduce: Bool) -> AnyTransition {
        reduce ? .opacity : .asymmetric(insertion: .scale(scale: 0.86).combined(with: .opacity),
                                        removal: .scale(scale: 0.96).combined(with: .opacity))
    }
}

struct DeckCatchUp: View {
    @Environment(ConnectionController.self) private var controller

    let navigator: GridNavigator
    @Binding var showPanel: Bool

    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var windowSeen = false

    static let margin: CGFloat = 26

    /// Nothing to list: the mark takes the middle of the page.
    private var isStill: Bool {
        switch controller.waitingContent {
        case .hidden: true
        case .caughtUp: !JustTaken.shows(controller)
        case .off, .noAccess, .rows: false
        }
    }

    var body: some View {
        let still = isStill
        VStack(alignment: .leading, spacing: 18) {
            DeckStateHeader(showPanel: $showPanel, centred: still).stepsBack(controller.deckFileDragging)
            if !still {
                CatchUpColumns {
                    // Tab goes through all of one column, then the other: by place
                    // alone it went from the upper photos to the rows and back.
                    WaitingSection(navigator: navigator).focusSection()
                    if JustTaken.shows(controller) {
                        JustTaken(look: look).stepsBack(controller.deckFileDragging).focusSection()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
            DeckFoot(navigator: navigator).focusSection()
        }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: still)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: controller.pickUpOffer)
        .pickUpWatch(visible: windowSeen)
        .newPhotosWatch(visible: windowSeen)
        .background { WindowInView { windowSeen = $0 } }
        .padding(.horizontal, Self.margin)
        .padding(.top, 4)
        .padding(.bottom, 22)
    }
}

/// What waits on the left and the photos on the right. The photos' two columns
/// decide their own width, so their squares always fit the height too.
struct CatchUpColumns: Layout {
    static let gap: CGFloat = 26
    /// The left column's share against the right one's.
    static let share: CGFloat = 1.25

    static func photosWidth(in size: CGSize) -> CGFloat {
        let byWidth = (size.width - gap) / (1 + share)
        let byHeight = size.height - JustTaken.titleHeight
        return max(min(byWidth, byHeight), 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 708, height: 340))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let waiting = subviews.first else { return }
        let photos = subviews.count > 1 ? Self.photosWidth(in: bounds.size) : 0
        let left = photos > 0 ? bounds.width - photos - Self.gap : bounds.width
        waiting.place(at: bounds.origin, anchor: .topLeading,
                      proposal: ProposedViewSize(width: left, height: bounds.height))
        for photo in subviews.dropFirst() {
            photo.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
                        proposal: ProposedViewSize(width: photos, height: bounds.height))
        }
    }
}

/// The mark, the state in words and the battery: one button to the phone's
/// controls. With nothing to list, the same mark and words stand in the middle.
private struct DeckStateHeader: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Binding var showPanel: Bool
    let centred: Bool

    var body: some View {
        let layout = centred ? AnyLayout(VStackLayout(spacing: 22)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            PlayMark(state: controller.link.mark, height: centred ? 148 : 52, looks: look == .looking)
            LookHeadline(controller.link.headline, look)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: centred ? .infinity : nil, alignment: centred ? .center : .leading)
        .overlay(alignment: centred ? .topTrailing : .trailing) { PhoneChip(showPanel: $showPanel) }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: controller.link.headline)
    }
}

/// The phone's lock and battery, and the way to its controls: the volume, Do
/// Not Disturb, the ringer and Ring Phone open from here (PANEL-18).
private struct PhoneChip: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Binding var showPanel: Bool

    var body: some View {
        // The popover needs its anchor also while the phone is away.
        ZStack {
            if controller.link.isOnline, let status = controller.status {
                Button { showPanel = true } label: { facts(status) }
                    .buttonStyle(ChipButtonStyle(open: showPanel))
                    .help("Phone controls")
                    .accessibilityLabel("Phone controls")
                    .accessibilityValue(spoken(status))
                    .accessibilityIdentifier("deck.statusPill")
                    .transition(.opacity)
            }
        }
        .frame(minWidth: 1, minHeight: 34)
        .popover(isPresented: $showPanel, arrowEdge: .bottom) {
            DeckPhonePopover().environment(controller)
        }
    }

    private func facts(_ status: PhoneStatus) -> some View {
        HStack(spacing: 10) {
            if status.locked { Image(systemName: "lock.fill") }
            if let battery = status.battery {
                HStack(spacing: 6) {
                    Image(systemName: BatterySymbol.name(level: battery, charging: status.charging))
                        .contentTransition(.symbolEffect(.replace))
                    Text("\(battery) %").monospacedDigit().contentTransition(.numericText())
                }
            }
            Image(systemName: "slider.horizontal.3")
        }
        .font(.system(size: 14, weight: .bold))
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: status)
    }

    private func spoken(_ status: PhoneStatus) -> String {
        [status.battery.map { "Battery \($0) %" + (status.charging ? ", charging" : "") }, status.locked ? "Phone locked" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// A wash of ink under the chip, whose corners square a little while pressed.
private struct ChipButtonStyle: ButtonStyle {
    let open: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(open: open, pressed: configuration.isPressed, label: configuration.label)
    }
}

private struct ChipBody<Label: View>: View {
    let open: Bool
    let pressed: Bool
    let label: Label

    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false

    var body: some View {
        label
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(look.inkColor.opacity(pressed || open ? 0.28 : hovering ? 0.2 : 0.12),
                        in: .rect(cornerRadius: pressed ? 10 : 17, style: .continuous))
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: hovering)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: open)
    }
}

/// A row or a tile that answers the pointer: a wash of its own ink under it,
/// deeper while pressed, and `rowPressed` for the shape inside.
struct RowPressStyle: ButtonStyle {
    /// Without the wash: the content answers by itself.
    var plain = false

    func makeBody(configuration: Configuration) -> some View {
        RowPressBody(plain: plain, pressed: configuration.isPressed, label: configuration.label)
    }
}

private struct RowPressBody<Label: View>: View {
    let plain: Bool
    let pressed: Bool
    let label: Label

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    private var wash: Double { plain || !enabled ? 0 : pressed ? 0.2 : hovering ? 0.1 : 0 }

    var body: some View {
        label
            .environment(\.rowPressed, pressed)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.primary.opacity(wash))
                    .padding(.horizontal, -8)
            }
            .onHover { hovering = $0 }
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: hovering)
    }
}

// MARK: - Waiting for you

struct CatchUpTitle: View {
    let words: String

    init(_ words: String) { self.words = words }

    var body: some View {
        Text(words)
            .font(.system(size: 13, weight: .bold))
            .frame(height: 16)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WaitingSection: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let navigator: GridNavigator

    private var showsMore: Bool { controller.deckShowsMore }
    private var reduce: Bool { Motion.reduce(system: systemReduceMotion) }

    var body: some View {
        let content = controller.waitingContent
        VStack(alignment: .leading, spacing: 8) {
            switch content {
            case .hidden:
                EmptyView()
            case .off:
                CatchUpTitle("Waiting for you")
                Button("Show notifications…") {
                    controller.openSettingsWindow(selecting: controller.activePhone.map { .phone($0.id) })
                }
                .buttonStyle(LookButtonStyle(look: look, small: true))
            case .noAccess:
                CatchUpTitle("Waiting for you")
                Text("Allow notification access on the phone.").font(.callout)
            case .caughtUp:
                caughtUp
            case .rows(let board):
                if board.first.isEmpty, !showsMore { caughtUp } else { title.stepsBack(controller.deckFileDragging) }
                list(board)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: content)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: showsMore)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: controller.deckOpenStacks)
    }

    /// A moon beside it while the phone's Do Not Disturb keeps banners away.
    private var title: some View {
        HStack(spacing: 6) {
            CatchUpTitle("Waiting for you")
            if controller.bannersHeld {
                Image(systemName: "moon.fill")
                    .font(.system(size: 11, weight: .bold))
                    .help("No banners while your phone is on Do Not Disturb")
                    .accessibilityLabel("No banners while your phone is on Do Not Disturb")
                    .transition(DeckMotion.arrival(reduce: reduce))
            }
        }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: controller.bannersHeld)
    }

    private var caughtUp: some View {
        LookHeadline("All caught up", look)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
    }

    @ViewBuilder
    private func list(_ board: WaitingBoard) -> some View {
        let open = showsMore && !board.more.isEmpty
        let shown = open ? board.first + board.more : board.first
        // A stack that opened may need the room of the whole page.
        let scrolls = open || shown.contains { $0.isStack && controller.deckOpenStacks.contains($0.id) }
        let clearable = (board.first + board.more).flatMap(\.clearable)
        // The four fit the window; only what the person asked for scrolls.
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                rows(shown)
            }
            .padding(.horizontal, 8)
        }
        .scrollDisabled(!scrolls)
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
        .padding(.horizontal, -8)
        .frame(maxHeight: board.first.isEmpty && !scrolls ? 0 : .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: !scrolls)
        if !board.more.isEmpty {
            HStack(spacing: 8) {
                Button { controller.deckShowsMore.toggle() } label: {
                    Text(open ? "Less" : "\(board.moreCount) more").contentTransition(.numericText())
                }
                .buttonStyle(LookButtonStyle(look: look, small: true, outlined: true))
                .stepsBack(controller.deckFileDragging)
                .accessibilityHint(open ? "Shows only what needs you" : "Shows every other notification")
                // Only where everything it takes is in the list.
                if open, !clearable.isEmpty {
                    Button("Clear all") { controller.clearWaiting(clearable) }
                        .buttonStyle(LookButtonStyle(look: look, small: true, outlined: true))
                        .stepsBack(controller.deckFileDragging)
                        .transition(.opacity)
                }
            }
        }
    }

    private func rows(_ items: [WaitingRowItem]) -> some View {
        // An open stack's rows come right under it.
        ForEach(items.flatMap { [$0] + (controller.deckOpenStacks.contains($0.id) ? $0.stack : []) }) { row in
            WaitingRow(row: row, navigator: navigator)
                .padding(.leading, row.inStack ? 56 : 0)
                .modifier(PersonDrop(row: row, look: look))
                .softens(within: SoftEdge.clippedSpan)
                .transition(DeckMotion.arrival(reduce: reduce))
        }
    }
}

private struct WaitingRow: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let row: WaitingRowItem
    let navigator: GridNavigator

    @State private var replying = false
    @State private var reply = ""
    /// What the button just did, said in its place for a moment.
    @State private var done: String?
    @FocusState private var replyFocused: Bool
    @State private var swipe = RowSwipe()
    @State private var hovering = false

    private var height: CGFloat { row.isMessage ? 42 : 54 }
    private var isOpen: Bool { row.isStack && controller.deckOpenStacks.contains(row.id) }
    private var clears: Bool { !row.clearable.isEmpty }

    private var item: WaitingItem { row.item }
    private var reduce: Bool { Motion.reduce(system: systemReduceMotion) }

    var body: some View {
        HStack(spacing: 12) {
            if replying, case .reply(let index)? = row.action {
                WaitingBadge(row: row, icon: controller.deckIcons[item.pkg])
                field(index).transition(.opacity)
            } else {
                Button(action: press) {
                    HStack(spacing: 12) {
                        if !row.inStack { WaitingBadge(row: row, icon: row.isOther ? nil : controller.deckIcons[item.pkg]) }
                        words
                        Spacer(minLength: 0)
                    }
                    .frame(height: height)
                    .contentShape(.rect)
                }
                .buttonStyle(RowPressStyle())
                .accessibilityElement(children: .combine)
                .accessibilityValue(row.isStack ? (isOpen ? "Open" : "Closed") : "")
                .accessibilityActions {
                    if clears { Button("Clear", action: clear) }
                    if !row.snoozable.isEmpty {
                        ForEach(RemindLater.choices(now: Date())) { choice in
                            Button("Remind Me \(choice.label)") { remind(choice) }
                        }
                    }
                    ForEach(row.kinds) { kind in
                        Button("Mute “\(kind.name)” on This Mac") { controller.muteFromRow(item, kind: kind) }
                    }
                    if row.mutes { Button("Mute \(item.app) on This Mac") { controller.muteFromRow(item) } }
                }
                button.transition(.opacity)
            }
        }
        .frame(height: height)
        .overlay(alignment: .topLeading) { clearButton }
        .onHover { hovering = $0 }
        .contextMenu {
            if clears { Button(row.clearable.count > 1 ? "Clear \(row.clearable.count)" : "Clear", systemImage: "xmark", action: clear) }
            if !row.snoozable.isEmpty {
                Menu("Remind Me", systemImage: "clock") {
                    ForEach(RemindLater.choices(now: Date())) { choice in
                        Button(choice.label) { remind(choice) }
                    }
                }
            }
            if row.mutes {
                Divider()
                ForEach(row.kinds) { kind in
                    Button("Mute “\(kind.name)” on This Mac", systemImage: "bell.slash") { controller.muteFromRow(item, kind: kind) }
                }
                Button("Mute \(item.app) on This Mac", systemImage: "bell.slash") { controller.muteFromRow(item) }
            }
        }
        .offset(x: reduce && swipe.isGone ? 0 : swipe.offset)
        .opacity(swipe.isGone ? 0 : 1 - min(0.6, abs(swipe.offset) / 320))
        .background { RowSwipeCatcher(active: !replying, onEvent: swiped).accessibilityHidden(true) }
        .animation(swipe.takes ? nil : Motion.animation(DeckMotion.move, system: systemReduceMotion), value: swipe)
        .onChange(of: clears, initial: true) { _, now in swipe.clears = now }
        .onChange(of: row.items) { _ = swipe.handle(.kept) }
        .task(id: swipe.isGone) {
            // The phone takes the row away; one it keeps comes back.
            guard swipe.isGone, (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
            _ = swipe.handle(.kept)
        }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: replying)
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: done)
        .onChange(of: replyFocused) { _, focused in navigator.isTypingElsewhere = focused }
        // The phone can take the row away in the middle of an answer.
        .onDisappear { if replying { navigator.isTypingElsewhere = false } }
        .task(id: done) {
            guard done != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { done = nil }
        }
    }

    /// A stack opens in place; one notification opens on the phone's app.
    private func press() {
        guard row.isStack else { return controller.openWaiting(item) }
        controller.deckOpenStacks.formSymmetricDifference([row.id])
    }

    private func clear() {
        swipe.clear()
        controller.clearWaiting(row.clearable)
    }

    /// It leaves as a cleared one does, and comes back if the phone keeps it.
    private func remind(_ choice: RemindLater) {
        if row.snoozable.count == row.count { swipe.clear() }
        controller.remind(row.snoozable, back: choice.back)
    }

    private func swiped(_ event: RowSwipe.Event) -> Bool {
        let was = swipe.willClear
        if swipe.handle(event) { controller.clearWaiting(row.clearable) }
        if swipe.willClear != was, swipe.takes {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        return swipe.takes
    }

    /// As on a Mac notification: at the corner, and only under the pointer.
    @ViewBuilder
    private var clearButton: some View {
        if hovering, clears, !replying, !swipe.isGone {
            Button(action: clear) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .black))
                    .foregroundStyle(look.inkColor)
                    .frame(width: 20, height: 20)
                    .background(look.groundColor, in: .circle)
                    .overlay { Circle().strokeBorder(look.inkColor, lineWidth: 1.6) }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Clear")
            .accessibilityHidden(true)
            .offset(x: row.inStack ? -26 : -6, y: row.inStack ? 17 : 0)
            .transition(reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
        }
    }

    @ViewBuilder
    private var button: some View {
        if let action = row.action {
            Button { act(action) } label: {
                HStack(spacing: 5) {
                    if done != nil { Image(systemName: "checkmark").transition(Motion.drawn(system: systemReduceMotion)).accessibilityHidden(true) }
                    Text(done ?? action.label).contentTransition(.opacity)
                }
            }
            .buttonStyle(LookButtonStyle(look: look, small: true))
            .lineLimit(1)
            .frame(maxWidth: 150, alignment: .trailing)
            .fixedSize()
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.title).font(row.isMessage ? .system(size: 13, weight: .medium) : .system(size: 14.5, weight: .bold))
                    .lineLimit(row.isMessage ? 2 : 1)
                    .monospacedDigit()
                if row.isStack {
                    Text("\(row.count)")
                        .font(.system(size: 11, weight: .heavy)).monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(look.groundColor)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(look.inkColor, in: .capsule)
                        .accessibilityLabel("\(row.count) notifications")
                }
            }
            if let live = item.live {
                HStack(spacing: 10) {
                    if let progress = live.progress {
                        WavyProgress(value: NotifyLiveText.fraction(progress))
                            .frame(maxWidth: 200)
                            .accessibilityLabel("Progress")
                            .accessibilityValue(NotifyLiveText.percent(progress))
                    }
                    Text(NotifyLiveText.state(live, now: controller.liveTick))
                        .font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1)
                        .fixedSize()
                }
            } else if !row.detail.isEmpty, !isOpen {
                Text(row.detail).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
        }
    }

    /// The answer takes the row's own place, so nothing below it moves.
    private func field(_ index: Int) -> some View {
        HStack(spacing: 4) {
            TextField("Reply to \(row.title)", text: $reply)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .focused($replyFocused)
                .onSubmit { send(index) }
                .onExitCommand { close() }
                .padding(.leading, 16)
                .accessibilityLabel("Reply to \(row.title)")
            Button { send(index) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(reply.isEmpty ? look.inkColor : look.groundColor)
                    .frame(width: 30, height: 30)
                    .background(look.inkColor.opacity(reply.isEmpty ? 0.2 : 1), in: LookShape(shape: .cookie, swell: reply.isEmpty ? 0 : 1))
            }
            .buttonStyle(.plain)
            .disabled(reply.isEmpty)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: reply.isEmpty)
            .accessibilityLabel("Send")
            .padding(.trailing, 5)
        }
        .frame(height: 40)
        .overlay { Capsule().strokeBorder(look.inkColor, lineWidth: 1.6) }
        .onAppear { replyFocused = true }
    }

    private func act(_ action: WaitingAction) {
        if case .reply = action { return replying = true }
        guard controller.actOnWaiting(item, action) else { return }
        if case .copyCode = action { done = "Copied" }
    }

    private func send(_ index: Int) {
        guard !reply.isEmpty else { return }
        // A refused answer keeps its words in the field.
        guard controller.actOnWaiting(item, .reply(index: index), text: reply) else { return }
        close()
        done = "Sent"
    }

    private func close() {
        reply = ""
        replyFocused = false
        replying = false
        navigator.isTypingElsewhere = false
    }
}

/// The sender's or app's letter in its shape. It draws itself out of a circle
/// when it arrives, and sinks back towards one under a press.
private struct WaitingBadge: View {
    let row: WaitingRowItem
    let icon: NSImage?

    @Environment(\.coLook) private var look
    @Environment(\.rowPressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var arrived = false

    var body: some View {
        Group {
            if row.isApp, let icon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else if !row.isApp, let face = row.item.face {
                Image(nsImage: face).resizable().interpolation(.high).scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(LookShape(shape: row.item.shape, swell: !arrived ? 0 : pressed ? 0.25 : 1))
                    .overlay(alignment: .bottomTrailing) { appMark }
                    .transition(.opacity)
            } else {
                Text(row.initial)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(look.groundColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(look.inkColor, in: LookShape(shape: row.shape, swell: !arrived ? 0 : pressed ? 0.25 : 1))
                    .overlay(alignment: .bottomTrailing) { appMark }
            }
        }
        .frame(width: 44, height: 44)
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
        .animation(Motion.animation(.smooth(duration: 0.5), system: systemReduceMotion), value: arrived)
        .onAppear { arrived = true }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var appMark: some View {
        if let icon {
            Image(nsImage: icon).resizable().interpolation(.high)
                .frame(width: 20, height: 20).offset(x: 3, y: 3)
        }
    }
}

/// The trackpad over one row (DECK-46): two fingers sideways are the row's,
/// up and down stay the list's.
private struct RowSwipeCatcher: NSViewRepresentable {
    let active: Bool
    let onEvent: (RowSwipe.Event) -> Bool

    func makeNSView(context: Context) -> RowSwipeView { RowSwipeView() }
    func updateNSView(_ view: RowSwipeView, context: Context) {
        view.active = active
        view.onEvent = onEvent
    }
    static func dismantleNSView(_ view: RowSwipeView, coordinator: ()) { view.stop() }
}

final class RowSwipeView: NSView {
    var active = true
    var onEvent: ((RowSwipe.Event) -> Bool)?
    private var monitor: Any?
    /// The fingers came down on this row.
    private var mine = false
    /// The rest of a swipe's own momentum.
    private var swallows = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.passes(event) ?? true } ? event : nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether the list gets the event too.
    private func passes(_ event: NSEvent) -> Bool {
        guard event.window === window, event.hasPreciseScrollingDeltas else { return true }
        if !event.momentumPhase.isEmpty { return !swallows }
        switch event.phase {
        case .began:
            swallows = false
            mine = active && visibleRect.contains(convert(event.locationInWindow, from: nil))
            if mine { _ = onEvent?(.began) }
            return true
        case .changed:
            guard mine else { return true }
            swallows = onEvent?(.moved(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)) ?? false
            return !swallows
        case .ended, .cancelled:
            // The list hears the end of what it heard begin.
            if mine { _ = onEvent?(event.phase == .ended ? .ended : .cancelled) }
            mine = false
            return true
        default:
            return true
        }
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

// MARK: - The line at the foot

/// Their pins and the apps they opened last, then the browser's pages and the
/// app open on the phone.
private struct DeckFoot: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let navigator: GridNavigator

    /// The app under the pointer, and for a moment the one it left: the name
    /// flows on to the next instead of going between them.
    @State private var pointed: String?
    @State private var leaving: Task<Void, Never>?

    var body: some View {
        let live = controller.presentation.deckInteractive
        let apps = controller.deckFoot
        // A photo has no pill to name the app under it.
        let named = DeckFootLine.named(in: apps, dropped: controller.deckPhotoDragging ? controller.deckDropPkg : nil, pointed: pointed,
                                       selected: { navigator.selection == DeckPageCell(section: .foot, app: $0).id })
        let digits = DeckShortcutCue.digits(cells: apps.map { DeckPageCell(section: .foot, app: $0) }, online: live)
        let dragging = live && controller.deckDragging
        HStack(spacing: 8) {
            HStack(spacing: DeckFootLine.gap) {
                ForEach(apps, id: \.id) { app in
                    let cell = DeckPageCell(section: .foot, app: app)
                    FootApp(app: app, digit: digits[cell.id], selected: navigator.selection == cell.id,
                            named: named.map { apps[$0].id == app.id } ?? false, point: { point(app.pkg, $0) })
                        .transition(DeckMotion.arrival(reduce: Motion.reduce(system: systemReduceMotion)))
                }
            }
            .background {
                if dragging, !apps.isEmpty {
                    DropArea(look: look, taking: controller.deckDropPkg != nil).padding(-10)
                        .transition(Motion.reduce(system: systemReduceMotion) ? .opacity : .opacity.combined(with: .scale(scale: 1.06)))
                }
            }
            .overlay(alignment: .topLeading) {
                FootName(app: named.map { apps[$0] },
                         digit: named.flatMap { digits[DeckPageCell(section: .foot, app: apps[$0]).id] }, index: named ?? 0)
            }
            Spacer(minLength: 0)
            // Neither takes a drop.
            PagesButton(look: look).opacity(dragging ? 0.35 : 1)
            PickUpPill(look: look).opacity(dragging ? 0.35 : 1)
        }
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: dragging)
        .frame(height: 48)
        .opacity(live ? 1 : 0.5)
        .disabled(!live)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: apps.map(\.id))
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: live)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: controller.showsPages)
        // A name rises over the page, not under it.
        .zIndex(1)
    }

    private func point(_ pkg: String, _ over: Bool) {
        if over {
            leaving?.cancel()
            pointed = pkg
        } else if pointed == pkg {
            leaving = Task {
                try? await Task.sleep(for: .seconds(0.12))
                if !Task.isCancelled { pointed = nil }
            }
        }
    }
}

/// Where the last line's apps stand, and which of them has its name up.
enum DeckFootLine {
    static let side: CGFloat = 48
    static let gap: CGFloat = 8

    static func leading(of index: Int) -> CGFloat { CGFloat(index) * (side + gap) }

    /// In the window, from its left edge.
    static func centre(of index: Int) -> CGFloat { DeckCatchUp.margin + leading(of: index) + side / 2 }

    /// The app under a drag, else under the pointer, else the keyboard's.
    static func named(in apps: [AppInfo], dropped: String?, pointed: String?, selected: (AppInfo) -> Bool) -> Int? {
        for pkg in [dropped, pointed] {
            if let pkg, let index = apps.firstIndex(where: { $0.pkg == pkg }) { return index }
        }
        return apps.firstIndex(where: selected)
    }
}

/// The one name over the line: a drop of glass that goes from app to app and
/// takes each name's width.
private struct FootName: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let app: AppInfo?
    let digit: Int?
    let index: Int

    var body: some View {
        GlassEffectContainer {
            if let app {
                HStack(spacing: 7) {
                    Text(app.displayLabel).contentTransition(.opacity)
                    if let digit {
                        Text(verbatim: "⌘\(digit)").contentTransition(.numericText()).opacity(0.6)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 26)
                .glassEffect(.regular, in: .capsule)
                .glassEffectTransition(.materialize)
                .offset(x: DeckFootLine.leading(of: index), y: -36)
                .transition(.opacity)
            }
        }
        .animation(Motion.animation(.smooth(duration: 0.24), system: systemReduceMotion), value: app?.pkg)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One app as its icon. Its name floats over it under the pointer, as in the Dock.
private struct FootApp: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let app: AppInfo
    let digit: Int?
    let selected: Bool
    let named: Bool
    /// The pointer came or went.
    let point: (Bool) -> Void

    @State private var hovering = false
    @State private var held = false

    var body: some View {
        let open = controller.deckOpenPkgs.contains(app.pkg)
        // Under a file, or while its picker is up; the pill has the name then.
        let aimed = controller.deckDropPkg == app.pkg || controller.deckDropTaker == app.pkg
        Button { controller.openApp(app) } label: {
            FootIcon(app: app, lifted: hovering || named || aimed, held: held)
                .overlay(alignment: .bottom) { OpenDot(open: open, color: look.inkColor) }
                .contentShape(.rect)
        }
        .buttonStyle(RowPressStyle(plain: true))
        .modifier(AppHandle(app: app, help: "", hovering: $hovering, pressed: $held))
        .onChange(of: hovering) { _, over in point(over) }
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: named)
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: aimed)
        .contextMenu { DockMenuItems(app: app) }
        .accessibilityLabel(app.label)
        .accessibilityValue(DeckTileStatus.value(openOnMac: open, pinned: controller.pins(app)) ?? "")
        .accessibilityHint(DeckShortcutCue.voiceOverHint(digit) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }
}

private struct FootIcon: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.rowPressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let app: AppInfo
    let lifted: Bool
    /// Pressed through the view that also drags it.
    let held: Bool

    var body: some View {
        AppIconView(app: app, rendered: controller.deckIcons[app.pkg],
                    isMissing: controller.missingIcons.contains(app.pkg) || !controller.link.isOnline, baseSide: 48)
            .frame(width: 48, height: 48)
            .scaleEffect(pressed || held ? 0.92 : lifted ? 1.1 : 1, anchor: .bottom)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed || held)
    }
}
