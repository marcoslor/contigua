// The menu bar item and the app's menu commands (docs/design/mac-redesign.md §3.8, §5).

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// The status item's own drawing. AppKit centres an image and applies the menu
/// bar's inactive-display treatment to it; a SwiftUI view layered over the
/// button got neither (the person's padding, off-centre glyph and bright icon on
/// the secondary display). So every frame here is one template image: the
/// mark (`CoMark`), plus the agent dot drawn into the same image.
enum MenuBarGlyph {
    /// The mark's height, beside the menu bar's own symbols.
    static let glyphHeight: CGFloat = 15
    /// Thinner than the icon's line, so the O keeps its hole at this size.
    static let markStroke: CGFloat = 9
    static let dotDiameter: CGFloat = 4
    /// The slot both marks share: the dot sits in its centre, the waiting
    /// ring (MCP-126) fills it, so the ring's centre stays hollow.
    static let slotDiameter: CGFloat = 6
    static let dotGap: CGFloat = 2
    /// The reconnecting pulse's off frame: the same template image at reduced
    /// alpha, which template rendering turns into the mask, so the system still
    /// dims this frame with the rest of the menu bar.
    static let dimFraction: CGFloat = 0.45

    /// Where the phone's O sits: on the C while connected, beside it while
    /// looking or when something is needed, and nowhere while offline.
    static func mark(for link: ContiguaCore.Link) -> CoMarkState {
        switch link {
        case .online: .joined
        case .idle, .connecting, .reconnecting, .needsPairing, .pairing, .settingUp: .apart
        case .offline: .gone
        }
    }

    /// The waiting marker's line (MCP-126): a ring in the dot's own slot.
    static let ringWidth: CGFloat = 1.2

