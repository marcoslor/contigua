// WindowHostWire's parity messages (docs/PROTOCOL.md §"Local: window host",
// docs/design/window-host.md §Rollout PR 4A): the shim's menu bar, ⌘V's paste
// intent, Finder drops, the drop and paste pills, Open Page on Mac's reply,
// Continue on Phone's refusal and A4's live icon. Each struct carries `"t"` and
// refuses a payload whose `"t"` names another message, as every v1 message does.
//
// What travels here is the person's (drop URLs, page URLs, pill words, recent
// pages, the icon's PNG): it stays on the `0600` socket and is never logged.
//
// Foundation only: both sides of the socket link ContiguaCore.

import Foundation

// MARK: - The forwarded menu items

/// A shim menu item the host runs (`menu.pick`): the same action function the
/// host's own bar runs. A closed set; an unknown token does not decode.
public enum WindowHostMenuItem: String, Codable, CaseIterable, Equatable, Sendable {
    case settings
    case findApps
    case phoneMirror
    case addPhone
    case installApk
    case exportDiagnostics
    case continueOnMac
    case pasteFromPhone
    case toggleDnd
    case hotspotWifi
    case hotspotMobile
    case hotspotJoin
    case hotspotOff
    case hotspotSettings
    case ringPhone
    /// Phone ▸ Recent Pages ▸ one page; `url` names it.
    case recentPage
    case clearRecentPages
    /// Open Page on Mac's answer reached the shim's window: the host opens
    /// `url` in the Mac's browser and adds it to Recent Pages (WIN-84).
    case openPage
    /// The drop pill's Cancel in a shim's window (FILES-14).
    case cancelDrop
    /// View ▸ Show Touches toggled in a shim, synced across host and shims (MENU-17).
    case toggleShowTouches

    public init(hotspot pick: HotspotPick) {
        switch pick {
        case .wifi: self = .hotspotWifi
        case .mobile: self = .hotspotMobile
        case .join: self = .hotspotJoin
        case .off: self = .hotspotOff
        case .settings: self = .hotspotSettings
        }
    }

    /// Items that bring one of `Contigua.app`'s windows forward: the shim
    /// yields activation to the host before it posts them (DOCK-10). The rest
    /// show nothing on the Mac and post without yielding.
    public var bringsHostForward: Bool {
        switch self {
        case .settings, .findApps, .phoneMirror, .addPhone, .installApk, .exportDiagnostics, .hotspotSettings:
            return true
        case .continueOnMac, .pasteFromPhone, .toggleDnd, .hotspotWifi, .hotspotMobile, .hotspotJoin,
            .hotspotOff, .ringPhone, .recentPage,
            .clearRecentPages, .openPage, .cancelDrop, .toggleShowTouches:
            return false
        }
    }

    /// Whether the item names a page (`url` must be present).
    public var needsURL: Bool { self == .recentPage || self == .openPage }
}

/// `menu.pick`: one forwarded item, from the shim's window `stream` when it
/// acted on one.
public struct WindowHostMenuPick: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .menuPick

    public var item: WindowHostMenuItem
    public var stream: UInt32?
    public var url: String?

    private enum CodingKeys: String, CodingKey { case t, item, stream, url }

    public init(item: WindowHostMenuItem, stream: UInt32? = nil, url: String? = nil) {
        self.item = item
        self.stream = stream
        self.url = url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        item = try container.decode(WindowHostMenuItem.self, forKey: .item)
        stream = try container.decodeIfPresent(UInt32.self, forKey: .stream)
        url = try container.decodeIfPresent(String.self, forKey: .url)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(item, forKey: .item)
        try container.encodeIfPresent(stream, forKey: .stream)
        try container.encodeIfPresent(url, forKey: .url)
    }
}

// MARK: - Shim → host: paste and drops

/// `window.pasteIntent`: ⌘V (or ⇧⌘V, `share`) in the shim's window. The shim
/// never reads the pasteboard; the host reads its own for that stream
/// (SHARE-2, SHARE-16, SHARE-17).
public struct WindowHostPasteIntent: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowPasteIntent

    public var stream: UInt32
    public var share: Bool

    private enum CodingKeys: String, CodingKey { case t, stream, share }

    public init(stream: UInt32, share: Bool = false) {
        self.stream = stream
        self.share = share
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        share = try container.decodeIfPresent(Bool.self, forKey: .share) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(share, forKey: .share)
    }
}

