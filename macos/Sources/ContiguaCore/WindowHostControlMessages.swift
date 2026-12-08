// The typed control payloads of WindowHostWire v1 (docs/PROTOCOL.md §"Local:
// window host"). Every struct carries `"t"` and refuses a payload whose `"t"`
// names another message, exactly as `WindowHostHello`/`Welcome`/`Reject` do:
// two messages with the same shape are still not interchangeable.
//
// Foundation only: both sides of the socket link ContiguaCore.

import Foundation

// MARK: - Values shared by several messages

/// Why a shim's window closed: the person (⌘W, the close light, the cover's
/// Close) or the app quitting. A host's `window.detach` never carries one.
public enum WindowHostCloseCause: String, Codable, Equatable, Sendable, CaseIterable {
    case person
    case quit
}

/// The window's own chrome choices (`window.chromeState`), so the host can
/// store them in the profile's defaults.
public struct WindowHostChromeState: Codable, Equatable, Sendable {
    public var style: String
    public var density: Double
    public var onTop: Bool
    public var liveText: Bool
    public var fullScreen: Bool
    public var hideDelay: String

    public init(
        style: String, density: Double, onTop: Bool, liveText: Bool, fullScreen: Bool,
        hideDelay: String
    ) {
        self.style = style
        self.density = density
        self.onTop = onTop
        self.liveText = liveText
        self.fullScreen = fullScreen
        self.hideDelay = hideDelay
    }
}

/// A window frame in screen points, for `window.attach`.
public struct WindowHostFrameRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

// MARK: - Shim → host

/// The window for an `attach` exists and is ready for video.
public struct WindowHostOpenedAck: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowOpenedAck

    public var stream: UInt32

    private enum CodingKeys: String, CodingKey { case t, stream }

    public init(stream: UInt32) { self.stream = stream }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
    }
}

/// The person closed a window; the host sends the phone `window.close`.
public struct WindowHostWindowClosed: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowClosed

    public var stream: UInt32
    public var cause: WindowHostCloseCause

    private enum CodingKeys: String, CodingKey { case t, stream, cause }

    public init(stream: UInt32, cause: WindowHostCloseCause) {
        self.stream = stream
        self.cause = cause
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        cause = try container.decode(WindowHostCloseCause.self, forKey: .cause)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(cause, forKey: .cause)
    }
}

/// A one-stream message: `window.focused`, `window.resigned`, `window.keyframe`,
/// `window.pause`, `window.resume`, `window.openAdditional`,
/// `window.continueOnPhone` and `window.pageFront` all carry only `stream`.
public struct WindowHostStreamControl: Codable, Equatable, Sendable {
    public let controlType: WindowHostControlType
    public var stream: UInt32

    private enum CodingKeys: String, CodingKey { case t, stream }

    public init(_ type: WindowHostControlType, stream: UInt32) {
        controlType = type
        self.stream = stream
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let raw = try container.decodeIfPresent(String.self, forKey: .t),
            let type = WindowHostControlType(rawValue: raw)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: CodingKeys.t, in: container,
                debugDescription: "a stream control message needs a known \"t\"")
        }
        guard Self.oneStreamTypes.contains(type) else {
            throw DecodingError.dataCorruptedError(
                forKey: CodingKeys.t, in: container,
                debugDescription: "not a one-stream control message")
        }
        controlType = type
        stream = try container.decode(UInt32.self, forKey: .stream)
    }

    public func encode(to encoder: Encoder) throws {
        guard Self.oneStreamTypes.contains(controlType) else {
            throw EncodingError.invalidValue(
                controlType, .init(codingPath: [CodingKeys.t], debugDescription: "not a one-stream control message"))
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
    }

    public static let oneStreamTypes: Set<WindowHostControlType> = [
        .windowFocused, .windowResigned, .windowKeyframe, .windowPause, .windowResume,
        .windowOpenAdditional, .windowContinueOnPhone, .windowPageFront,
    ]
}

/// AppKit occlusion changed; the host pauses or resumes the stream.
public struct WindowHostOccluded: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowOccluded

    public var stream: UInt32
    public var occluded: Bool

    private enum CodingKeys: String, CodingKey { case t, stream, occluded }

    public init(stream: UInt32, occluded: Bool) {
        self.stream = stream
        self.occluded = occluded
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        occluded = try container.decode(Bool.self, forKey: .occluded)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(occluded, forKey: .occluded)
    }
}

