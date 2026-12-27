// The apps in the Mac window: the last line of the first page and the list
// that a search or ⌘K opens (DECK-3, DECK-8, DECK-26), the pins this Mac keeps
// per phone and the apps opened last from here (DECK-28). Pure, so every rule
// is pinned without a window.

import AppKit
import ContiguaCore
import SwiftUI

/// Where an app is drawn.
enum DeckSection: String, Equatable {
    case foot
    case list
}

/// One app on a page, in reading order.
struct DeckPageCell: Identifiable, Equatable {
    let section: DeckSection
    let app: AppInfo

    var id: String { "\(section.rawValue)/\(app.id)" }
}

enum DeckPage {
    /// The pins' limit (ISS-74): the ninth tile is refused, not queued.
    static let pinnedLimit = 8
    /// The ninth pin's menu item's help tag (ISS-74).
    static let pinFullHelp = "You can pin up to eight apps."
    /// How many the last apps opened fill the line up to.
    static let footCount = 6

    /// [DECK-26] Every pin in pin order, then the apps opened last from this
    /// Mac until the line has six. Never an app nobody asked for.
    static func foot(apps: [AppInfo], pinnedPkgs: [String], recentPkgs: [String]) -> [AppInfo] {
        let pins = Array(pinnedPkgs.prefix(pinnedLimit))
        var seen = Set<String>()
        let known = (pins + recentPkgs).compactMap { pkg in
            seen.insert(pkg).inserted ? apps.first { $0.pkg == pkg } : nil
        }
        return Array(known.prefix(max(footCount, known.filter { pins.contains($0.pkg) }.count)))
    }

    /// [DECK-8] The list: every app by name, or what a search finds, with the
    /// names that begin with it first.
    static func list(apps: [AppInfo], query: String) -> [AppInfo] {
        let found = sorted(GridNavigation.filter(unique(apps), query: query))
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return found }
        let begins = found.filter { $0.displayLabel.range(of: query, options: [.caseInsensitive, .anchored, .diacriticInsensitive]) != nil }
        let ids = Set(begins.map(\.id))
        return begins + found.filter { !ids.contains($0.id) }
    }

    /// Sorted by name, the way macOS sorts names ("App 2" before
    /// "App 10"): never the phone's own order. Equal names keep a
    /// stable order by their id.
    static func sorted(_ apps: [AppInfo]) -> [AppInfo] {
        apps.sorted { first, second in
            let order = first.displayLabel.localizedStandardCompare(second.displayLabel)
            if order != .orderedSame { return order == .orderedAscending }
            return first.id < second.id
        }
    }

    /// One cell per launch target, in the phone's order, deduplicated by id:
    /// a repeated entry drew neither tile (DECK-3, the person's empty slot).
    static func unique(_ apps: [AppInfo]) -> [AppInfo] {
        var seen = Set<String>()
        return apps.filter { seen.insert($0.id).inserted }
    }

    static func cells(_ apps: [AppInfo], in section: DeckSection) -> [DeckPageCell] {
        apps.map { DeckPageCell(section: section, app: $0) }
    }

    /// The page's visual rows, `columns` wide.
    static func rows(_ cells: [DeckPageCell], columns: Int) -> [[DeckPageCell]] {
        let width = max(columns, 1)
        return stride(from: 0, to: cells.count, by: width).map { Array(cells[$0..<min($0 + width, cells.count)]) }
    }

    /// The cell an arrow key moves to, over the page's own rows. The first
    /// arrow selects the first cell; left and right move one cell at a time
    /// through reading order; up and down keep the column and stay put when
    /// the next row is too short (today's rule, DECK-11).
    static func move(selection: String?, cells: [DeckPageCell],
                     rows: [[DeckPageCell]], _ direction: GridDirection) -> String? {
        guard !cells.isEmpty else { return nil }
        guard let selection,
              let index = cells.firstIndex(where: { $0.id == selection }) else {
            return cells[0].id
        }
        switch direction {
        case .left:
            return cells[max(index - 1, 0)].id
        case .right:
            return cells[min(index + 1, cells.count - 1)].id
        case .up, .down:
            guard let rowIndex = rows.firstIndex(where: { row in row.contains { $0.id == selection } }),
                  let column = rows[rowIndex].firstIndex(where: { $0.id == selection }) else {
                return selection
            }
            let target = direction == .up ? rowIndex - 1 : rowIndex + 1
            guard rows.indices.contains(target), rows[target].indices.contains(column) else {
                return selection
            }
            return rows[target][column].id
        }
    }
}