/// `window.dropFiles`: Finder files dropped on (or ⌘V'd as files into) the
/// shim's window, as `file://` URLs, with the drop point in the window's
/// picture (points). The URLs are the person's: never logged.
public struct WindowHostDropFiles: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowDropFiles

    public var stream: UInt32
    public var urls: [String]
    public var x: Double
    public var y: Double

    private enum CodingKeys: String, CodingKey { case t, stream, urls, x, y }

    public init(stream: UInt32, urls: [String], x: Double = 0, y: Double = 0) {
        self.stream = stream
        self.urls = urls
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        urls = try container.decode([String].self, forKey: .urls)
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(urls, forKey: .urls)
        try container.encode(x, forKey: .x)
        try container.encode(y, forKey: .y)
    }

    /// The `file://` URLs that parse; anything else is dropped here.
    public var fileURLs: [URL] {
        urls.compactMap { URL(string: $0) }.filter(\.isFileURL)
    }
}

/// A drag over the shim's window: the target's enter and exit (informational
/// for the host), or the drop of sources that are not plain files (SHARE-18).
public enum WindowHostDropPhase: String, Codable, CaseIterable, Equatable, Sendable {
    case enter
    case update
    case exit
    case drop
}

/// `window.dropDrag`: a drag's phase over the shim's window. A `drop` carries
/// the sources a shim can hand over: a dragged link (`remote`) or image bytes
/// (`image`, base64, with `mime`; at most `ClipImage`'s 8 MiB). Promised files
/// are received in the shim and arrive as `window.dropFiles`.
public struct WindowHostDropDrag: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowDropDrag
    /// The image cap the drop path takes (the phone's clipboard image cap).
    public static let maxImageBytes = 8 * 1024 * 1024

    public var stream: UInt32
    public var phase: WindowHostDropPhase
    public var x: Double
    public var y: Double
    public var remote: String?
    public var image: String?
    public var mime: String?

    private enum CodingKeys: String, CodingKey { case t, stream, phase, x, y, remote, image, mime }

    public init(
        stream: UInt32, phase: WindowHostDropPhase, x: Double = 0, y: Double = 0,
        remote: String? = nil, image: String? = nil, mime: String? = nil
    ) {
        self.stream = stream
        self.phase = phase
        self.x = x
        self.y = y
        self.remote = remote
        self.image = image
        self.mime = mime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        phase = try container.decode(WindowHostDropPhase.self, forKey: .phase)
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0
        remote = try container.decodeIfPresent(String.self, forKey: .remote)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        mime = try container.decodeIfPresent(String.self, forKey: .mime)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(phase, forKey: .phase)
        try container.encode(x, forKey: .x)
        try container.encode(y, forKey: .y)
        try container.encodeIfPresent(remote, forKey: .remote)
        try container.encodeIfPresent(image, forKey: .image)
        try container.encodeIfPresent(mime, forKey: .mime)
    }

    /// The image bytes, when present, decodable and within the cap.
    public var imageData: Data? {
        guard let image, image.utf8.count <= ((Self.maxImageBytes + 2) / 3) * 4,
            let data = Data(base64Encoded: image), !data.isEmpty,
            data.count <= Self.maxImageBytes
        else { return nil }
        return data
    }
}

// MARK: - Host → shim: menus

/// One Recent Pages row (MENU-22): what it reads and what it opens.
public struct WindowHostRecentPage: Codable, Equatable, Sendable {
    public var title: String
    public var url: String

    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }
}