/// The shim's resize coalescer asks once; the host sends the phone's
/// `window.resize`.
public struct WindowHostResize: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowResize

    public var stream: UInt32
    public var w: Int
    public var h: Int
    public var density: Double

    private enum CodingKeys: String, CodingKey { case t, stream, w, h, density }

    public init(stream: UInt32, w: Int, h: Int, density: Double) {
        self.stream = stream
        self.w = w
        self.h = h
        self.density = density
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        w = try container.decode(Int.self, forKey: .w)
        h = try container.decode(Int.self, forKey: .h)
        density = try container.decode(Double.self, forKey: .density)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(w, forKey: .w)
        try container.encode(h, forKey: .h)
        try container.encode(density, forKey: .density)
    }
}

/// ChainGuard/discard counters: numbers only.
public struct WindowHostFrameDiscarded: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowFrameDiscarded

    public var stream: UInt32
    public var count: Int

    private enum CodingKeys: String, CodingKey { case t, stream, count }

    public init(stream: UInt32, count: Int) {
        self.stream = stream
        self.count = count
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        count = try container.decode(Int.self, forKey: .count)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(count, forKey: .count)
    }
}

/// The window's own chrome choices, for the profile's defaults.
public struct WindowHostChromeStateMessage: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowChromeState

    public var stream: UInt32
    public var style: String
    public var density: Double
    public var onTop: Bool
    public var liveText: Bool
    public var fullScreen: Bool
    public var hideDelay: String

    private enum CodingKeys: String, CodingKey {
        case t, stream, style, density, onTop, liveText, fullScreen, hideDelay
    }

    public init(stream: UInt32, state: WindowHostChromeState) {
        self.stream = stream
        style = state.style
        density = state.density
        onTop = state.onTop
        liveText = state.liveText
        fullScreen = state.fullScreen
        hideDelay = state.hideDelay
    }

    public var state: WindowHostChromeState {
        WindowHostChromeState(
            style: style, density: density, onTop: onTop, liveText: liveText,
            fullScreen: fullScreen, hideDelay: hideDelay)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        style = try container.decode(String.self, forKey: .style)
        density = try container.decode(Double.self, forKey: .density)
        onTop = try container.decode(Bool.self, forKey: .onTop)
        liveText = try container.decode(Bool.self, forKey: .liveText)
        fullScreen = try container.decode(Bool.self, forKey: .fullScreen)
        hideDelay = try container.decode(String.self, forKey: .hideDelay)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(style, forKey: .style)
        try container.encode(density, forKey: .density)
        try container.encode(onTop, forKey: .onTop)
        try container.encode(liveText, forKey: .liveText)
        try container.encode(fullScreen, forKey: .fullScreen)
        try container.encode(hideDelay, forKey: .hideDelay)
    }
}

/// `app.reopen` and `app.quit`: no fields beyond `t`.
public struct WindowHostAppControl: Codable, Equatable, Sendable {
    public let controlType: WindowHostControlType

    private enum CodingKeys: String, CodingKey { case t }

    public init(_ type: WindowHostControlType) { controlType = type }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let raw = try container.decodeIfPresent(String.self, forKey: .t),
            let type = WindowHostControlType(rawValue: raw), Self.types.contains(type)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: CodingKeys.t, in: container,
                debugDescription: "a fieldless app control message needs \"app.reopen\" or \"app.quit\"")
        }
        controlType = type
    }

    public func encode(to encoder: Encoder) throws {
        guard Self.types.contains(controlType) else {
            throw EncodingError.invalidValue(
                controlType, .init(codingPath: [CodingKeys.t], debugDescription: "not an app control message"))
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(controlType.rawValue, forKey: .t)
    }

    public static let types: Set<WindowHostControlType> = [.appReopen, .appQuit]
}

/// The answer to a `ping`.
public struct WindowHostPong: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .pong

    public var n: UInt64

    private enum CodingKeys: String, CodingKey { case t, n }

    public init(n: UInt64) { self.n = n }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        n = try container.decode(UInt64.self, forKey: .n)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(n, forKey: .n)
    }
}

