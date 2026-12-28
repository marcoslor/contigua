// The host's half of a Dock shim's menu bar (docs/design/window-host.md §"The
// shim's menu bar", Rollout PR 4A): what the shim's bar shows that only the host
// knows (`menu.state`), and what each forwarded item does (`menu.pick`). Both
// read the same mappings the host's own bar reads — `MenuSnapshot.Phone` over
// `PhoneControlsState` and `PhoneControlsActions` — so the two bars cannot
// disagree (MENU-5, MENU-17). Nothing here logs a value: URLs and titles stay
// on the socket.

import AppKit
import ContiguaCore
import ContiguaWindowHost

extension ConnectionController {
    /// Hands the window host this controller's menu values and actions.
    func bindWindowHostMenus(_ server: WindowHostServer) {
        server.menuState = { [weak self] key in
            self?.windowHostMenuState(pkg: key.pkg, deviceId: key.deviceId) ?? WindowHostMenuState()
        }
        server.onMenuPick = { [weak self] pick, _ in self?.runWindowHostMenuPick(pick) }
    }

    /// `menu.state` for one shim's app: the Phone menu's values, its New
    /// <App> Window item, the phone's Recent Pages and whether it is a browser.
    func windowHostMenuState(pkg: String, deviceId: String) -> WindowHostMenuState {
        let phone = MenuSnapshot.Phone(PhoneControlsState(controller: self))
        let item = windows.newWindowItem(for: pkg, deviceId: deviceId)
        return WindowHostMenuState(
            mirrorEnabled: phone.mirrorEnabled, continueEnabled: phone.continueEnabled,
            continueTitle: phone.continueTitle, continueHelp: phone.continueHelp,
            pasteEnabled: phone.pasteEnabled, online: phone.online, dndEnabled: phone.dndEnabled,
            dndOn: phone.dndOn, hotspotEnabled: phone.hotspotEnabled, hotspotMenu: phone.hotspotMenu,
            ringEnabled: phone.ringEnabled, ringing: phone.ringing,
            ringTitle: phone.ringTitle, installEnabled: phone.installEnabled,
            installTitle: phone.installTitle, newWindowTitle: item.title, newWindowEnabled: item.enabled,
            newWindowHelp: item.help,
            recentPages: recentPageItems.map { WindowHostRecentPage(title: $0.title, url: $0.url.absoluteString) },
            isBrowser: windows.appsByPkg[pkg]?.browser == true)
    }

    /// A shim's forwarded item: the same function the host's own bar runs.
    /// The shim already yielded activation for the items that show a host
    /// window (DOCK-10).
    func runWindowHostMenuPick(_ pick: WindowHostMenuPick) {
        let actions = PhoneControlsActions(controller: self) { DeckWindow.open() }
        switch pick.item {
        case .settings:
            openSettingsWindow()
        case .findApps:
            actions.findApps()
        case .phoneMirror:
            actions.openPhoneScreen()
        case .addPhone:
            DeckWindow.open()
            sheet = .addPhone
        case .installApk:
            actions.installApk()
        case .exportDiagnostics:
            exportDiagnostics()
        case .continueOnMac:
            actions.continueOnMac()
        case .pasteFromPhone:
            actions.pasteFromPhone()
        case .toggleDnd:
            let on = MenuSnapshot.Phone(PhoneControlsState(controller: self)).dndOn
            actions.setDnd(!on)
        case .hotspotWifi: actions.pickHotspot(.wifi)
        case .hotspotMobile: actions.pickHotspot(.mobile)
        case .hotspotJoin: actions.pickHotspot(.join)
        case .hotspotOff: actions.pickHotspot(.off)
        case .hotspotSettings: actions.pickHotspot(.settings)
        case .ringPhone:
            if MenuSnapshot.Phone(PhoneControlsState(controller: self)).ringing {
                actions.stopRing()
            } else {
                actions.ring()
            }
        case .recentPage:
            guard let url = pick.url.flatMap(URL.init(string:)) else { return }
            openRecentPage(url)
        case .clearRecentPages:
            clearRecentPages()
        case .openPage:
            // WIN-84: the page a shim's browser window named, validated as the
            // in-process window's machine validates it.
            guard let url = pick.url.flatMap(PageFrontURL.validate) else { return }
            windows.openPhonePage(url)
        case .cancelDrop:
            cancelDrop()
        case .toggleShowTouches:
            windows.showTouches.toggle()
        }
    }

    /// A4: the Dock's 1296 px icon reached the cache; a shim that launched
    /// without it upgrades (DOCK-11).
    func windowHostDockIconArrived(pkg: String, deviceId: String) {
        windows.remoteHost?.dockIconArrived(deviceId: deviceId, pkg: pkg)
    }
}