/// `menu.state`: the host-owned values a shim's bar shows (MENU-5, MENU-17,
/// WIN-27): the Phone menu's items from the panel's own mapping, File ▸ New
/// <App> Window for this shim's app, the phone's Recent Pages and whether the
/// app is a browser (WIN-84). The host pushes it when it differs from the
/// shim's last copy.
public struct WindowHostMenuState: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .menuState

    public var mirrorEnabled: Bool
    public var continueEnabled: Bool
    public var continueTitle: String
    public var continueHelp: String?
    public var pasteEnabled: Bool
    public var online: Bool
    public var dndEnabled: Bool
    public var dndOn: Bool
    public var hotspotEnabled: Bool
    public var hotspotMenu: [HotspotMenuRow]
    public var ringEnabled: Bool
    public var ringing: Bool
    public var ringTitle: String
    public var installEnabled: Bool
    public var installTitle: String
    public var newWindowTitle: String
    public var newWindowEnabled: Bool
    public var newWindowHelp: String?
    public var recentPages: [WindowHostRecentPage]
    public var isBrowser: Bool

    private enum CodingKeys: String, CodingKey {
        case t, mirrorEnabled, continueEnabled, continueTitle, continueHelp, pasteEnabled, online,
            dndEnabled, dndOn, hotspotEnabled, hotspotMenu, ringEnabled, ringing, ringTitle, installEnabled, installTitle,
            newWindowTitle, newWindowEnabled, newWindowHelp, recentPages, isBrowser
    }

    public init(
        mirrorEnabled: Bool = false, continueEnabled: Bool = false,
        continueTitle: String = "Open Current App on Mac", continueHelp: String? = nil,
        pasteEnabled: Bool = false, online: Bool = false, dndEnabled: Bool = false,
        dndOn: Bool = false, hotspotEnabled: Bool = false, hotspotMenu: [HotspotMenuRow] = [], ringEnabled: Bool = false, ringing: Bool = false,
        ringTitle: String = "Ring Phone", installEnabled: Bool = false,
        installTitle: String = "Install APK…", newWindowTitle: String = "New Window",
        newWindowEnabled: Bool = false, newWindowHelp: String? = nil,
        recentPages: [WindowHostRecentPage] = [], isBrowser: Bool = false
    ) {
        self.mirrorEnabled = mirrorEnabled
        self.continueEnabled = continueEnabled
        self.continueTitle = continueTitle
        self.continueHelp = continueHelp
        self.pasteEnabled = pasteEnabled
        self.online = online
        self.dndEnabled = dndEnabled
        self.dndOn = dndOn
        self.hotspotEnabled = hotspotEnabled
        self.hotspotMenu = hotspotMenu
        self.ringEnabled = ringEnabled
        self.ringing = ringing
        self.ringTitle = ringTitle
        self.installEnabled = installEnabled
        self.installTitle = installTitle
        self.newWindowTitle = newWindowTitle
        self.newWindowEnabled = newWindowEnabled
        self.newWindowHelp = newWindowHelp
        self.recentPages = recentPages
        self.isBrowser = isBrowser
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: c, forKey: .t)
        mirrorEnabled = try c.decode(Bool.self, forKey: .mirrorEnabled)
        continueEnabled = try c.decode(Bool.self, forKey: .continueEnabled)
        continueTitle = try c.decode(String.self, forKey: .continueTitle)
        continueHelp = try c.decodeIfPresent(String.self, forKey: .continueHelp)
        pasteEnabled = try c.decode(Bool.self, forKey: .pasteEnabled)
        online = try c.decode(Bool.self, forKey: .online)
        dndEnabled = try c.decode(Bool.self, forKey: .dndEnabled)
        dndOn = try c.decode(Bool.self, forKey: .dndOn)
        hotspotEnabled = try c.decode(Bool.self, forKey: .hotspotEnabled)
        hotspotMenu = try c.decode([HotspotMenuRow].self, forKey: .hotspotMenu)
        ringEnabled = try c.decode(Bool.self, forKey: .ringEnabled)
        ringing = try c.decode(Bool.self, forKey: .ringing)
        ringTitle = try c.decode(String.self, forKey: .ringTitle)
        installEnabled = try c.decode(Bool.self, forKey: .installEnabled)
        installTitle = try c.decode(String.self, forKey: .installTitle)
        newWindowTitle = try c.decode(String.self, forKey: .newWindowTitle)
        newWindowEnabled = try c.decode(Bool.self, forKey: .newWindowEnabled)
        newWindowHelp = try c.decodeIfPresent(String.self, forKey: .newWindowHelp)
        recentPages = try c.decodeIfPresent([WindowHostRecentPage].self, forKey: .recentPages) ?? []
        isBrowser = try c.decodeIfPresent(Bool.self, forKey: .isBrowser) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.controlType.rawValue, forKey: .t)
        try c.encode(mirrorEnabled, forKey: .mirrorEnabled)
        try c.encode(continueEnabled, forKey: .continueEnabled)
        try c.encode(continueTitle, forKey: .continueTitle)
        try c.encodeIfPresent(continueHelp, forKey: .continueHelp)
        try c.encode(pasteEnabled, forKey: .pasteEnabled)
        try c.encode(online, forKey: .online)
        try c.encode(dndEnabled, forKey: .dndEnabled)
        try c.encode(dndOn, forKey: .dndOn)
        try c.encode(hotspotEnabled, forKey: .hotspotEnabled)
        try c.encode(hotspotMenu, forKey: .hotspotMenu)
        try c.encode(ringEnabled, forKey: .ringEnabled)
        try c.encode(ringing, forKey: .ringing)
        try c.encode(ringTitle, forKey: .ringTitle)
        try c.encode(installEnabled, forKey: .installEnabled)
        try c.encode(installTitle, forKey: .installTitle)
        try c.encode(newWindowTitle, forKey: .newWindowTitle)
        try c.encode(newWindowEnabled, forKey: .newWindowEnabled)
        try c.encodeIfPresent(newWindowHelp, forKey: .newWindowHelp)
        try c.encode(recentPages, forKey: .recentPages)
        try c.encode(isBrowser, forKey: .isBrowser)
    }
}