// MARK: - Host → shim

/// The window kinds a shim can host.
public enum WindowHostWindowKind: String, Codable, Equatable, Sendable, CaseIterable {
    case app
    case link
}

/// Make a window; `0x02` and the buffered GOP follow.
public struct WindowHostAttach: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowAttach

    public var stream: UInt32
    public var kind: WindowHostWindowKind
    public var pkg: String
    public var activity: String?
    public var deviceId: String
    public var title: String
    public var label: String
    public var style: String
    public var density: Double
    public var onTop: Bool
    public var frame: WindowHostFrameRect?
    public var key: Bool
    public var agent: Bool
    public var displayId: Int?
    /// What the shim's bar and cover read from the session without waiting for
    /// a second message.
    public var phoneName: String
    public var online: Bool
    public var linkPhase: String
    public var maxWindows: Int
    public var phoneWidth: Int
    public var phoneHeight: Int
    public var phoneDpi: Double
    public var streamStrategy: String

    private enum CodingKeys: String, CodingKey {
        case t, stream, kind, pkg, activity, deviceId, title, label, style, density, onTop, frame,
            key, agent, displayId, phoneName, online, linkPhase, maxWindows, phoneWidth,
            phoneHeight, phoneDpi, streamStrategy
    }

    public init(
        stream: UInt32, kind: WindowHostWindowKind, pkg: String, activity: String? = nil,
        deviceId: String, title: String, label: String, style: String, density: Double, onTop: Bool,
        frame: WindowHostFrameRect? = nil, key: Bool = true, agent: Bool = false,
        displayId: Int? = nil, phoneName: String = "", online: Bool = true, linkPhase: String = "up",
        maxWindows: Int = 4, phoneWidth: Int = 0, phoneHeight: Int = 0, phoneDpi: Double = 0,
        streamStrategy: String = ""
    ) {
        self.stream = stream
        self.kind = kind
        self.pkg = pkg
        self.activity = activity
        self.deviceId = deviceId
        self.title = title
        self.label = label
        self.style = style
        self.density = density
        self.onTop = onTop
        self.frame = frame
        self.key = key
        self.agent = agent
        self.displayId = displayId
        self.phoneName = phoneName
        self.online = online
        self.linkPhase = linkPhase
        self.maxWindows = maxWindows
        self.phoneWidth = phoneWidth
        self.phoneHeight = phoneHeight
        self.phoneDpi = phoneDpi
        self.streamStrategy = streamStrategy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        kind = try container.decode(WindowHostWindowKind.self, forKey: .kind)
        pkg = try container.decode(String.self, forKey: .pkg)
        activity = try container.decodeIfPresent(String.self, forKey: .activity)
        deviceId = try container.decode(String.self, forKey: .deviceId)
        title = try container.decode(String.self, forKey: .title)
        label = try container.decode(String.self, forKey: .label)
        style = try container.decode(String.self, forKey: .style)
        density = try container.decode(Double.self, forKey: .density)
        onTop = try container.decode(Bool.self, forKey: .onTop)
        frame = try container.decodeIfPresent(WindowHostFrameRect.self, forKey: .frame)
        key = try container.decodeIfPresent(Bool.self, forKey: .key) ?? true
        agent = try container.decodeIfPresent(Bool.self, forKey: .agent) ?? false
        displayId = try container.decodeIfPresent(Int.self, forKey: .displayId)
        phoneName = try container.decodeIfPresent(String.self, forKey: .phoneName) ?? ""
        online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? true
        linkPhase = try container.decodeIfPresent(String.self, forKey: .linkPhase) ?? "up"
        maxWindows = try container.decodeIfPresent(Int.self, forKey: .maxWindows) ?? 4
        phoneWidth = try container.decodeIfPresent(Int.self, forKey: .phoneWidth) ?? 0
        phoneHeight = try container.decodeIfPresent(Int.self, forKey: .phoneHeight) ?? 0
        phoneDpi = try container.decodeIfPresent(Double.self, forKey: .phoneDpi) ?? 0
        streamStrategy = try container.decodeIfPresent(String.self, forKey: .streamStrategy) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(kind, forKey: .kind)
        try container.encode(pkg, forKey: .pkg)
        try container.encodeIfPresent(activity, forKey: .activity)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(title, forKey: .title)
        try container.encode(label, forKey: .label)
        try container.encode(style, forKey: .style)
        try container.encode(density, forKey: .density)
        try container.encode(onTop, forKey: .onTop)
        try container.encodeIfPresent(frame, forKey: .frame)
        try container.encode(key, forKey: .key)
        try container.encode(agent, forKey: .agent)
        try container.encodeIfPresent(displayId, forKey: .displayId)
        try container.encode(phoneName, forKey: .phoneName)
        try container.encode(online, forKey: .online)
        try container.encode(linkPhase, forKey: .linkPhase)
        try container.encode(maxWindows, forKey: .maxWindows)
        try container.encode(phoneWidth, forKey: .phoneWidth)
        try container.encode(phoneHeight, forKey: .phoneHeight)
        try container.encode(phoneDpi, forKey: .phoneDpi)
        try container.encode(streamStrategy, forKey: .streamStrategy)
    }
}

