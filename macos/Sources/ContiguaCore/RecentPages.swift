// Phone ▸ Recent Pages (docs/specs/menus.md MENU-22): the pages from the phone
// this Mac opened in its default browser this run — Open Page on Mac (WIN-84,
// MENU-21), the menu-bar card's page row (PANEL-30/31) and a link sent with
// Send to Mac (SHARE-4) — per phone, newest first.
//
// Memory only: nothing here touches UserDefaults or the disk, and nothing is
// logged (R-PRIV-1). The list goes when that phone disconnects or is
// forgotten, on Clear Menu, and with the app.

import Foundation

/// One remembered page. `title` is the phone's, when it sent one (PANEL-31);
/// the menu does not show it, the Mac window does (DECK-43).
public struct RecentPage: Equatable, Sendable {
    public var url: URL
    public var title: String?

    public init(url: URL, title: String? = nil) {
        self.url = url
        self.title = title
    }
}

/// One item of the submenu: what it reads and what it opens.
public struct RecentPageItem: Equatable, Sendable {
    public var title: String
    public var url: URL

    public init(title: String, url: URL) {
        self.title = title
        self.url = url
    }
}

/// The per-phone lists as one value. Every mutation is explicit; nothing
/// records on its own.
public struct RecentPages: Equatable, Sendable {
    /// The most pages one phone's list holds.
    public static let cap = 30
    /// The most of them the Phone menu lists; the Mac window lists them all.
    public static let menuCap = 8
    /// The longest item title, in characters (an ellipsis included).
    public static let maxTitle = 48

    /// The submenu's own words (MENU-13).
    public static let menuTitle = "Recent Pages"
    public static let emptyTitle = "No Recent Pages"
    public static let clearTitle = "Clear Menu"
    public static let clearListTitle = "Clear"

    private var byPhone: [String: [RecentPage]] = [:]

    public init() {}

    /// Records a page this Mac opened for `phoneID`. A URL the Mac would not
    /// open (`PageFrontURL`: not http/https, no host, a loopback host) or an
    /// empty phone id records nothing and returns false. A URL already in the
    /// list moves to the top; the oldest falls off past `cap`.
    @discardableResult
    public mutating func record(url: URL, title: String? = nil, for phoneID: String) -> Bool {
        guard !phoneID.isEmpty, let valid = PageFrontURL.validate(url.absoluteString) else { return false }
        var list = byPhone[phoneID] ?? []
        let known = list.first { $0.url.absoluteString == valid.absoluteString }?.title
        list.removeAll { $0.url.absoluteString == valid.absoluteString }
        list.insert(RecentPage(url: valid, title: PageFrontReply.cleanTitle(title) ?? known), at: 0)
        if list.count > Self.cap { list.removeLast(list.count - Self.cap) }
        byPhone[phoneID] = list
        return true
    }

    /// The phone's pages, newest first.
    public func entries(for phoneID: String) -> [RecentPage] {
        byPhone[phoneID] ?? []
    }

    /// Drops one phone's list (Clear Menu, a disconnect, a forget).
    public mutating func clear(for phoneID: String) {
        byPhone[phoneID] = nil
    }

    public mutating func clearAll() {
        byPhone.removeAll()
    }

    /// The submenu's items for one phone, newest first, every title unique.
    public func items(for phoneID: String) -> [RecentPageItem] {
        let pages = Array(entries(for: phoneID).prefix(Self.menuCap))
        return zip(Self.titles(for: pages.map(\.url)), pages).map { RecentPageItem(title: $0, url: $1.url) }
    }

    // MARK: - The titles

    /// Item titles for `urls` in order, never two the same (MENU-11). Each is
    /// its host (lowercased, without a leading `www.`); where two pages share
    /// a host, both read `host/path` (with the query when the paths match
    /// too); each is capped at `maxTitle` with an ellipsis in the middle; any
    /// title still taken gets " (2)", " (3)"… after the newest keeps it.
    public static func titles(for urls: [URL]) -> [String] {
        let hosts = urls.map(host(of:))
        var counts: [String: Int] = [:]
        for host in hosts { counts[host, default: 0] += 1 }
        let labels = zip(urls, hosts).map { url, host -> String in
            guard counts[host, default: 0] > 1 else { return host }
            let path = trimmedPath(url)
            let samePath = zip(urls, hosts).filter { $0.1 == host && trimmedPath($0.0) == path }.count > 1
            var label = path.isEmpty ? host : "\(host)/\(path)"
            if samePath, let query = url.query, !query.isEmpty { label += "?\(query)" }
            return label
        }
        var used = Set<String>()
        return labels.map { label in
            var title = cap(label, to: maxTitle)
            var n = 2
            while used.contains(title) {
                let suffix = " (\(n))"
                title = cap(label, to: maxTitle - suffix.count) + suffix
                n += 1
            }
            used.insert(title)
            return title
        }
    }

    /// What a page without a title is called: where it is on its site.
    public static func pathTitle(_ url: URL) -> String? {
        let path = trimmedPath(url)
        return path.isEmpty ? nil : cap(path, to: maxTitle)
    }

    public static func host(of url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        return host
    }

    /// The path (as `URL` decodes it) without its slashes at either end; a
    /// decoded line break or control character reads as a space, so a title
    /// stays one line.
    static func trimmedPath(_ url: URL) -> String {
        let flat = String(String.UnicodeScalarView(url.path.unicodeScalars.map {
            CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : $0
        }))
        return flat.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// `text` at most `limit` characters: the start and the end kept, an
    /// ellipsis between.
    static func cap(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        let keep = limit - 1
        let head = (keep + 1) / 2
        let tail = keep - head
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }
}
