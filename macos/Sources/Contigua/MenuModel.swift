// The rules behind the app's menus (docs/design/mac-redesign.md §3.8). Pure, so
// the checks, the enablement and the titles are unit tested here; the SwiftUI
// commands (MenuBar.swift) build every item and read these decisions. Nothing
// in the app inserts an AppKit item into a SwiftUI menu: SwiftUI rebuilds those
// menus, and an inserted item is dropped when it does.

import ContiguaCore
import ContiguaWindowHost
import Foundation

enum MenuModel {
    /// View ▸ the style items, top to bottom: Framed, Compact, Immersive.
    static let styles: [WindowStyle] = WindowStyle.allCases

    /// Exactly one of the styles is checked: the key stream window's style.
    static func styleChecked(_ item: WindowStyle, key: WindowStyle) -> Bool { item == key }

    /// Hide Controls is the Immersive pill's reveal choice: it needs a key
    /// stream window wearing Immersive. The item stays in the menu (a person
    /// finds it where it always was) but is disabled for Framed and Compact,
    /// where it does nothing; its stored choice is kept.
    static func hideControlsEnabled(hasStream: Bool, style: WindowStyle) -> Bool {
        hasStream && style == .immersive
    }

    /// Hide Controls' items, top to bottom (the three delays, a separator,
    /// Always Visible).
    static let hideControls: [FullScreenMenuItem] = FullScreenMenuModel.items

    /// The Density item that clears the app's override. It names the Settings
    /// default, so the person knows what "Default" restores.
    static func densityDefaultTitle(settings: Double) -> String {
        "Default (\(DensityRules.percentLabel(settings)))"
    }

    /// The percentage items: every option except the one the Default item
    /// already names, so the same value never appears twice.
    static func densityOptions(settings: Double) -> [(label: String, value: Double)] {
        WindowDensity.options.filter { abs($0.value - settings) > 0.0005 }
    }

    /// View ▸ Icon Size's items: the Deck's four icon-size steps (DECK-6). The
    /// space before the sign keeps them distinct from Density's app percentages
    /// in the same menu, which name a different setting.
    static func iconSizeTitle(_ value: CGFloat) -> String {
        "\(Int((Double(value) * 100).rounded())) %"
    }

    /// Phone ▸ Open Page on Mac ⌥⌘O (MENU-21): its title, always shown.
    static let openPageTitle = "Open Page on Mac"

    /// The item's state: enabled only for a key browser window (WIN-84) with a
    /// live picture and the phone online; disabled, never hidden, with the
    /// sentence that says what would make it work.
    struct OpenPageItem: Equatable {
        var enabled: Bool
        var help: String
    }

    static let openPageHelp = "Opens the page this browser window shows in your Mac's browser (⌥⌘O)"
    static let openPageNoBrowser = "Works in a browser window from your phone."
    static let openPageOffline = "Connect your phone to use these."
    static let openPageFrozen = "Works while the window shows a live picture."

    /// The link first (nothing can be sent), then the window (it must be a
    /// browser), then the picture (frozen by Live Text or a cover).
    static func openPage(hasStream: Bool, browser: Bool, frozen: Bool, offline: Bool) -> OpenPageItem {
        if hasStream, browser, offline { return OpenPageItem(enabled: false, help: openPageOffline) }
        guard hasStream, browser else { return OpenPageItem(enabled: false, help: openPageNoBrowser) }
        if frozen { return OpenPageItem(enabled: false, help: openPageFrozen) }
        return OpenPageItem(enabled: true, help: openPageHelp)
    }

    /// Phone ▸ Recent Pages ›, right after Open Page on Mac (MENU-22).
    enum RecentRow: Equatable {
        case page(RecentPageItem)
        case empty
        case separator
        case clear(enabled: Bool)
    }

    static let recentPagesSymbol = "clock.arrow.circlepath"
    static let recentPageSymbol = "globe"

    /// The submenu, top to bottom: the pages (or the disabled "No Recent
    /// Pages"), a separator, then Clear Menu, disabled with nothing to clear.
    /// Never a leading, trailing or doubled separator (MENU-11).
    static func recentRows(_ items: [RecentPageItem]) -> [RecentRow] {
        let head: [RecentRow] = items.isEmpty ? [.empty] : items.map { .page($0) }
        return head + [.separator, .clear(enabled: !items.isEmpty)]
    }
}