/// The stream ended phone-side: close that window without asking again.
public struct WindowHostDetach: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowDetach

    public var stream: UInt32
    public var reason: String

    private enum CodingKeys: String, CodingKey { case t, stream, reason }

    public init(stream: UInt32, reason: String) {
        self.stream = stream
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        reason = try container.decode(String.self, forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(reason, forKey: .reason)
    }
}

/// WIN-2's raise: order front, then activate (or `key: false` for
/// `orderFrontRegardless()` only).
public struct WindowHostRaise: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowRaise

    public var stream: UInt32
    public var key: Bool

    private enum CodingKeys: String, CodingKey { case t, stream, key }

    public init(stream: UInt32, key: Bool) {
        self.stream = stream
        self.key = key
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        key = try container.decode(Bool.self, forKey: .key)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(key, forKey: .key)
    }
}

/// Close it as the person would (MCP `close_window`, Close All).
public struct WindowHostClose: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowClose

    public var stream: UInt32

    private enum CodingKeys: String, CodingKey { case t, stream }

    public init(stream: UInt32) { self.stream = stream }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
    }
}

/// WIN-3/WIN-28 titles from `window.title`.
public struct WindowHostRetitle: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowRetitle

    public var stream: UInt32
    public var title: String
    public var label: String

    private enum CodingKeys: String, CodingKey { case t, stream, title, label }

    public init(stream: UInt32, title: String, label: String) {
        self.stream = stream
        self.title = title
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        title = try container.decode(String.self, forKey: .title)
        label = try container.decode(String.self, forKey: .label)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(title, forKey: .title)
        try container.encode(label, forKey: .label)
    }
}

/// The phone says the window is still, so silence is not a stall.
public struct WindowHostStill: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowStill

    public var stream: UInt32
    public var still: Bool

    private enum CodingKeys: String, CodingKey { case t, stream, still }

    public init(stream: UInt32, still: Bool) {
        self.stream = stream
        self.still = still
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        still = try container.decode(Bool.self, forKey: .still)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(still, forKey: .still)
    }
}

/// The size the phone applied.
public struct WindowHostResizeAck: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowResizeAck

    public var stream: UInt32
    public var w: Int
    public var h: Int

    private enum CodingKeys: String, CodingKey { case t, stream, w, h }

    public init(stream: UInt32, w: Int, h: Int) {
        self.stream = stream
        self.w = w
        self.h = h
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        w = try container.decode(Int.self, forKey: .w)
        h = try container.decode(Int.self, forKey: .h)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(w, forKey: .w)
        try container.encode(h, forKey: .h)
    }
}

/// The host resizes the window (MCP shapes, MCP-100/MCP-121).
public struct WindowHostSetContentSize: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .windowSetContentSize

    public var stream: UInt32
    public var w: Double
    public var h: Double

    private enum CodingKeys: String, CodingKey { case t, stream, w, h }

    public init(stream: UInt32, w: Double, h: Double) {
        self.stream = stream
        self.w = w
        self.h = h
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        stream = try container.decode(UInt32.self, forKey: .stream)
        w = try container.decode(Double.self, forKey: .w)
        h = try container.decode(Double.self, forKey: .h)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(stream, forKey: .stream)
        try container.encode(w, forKey: .w)
        try container.encode(h, forKey: .h)
    }
}