    /// `waiting`: a hand-over waits for the person (MCP-126): the slot draws
    /// a ring instead of the dot, with or without an agent connected.
    static func image(link: ContiguaCore.Link, dot: Bool, waiting: Bool = false, dimmed: Bool = false) -> NSImage {
        let glyph = glyph(for: link)
        let layout = layout(link: link, dot: dot, waiting: waiting)
        let fraction = dimmed ? dimFraction : 1
        let image = NSImage(size: layout.imageSize, flipped: false) { rect in
            glyph.draw(in: layout.glyphRect, from: .zero, operation: .sourceOver, fraction: fraction)
            if let dotRect = layout.dotRect {
                NSColor.black.withAlphaComponent(fraction).set()
                if layout.ring {
                    let slot = dotRect.insetBy(dx: (dotDiameter - slotDiameter) / 2, dy: (dotDiameter - slotDiameter) / 2)
                    let ring = NSBezierPath(ovalIn: slot.insetBy(dx: ringWidth / 2, dy: ringWidth / 2))
                    ring.lineWidth = ringWidth
                    ring.stroke()
                } else {
                    NSBezierPath(ovalIn: dotRect).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Contigua"
        return image
    }

    /// The item's VoiceOver label: the drawing's meaning (PANEL-25, MCP-126).
    static func accessibilityLabel(dot: Bool, waiting: Bool) -> String {
        if waiting { return "Contigua, an AI agent is waiting for you" }
        return dot ? "Contigua, an AI agent is connected" : "Contigua"
    }

    /// The glyph itself: the mark in the state's shape.
    static func glyph(for link: ContiguaCore.Link) -> NSImage {
        let mark = CoMark.path(mark(for: link), height: glyphHeight, strokeWidth: markStroke)
        // The mark's y points down, as in a flipped image.
        return NSImage(size: mark.size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(mark.path)
            context.setFillColor(.black)
            context.fillPath()
            return true
        }
    }

    /// One layout for both frames: the image's size, the glyph's box and, when
    /// the dot shows, its slot. The slot is reserved in both states, so an
    /// agent connecting never widens the image or moves the glyph (PANEL-25).
    static func layout(link: ContiguaCore.Link, dot: Bool, waiting: Bool = false) -> MenuBarGlyphLayout {
        let glyph = glyph(for: link)
        let size = NSSize(width: glyph.size.width + dotGap + slotDiameter,
                          height: glyph.size.height)
        let glyphRect = NSRect(x: 0, y: 0, width: glyph.size.width, height: glyph.size.height)
        let dotRect = dot || waiting
            ? NSRect(x: glyph.size.width + dotGap + (slotDiameter - dotDiameter) / 2,
                     y: (size.height - dotDiameter) / 2,
                     width: dotDiameter, height: dotDiameter)
            : nil
        return MenuBarGlyphLayout(imageSize: size, glyphRect: glyphRect, dotRect: dotRect, ring: waiting)
    }
}

/// The status item image's geometry, so the dot's effect on the item's size and
/// the glyph's place is one testable value (MenuBarIconTests).
struct MenuBarGlyphLayout: Equatable {
    let imageSize: NSSize
    let glyphRect: NSRect
    let dotRect: NSRect?
    /// MCP-126: the slot draws the waiting ring, not the dot.
    var ring = false
}

/// The reconnecting pulse: two template frames swapped on a timer. One machine
/// decides the frame, so the link change and every tick are explicit, tested
/// transitions rather than a loose flag beside NSTimer.
enum MenuBarPulseState: String, Equatable {
    case steady
    case bright
    case dim
}

enum MenuBarPulseEvent: Equatable {
    /// The link started (true) or stopped pulsing.
    case pulses(Bool)
    /// The frame timer fired.
    case tick
}

enum MenuBarPulseAction: Equatable {
    /// Redraw the button's image: the dim frame or the full one.
    case show(dim: Bool)
    case startTimer
    case stopTimer
}

struct MenuBarPulseMachine {
    private(set) var state: MenuBarPulseState = .steady

    var isDim: Bool { state == .dim }

    mutating func handle(_ event: MenuBarPulseEvent) -> [MenuBarPulseAction] {
        switch (state, event) {
        case (.steady, .pulses(true)):
            state = .bright
            return [.show(dim: false), .startTimer]
        case (.steady, .pulses(false)), (.steady, .tick):
            return []
        case (.bright, .pulses(true)), (.dim, .pulses(true)):
            return []
        case (.bright, .pulses(false)), (.dim, .pulses(false)):
            state = .steady
            return [.show(dim: false), .stopTimer]
        case (.bright, .tick):
            state = .dim
            return [.show(dim: true)]
        case (.dim, .tick):
            state = .bright
            return [.show(dim: false)]
        }
    }
}

/// The menu bar's window panel: the shared phone controls with the menu bar's
/// own way of creating the Deck window (the Deck popover needs none).
struct MenuBarContent: View {
    @Environment(ConnectionController.self) private var controller

    /// Called when a row opens a window: the AppKit panel closes itself, as a
    /// menu bar panel does after its command ran.
    var onOpenWindow: (() -> Void)?

    /// Opens the icon's menu: the right-click and the panel's gear use this one
    /// function, so they cannot drift apart.
    var onSecondaryMenu: (() -> Void)?

    /// The card's height changed (a row arrived or left): the AppKit panel
    /// follows it from its top edge (PANEL-4).
    var onSizeChange: ((CGFloat) -> Void)?

    /// The state's colour changed: the panel tints its glass.
    var onLookChange: ((CoLook) -> Void)?

    var body: some View {
        PhonePanelView(state: PhoneControlsState(controller: controller),
                       actions: actions,
                       onGear: onSecondaryMenu,
                       onSizeChange: onSizeChange,
                       onLookChange: onLookChange)
    }

    private var actions: PhoneControlsActions {
        Self.wrap(PhoneControlsActions(controller: controller) { DeckWindow.open() },
                  onOpenWindow: onOpenWindow)
    }

    static func wrap(_ base: PhoneControlsActions, onOpenWindow close: (() -> Void)?) -> PhoneControlsActions {
        var actions = base
        let openPhoneMirror = actions.openPhoneScreen
        let findApps = actions.findApps
        let continueOnMac = actions.continueOnMac
        let openFrontPage = actions.openFrontPage
        let installApk = actions.installApk
        actions.openPhoneScreen = {
            openPhoneMirror()
            close?()
        }
        actions.findApps = {
            findApps()
            close?()
        }
        actions.continueOnMac = {
            continueOnMac()
            close?()
        }
        actions.openFrontPage = {
            openFrontPage()
            close?()
        }
        actions.installApk = {
            installApk()
            close?()
        }
        return actions
    }
}

struct AppCommands: Commands {
    let controller: ConnectionController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // The e2e `menus` check counts these: each one is a build of the
        // commands' NSMenu items, and one of them under an open menu is the
        // person's flickering submenu (MenuTrack.swift).
        let _ = Menus.noteBuild()
        // Every value the items show comes from this one snapshot (MenuBarModel):
        // the body reads nothing else that changes with the phone's state, so a
        // battery report, a stall or a Now Playing change does not rebuild the
        // bar under an open menu.
        let menu = MenuBarModel.shared.snapshot
        // The AppKit menu bar item and its panel live outside every scene, so
        // the panel's rows cannot ask SwiftUI to open a window themselves. The
        // commands do have the action, and they exist at launch even when the
        // app was started from a shell and SwiftUI presented no Deck yet.
        let _ = DeckWindow.openAction = { openWindow(id: DeckWindow.id) }

        // ⌘P is "Phone Mirror" (docs/design/mac-redesign.md §5); the app prints
        // nothing. File is Add Phone… ⇧⌘N · rule · New <App> Window ⌘N · rule ·
        // Close ⌘W · Close All ⌥⌘W (MENU-2). The two rules are the items'
        // own: SwiftUI's group separator disappears when its groups are
        // rebuilt, and an open menu is never rebuilt to fix one.
        CommandGroup(replacing: .newItem) {
            Button {
                show()
                controller.sheet = .addPhone
            } label: {
                Label("Add Phone…", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            // One more window of the key app on the phone in use (WIN-25). It
            // reads what it will do, and while it cannot act the sentence that
            // says why is its help tag and VoiceOver hint (WIN-27, WIN-32,
            // WIN-34). SwiftUI builds the item once and keeps its values, so
            // MenuMarks writes the title, flag and sentence when the menu opens
            // (and on every window change).
            Button {
                controller.newWindow()
            } label: {
                Label(menu.newWindow.title, systemImage: "plus.rectangle.on.rectangle")
            }
            .keyboardShortcut("n")
            .disabled(!menu.newWindow.enabled)
            .help(menu.newWindow.help ?? "Open another window of an app on your phone.")
            .accessibilityHint(menu.newWindow.help ?? "")
        }
        CommandGroup(after: .toolbar) {
            Button {
                show()
                controller.requestSearchFocus()
            } label: {
                Label("Find Apps", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("k")
            // View ▸ Framed / Compact / Immersive: the style picker for the key
            // stream window, built by the commands themselves. An inline Picker
            // renders it as checkmarked radio items with no section title; an
            // AppKit item inserted here is dropped the moment SwiftUI rebuilds
            // the menu — how the person's v104 and v107 menus lost these. ⌥⌘F
            // is the group's: it re-picks the checked style, which this binding
            // reads as "the next one". MenuMarks moves the key onto the
            // checked style; this one is only where SwiftUI first puts it.
            Picker(selection: Binding(
                get: { MenuBarModel.shared.snapshot.style },
                set: { picked in
                    // The group's ⌥⌘F is "the next style" whichever item
                    // holds it; a click on another style sets that one.
                    switch WindowStyle.menuPick(picked, current: MenuBarModel.shared.snapshot.style,
                                                fromStyleKey: WindowStyle.isGroupKey(NSApp.currentEvent)) {
                    case .next: controller.windows.toggleKeyWindowStyle()
                    case .set(let style): controller.windows.setKeyWindowStyle(style)
                    }
                })) {
                Text(WindowStyle.framed.label)
                    .tag(WindowStyle.framed)
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Text(WindowStyle.compact.label)
                    .tag(WindowStyle.compact)
                Text(WindowStyle.immersive.label)
                    .tag(WindowStyle.immersive)
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
            .labelsHidden()
            // The styles act on the key stream window only, and SwiftUI builds
            // the items once: MenuMarks writes both the mark and the enabled
            // flag when the menu opens and whenever the key window changes.
            // The items stay enabled here on purpose — a disabled menu item
            // eats its key equivalent, and ⌥⌘F is on this group.
            // The reveal choice: enabled only while the key window wears
            // Immersive (its pill's dwell). A pick stores the delay and leaves
            // the window's style.
            Menu {
                ForEach(MenuModel.hideControls, id: \.self) { entry in
                    if entry == .separator {
                        Divider()
                    } else {
                        Toggle(entry.title, isOn: Binding(
                            get: { FullScreenMenuModel.isChecked(entry, reveal: MenuBarModel.shared.snapshot.revealDelay) },
                            set: { _ in controller.windows.pickHideControls(entry) }))
                    }
                }
            } label: {
                Text("Hide Controls")
            }
            .disabled(!MenuModel.hideControlsEnabled(hasStream: menu.hasStream, style: menu.style))
            Divider()
            Toggle(isOn: Binding(
                get: { menu.showTouches },
                set: { controller.windows.showTouches = $0 })) {
                Label("Show Touches", systemImage: "hand.tap")
            }
            Toggle(isOn: Binding(
                get: { menu.liveText },
                set: { controller.windows.setKeyWindowLiveText($0) })) {
                Label("Live Text", systemImage: "text.viewfinder")
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            // View ▸ Icon Size: the Deck's own choice, one size per Mac
            // (DECK-6). The checkmark follows the stored value when the menu
            // opens (MenuMarks); the four items are the same steps ⌘+ / ⌘− /
            // ⌘0 walk while the Deck is key.
            Menu {
                ForEach(DeckZoom.options, id: \.self) { option in
                    Toggle(MenuModel.iconSizeTitle(option), isOn: Binding(
                        get: { abs(iconSize - option) < 0.0005 },
                        set: { _ in pickIconSize(option) }))
                }
            } label: {
                Label("Icon Size", systemImage: "square.grid.2x2")
            }
            Divider()
            // View ▸ Density: the key stream window's app override, remembered
            // per app (WindowDensityStore) and applied to every open window of
            // that app. "Default" clears it; the check mark follows the
            // override (none checked when ⌘+/⌘- landed between two options).
            // Disabled without a key stream window that shows an app.
            Menu {
                Toggle(MenuModel.densityDefaultTitle(settings: menu.settingsDensity),
                       isOn: Binding(get: { densityCheck == .defaultItem },
                                     set: { _ in pickDensity(nil) }))
                Divider()
                ForEach(MenuModel.densityOptions(settings: menu.settingsDensity), id: \.value) { option in
                    Toggle(option.label, isOn: Binding(
                        get: { densityCheck == .value(option.value) },
                        set: { _ in pickDensity(option.value) }))
                }
                Divider()
                // The stream window's own ⌘+ ⌘− ⌘0, now visible.
                Button {
                    controller.windows.adjustKeyWindowDensity(DensityRules.step)
                } label: {
                    Label("Larger", systemImage: "plus.magnifyingglass")
                }
                .keyboardShortcut("+", modifiers: .command)
                Button {
                    controller.windows.adjustKeyWindowDensity(-DensityRules.step)
                } label: {
                    Label("Smaller", systemImage: "minus.magnifyingglass")
                }
                .keyboardShortcut("-", modifiers: .command)
                Button {
                    controller.windows.resetKeyWindowDensity()
                } label: {
                    Label("Actual Size", systemImage: "1.magnifyingglass")
                }
                .keyboardShortcut("0", modifiers: .command)
            } label: {
                Label("Density", systemImage: "textformat.size")
            }
            .disabled(!menu.hasStream || menu.densityPackage == nil)
            // ⌃⌘F is the system's other full-screen shortcut. AppKit's own View
            // item shows only fn-F and does not take ⌃⌘F in this app, so the
            // key lives on this item; MenuMarks hides it and lets it keep its
            // key, and the person sees only macOS's item (MENU-4, MENU-8).
            Button {
                guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
                      FullScreenMenu.allowsFullScreen(window) else { return }
                window.toggleFullScreen(nil)
            } label: {
                Label("Enter Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .keyboardShortcut("f", modifiers: [.control, .command])
        }
        // Phone ▸ the phone's own controls. The state and the actions are the
        // menu-bar panel's and the Deck popover's (PhonePanel.swift), so one
        // mapping decides what can work and a control that cannot is disabled,
        // never hidden (AGENTS "Honest settings").
        CommandMenu("Phone") {
            // The items read the snapshot's phone block, which is the same
            // PhoneControlsState mapping the panel uses but only its menu
            // values (MenuBarModel.Phone), so a battery or media report cannot
            // rebuild this menu.
            let phone = menu.phone
            let actions = PhoneControlsActions(controller: controller) { show() }
            Button {
                actions.openPhoneScreen()
            } label: {
                Label("Phone Mirror", systemImage: "iphone")
            }
            .keyboardShortcut("p")
            .disabled(!phone.mirrorEnabled)
            Button {
                actions.continueOnMac()
            } label: {
                Label(phone.continueTitle, systemImage: "arrow.up.forward.app")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help(phone.continueHelp ?? "")
            .accessibilityHint(phone.continueHelp ?? "")
            .disabled(!phone.continueEnabled)
            // The inverse, right beside it (WIN-83, MENU-20): the key app,
            // link or handoff window's task goes back to the phone's screen,
            // behind its lock screen when it is locked. Enabled only for a
            // live one on an online phone; MenuMarks writes the flag when the
            // menu opens. The help tag says what happens to a locked phone.
            Button {
                controller.windows.continueKeyWindowOnPhone()
            } label: {
                Label(ContinueOnPhoneCopy.title, systemImage: "iphone.and.arrow.forward")
            }
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .help(ContinueOnPhoneCopy.help)
            .accessibilityHint(ContinueOnPhoneCopy.help)
            .disabled(!menu.continueOnPhoneEnabled)
            // The page the key browser window shows, in the Mac's browser
            // (MENU-21, WIN-84). Read on the pick, never when the menu opens;
            // MenuMarks writes the flag and sentence when it does. ⌥⌘O never
            // reaches the phone (WIN-15: every ⌥ chord stays on the Mac).
            Button {
                controller.windows.openKeyWindowPage()
            } label: {
                Label(MenuModel.openPageTitle, systemImage: "globe")
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .help(menu.openPage.help)
            .accessibilityHint(menu.openPage.enabled ? "" : menu.openPage.help)
            .disabled(!menu.openPage.enabled)
            // The pages from this phone the Mac opened this run (MENU-22):
            // memory only, the phone in use's, opened in the Mac's browser
            // with nothing sent to the phone. The rows come from the snapshot,
            // so a new page rebuilds the bar once, never while it tracks.
            Menu {
                ForEach(Array(MenuModel.recentRows(menu.recentPages).enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .page(let item):
                        Button {
                            controller.openRecentPage(item.url)
                        } label: {
                            Label(item.title, systemImage: MenuModel.recentPageSymbol)
                        }
                    case .empty:
                        Button(RecentPages.emptyTitle) {}
                            .disabled(true)
                    case .separator:
                        Divider()
                    case .clear(let enabled):
                        Button(RecentPages.clearTitle) {
                            controller.clearRecentPages()
                        }
                        .disabled(!enabled)
                    }
                }
            } label: {
                Label(RecentPages.menuTitle, systemImage: MenuModel.recentPagesSymbol)
            }
            // One read of the phone's clipboard onto this Mac's (SHARE-21);
            // the background sync switch stays as it is.
            Button {
                actions.pasteFromPhone()
            } label: {
                Label(PasteFromPhoneCopy.title, systemImage: "doc.on.clipboard")
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .help(PasteFromPhoneCopy.help)
            .accessibilityHint(PasteFromPhoneCopy.help)
            .disabled(!phone.pasteEnabled)
            Divider()
            // The phone holds its own panel's power off while the mirror keeps
            // rendering (docs/design/phone-mirror.md). The check follows the
            // phone's `state.panel`, never a local guess; MenuMarks writes it
            // onto the item when the menu opens too.
            Toggle(isOn: Binding(
                get: { MenuBarModel.shared.snapshot.panelOff },
                set: { _ in controller.windows.togglePhonePanelOff() })) {
                Label("Turn Off Phone Screen", systemImage: "iphone.slash")
            }
            .disabled(!menu.phoneWindow || menu.phoneOffline)
            Toggle(isOn: Binding(
                get: { MenuBarModel.shared.snapshot.phone.dndOn },
                set: { actions.setDnd($0) })) {
                // The menu keeps the phone control's word (MENU-5/MENU-13);
                // the card's module title is "Focus" (PANEL-8).
                Label("Do Not Disturb", systemImage: "moon.fill")
            }
            .disabled(!phone.dndEnabled)
            Button {
                if phone.ringing {
                    actions.stopRing()
                } else {
                    actions.ring()
                }
            } label: {
                Label(phone.ringTitle,
                      systemImage: phone.ringing ? "bell.slash" : "iphone.radiowaves.left.and.right")
            }
            .disabled(!phone.ringEnabled)
            Divider()
            Button {
                actions.installApk()
            } label: {
                Label(phone.installTitle, systemImage: "arrow.down.app")
            }
            .disabled(!phone.installEnabled)
        }
        // Enter Full Screen is AppKit's own, last in View: only a system item
        // can carry the standard fn‑F shortcut, and AppKit follows the key
        // window itself, disabling it for the Phone Mirror (MENU-4).
        CommandMenu("Navigate") {
            Button {
                send(#selector(StreamWindowController.navigateBack(_:)))
            } label: {
                Label("Back", systemImage: "chevron.backward")
            }
            .keyboardShortcut("[")
            .disabled(menu.frozen || menu.phoneOffline)
            Button {
                send(#selector(PhoneWindowController.navigateHome(_:)))
            } label: {
                Label("Home", systemImage: "house")
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(menu.frozen || menu.phoneOffline)
            Button {
                send(#selector(PhoneWindowController.navigateRecents(_:)))
            } label: {
                Label("Recents", systemImage: "square.stack")
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(menu.frozen || menu.phoneOffline)
        }
        // Window ▸ Next Window and nothing of the app's for full screen: the
        // system's own item lives last in View and follows the key window.
        CommandGroup(after: .windowSize) {
            // Window ▸ Next Window ⌘` (MENU-7, WIN-29, WIN-30): the next
            // window of the key app in front-to-back order, wrapping; nothing
            // reaches the phone. Enabled only while the key app has two or more
            // windows, and MenuMarks writes that flag when the menu opens.
            // AppKit's own "Cycle Through Windows" is removed by MenuCleanup,
            // so ⌘` has one owner.
            Button("Next Window") {
                controller.windows.cycleKeyWindow()
            }
            .keyboardShortcut(KeyEquivalent("`"), modifiers: [.command])
            .disabled(!menu.nextWindowEnabled)
            // Window ▸ Keep on Top ⌥⌘T (MENU-19, WIN-81): the key stream
            // window floats above the Mac's other windows, remembered for its
            // app or the Phone Mirror. Checked from the key stream window and
            // disabled with the Deck, Settings or a sheet key; MenuMarks
            // writes both when the menu opens. The pick toggles the window's
            // own value, never this snapshot's. The help tag says what it
            // cannot do: a full-screen Space covers it, and it pauses hidden.
            Toggle(isOn: Binding(
                get: { menu.keepOnTop },
                set: { _ in controller.windows.toggleKeyWindowKeepOnTop() })) {
                Label(KeepOnTopCopy.title, systemImage: "pin")
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(!menu.hasStream)
            .help(KeepOnTopCopy.help)
            .accessibilityHint(KeepOnTopCopy.help)
        }
        // Help has no help book and the app has no public issue tracker, so its
        // one item is Export Diagnostics… (MENU-1, SET-WIN-11), the app's only
        // way to export a diagnostics report. SwiftUI's own sidebar command lands
        // here too; there is no sidebar to toggle.
        CommandGroup(replacing: .help) {
            Button {
                controller.exportDiagnostics()
            } label: {
                Label("Export Diagnostics…", systemImage: "doc.text.magnifyingglass")
            }
        }
    }

    private func show() {
        if DeckWindow.window == nil { openWindow(id: DeckWindow.id) }
        DeckWindow.show()
    }

    /// Which View ▸ Density item is checked for the key stream window.
    private var densityCheck: DensityCheck {
        DensityCheck.forOverride(MenuBarModel.shared.snapshot.densityOverride)
    }

    private func pickDensity(_ value: Double?) {
        controller.windows.setKeyWindowDensity(value)
    }

    /// The Deck's stored icon size (DECK-6).
    private var iconSize: CGFloat {
        DeckZoom.stored(in: Profile.active.defaults)
    }

    private func pickIconSize(_ value: CGFloat) {
        Profile.active.defaults.set(Double(value), forKey: DeckZoom.key)
    }

    /// Stream windows implement these; the key window's controller answers.
    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}
