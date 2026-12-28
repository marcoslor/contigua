// A Dock shim's menu bar, "<App> (Phone)" (docs/design/window-host.md §"The
// shim's menu bar", WIN-26, MENU-1..22): pure AppKit, no SwiftUI. The bar is
// built from one Equatable snapshot — the shim's key stream window (the same
// `StreamMenuKeyMachine` values the host's bar reads), the host's `menu.state`
// and `session.state` — through the same pure `MenuModel` rules the host's
// SwiftUI commands use, so the two bars cannot disagree. It is rebuilt at most
// every 250 ms and never while a menu tracks (`MenuValueGate`); the latest
// value lands when tracking ends.
//
// Local items act on the shim's own windows; forwarded items post `menu.pick`
// and the host runs the same action its own bar runs. Not here: Icon Size (the
// Deck's) and Turn Off Phone Screen (the Phone Mirror's).

import AppKit
import ContiguaCore

// MARK: - The snapshot

/// Everything the shim's bar shows, as one value.
public struct ShimMenuSnapshot: Equatable {
    /// "<App> (Phone)": the app menu's and the Hide/Quit items' name.
    public var appName: String
    /// The key stream window's values, nil when none of the shim's windows is key.
    public var key: StreamMenuValues?
    public var showTouches: Bool
    public var revealDelay: RevealDelay
    /// Settings ▸ General's default density (View ▸ Density ▸ Default).
    public var settingsDensity: Double
    /// The phone's session is live (the Navigate items and Continue on Phone need it).
    public var online: Bool
    /// The host's values: the Phone menu, New <App> Window, Recent Pages.
    public var menu: WindowHostMenuState

    public init(
        appName: String, key: StreamMenuValues? = nil, showTouches: Bool = false,
        revealDelay: RevealDelay = .short, settingsDensity: Double = 1, online: Bool = true,
        menu: WindowHostMenuState = WindowHostMenuState()
    ) {
        self.appName = appName
        self.key = key
        self.showTouches = showTouches
        self.revealDelay = revealDelay
        self.settingsDensity = settingsDensity
        self.online = online
        self.menu = menu
    }

    var hasStream: Bool { key != nil }
    var style: WindowStyle { key?.style ?? .standard }

    /// Navigate's items: a key stream window with a live picture on an online
    /// phone (the host's `menu.frozen || menu.phoneOffline` rule).
    var navigateEnabled: Bool {
        guard let key else { return false }
        return !key.frozen && !key.phoneOffline && online
    }

    var openPage: MenuModel.OpenPageItem {
        MenuModel.openPage(
            hasStream: hasStream, browser: key?.browser ?? false, frozen: key?.frozen ?? false,
            offline: !online || (key?.phoneOffline ?? false))
    }

    var continueOnPhoneEnabled: Bool { (key?.continueOnPhone ?? false) && menu.online && online }

    var recentRows: [MenuModel.RecentRow] {
        MenuModel.recentRows(
            menu.recentPages.compactMap { page in
                URL(string: page.url).map { RecentPageItem(title: page.title, url: $0) }
            })
    }
}

// MARK: - What an item does

/// One pick of the shim's bar. Forwarded items are `.forward`; the rest act on
/// the shim's own windows.
public enum ShimMenuCommand: Equatable {
    case forward(WindowHostMenuItem, url: String?)
    case about
    case newWindow
    case closeAll
    case style(WindowStyle.MenuPick)
    case hideControls(FullScreenMenuItem)
    case showTouches(Bool)
    case liveText(Bool)
    case density(Double?)
    case adjustDensity(Double)
    case resetDensity
    case navigateBack
    case continueOnPhone
    case openPage
    case keepOnTop
}

/// A menu item that runs one command through its bar.
public final class ShimMenuItem: NSMenuItem {
    public let command: ShimMenuCommand
    /// The snapshot's flag. Validation answers it, so a menu that
    /// auto-enables (Window, beside the system's items) still shows it.
    var allowed = true