/// Everything the shim's menus and covers read from the session.
public struct WindowHostSessionState: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .sessionState

    public var linkPhase: String
    public var phoneName: String
    public var maxWindows: Int
    public var online: Bool
    public var capabilities: [String]
    public var frontApp: String?
    public var recentPages: [String]

    private enum CodingKeys: String, CodingKey {
        case t, linkPhase, phoneName, maxWindows, online, capabilities, frontApp, recentPages
    }

    public init(
        linkPhase: String, phoneName: String, maxWindows: Int, online: Bool,
        capabilities: [String] = [], frontApp: String? = nil, recentPages: [String] = []
    ) {
        self.linkPhase = linkPhase
        self.phoneName = phoneName
        self.maxWindows = maxWindows
        self.online = online
        self.capabilities = capabilities
        self.frontApp = frontApp
        self.recentPages = recentPages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        linkPhase = try container.decode(String.self, forKey: .linkPhase)
        phoneName = try container.decode(String.self, forKey: .phoneName)
        maxWindows = try container.decode(Int.self, forKey: .maxWindows)
        online = try container.decode(Bool.self, forKey: .online)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        frontApp = try container.decodeIfPresent(String.self, forKey: .frontApp)
        recentPages = try container.decodeIfPresent([String].self, forKey: .recentPages) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(linkPhase, forKey: .linkPhase)
        try container.encode(phoneName, forKey: .phoneName)
        try container.encode(maxWindows, forKey: .maxWindows)
        try container.encode(online, forKey: .online)
        try container.encode(capabilities, forKey: .capabilities)
        try container.encodeIfPresent(frontApp, forKey: .frontApp)
        try container.encode(recentPages, forKey: .recentPages)
    }
}

/// The profile's settings the window reads.
public struct WindowHostSettingsSync: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .settingsSync

    public var defaultDensity: Double
    public var pkgDensity: Double?
    public var showTouches: Bool
    public var revealDelay: String
    public var hover: Bool
    public var secondaryClick: String
    public var streamStrategy: String

    private enum CodingKeys: String, CodingKey {
        case t, defaultDensity, pkgDensity, showTouches, revealDelay, hover, secondaryClick,
            streamStrategy
    }

    public init(
        defaultDensity: Double, pkgDensity: Double?, showTouches: Bool,
        revealDelay: String, hover: Bool, secondaryClick: String, streamStrategy: String
    ) {
        self.defaultDensity = defaultDensity
        self.pkgDensity = pkgDensity
        self.showTouches = showTouches
        self.revealDelay = revealDelay
        self.hover = hover
        self.secondaryClick = secondaryClick
        self.streamStrategy = streamStrategy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        defaultDensity = try container.decode(Double.self, forKey: .defaultDensity)
        pkgDensity = try container.decodeIfPresent(Double.self, forKey: .pkgDensity)
        showTouches = try container.decode(Bool.self, forKey: .showTouches)
        revealDelay = try container.decode(String.self, forKey: .revealDelay)
        hover = try container.decode(Bool.self, forKey: .hover)
        secondaryClick = try container.decode(String.self, forKey: .secondaryClick)
        streamStrategy = try container.decode(String.self, forKey: .streamStrategy)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(defaultDensity, forKey: .defaultDensity)
        try container.encodeIfPresent(pkgDensity, forKey: .pkgDensity)
        try container.encode(showTouches, forKey: .showTouches)
        try container.encode(revealDelay, forKey: .revealDelay)
        try container.encode(hover, forKey: .hover)
        try container.encode(secondaryClick, forKey: .secondaryClick)
        try container.encode(streamStrategy, forKey: .streamStrategy)
    }
}

/// Every `pingInterval`; the shim answers `pong` on the main actor.
public struct WindowHostPing: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .ping

    public var n: UInt64

    private enum CodingKeys: String, CodingKey { case t, n }

    public init(n: UInt64) { self.n = n }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
        n = try container.decode(UInt64.self, forKey: .n)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(n, forKey: .n)
    }
}