// MARK: - Host → shim: replies

/// `window.pageFrontReply`: the phone's `page.front` answer for the shim's
/// window (WIN-84). The fields are `PageFrontReply`'s; the window's own seq is
/// the shim's (the host's request seq never leaves the host).
public struct WindowHostPageFrontReply: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowPageFrontReply

    public var stream: UInt32
    public var ok: Bool
    public var url: String?
    public var exact: Bool
    public var code: String?
    public var title: String?

    private enum CodingKeys: String, CodingKey { case t, stream, ok, url, exact, code, title }

    public init(
        stream: UInt32, ok: Bool, url: String? = nil, exact: Bool = false, code: String? = nil,
        title: String? = nil
    ) {
        self.stream = stream
        self.ok = ok
        self.url = url
        self.exact = exact
        self.code = code
        self.title = title
    }

    public init(stream: UInt32, reply: PageFrontReply) {
        self.init(
            stream: stream, ok: reply.ok, url: reply.url, exact: reply.exact, code: reply.code,
            title: reply.title)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        ok = try container.decode(Bool.self, forKey: .ok)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        exact = try container.decodeIfPresent(Bool.self, forKey: .exact) ?? false
        code = try container.decodeIfPresent(String.self, forKey: .code)
        title = try container.decodeIfPresent(String.self, forKey: .title)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(ok, forKey: .ok)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encode(exact, forKey: .exact)
        try container.encodeIfPresent(code, forKey: .code)
        try container.encodeIfPresent(title, forKey: .title)
    }

    /// The reply as the window's machine reads it, under the window's `seq`.
    public func reply(seq: Int) -> PageFrontReply {
        PageFrontReply(seq: seq, stream: stream, ok: ok, url: url, exact: exact, code: code, title: title)
    }
}

/// `window.continueOnPhoneRefused`: the phone kept the app (`cannot_return`,
/// WIN-83); the window stays and says so.
public struct WindowHostContinueOnPhoneRefused: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowContinueOnPhoneRefused

    public var stream: UInt32
    public var reason: String?

    private enum CodingKeys: String, CodingKey { case t, stream, reason }

    public init(stream: UInt32, reason: String? = nil) {
        self.stream = stream
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encodeIfPresent(reason, forKey: .reason)
    }
}

/// What the drop pill shows (SHARE-11, FILES-14).
public enum WindowHostDropPillPhase: String, Codable, CaseIterable, Equatable, Sendable {
    /// No pill.
    case hidden
    /// A transfer runs: the spinner and the Cancel button.
    case sending
    /// The transfer's outcome, no button.
    case outcome
}

