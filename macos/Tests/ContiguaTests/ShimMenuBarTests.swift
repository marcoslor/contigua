// A Dock shim's menu bar "<App> (Phone)" and its Dock menu
// (docs/design/window-host.md §"The shim's menu bar", Rollout PR 4A): the bar
// is pure AppKit, built from the shared `MenuModel` rules and gated by the same
// `MenuValueGate` the host's bar uses (MENU-17); forwarded items post
// `menu.pick` and yield activation only for host windows (DOCK-10); the Dock
// menu lists the shim's own windows (WIN-26). The live spec rows change in PR 5;
// these tests name the rows the shim's bar mirrors.

import AppKit
import XCTest
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class ShimMenuBarTests: XCTestCase {
    private let app = "Notes (Pixel)"

    private func snapshot(
        key: StreamMenuValues? = StreamMenuValues(stream: 3, style: .compact, densityPackage: "com.example.notes"),
        online: Bool = true, menu: WindowHostMenuState = WindowHostMenuState(newWindowTitle: "New Notes Window")
    ) -> ShimMenuSnapshot {
        ShimMenuSnapshot(appName: app, key: key, showTouches: true, revealDelay: .short, settingsDensity: 1,
                         online: online, menu: menu)
    }

    private func bar(_ commands: ((ShimMenuCommand) -> Void)? = nil) -> ShimMenuBar {
        ShimMenuBar(installs: false) { commands?($0) }
    }

    private func submenu(_ bar: NSMenu, _ title: String) -> NSMenu? {
        bar.item(withTitle: title)?.submenu
    }

    private func titles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : $0.title }
    }

    // MARK: Structure (MENU-1, MENU-5, MENU-8)

    func testTheBarIsTheAppsOwnWithEveryMenu_MENU1() {
        let menu = bar().build(snapshot())
        XCTAssertEqual(titles(menu), [app, "File", "Edit", "View", "Phone", "Navigate", "Window", "Help"])
        let appMenu = submenu(menu, app)
        XCTAssertEqual(
            titles(appMenu),
            ["About \(app)", "-", "Settings…", "-", "Services", "-", "Hide \(app)", "Hide Others", "Show All", "-",
             "Quit \(app)"])
        XCTAssertEqual(appMenu?.item(withTitle: "Settings…")?.keyEquivalent, ",")
        XCTAssertEqual(appMenu?.item(withTitle: "Quit \(app)")?.keyEquivalent, "q")
        XCTAssertEqual(appMenu?.item(withTitle: "Quit \(app)")?.action, #selector(NSApplication.terminate(_:)))
        XCTAssertEqual(appMenu?.item(withTitle: "Hide \(app)")?.keyEquivalent, "h")
        XCTAssertEqual(titles(submenu(menu, "File")), ["New Notes Window", "-", "Close", "Close All"])
        XCTAssertEqual(submenu(menu, "File")?.item(withTitle: "Close All")?.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(titles(submenu(menu, "Edit")), ["Undo", "Redo", "-", "Cut", "Copy", "Paste", "Select All"])
        XCTAssertEqual(titles(submenu(menu, "Help")), ["Export Diagnostics…"])
        XCTAssertEqual(titles(submenu(menu, "Navigate")), ["Back", "Home", "Recents"])
    }

    /// Not in a shim's bar: Icon Size (the Deck's) and Turn Off Phone Screen
    /// (the Phone Mirror's).
    func testTheShimsBarHasNoIconSizeAndNoTurnOffPhoneScreen_MENU5() {
        let menu = bar().build(snapshot())
        let all = menu.items.flatMap { item in (item.submenu?.items ?? []).map(\.title) }
        XCTAssertFalse(all.contains("Icon Size"))
        XCTAssertFalse(all.contains("Turn Off Phone Screen"))
        XCTAssertEqual(
            titles(submenu(menu, "Phone")),
            ["Find Apps", "Phone Mirror", "Open Current App on Mac", ContinueOnPhoneCopy.title, MenuModel.openPageTitle,
             RecentPages.menuTitle, PasteFromPhoneCopy.title, "-", "Do Not Disturb", "Personal Hotspot", "Ring Phone", "-", "Add Phone…",
             "Install APK…"])
    }

    /// ⌥⌘F sits on the checked style (MENU-4); a pick of another style sets it.
    func testTheStyleKeyFollowsTheCheckedStyle_MENU4() {
        var commands: [ShimMenuCommand] = []
        let shimBar = bar { commands.append($0) }
        shimBar.start(snapshot())
        let view = submenu(shimBar.current!, "View")!
        for style in WindowStyle.allCases {
            let item = view.item(withTitle: style.label)!
            XCTAssertEqual(item.state == .on, style == .compact, style.label)
            XCTAssertEqual(item.keyEquivalent, style == .compact ? "f" : "", style.label)
        }
        XCTAssertEqual(view.item(withTitle: "Compact")?.keyEquivalentModifierMask, [.command, .option])
        view.performActionForItem(at: view.indexOfItem(withTitle: "Immersive"))
        view.performActionForItem(at: view.indexOfItem(withTitle: "Compact"))
        XCTAssertEqual(commands, [.style(.set(.immersive)), .style(.next)])
    }

    func testHideControlsIsForAnImmersiveKeyWindowOnly_MENU4() {
        let shimBar = bar()
        let compact = submenu(shimBar.build(snapshot()), "View")!.item(withTitle: "Hide Controls")!
        XCTAssertFalse(compact.isEnabled)
        let immersive = submenu(
            shimBar.build(snapshot(key: StreamMenuValues(stream: 3, style: .immersive))), "View")!
            .item(withTitle: "Hide Controls")!
        XCTAssertTrue(immersive.isEnabled)
        XCTAssertEqual(immersive.submenu?.items.filter { $0.state == .on }.map(\.title), [RevealDelay.short.label])
    }

    func testNavigateIsDisabledWhileFrozenOrOffline_MENU6() {
        let shimBar = bar()
        func enabled(_ s: ShimMenuSnapshot) -> [Bool] {
            submenu(shimBar.build(s), "Navigate")!.items.map(\.isEnabled)
        }
        // Home and Recents stay visible and disabled in an app-window shim (MENU-6 / MENU-S4).
        XCTAssertEqual(enabled(snapshot()), [true, false, false])
        XCTAssertEqual(enabled(snapshot(key: StreamMenuValues(stream: 3, frozen: true))), [false, false, false])
        XCTAssertEqual(enabled(snapshot(online: false)), [false, false, false])
        XCTAssertEqual(enabled(snapshot(key: StreamMenuValues(stream: 3, phoneOffline: true))), [false, false, false])
        XCTAssertEqual(enabled(snapshot(key: nil)), [false, false, false])
    }

    /// Density's Default names the Settings value and the override is checked.
    func testDensityFollowsTheKeyWindowsOverride() {
        let s = snapshot(key: StreamMenuValues(stream: 3, densityPackage: "p", densityOverride: 1.25))
        let density = submenu(bar().build(s), "View")!.item(withTitle: "Density")!
        XCTAssertTrue(density.isEnabled)
        XCTAssertEqual(density.submenu?.items.first?.title, "Default (100%)")
        XCTAssertEqual(density.submenu?.items.filter { $0.state == .on }.map(\.title), ["125%"])
        let none = submenu(bar().build(snapshot(key: StreamMenuValues(stream: 3))), "View")!.item(withTitle: "Density")!
        XCTAssertFalse(none.isEnabled, "no app package: nothing to remember")
    }

    /// The hidden ⌃⌘F keeps its key while hidden (MENU-8).
    func testTheFullScreenAlternateIsHiddenWithItsKey_MENU8() {
        let full = submenu(bar().build(snapshot()), "View")!.items.first { $0.keyEquivalent == "f" && $0.isHidden }
        XCTAssertEqual(full?.keyEquivalentModifierMask, [.control, .command])
        XCTAssertEqual(full?.allowsKeyEquivalentWhenHidden, true)
    }

    /// Recent Pages come from `menu.state` through `MenuModel.recentRows`.
    func testRecentPagesAreTheHostsRows_MENU22() {
        let page = WindowHostRecentPage(title: "Example", url: "https://example.com/")
        var commands: [ShimMenuCommand] = []
        let shimBar = bar { commands.append($0) }
        shimBar.start(snapshot(menu: WindowHostMenuState(recentPages: [page])))
        let recent = submenu(shimBar.current!, "Phone")!.item(withTitle: RecentPages.menuTitle)!.submenu!
        XCTAssertEqual(titles(recent), ["Example", "-", RecentPages.clearTitle])
        recent.performActionForItem(at: 0)
        recent.performActionForItem(at: 2)
        XCTAssertEqual(commands, [.forward(.recentPage, url: "https://example.com/"), .forward(.clearRecentPages, url: nil)])
        let empty = submenu(bar().build(snapshot()), "Phone")!.item(withTitle: RecentPages.menuTitle)!.submenu!
        XCTAssertEqual(titles(empty), [RecentPages.emptyTitle, "-", RecentPages.clearTitle])
        XCTAssertEqual(empty.items.filter { !$0.isSeparatorItem }.map(\.isEnabled), [false, false],
                       "No Recent Pages and Clear Menu are disabled with nothing to clear")
    }

    // MARK: The cadence (MENU-17)

    /// A change waits while a menu tracks and lands, once, when it closes;
    /// an unchanged value is never a rebuild.
    func testTheBarNeverRebuildsWhileAMenuTracks_MENU17() {
        let shimBar = bar()
        shimBar.start(snapshot())
        XCTAssertEqual(shimBar.builds, 1)
        shimBar.update(snapshot())
        XCTAssertEqual(shimBar.builds, 1, "the same value is no change")
        shimBar.tracking(true)
        shimBar.update(snapshot(online: false))
        shimBar.update(snapshot(key: nil))
        XCTAssertEqual(shimBar.builds, 1, "nothing rebuilds under an open menu")
        shimBar.tracking(false)
        XCTAssertEqual(shimBar.builds, 2)
        XCTAssertEqual(shimBar.applied, snapshot(key: nil), "the latest value lands")
        shimBar.update(snapshot(key: nil))
        XCTAssertEqual(shimBar.builds, 2)
    }

    // MARK: The driver: forwarded items, the Dock menu

    private func driver() -> WindowHostShimDriver {
        let driver = WindowHostShimDriver(
            deviceId: "phone-1", pkg: "com.example.notes", label: "Notes", token: "t", profileName: "default",
            hostURL: nil, automatic: true, socketPath: "/tmp/none.sock", defaults: makeIsolatedDefaults("shimbar"))
        driver.appliesIcon = false
        driver.startMenuBar(installs: false)
        return driver
    }

    private func picks(_ sent: LockedBox<[WindowHostControl]>) -> [WindowHostMenuPick] {
        sent.value.compactMap { if case .menuPick(let pick) = $0 { return pick } else { return nil } }
    }

    /// Items that show a host window yield to the host first; the rest post
    /// without yielding (DOCK-10). Each posts one `menu.pick`.
    func testForwardedItemsPickAndYieldOnlyForHostWindows_DOCK10() {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        var yields = 0
        shim.yieldToHost = { yields += 1 }
        for item in WindowHostMenuItem.allCases where !item.needsURL {
            shim.runMenuCommand(.forward(item, url: nil))
        }
        XCTAssertEqual(picks(sent).map(\.item), WindowHostMenuItem.allCases.filter { !$0.needsURL })
        XCTAssertEqual(yields, WindowHostMenuItem.allCases.filter(\.bringsHostForward).count)
        shim.runMenuCommand(.forward(.recentPage, url: nil))
        XCTAssertEqual(picks(sent).count, WindowHostMenuItem.allCases.filter { !$0.needsURL }.count,
                       "a page item without its URL posts nothing")
        // Through the built bar: Find Apps yields, Ring Phone does not.
        yields = 0
        let phone = submenu(shim.menuBar!.current!, "Phone")!
        phone.performActionForItem(at: phone.indexOfItem(withTitle: "Find Apps"))
        XCTAssertEqual(yields, 1)
        XCTAssertEqual(picks(sent).last?.item, .findApps)
    }

    /// The shim's bar follows `menu.state` and its own key window.
    func testTheBarFollowsTheHostsMenuState_MENU17() {
        let shim = driver()
        shim.receiveControl(.menuState(WindowHostMenuState(mirrorEnabled: true, newWindowTitle: "New Notes Window",
                                                           newWindowEnabled: true)))
        shim.refreshMenuBar()
        let file = submenu(shim.menuBar!.current!, "File")!
        XCTAssertEqual(file.items.first?.title, "New Notes Window")
        XCTAssertTrue(file.items.first?.isEnabled == true)
        XCTAssertTrue(submenu(shim.menuBar!.current!, "Phone")!.item(withTitle: "Phone Mirror")!.isEnabled)
        shim.performMenuKey(.streamBecameKey(StreamMenuValues(stream: 2, style: .immersive)))
        shim.refreshMenuBar()
        XCTAssertEqual(shim.menuBar?.applied?.key?.style, .immersive)
    }

    private func attach(_ stream: UInt32, title: String) -> WindowHostAttach {
        WindowHostAttach(stream: stream, kind: .app, pkg: "com.example.notes", deviceId: "phone-1", title: title,
                         label: "Notes", style: "", density: 1, onTop: false, key: false, agent: false)
    }

    /// WIN-26: the Dock menu is New <App> Window, then the shim's windows front
    /// to back with the front one checked; a window row raises it here, New
    /// asks the host for one more window of this app.
    func testTheDockMenuListsTheShimsOwnWindows_WIN26() throws {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        shim.receiveControl(.menuState(WindowHostMenuState(newWindowTitle: "New Notes Window", newWindowEnabled: true)))
        shim.openWindowForTesting(attach(11, title: "Groceries"))
        shim.openWindowForTesting(attach(12, title: "Ideas"))
        _ = shim.controller(for: 11)?.setTaskLabel("Groceries")
        _ = shim.controller(for: 12)?.setTaskLabel("Ideas")
        defer {
            shim.controller(for: 11)?.window?.close()
            shim.controller(for: 12)?.window?.close()
        }
        shim.controller(for: 12)?.window?.orderFrontRegardless()

        let rows = shim.dockMenuRows()
        XCTAssertEqual(rows.first?.title, "New Notes Window")
        XCTAssertEqual(rows.first?.action, .newWindow)
        XCTAssertEqual(rows.dropFirst().compactMap(\.stream), [12, 11])
        XCTAssertEqual(rows.dropFirst().map(\.checked), [true, false])
        XCTAssertEqual(rows.filter(\.checked).count, 1, "only the front window is checked")

        let menu = try XCTUnwrap(shim.applicationDockMenu(NSApp))
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items.first?.keyEquivalent, "n")
        let back = try XCTUnwrap(rows.firstIndex { $0.stream == 11 })
        menu.performActionForItem(at: back + 1)  // the separator sits after New
        XCTAssertTrue(shim.controller(for: 11)?.window?.isVisible == true)
        menu.performActionForItem(at: 0)
        XCTAssertTrue(sent.value.contains { control in
            if case .streamControl(let value) = control { return value.controlType == .windowOpenAdditional }
            return false
        })
    }

    /// A disabled New row carries the host's sentence and sends nothing (WIN-27).
    func testADisabledNewRowSendsNothing_WIN27() {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        shim.receiveControl(.menuState(WindowHostMenuState(newWindowTitle: "New Notes Window", newWindowEnabled: false,
                                                           newWindowHelp: "Close a Notes window to open another.")))
        shim.openWindowForTesting(attach(21, title: "A"))
        defer { shim.controller(for: 21)?.window?.close() }
        let menu = shim.dockMenu()
        XCTAssertFalse(menu.items[0].isEnabled)
        XCTAssertEqual(menu.items[0].toolTip, "Close a Notes window to open another.")
        sent.update { $0.removeAll() }
        shim.dockPick(menu.items[0])
        XCTAssertFalse(sent.value.contains { if case .streamControl = $0 { return true } else { return false } })
    }

    /// Navigate ▸ Back sends `0x05` nav("back") while the picture is live and
    /// does nothing while frozen or offline; Home and Recents stay disabled in
    /// an app-window shim and send nothing (MENU-6).
    func testNavigateBackSendsNavFrameAndHomeRecentsStayDisabled_MENU6() throws {
        let shim = driver()
        let frames = LockedBox<[WindowHostFrame]>([])
        shim.channel.setFrameTap { frame in frames.update { $0.append(frame) } }
        shim.openWindowForTesting(attach(3, title: "Notes"))
        defer { shim.controller(for: 3)?.window?.close() }
        let controller = try XCTUnwrap(shim.controller(for: 3))
        controller.noteFirstFrame()
        shim.performMenuKey(.streamBecameKey(StreamMenuValues(stream: 3, style: .compact, densityPackage: "com.example.notes")))
        shim.refreshMenuBar()

        let navigate = try XCTUnwrap(submenu(shim.menuBar!.current!, "Navigate"))
        XCTAssertEqual(navigate.items.map(\.isEnabled), [true, false, false])
        navigate.performActionForItem(at: 0)
        XCTAssertEqual(frames.value, [.inputEvent(stream: 3, event: .nav(WindowHostNav.back))])

        navigate.performActionForItem(at: 1)
        navigate.performActionForItem(at: 2)
        XCTAssertEqual(frames.value.count, 1, "Home and Recents never send in an app-window shim")

        XCTAssertTrue(controller.enterLiveText())
        navigate.performActionForItem(at: 0)
        XCTAssertEqual(frames.value.count, 1, "Back does nothing while frozen in Live Text")
        controller.exitLiveText(.menu)

        shim.receiveControl(
            .sessionState(WindowHostSessionState(linkPhase: "offline", phoneName: "Pixel", maxWindows: 4, online: false)))
        shim.refreshMenuBar()
        let offlineNav = try XCTUnwrap(submenu(shim.menuBar!.current!, "Navigate"))
        XCTAssertEqual(offlineNav.items.map(\.isEnabled), [false, false, false])
        offlineNav.performActionForItem(at: 0)
        XCTAssertEqual(frames.value.count, 1, "Back does nothing while offline")
    }

    /// View ▸ Show Touches updates the shim's windows immediately and notifies
    /// the host without yielding activation (MENU-17).
    func testShowTouchesTogglesLocallyAndNotifiesHost_MENU17() throws {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        var yields = 0
        shim.yieldToHost = { yields += 1 }
        shim.openWindowForTesting(attach(4, title: "Notes"))
        defer { shim.controller(for: 4)?.window?.close() }
        shim.refreshMenuBar()

        XCTAssertTrue(shim.showTouches)
        let view = try XCTUnwrap(submenu(shim.menuBar!.current!, "View"))
        view.performActionForItem(at: view.indexOfItem(withTitle: "Show Touches"))
        XCTAssertFalse(shim.showTouches)
        XCTAssertEqual(shim.controller(for: 4)?.videoView.showsTouches, false)
        XCTAssertEqual(picks(sent), [WindowHostMenuPick(item: .toggleShowTouches)])
        XCTAssertEqual(yields, 0)
    }
}