/// The host is quitting: close every window and exit.
public struct WindowHostShutdown: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .hostShutdown

    private enum CodingKeys: String, CodingKey { case t }

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(Self.controlType, in: container, forKey: .t)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
    }
}

// MARK: - The envelope

/// One decoded `0x01` control payload: the `"t"` token and its typed message.
public enum WindowHostControl: Equatable, Sendable {
    case hello(WindowHostHello)
    case welcome(WindowHostWelcome)
    case reject(WindowHostReject)
    case openedAck(WindowHostOpenedAck)
    case windowClosed(WindowHostWindowClosed)
    case streamControl(WindowHostStreamControl)
    case occluded(WindowHostOccluded)
    case resize(WindowHostResize)
    case frameDiscarded(WindowHostFrameDiscarded)
    case chromeState(WindowHostChromeStateMessage)
    case appControl(WindowHostAppControl)
    case pong(WindowHostPong)
    case attach(WindowHostAttach)
    case detach(WindowHostDetach)
    case raise(WindowHostRaise)
    case close(WindowHostClose)
    case retitle(WindowHostRetitle)
    case still(WindowHostStill)
    case resizeAck(WindowHostResizeAck)
    case setContentSize(WindowHostSetContentSize)
    case sessionState(WindowHostSessionState)
    case settingsSync(WindowHostSettingsSync)
    case ping(WindowHostPing)
    case shutdown(WindowHostShutdown)
    // PR 4A's parity messages (WindowHostParityMessages.swift).
    case menuPick(WindowHostMenuPick)
    case pasteIntent(WindowHostPasteIntent)
    case dropFiles(WindowHostDropFiles)
    case dropDrag(WindowHostDropDrag)
    case menuState(WindowHostMenuState)
    case pageFrontReply(WindowHostPageFrontReply)
    case continueOnPhoneRefused(WindowHostContinueOnPhoneRefused)
    case dropPill(WindowHostDropPill)
    case dropFailure(WindowHostDropFailure)
    case clipImageDone(WindowHostClipImageDone)
    case iconUpdate(WindowHostIconUpdate)

    public var type: WindowHostControlType {
        switch self {
        case .hello: return .hello
        case .welcome: return .welcome
        case .reject: return .reject
        case .openedAck: return .windowOpenedAck
        case .windowClosed: return .windowClosed
        case .streamControl(let value): return value.controlType
        case .occluded: return .windowOccluded
        case .resize: return .windowResize
        case .frameDiscarded: return .windowFrameDiscarded
        case .chromeState: return .windowChromeState
        case .appControl(let value): return value.controlType
        case .pong: return .pong
        case .attach: return .windowAttach
        case .detach: return .windowDetach
        case .raise: return .windowRaise
        case .close: return .windowClose
        case .retitle: return .windowRetitle
        case .still: return .windowStill
        case .resizeAck: return .windowResizeAck
        case .setContentSize: return .windowSetContentSize
        case .sessionState: return .sessionState
        case .settingsSync: return .settingsSync
        case .ping: return .ping
        case .shutdown: return .hostShutdown
        case .menuPick: return .menuPick
        case .pasteIntent: return .windowPasteIntent
        case .dropFiles: return .windowDropFiles
        case .dropDrag: return .windowDropDrag
        case .menuState: return .menuState
        case .pageFrontReply: return .windowPageFrontReply
        case .continueOnPhoneRefused: return .windowContinueOnPhoneRefused
        case .dropPill: return .windowDropPill
        case .dropFailure: return .windowDropFailure
        case .clipImageDone: return .windowClipImageDone
        case .iconUpdate: return .iconUpdate
        }
    }