/// `window.dropPill`: the host's drop pill for one of the shim's windows. The
/// words are the host's line (the file's name and percentage); `done` and
/// `total` are the transfer's byte counts when known.
public struct WindowHostDropPill: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowDropPill

    public var stream: UInt32
    public var phase: WindowHostDropPillPhase
    public var text: String
    public var done: Int
    public var total: Int

    private enum CodingKeys: String, CodingKey { case t, stream, phase, text, done, total }

    public init(stream: UInt32, phase: WindowHostDropPillPhase, text: String = "", done: Int = 0, total: Int = 0) {
        self.stream = stream
        self.phase = phase
        self.text = text
        self.done = done
        self.total = total
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        phase = try container.decode(WindowHostDropPillPhase.self, forKey: .phase)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        done = try container.decodeIfPresent(Int.self, forKey: .done) ?? 0
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(phase, forKey: .phase)
        try container.encode(text, forKey: .text)
        try container.encode(done, forKey: .done)
        try container.encode(total, forKey: .total)
    }
}

/// `window.dropFailure`: a drag source's refusal as its closed token
/// (SHARE-18), or none to clear it.
public struct WindowHostDropFailure: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowDropFailure

    public var stream: UInt32
    public var code: String?

    private enum CodingKeys: String, CodingKey { case t, stream, code }

    public init(stream: UInt32, code: String?) {
        self.stream = stream
        self.code = code
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        code = try container.decodeIfPresent(String.self, forKey: .code)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encodeIfPresent(code, forKey: .code)
    }
}

/// Where ⌘V's image is, as the shim's paste flow reads it (SHARE-16).
public enum WindowHostClipImagePhase: String, Codable, CaseIterable, Equatable, Sendable {
    /// The host found an image and is sending it under `id`.
    case started
    /// The bytes left the Mac.
    case sent
    /// It could not be sent at all.
    case failed
    /// The phone answered `clip.image.done` (`ok`).
    case done
}

/// `window.clipImageDone`: ⌘V's image for one of the shim's windows, by the
/// wire transfer's `id`. The shim's paste flow shows its pills and, on `done`
/// with `ok`, sends the one paste key.
public struct WindowHostClipImageDone: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowClipImageDone

    public var stream: UInt32
    public var id: UInt32
    public var phase: WindowHostClipImagePhase
    public var ok: Bool

    private enum CodingKeys: String, CodingKey { case t, stream, id, phase, ok }

    public init(stream: UInt32, id: UInt32, phase: WindowHostClipImagePhase = .done, ok: Bool = true) {
        self.stream = stream
        self.id = id
        self.phase = phase
        self.ok = ok
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        id = try container.decode(UInt32.self, forKey: .id)
        phase = try container.decodeIfPresent(WindowHostClipImagePhase.self, forKey: .phase) ?? .done
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(id, forKey: .id)
        try container.encode(phase, forKey: .phase)
        try container.encode(ok, forKey: .ok)
    }
}

/// `icon.update`: A4's live icon. The app's 1024 px Dock icon as base64 PNG,
/// shown at once with `NSApp.applicationIconImage`; the bundle's `.icns` is
/// rebuilt only after the shim exits.
public struct WindowHostIconUpdate: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .iconUpdate
    /// The PNG's cap, well inside the frame's 16 MiB.
    public static let maxPNGBytes = 4 * 1024 * 1024

    public var png: String

    private enum CodingKeys: String, CodingKey { case t, png }

    public init(png: String) { self.png = png }

    /// Nil when the PNG is empty or over the cap.
    public init?(pngData: Data) {
        guard !pngData.isEmpty, pngData.count <= Self.maxPNGBytes else { return nil }
        png = pngData.base64EncodedString()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        png = try container.decode(String.self, forKey: .png)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(png, forKey: .png)
    }

    /// The PNG's bytes when they decode and fit the cap.
    public var pngData: Data? {
        guard png.utf8.count <= ((Self.maxPNGBytes + 2) / 3) * 4,
            let data = Data(base64Encoded: png), !data.isEmpty, data.count <= Self.maxPNGBytes
        else {
            return nil
        }
        return data
    }
}