/// [DECK-28] The pins this Mac keeps for one phone. The Deck never writes to
/// the phone: the list is a stored preference per device, in pin order, at most
/// eight. A pin whose app the phone no longer lists is dropped silently.
struct DeckPins: Equatable {
    private(set) var pkgs: [String]

    init(_ pkgs: [String] = []) {
        var seen = Set<String>()
        var kept: [String] = []
        for pkg in pkgs where !pkg.isEmpty && seen.insert(pkg).inserted {
            kept.append(pkg)
        }
        if kept.count > DeckPage.pinnedLimit {
            kept.removeLast(kept.count - DeckPage.pinnedLimit)
        }
        self.pkgs = kept
    }

    var isFull: Bool { pkgs.count >= DeckPage.pinnedLimit }
    func contains(_ pkg: String) -> Bool { pkgs.contains(pkg) }

    /// Pin an app at the end of the list. A full list stays as it is (the ninth
    /// pin's menu item is disabled before this is called).
    func pinning(_ pkg: String) -> DeckPins {
        guard !pkg.isEmpty, !contains(pkg), !isFull else { return self }
        return DeckPins(pkgs + [pkg])
    }

    func unpinning(_ pkg: String) -> DeckPins {
        DeckPins(pkgs.filter { $0 != pkg })
    }

    /// Drop the pins of apps the phone no longer lists, keeping the others'
    /// order. Nothing is shown about a dropped pin: the app is gone.
    func pruning(_ installed: Set<String>) -> DeckPins {
        DeckPins(pkgs.filter { installed.contains($0) })
    }
}

/// [DECK-28] The pins' one store: the profile's defaults, one list per phone.
enum DeckPinStore {
    static func key(deviceId: String) -> String { "deckPins.\(deviceId)" }

    static func load(deviceId: String, from defaults: UserDefaults) -> DeckPins {
        guard !deviceId.isEmpty else { return DeckPins() }
        return DeckPins(defaults.stringArray(forKey: key(deviceId: deviceId)) ?? [])
    }

    static func save(_ pins: DeckPins, deviceId: String, to defaults: UserDefaults) {
        guard !deviceId.isEmpty else { return }
        defaults.set(pins.pkgs, forKey: key(deviceId: deviceId))
    }
}

/// [DECK-26] The apps opened last from this Mac, the newest first: package
/// names in the profile's defaults, one short list per phone, never on the wire.
enum DeckRecents {
    static let limit = 8

    static func key(deviceId: String) -> String { "deckRecents.\(deviceId)" }

    static func load(deviceId: String, from defaults: UserDefaults) -> [String] {
        guard !deviceId.isEmpty else { return [] }
        return defaults.stringArray(forKey: key(deviceId: deviceId)) ?? []
    }

    static func adding(_ pkg: String, to list: [String]) -> [String] {
        Array(([pkg] + list.filter { $0 != pkg }).prefix(limit))
    }

    /// Whether the list changed.
    static func note(_ pkg: String, deviceId: String, in defaults: UserDefaults) -> Bool {
        guard !deviceId.isEmpty, !pkg.isEmpty else { return false }
        let old = load(deviceId: deviceId, from: defaults)
        let new = adding(pkg, to: old)
        guard new != old else { return false }
        defaults.set(new, forKey: key(deviceId: deviceId))
        return true
    }

    static func forget(deviceId: String, in defaults: UserDefaults) {
        defaults.removeObject(forKey: key(deviceId: deviceId))
    }
}

/// [DECK-31] The Deck's title: the phone's name with one phone, a menu of the
/// remembered phones with two or more. Pure, so the rule is pinned without a
/// window; the view draws the rows.
enum DeckTitle {
    struct Row: Equatable {
        let id: String
        let name: String
        let checked: Bool
    }

    static func isMenu(phoneCount: Int) -> Bool { phoneCount > 1 }

    /// One row per remembered phone, the one in use checked.
    static func rows(_ phones: [(id: String, name: String)], inUse: String?) -> [Row] {
        phones.map { Row(id: $0.id, name: $0.name, checked: $0.id == inUse) }
    }
}