    /// The `"t"` token of a control payload, without decoding the rest.
    public static func token(in data: Data) -> WindowHostControlType? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let raw = object["t"] as? String
        else { return nil }
        return WindowHostControlType(rawValue: raw)
    }

    public static func decode(_ data: Data) throws -> WindowHostControl {
        guard let token = token(in: data) else {
            throw WindowHostControlError.missingDiscriminator
        }
        let decoder = JSONDecoder()
        switch token {
        case .hello: return .hello(try decoder.decode(WindowHostHello.self, from: data))
        case .welcome: return .welcome(try decoder.decode(WindowHostWelcome.self, from: data))
        case .reject: return .reject(try decoder.decode(WindowHostReject.self, from: data))
        case .windowOpenedAck: return .openedAck(try decoder.decode(WindowHostOpenedAck.self, from: data))
        case .windowClosed: return .windowClosed(try decoder.decode(WindowHostWindowClosed.self, from: data))
        case .windowFocused, .windowResigned, .windowKeyframe, .windowPause, .windowResume,
            .windowOpenAdditional, .windowContinueOnPhone, .windowPageFront:
            return .streamControl(try decoder.decode(WindowHostStreamControl.self, from: data))
        case .windowOccluded: return .occluded(try decoder.decode(WindowHostOccluded.self, from: data))
        case .windowResize: return .resize(try decoder.decode(WindowHostResize.self, from: data))
        case .windowFrameDiscarded:
            return .frameDiscarded(try decoder.decode(WindowHostFrameDiscarded.self, from: data))
        case .windowChromeState:
            return .chromeState(try decoder.decode(WindowHostChromeStateMessage.self, from: data))
        case .appReopen, .appQuit:
            return .appControl(try decoder.decode(WindowHostAppControl.self, from: data))
        case .pong: return .pong(try decoder.decode(WindowHostPong.self, from: data))
        case .windowAttach: return .attach(try decoder.decode(WindowHostAttach.self, from: data))
        case .windowDetach: return .detach(try decoder.decode(WindowHostDetach.self, from: data))
        case .windowRaise: return .raise(try decoder.decode(WindowHostRaise.self, from: data))
        case .windowClose: return .close(try decoder.decode(WindowHostClose.self, from: data))
        case .windowRetitle: return .retitle(try decoder.decode(WindowHostRetitle.self, from: data))
        case .windowStill: return .still(try decoder.decode(WindowHostStill.self, from: data))
        case .windowResizeAck: return .resizeAck(try decoder.decode(WindowHostResizeAck.self, from: data))
        case .windowSetContentSize:
            return .setContentSize(try decoder.decode(WindowHostSetContentSize.self, from: data))
        case .sessionState: return .sessionState(try decoder.decode(WindowHostSessionState.self, from: data))
        case .settingsSync: return .settingsSync(try decoder.decode(WindowHostSettingsSync.self, from: data))
        case .ping: return .ping(try decoder.decode(WindowHostPing.self, from: data))
        case .hostShutdown: return .shutdown(try decoder.decode(WindowHostShutdown.self, from: data))
        case .menuPick: return .menuPick(try decoder.decode(WindowHostMenuPick.self, from: data))
        case .windowPasteIntent:
            return .pasteIntent(try decoder.decode(WindowHostPasteIntent.self, from: data))
        case .windowDropFiles: return .dropFiles(try decoder.decode(WindowHostDropFiles.self, from: data))
        case .windowDropDrag: return .dropDrag(try decoder.decode(WindowHostDropDrag.self, from: data))
        case .menuState: return .menuState(try decoder.decode(WindowHostMenuState.self, from: data))
        case .windowPageFrontReply:
            return .pageFrontReply(try decoder.decode(WindowHostPageFrontReply.self, from: data))
        case .windowContinueOnPhoneRefused:
            return .continueOnPhoneRefused(
                try decoder.decode(WindowHostContinueOnPhoneRefused.self, from: data))
        case .windowDropPill: return .dropPill(try decoder.decode(WindowHostDropPill.self, from: data))
        case .windowDropFailure: return .dropFailure(try decoder.decode(WindowHostDropFailure.self, from: data))
        case .windowClipImageDone:
            return .clipImageDone(try decoder.decode(WindowHostClipImageDone.self, from: data))
        case .iconUpdate: return .iconUpdate(try decoder.decode(WindowHostIconUpdate.self, from: data))
        // Tokens this build knows but PR 4A does not carry (PR 4B's agent
        // hold and debug verb): not part of the typed set here, and a shim
        // never sends them.
        case .windowAgentHold, .debugVerb:
            throw WindowHostControlError.unsupportedToken(token)
        }
    }

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        switch self {
        case .hello(let value): return try encoder.encode(value)
        case .welcome(let value): return try encoder.encode(value)
        case .reject(let value): return try encoder.encode(value)
        case .openedAck(let value): return try encoder.encode(value)
        case .windowClosed(let value): return try encoder.encode(value)
        case .streamControl(let value): return try encoder.encode(value)
        case .occluded(let value): return try encoder.encode(value)
        case .resize(let value): return try encoder.encode(value)
        case .frameDiscarded(let value): return try encoder.encode(value)
        case .chromeState(let value): return try encoder.encode(value)
        case .appControl(let value): return try encoder.encode(value)
        case .pong(let value): return try encoder.encode(value)
        case .attach(let value): return try encoder.encode(value)
        case .detach(let value): return try encoder.encode(value)
        case .raise(let value): return try encoder.encode(value)
        case .close(let value): return try encoder.encode(value)
        case .retitle(let value): return try encoder.encode(value)
        case .still(let value): return try encoder.encode(value)
        case .resizeAck(let value): return try encoder.encode(value)
        case .setContentSize(let value): return try encoder.encode(value)
        case .sessionState(let value): return try encoder.encode(value)
        case .settingsSync(let value): return try encoder.encode(value)
        case .ping(let value): return try encoder.encode(value)
        case .shutdown(let value): return try encoder.encode(value)
        case .menuPick(let value): return try encoder.encode(value)
        case .pasteIntent(let value): return try encoder.encode(value)
        case .dropFiles(let value): return try encoder.encode(value)
        case .dropDrag(let value): return try encoder.encode(value)
        case .menuState(let value): return try encoder.encode(value)
        case .pageFrontReply(let value): return try encoder.encode(value)
        case .continueOnPhoneRefused(let value): return try encoder.encode(value)
        case .dropPill(let value): return try encoder.encode(value)
        case .dropFailure(let value): return try encoder.encode(value)
        case .clipImageDone(let value): return try encoder.encode(value)
        case .iconUpdate(let value): return try encoder.encode(value)
        }
    }

    /// The wire frame for this message.
    public func frame() throws -> WindowHostFrame {
        .control(try encode())
    }
}