    init(_ title: String, command: ShimMenuCommand, key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
        self.command = command
        super.init(title: title, action: #selector(ShimMenuBar.fire(_:)), keyEquivalent: key)
        if !key.isEmpty { keyEquivalentModifierMask = modifiers }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive
}

// MARK: - The bar

@MainActor
public final class ShimMenuBar: NSObject {
    /// The cadence the driver feeds new snapshots at (MENU-17).
    public nonisolated static let interval: TimeInterval = 0.25

    /// Runs a pick. Forwarded items yield to the host first when they bring a
    /// host window forward (the driver's rule, `WindowHostMenuItem.bringsHostForward`).
    public var perform: (ShimMenuCommand) -> Void

    /// Whether `update` writes `NSApp.mainMenu` (false in a unit test).
    private let installs: Bool
    private var gate = MenuValueGate<ShimMenuSnapshot>()
    private var observers: [NSObjectProtocol] = []
    /// The menu last built from the gate's value.
    public private(set) var current: NSMenu?
    /// How many times the bar was built (a rebuild under an open menu is the bug).
    public private(set) var builds = 0
    public private(set) var isTracking = false
    /// A menu began or ended tracking (the windows' transient-menu rule).
    public var onTracking: ((Bool) -> Void)?

    public init(installs: Bool = true, perform: @escaping (ShimMenuCommand) -> Void) {
        self.installs = installs
        self.perform = perform
        super.init()
    }

    /// The first build: the launch state, so it is built once.
    public func start(_ snapshot: ShimMenuSnapshot) {
        gate.begin(from: snapshot)
        apply(snapshot)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tracking(true) }
            })
        observers.append(
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tracking(false) }
            })
    }

    public func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    /// A new value: built now, or held until the open menu closes.
    public func update(_ snapshot: ShimMenuSnapshot) {
        guard let published = gate.update(snapshot) else { return }
        apply(published)
    }

    /// A menu began (true) or ended tracking.
    public func tracking(_ began: Bool) {
        isTracking = began
        onTracking?(began)
        guard let published = gate.tracking(began) else { return }
        apply(published)
    }

    /// The value the bar shows now.
    public var applied: ShimMenuSnapshot? { gate.applied }

    private func apply(_ snapshot: ShimMenuSnapshot) {
        let menu = build(snapshot)
        current = menu
        builds += 1
        guard installs else { return }
        NSApp.mainMenu = menu
        if let services = menu.item(withTitle: snapshot.appName)?.submenu?.item(withTitle: "Services")?.submenu {
            NSApp.servicesMenu = services
        }
        if let window = menu.item(withTitle: "Window")?.submenu { NSApp.windowsMenu = window }
        if let help = menu.item(withTitle: "Help")?.submenu { NSApp.helpMenu = help }
    }

    @objc func fire(_ sender: NSMenuItem) {
        guard let item = sender as? ShimMenuItem, item.allowed else { return }
        var command = item.command
        // The style group's ⌥⌘F is "the next style" whichever item holds it.
        if case .style(.set(let picked)) = command {
            command = .style(
                WindowStyle.menuPick(
                    picked, current: gate.applied?.style ?? .standard,
                    fromStyleKey: WindowStyle.isGroupKey(NSApp.currentEvent)))
        }
        perform(command)
    }

    // MARK: Building

    /// The whole bar for `snapshot`: the app menu, File, Edit, View, Phone,
    /// Navigate, Window and Help.
    public func build(_ s: ShimMenuSnapshot) -> NSMenu {
        let bar = NSMenu(title: "Main Menu")
        for (title, menu) in [
            (s.appName, appMenu(s)), ("File", fileMenu(s)), ("Edit", editMenu()), ("View", viewMenu(s)),
            ("Phone", phoneMenu(s)), ("Navigate", navigateMenu(s)), ("Window", windowMenu(s)),
            ("Help", helpMenu()),
        ] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menu.title = title
            top.submenu = menu
            bar.addItem(top)
        }
        return bar
    }

    private func item(
        _ title: String, _ command: ShimMenuCommand, key: String = "",
        modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true, symbol: String? = nil,
        help: String? = nil
    ) -> ShimMenuItem {
        let item = ShimMenuItem(title, command: command, key: key, modifiers: modifiers)
        item.target = self
        item.allowed = enabled
        item.isEnabled = enabled
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if let help {
            item.toolTip = help
            item.setAccessibilityHelp(help)
        }
        return item
    }

    /// A system item: the responder chain (or `NSApp`) answers it.
    private func system(
        _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }

    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        // The flags are the snapshot's, never AppKit's validation.
        menu.autoenablesItems = false
        for item in items { menu.addItem(item) }
        return menu
    }

    private func appMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        let hide = system("Hide \(s.appName)", #selector(NSApplication.hide(_:)), key: "h")
        hide.target = NSApp
        let hideOthers = system(
            "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
            modifiers: [.command, .option])
        hideOthers.target = NSApp
        let showAll = system("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        showAll.target = NSApp
        let quit = system("Quit \(s.appName)", #selector(NSApplication.terminate(_:)), key: "q")
        quit.target = NSApp
        return menu(
            s.appName,
            [
                item("About \(s.appName)", .about),
                .separator(),
                item("Settings…", .forward(.settings, url: nil), key: ","),
                .separator(),
                services,
                .separator(),
                hide, hideOthers, showAll,
                .separator(),
                quit,
            ])
    }

    private func fileMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        menu(
            "File",
            [
                // WIN-25/WIN-27: one more window of this app, with the host's
                // sentence while it cannot act.
                item(
                    s.menu.newWindowTitle, .newWindow, key: "n", enabled: s.menu.newWindowEnabled,
                    symbol: "plus.rectangle.on.rectangle",
                    help: s.menu.newWindowHelp ?? "Open another window of an app on your phone."),
                .separator(),
                system("Close", #selector(NSWindow.performClose(_:)), key: "w"),
                item("Close All", .closeAll, key: "w", modifiers: [.command, .option]),
            ])
    }

    private func editMenu() -> NSMenu {
        // The system's standard items (MENU-3): the responder chain answers.
        // A stream window answers Paste only in a shim, where ⌘V becomes the
        // host's `window.pasteIntent` (SHARE-2); the shim never reads the
        // pasteboard itself.
        let edit = NSMenu(title: "Edit")
        for item in [
            system("Undo", Selector(("undo:")), key: "z"),
            system("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift]),
            .separator(),
            system("Cut", #selector(NSText.cut(_:)), key: "x"),
            system("Copy", #selector(NSText.copy(_:)), key: "c"),
            system("Paste", #selector(NSText.paste(_:)), key: "v"),
            system("Select All", #selector(NSText.selectAll(_:)), key: "a"),
        ] {
            edit.addItem(item)
        }
        return edit
    }

    private func viewMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        var items: [NSMenuItem] = []
        // Framed / Compact / Immersive: one checked, ⌥⌘F on the checked one.
        for style in MenuModel.styles {
            let checked = s.hasStream && MenuModel.styleChecked(style, key: s.style)
            let entry = item(
                style.label, .style(.set(style)), key: checked ? "f" : "",
                modifiers: [.command, .option], enabled: s.hasStream)
            entry.state = checked ? .on : .off
            items.append(entry)
        }
        let hide = NSMenuItem(title: "Hide Controls", action: nil, keyEquivalent: "")
        hide.isEnabled = MenuModel.hideControlsEnabled(hasStream: s.hasStream, style: s.style)
        hide.submenu = menu(
            "Hide Controls",
            MenuModel.hideControls.map { entry -> NSMenuItem in
                guard entry != .separator else { return .separator() }
                let row = item(entry.title, .hideControls(entry), enabled: hide.isEnabled)
                row.state = FullScreenMenuModel.isChecked(entry, reveal: s.revealDelay) ? .on : .off
                return row
            })
        items.append(hide)
        items.append(.separator())
        let touches = item("Show Touches", .showTouches(!s.showTouches), symbol: "hand.tap")
        touches.state = s.showTouches ? .on : .off
        items.append(touches)
        let liveText = item(
            "Live Text", .liveText(!(s.key?.liveText ?? false)), key: "t", modifiers: [.command, .shift],
            enabled: s.hasStream, symbol: "text.viewfinder")
        liveText.state = s.key?.liveText == true ? .on : .off
        items.append(liveText)
        items.append(.separator())
        items.append(densityItem(s))
        // ⌃⌘F: macOS's own Enter Full Screen is the one the person sees; this
        // hidden item keeps the other system shortcut (MENU-8).
        let full = system(
            "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f",
            modifiers: [.control, .command])
        full.isHidden = true
        full.allowsKeyEquivalentWhenHidden = true
        items.append(full)
        return menu("View", items)
    }

    private func densityItem(_ s: ShimMenuSnapshot) -> NSMenuItem {
        let enabled = s.hasStream && s.key?.densityPackage != nil
        let check = DensityCheck.forOverride(s.key?.densityOverride)
        var rows: [NSMenuItem] = []
        let reset = item(MenuModel.densityDefaultTitle(settings: s.settingsDensity), .density(nil), enabled: enabled)
        reset.state = check == .defaultItem ? .on : .off
        rows.append(reset)
        rows.append(.separator())
        for option in MenuModel.densityOptions(settings: s.settingsDensity) {
            let row = item(option.label, .density(option.value), enabled: enabled)
            row.state = check == .value(option.value) ? .on : .off
            rows.append(row)
        }
        rows.append(.separator())
        rows.append(item("Larger", .adjustDensity(DensityRules.step), key: "+", enabled: enabled, symbol: "plus.magnifyingglass"))
        rows.append(item("Smaller", .adjustDensity(-DensityRules.step), key: "-", enabled: enabled, symbol: "minus.magnifyingglass"))
        rows.append(item("Actual Size", .resetDensity, key: "0", enabled: enabled, symbol: "1.magnifyingglass"))
        let density = NSMenuItem(title: "Density", action: nil, keyEquivalent: "")
        density.isEnabled = enabled
        density.submenu = menu("Density", rows)
        return density
    }

    private func phoneMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        let phone = s.menu
        var items: [NSMenuItem] = [
            item("Find Apps", .forward(.findApps, url: nil), key: "k", symbol: "magnifyingglass"),
            item("Phone Mirror", .forward(.phoneMirror, url: nil), key: "p", enabled: phone.mirrorEnabled, symbol: "iphone"),
            item(
                phone.continueTitle, .forward(.continueOnMac, url: nil), key: "c", modifiers: [.command, .shift],
                enabled: phone.continueEnabled, symbol: "arrow.up.forward.app", help: phone.continueHelp),
            item(
                ContinueOnPhoneCopy.title, .continueOnPhone, key: "\r", modifiers: [.command, .shift],
                enabled: s.continueOnPhoneEnabled, symbol: "iphone.and.arrow.forward",
                help: ContinueOnPhoneCopy.help),
        ]
        let openPage = s.openPage
        items.append(
            item(
                MenuModel.openPageTitle, .openPage, key: "o", modifiers: [.command, .option],
                enabled: openPage.enabled, symbol: "globe", help: openPage.help))
        let recent = NSMenuItem(title: RecentPages.menuTitle, action: nil, keyEquivalent: "")
        recent.image = NSImage(systemSymbolName: MenuModel.recentPagesSymbol, accessibilityDescription: nil)
        recent.submenu = menu(
            RecentPages.menuTitle,
            s.recentRows.map { row -> NSMenuItem in
                switch row {
                case .page(let page):
                    return item(
                        page.title, .forward(.recentPage, url: page.url.absoluteString),
                        symbol: MenuModel.recentPageSymbol)
                case .empty:
                    return item(RecentPages.emptyTitle, .forward(.recentPage, url: nil), enabled: false)
                case .separator:
                    return .separator()
                case .clear(let enabled):
                    return item(RecentPages.clearTitle, .forward(.clearRecentPages, url: nil), enabled: enabled)
                }
            })
        items.append(recent)
        items.append(
            item(
                PasteFromPhoneCopy.title, .forward(.pasteFromPhone, url: nil), key: "v",
                modifiers: [.command, .option], enabled: phone.pasteEnabled, symbol: "doc.on.clipboard",
                help: PasteFromPhoneCopy.help))
        items.append(.separator())
        let dnd = item("Do Not Disturb", .forward(.toggleDnd, url: nil), enabled: phone.dndEnabled, symbol: "moon.fill")
        dnd.state = phone.dndOn ? .on : .off
        items.append(dnd)
        let hotspot = NSMenuItem(title: "Personal Hotspot", action: nil, keyEquivalent: "")
        hotspot.image = NSImage(systemSymbolName: "personalhotspot", accessibilityDescription: nil)
        hotspot.isEnabled = phone.hotspotEnabled
        hotspot.submenu = menu(
            "Personal Hotspot",
            phone.hotspotMenu.flatMap { row -> [NSMenuItem] in
                let pick = item(row.title, .forward(WindowHostMenuItem(hotspot: row.pick), url: nil), enabled: row.enabled)
                pick.subtitle = row.detail
                pick.state = row.checked ? .on : .off
                return row.pick == .off ? [.separator(), pick] : [pick]
            })
        items.append(hotspot)
        items.append(
            item(
                phone.ringTitle, .forward(.ringPhone, url: nil), enabled: phone.ringEnabled,
                symbol: phone.ringing ? "bell.slash" : "iphone.radiowaves.left.and.right"))
        items.append(.separator())
        items.append(item("Add Phone…", .forward(.addPhone, url: nil), key: "n", modifiers: [.command, .shift], symbol: "plus"))
        items.append(
            item(phone.installTitle, .forward(.installApk, url: nil), enabled: phone.installEnabled, symbol: "arrow.down.app"))
        return menu("Phone", items)
    }

    private func navigateMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        let enabled = s.navigateEnabled
        let back = item("Back", .navigateBack, key: "[", enabled: enabled, symbol: "chevron.backward")
        // MENU-6 / MENU-S4: Home and Recents act only in a phone-mode window
        // (`PhoneWindowController` stays in `Contigua.app`), so an app-window
        // shim keeps them visible and disabled rather than calling missing
        // responder selectors.
        let home = system("Home", Selector(("navigateHome:")), key: "h", modifiers: [.command, .shift])
        let up = String(UnicodeScalar(NSUpArrowFunctionKey).map(Character.init) ?? "↑")
        let recents = system("Recents", Selector(("navigateRecents:")), key: up)
        for (entry, symbol) in [(home, "house"), (recents, "square.stack")] {
            entry.isEnabled = false
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return menu("Navigate", [back, home, recents])
    }

    private func windowMenu(_ s: ShimMenuSnapshot) -> NSMenu {
        let onTop = item(
            KeepOnTopCopy.title, .keepOnTop, key: "t", modifiers: [.command, .option], enabled: s.hasStream,
            symbol: "pin", help: KeepOnTopCopy.help)
        onTop.state = s.key?.keepOnTop == true ? .on : .off
        let window = NSMenu(title: "Window")
        // The system's window items; AppKit appends this app's own window
        // list (and ⌘` cycles it natively, WIN-29).
        for entry in [
            system("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"),
            system("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            onTop,
            .separator(),
            system("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ] {
            window.addItem(entry)
        }
        return window
    }

    private func helpMenu() -> NSMenu {
        menu(
            "Help",
            [item("Export Diagnostics…", .forward(.exportDiagnostics, url: nil), symbol: "doc.text.magnifyingglass")])
    }
}

extension ShimMenuBar: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        (menuItem as? ShimMenuItem)?.allowed ?? true
    }
}
