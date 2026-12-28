// Every app by name (DECK-3, DECK-8): what ⌘K, a click in the search field or a
// typed letter opens. It is a way to an app, never the page the window rests on.

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

struct DeckAppList: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let apps: [AppInfo]
    let query: String
    let navigator: GridNavigator

    /// What a search found reads down; every app takes the window's width.
    @State private var wide = false

    static let wideWidth: CGFloat = 780

    static func columns(wide: Bool, searching: Bool) -> Int { searching ? 1 : wide ? 3 : 2 }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let columns = Self.columns(wide: wide, searching: searching)
        ScrollViewReader { proxy in
            ScrollView {
                if apps.isEmpty {
                    Text(DeckListEmpty.words(query: query, appsLoaded: controller.appsLoaded,
                                             phoneHasApps: !controller.apps.isEmpty))
                        .font(.system(size: 15, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .transition(.opacity)
                } else {
                    lines(columns: columns)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .softEdges()
            .onChange(of: navigator.selection) { _, cell in
                guard let cell else { return }
                withAnimation(Motion.animation(DeckMotion.touch, system: systemReduceMotion)) { proxy.scrollTo(cell) }
            }
        }
        .animation(Motion.animation(.smooth(duration: 0.24), system: systemReduceMotion), value: apps.map(\.id))
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.wideWidth } action: { wide = $0 }
        .onChange(of: columns, initial: true) { _, columns in navigator.columns = columns }
        // The drawn icons are part of the id: an icon's ink is only known once
        // its render lands (the e2e's flat-icon check reads it).
        .task(id: apps.map(\.id) + ["drawn:\(controller.deckIcons.count)"]) {
            DeckGridProbe.report(apps, icons: controller.icons, rendered: controller.deckIcons,
                                 missing: controller.missingIcons, online: controller.link.isOnline)
        }
    }

    private func lines(columns: Int) -> some View {
        let digits = DeckShortcutCue.digits(cells: DeckPage.cells(apps, in: .list), online: controller.link.isOnline)
        let open = Set(controller.deckOpenPkgs)
        let pins = Set(controller.deckPins)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 2) {
            ForEach(apps, id: \.id) { app in
                let cell = DeckPageCell(section: .list, app: app)
                AppLine(app: app, digit: digits[cell.id], selected: navigator.selection == cell.id,
                        open: open.contains(app.pkg), pinned: pins.contains(app.pkg))
                    .softens(at: .top)
                    .id(cell.id)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, DeckCatchUp.margin - 10)
        .padding(.top, 4)
        .padding(.bottom, 22)
    }
}

/// What the list says with no app to show (DECK-8).
enum DeckListEmpty {
    static func words(query: String, appsLoaded: Bool, phoneHasApps: Bool) -> String {
        if !appsLoaded { return "Loading apps…" }
        return phoneHasApps ? "No apps match “\(query)”" : "No apps on this phone"
    }
}

/// One app: its icon, its name, and the ink under the one Return opens.
struct AppLine: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let app: AppInfo
    let digit: Int?
    let selected: Bool
    let open: Bool
    let pinned: Bool

    @State private var hovering = false
    @State private var held = false

    var body: some View {
        // A file over the line lights it as Return would.
        let lit = selected || controller.deckDropPkg == app.pkg
        Button { controller.openApp(app) } label: {
            HStack(spacing: 12) {
                AppIconView(app: app, rendered: controller.deckIcons[app.pkg],
                            isMissing: controller.missingIcons.contains(app.pkg) || !controller.link.isOnline, baseSide: 36)
                    .frame(width: 36, height: 36)
                    .overlay(alignment: .bottom) { OpenDot(open: open, color: lit ? look.groundColor : look.inkColor) }
                Text(app.displayLabel).font(.system(size: 14.5, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
                if pinned { mark("pin.fill") }
                if selected { mark("return") }
            }
            .padding(.horizontal, 10)
            .frame(height: 50)
            .contentShape(.rect)
        }
        .buttonStyle(AppLineStyle(look: look, selected: lit, held: held))
        .modifier(AppHandle(app: app, help: DeckShortcutCue.help(label: app.displayLabel, digit: digit),
                            hovering: $hovering, pressed: $held))
        .contextMenu { DockMenuItems(app: app) }
        // [CONV-MAC-21] The state is a trait and words, never the ink alone.
        .accessibilityLabel(app.label)
        .accessibilityValue(DeckTileStatus.value(openOnMac: open, pinned: pinned) ?? "")
        .accessibilityHint(DeckShortcutCue.voiceOverHint(digit) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

    private func mark(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .bold))
            .accessibilityHidden(true)
            .transition(.opacity)
    }
}

/// Under the icon of an app with a window on this Mac, wherever the window
/// shows apps (DECK-27); it grows and shrinks in its place.
struct OpenDot: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let open: Bool
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 5, height: 5)
            .scaleEffect(open ? 1 : 0.01).opacity(open ? 1 : 0).offset(y: 5)
            .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: open)
    }
}

struct AppLineStyle: ButtonStyle {
    let look: CoLook
    let selected: Bool
    var held = false

    func makeBody(configuration: Configuration) -> some View {
        AppLineBody(look: look, selected: selected, pressed: configuration.isPressed || held, label: configuration.label)
    }
}

private struct AppLineBody<Label: View>: View {
    let look: CoLook
    let selected: Bool
    let pressed: Bool
    let label: Label

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false

    var body: some View {
        let ink = selected ? 1 : pressed ? 0.24 : hovering ? 0.12 : 0
        label
            .foregroundStyle(selected ? look.groundColor : look.inkColor)
            .background(look.inkColor.opacity(ink),
                        in: .rect(cornerRadius: pressed ? 12 : 18, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: selected)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: hovering)
            .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
    }
}