public enum WindowHostControlError: Error, Equatable, Sendable {
    case missingDiscriminator
    case unsupportedToken(WindowHostControlType)
}

// MARK: - The Mac stream strategy over the wire

extension MacStreamStrategy {
    /// The three closed tokens in one string, the form `settings.sync` carries.
    public var wireValue: String {
        "\(MacStreamStrategy.presentKey)=\(present.rawValue) "
            + "\(MacStreamStrategy.pixelsKey)=\(pixels.rawValue) "
            + "\(MacStreamStrategy.netKey)=\(net.rawValue)"
    }

    /// Reads `wireValue`; an unknown token keeps that key's default.
    public init(wireValue: String) {
        var present = MacStreamStrategy.Present.immediate
        var pixels = MacStreamStrategy.Pixels.backing
        var net = MacStreamStrategy.Net.default
        for part in wireValue.split(separator: " ") {
            let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pieces.count == 2 else { continue }
            switch pieces[0] {
            case MacStreamStrategy.presentKey:
                present = MacStreamStrategy.Present(rawValue: pieces[1]) ?? present
            case MacStreamStrategy.pixelsKey:
                pixels = MacStreamStrategy.Pixels(rawValue: pieces[1]) ?? pixels
            case MacStreamStrategy.netKey:
                net = MacStreamStrategy.Net(rawValue: pieces[1]) ?? net
            default:
                break
            }
        }
        self.init(present: present, pixels: pixels, net: net)
    }
}

extension WindowHostSettingsSync {
    public var macStreamStrategy: MacStreamStrategy { MacStreamStrategy(wireValue: streamStrategy) }
}

extension WindowHostControl {
    /// The one-stream control message (`window.pause`, `window.keyframe`, …) for
    /// `stream`.
    public static func oneStream(
        _ type: WindowHostControlType, stream: UInt32
    ) -> WindowHostControl {
        .streamControl(WindowHostStreamControl(type, stream: stream))
    }
}
