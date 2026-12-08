// WindowHostWire v1: the private control and video socket between the app (the
// host) and each app window's ContiguaShim. It is not the phone's wire
// (Protocol.swift); it carries the same picture and input types so a stream can
// live in the shim process. Foundation only: both sides link ContiguaCore.
//
// Framing is `[u32 payloadLength][u8 kind][payload]`, big-endian, with the
// length counting only the payload. A frame above 16 MiB, an unknown kind or a
// malformed payload closes the connection (WIN-33 bounds the picture memory).

import Foundation

public enum WindowHostProtocol: Sendable {
    /// The `v` in hello, welcome and reject.
    public static let version = 1
    /// The most one frame's payload may be: 16 MiB (WIN-33).
    public static let maxPayloadBytes = 16 * 1024 * 1024
    public static let socketFileName = "windowhost.sock"
    /// `sockaddr_un.sun_path`'s size; the NUL leaves one byte less usable.
    public static let sunPathMaxBytes = 104
    /// The socket's folder is private to this user, the socket itself 0600.
    public static let directoryPermissions = 0o700
    public static let socketPermissions = 0o600
}

/// `<profileSupportDir>/windowhost.sock`, with the `sun_path` guard every UNIX
/// socket in the app uses (MCPServer.swift and FilesBridge.swift).
public enum WindowHostSocketPath: Sendable {
    public static func path(profileSupportDir: String) -> String {
        (profileSupportDir as NSString).appendingPathComponent(WindowHostProtocol.socketFileName)
    }

    /// `sun_path` must hold the path and its terminating NUL.
    public static func fits(_ path: String) -> Bool {
        let bytes = path.utf8.count
        return bytes > 0 && bytes < WindowHostProtocol.sunPathMaxBytes
    }
}

public enum WindowHostFrameKind: UInt8, Equatable, Sendable {
    case control = 0x01
    case videoConfig = 0x02
    case videoData = 0x03
    case videoChunkIncomplete = 0x04
    case inputEvent = 0x05
}

public enum WindowHostInputSubkind: UInt8, Equatable, Sendable {
    case touch = 1
    case key = 2
    case scroll = 3
    case hover = 4
    case nav = 5
    case text = 6
}

/// One input event from a shim to the host. The frame's input payload is
/// `[u32 stream][u8 subkind][event payload]`.
public enum WindowHostInputEvent: Equatable, Sendable {
    case touch(TouchEvent)
    case key(KeyEvent)
    case scroll(ScrollEvent)
    case hover(HoverEvent)
    case nav(UInt8)
    case text(String)

    public var subkind: WindowHostInputSubkind {
        switch self {
        case .touch: return .touch
        case .key: return .key
        case .scroll: return .scroll
        case .hover: return .hover
        case .nav: return .nav
        case .text: return .text
        }
    }

    /// The event payload, without the subkind byte.
    public var payload: [UInt8] {
        switch self {
        case .touch(let event): return event.payload
        case .key(let event): return event.payload
        case .scroll(let event): return event.payload
        case .hover(let event): return event.payload
        case .nav(let value): return [value]
        case .text(let value): return Array(value.utf8)
        }
    }

    public init(subkind: UInt8, payload: [UInt8]) throws {
        guard let kind = WindowHostInputSubkind(rawValue: subkind) else {
            throw WindowHostWireError.unknownInputSubkind(subkind)
        }
        switch kind {
        case .touch:
            guard payload.count == 10 else { throw WindowHostWireError.malformedPayload }
            do { self = .touch(try TouchEvent(payload: payload)) } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .key:
            guard payload.count == 9 else { throw WindowHostWireError.malformedPayload }
            do { self = .key(try KeyEvent(payload: payload)) } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .scroll:
            guard payload.count == 16 else { throw WindowHostWireError.malformedPayload }
            do { self = .scroll(try ScrollEvent(payload: payload)) } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .hover:
            guard payload.count == 9 else { throw WindowHostWireError.malformedPayload }
            do { self = .hover(try HoverEvent(payload: payload)) } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .nav:
            guard payload.count == 1 else { throw WindowHostWireError.malformedPayload }
            self = .nav(payload[0])
        case .text:
            guard let text = String(bytes: payload, encoding: .utf8) else {
                throw WindowHostWireError.malformedPayload
            }
            self = .text(text)
        }
    }
}

/// One WindowHostWire v1 frame. Control carries a UTF-8 JSON object whose `t`
/// is a `WindowHostControlType`; the other kinds carry the phone wire's typed
/// payloads.
public enum WindowHostFrame: Equatable, Sendable {
    case control(Data)
    case videoConfig(stream: UInt32, picture: PictureRect, config: VideoConfig)
    case videoData(stream: UInt32, seq: UInt64, receivedAtUs: UInt64, frame: VideoFrameData)
    case videoChunkIncomplete(stream: UInt32)
    case inputEvent(stream: UInt32, event: WindowHostInputEvent)

    public var kind: WindowHostFrameKind {
        switch self {
        case .control: return .control
        case .videoConfig: return .videoConfig
        case .videoData: return .videoData
        case .videoChunkIncomplete: return .videoChunkIncomplete
        case .inputEvent: return .inputEvent
        }
    }

    /// The payload only; the codec adds the length and kind bytes.
    public var payload: [UInt8] {
        switch self {
        case .control(let data):
            return [UInt8](data)
        case .videoConfig(let stream, let picture, let config):
            var out = [UInt8]()
            out.appendBE(stream)
            out.appendBE(Int32(truncatingIfNeeded: picture.x))
            out.appendBE(Int32(truncatingIfNeeded: picture.y))
            out.appendBE(Int32(truncatingIfNeeded: picture.w))
            out.appendBE(Int32(truncatingIfNeeded: picture.h))
            out.append(contentsOf: config.payload)
            return out
        case .videoData(let stream, let seq, let receivedAtUs, let frame):
            var out = [UInt8]()
            out.appendBE(stream)
            out.appendBE(seq)
            out.appendBE(receivedAtUs)
            out.append(contentsOf: frame.payload)
            return out
        case .videoChunkIncomplete(let stream):
            var out = [UInt8]()
            out.appendBE(stream)
            return out
        case .inputEvent(let stream, let event):
            var out = [UInt8]()
            out.appendBE(stream)
            out.append(event.subkind.rawValue)
            out.append(contentsOf: event.payload)
            return out
        }
    }

    public init(kind: WindowHostFrameKind, payload: [UInt8]) throws {
        switch kind {
        case .control:
            self = .control(Data(payload))
        case .videoConfig:
            guard payload.count >= 20 else { throw WindowHostWireError.malformedPayload }
            var reader = ByteReader(payload)
            do {
                let stream = try reader.u32()
                let picture = PictureRect(
                    x: Int(Int32(bitPattern: try reader.u32())),
                    y: Int(Int32(bitPattern: try reader.u32())),
                    w: Int(Int32(bitPattern: try reader.u32())),
                    h: Int(Int32(bitPattern: try reader.u32())))
                let config = try VideoConfig(payload: reader.rest())
                self = .videoConfig(stream: stream, picture: picture, config: config)
            } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .videoData:
            guard payload.count >= 20 else { throw WindowHostWireError.malformedPayload }
            var reader = ByteReader(payload)
            do {
                let stream = try reader.u32()
                let seq = try reader.u64()
                let receivedAtUs = try reader.u64()
                let frame = try VideoFrameData(payload: reader.rest())
                self = .videoData(stream: stream, seq: seq, receivedAtUs: receivedAtUs, frame: frame)
            } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .videoChunkIncomplete:
            guard payload.count == 4 else { throw WindowHostWireError.malformedPayload }
            var reader = ByteReader(payload)
            do { self = .videoChunkIncomplete(stream: try reader.u32()) } catch {
                throw WindowHostWireError.malformedPayload
            }
        case .inputEvent:
            guard payload.count >= 5 else { throw WindowHostWireError.malformedPayload }
            var reader = ByteReader(payload)
            do {
                let stream = try reader.u32()
                let subkind = try reader.u8()
                let event = try WindowHostInputEvent(subkind: subkind, payload: reader.rest())
                self = .inputEvent(stream: stream, event: event)
            } catch let error as WindowHostWireError {
                throw error
            } catch {
                throw WindowHostWireError.malformedPayload
            }
        }
    }

}

public enum WindowHostWireError: Error, Equatable, Sendable {
    case frameTooLarge
    case unknownKind(UInt8)
    case malformedPayload
    case unknownInputSubkind(UInt8)
}

public enum WindowHostFrameCodec: Sendable {
    public static func encode(_ frame: WindowHostFrame) throws -> [UInt8] {
        let payload = frame.payload
        guard payload.count <= WindowHostProtocol.maxPayloadBytes else {
            throw WindowHostWireError.frameTooLarge
        }
        var out = [UInt8]()
        out.reserveCapacity(payload.count + 5)
        out.appendBE(UInt32(payload.count))
        out.append(frame.kind.rawValue)
        out.append(contentsOf: payload)
        return out
    }

    public static func encodeData(_ frame: WindowHostFrame) throws -> Data {
        Data(try encode(frame))
    }
}

/// Incremental reader for WindowHostWire frames. A header that announces more
/// than `maxPayloadBytes` throws before its payload is buffered; unknown kinds
/// and malformed payloads throw too, and the caller closes the connection.
public struct WindowHostFrameDecoder: Sendable {
    private var buffer: [UInt8] = []

    /// Buffered but not yet decoded bytes; useful for diagnostics.
    public var pending: Int { buffer.count }

    public init() {}

    public mutating func append(_ data: [UInt8]) throws -> [WindowHostFrame] {
        if !data.isEmpty { buffer.append(contentsOf: data) }
        return try drain()
    }

    public mutating func append(_ data: Data) throws -> [WindowHostFrame] {
        try append([UInt8](data))
    }

    private mutating func drain() throws -> [WindowHostFrame] {
        var frames: [WindowHostFrame] = []
        var consumed = 0
        while buffer.count - consumed >= 4 {
            let length =
                UInt32(buffer[consumed]) << 24 | UInt32(buffer[consumed + 1]) << 16
                | UInt32(buffer[consumed + 2]) << 8 | UInt32(buffer[consumed + 3])
            guard length <= UInt32(WindowHostProtocol.maxPayloadBytes) else {
                throw WindowHostWireError.frameTooLarge
            }
            // The length alone is enough to reject a frame too large to hold;
            // wait for the kind byte only after that guard.
            guard buffer.count - consumed >= 5 else { break }
            let rawKind = buffer[consumed + 4]
            guard let kind = WindowHostFrameKind(rawValue: rawKind) else {
                throw WindowHostWireError.unknownKind(rawKind)
            }
            let total = 5 + Int(length)
            guard buffer.count - consumed >= total else { break }
            let payload = Array(buffer[(consumed + 5)..<(consumed + total)])
            do {
                frames.append(try WindowHostFrame(kind: kind, payload: payload))
            } catch {
                buffer.removeFirst(consumed + total)
                throw error
            }
            consumed += total
        }
        if consumed > 0 { buffer.removeFirst(consumed) }
        return frames
    }
}

// MARK: - Control messages

/// The closed `t` set of WindowHostWire v1 control frames.
public enum WindowHostControlType: String, CaseIterable, Equatable, Sendable {
    // Shim → host.
    case hello
    case windowOpenedAck = "window.openedAck"
    case windowClosed = "window.closed"
    case windowFocused = "window.focused"
    case windowResigned = "window.resigned"
    case windowOccluded = "window.occluded"
    case windowResize = "window.resize"
    case windowKeyframe = "window.keyframe"
    case windowPause = "window.pause"
    case windowResume = "window.resume"
    case windowOpenAdditional = "window.openAdditional"
    case windowContinueOnPhone = "window.continueOnPhone"
    case windowPageFront = "window.pageFront"
    case windowPasteIntent = "window.pasteIntent"
    case windowDropFiles = "window.dropFiles"
    case windowDropDrag = "window.dropDrag"
    case windowFrameDiscarded = "window.frameDiscarded"
    case windowChromeState = "window.chromeState"
    case menuPick = "menu.pick"
    case appReopen = "app.reopen"
    case appQuit = "app.quit"
    case pong

    // Host → shim.
    case welcome
    case reject
    case windowAttach = "window.attach"
    case windowDetach = "window.detach"
    case windowRaise = "window.raise"
    case windowClose = "window.close"
    case windowRetitle = "window.retitle"
    case windowStill = "window.still"
    case windowResizeAck = "window.resizeAck"
    case windowPageFrontReply = "window.pageFrontReply"
    case windowContinueOnPhoneRefused = "window.continueOnPhoneRefused"
    case windowAgentHold = "window.agentHold"
    case windowDropPill = "window.dropPill"
    case windowDropFailure = "window.dropFailure"
    case windowClipImageDone = "window.clipImageDone"
    case windowSetContentSize = "window.setContentSize"
    case sessionState = "session.state"
    case settingsSync = "settings.sync"
    case menuState = "menu.state"
    case iconUpdate = "icon.update"
    case debugVerb = "debug.verb"
    case ping
    case hostShutdown = "host.shutdown"
}

/// The `t` every control message carries. A message without it, or with
/// another message's token, is not that message and does not decode.
enum WindowHostControlDiscriminator {
    static func require<K: CodingKey>(
        _ expected: WindowHostControlType, in container: KeyedDecodingContainer<K>, forKey key: K
    ) throws {
        guard let found = try container.decodeIfPresent(String.self, forKey: key) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: container,
                debugDescription: "a \(expected.rawValue) message needs \"t\"")
        }
        guard found == expected.rawValue else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: container,
                debugDescription: "expected \"t\" = \(expected.rawValue), not another token")
        }
    }
}

/// The shim's first control message: `hello`. Its `"t"` is `hello`, and a
/// payload with another `"t"`, or none, does not decode.
public struct WindowHostHello: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .hello

    public var v: Int
    public var deviceId: String
    public var pkg: String
    public var pid: Int32
    public var token: String
    public var automatic: Bool
    public var agent: Bool

    private enum CodingKeys: String, CodingKey {
        case t, v, deviceId, pkg, pid, token, automatic, agent
    }

    public init(
        v: Int = WindowHostProtocol.version, deviceId: String, pkg: String, pid: Int32,
        token: String, automatic: Bool, agent: Bool
    ) {
        self.v = v
        self.deviceId = deviceId
        self.pkg = pkg
        self.pid = pid
        self.token = token
        self.automatic = automatic
        self.agent = agent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(
            Self.controlType, in: container, forKey: .t)
        v = try container.decode(Int.self, forKey: .v)
        deviceId = try container.decode(String.self, forKey: .deviceId)
        pkg = try container.decode(String.self, forKey: .pkg)
        pid = try container.decode(Int32.self, forKey: .pid)
        token = try container.decode(String.self, forKey: .token)
        automatic = try container.decode(Bool.self, forKey: .automatic)
        agent = try container.decode(Bool.self, forKey: .agent)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(v, forKey: .v)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(pkg, forKey: .pkg)
        try container.encode(pid, forKey: .pid)
        try container.encode(token, forKey: .token)
        try container.encode(automatic, forKey: .automatic)
        try container.encode(agent, forKey: .agent)
    }
}

public struct WindowHostWelcome: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .welcome

    public var v: Int
    public var hostPid: Int32
    public var phoneName: String
    public var online: Bool
    public var linkPhase: String
    public var maxWindows: Int
    public var displayId: Int?

    private enum CodingKeys: String, CodingKey {
        case t, v, hostPid, phoneName, online, linkPhase, maxWindows, displayId
    }

    public init(
        v: Int = WindowHostProtocol.version, hostPid: Int32, phoneName: String,
        online: Bool, linkPhase: String, maxWindows: Int, displayId: Int? = nil
    ) {
        self.v = v
        self.hostPid = hostPid
        self.phoneName = phoneName
        self.online = online
        self.linkPhase = linkPhase
        self.maxWindows = maxWindows
        self.displayId = displayId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(
            Self.controlType, in: container, forKey: .t)
        v = try container.decode(Int.self, forKey: .v)
        hostPid = try container.decode(Int32.self, forKey: .hostPid)
        phoneName = try container.decode(String.self, forKey: .phoneName)
        online = try container.decode(Bool.self, forKey: .online)
        linkPhase = try container.decode(String.self, forKey: .linkPhase)
        maxWindows = try container.decode(Int.self, forKey: .maxWindows)
        displayId = try container.decodeIfPresent(Int.self, forKey: .displayId)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(v, forKey: .v)
        try container.encode(hostPid, forKey: .hostPid)
        try container.encode(phoneName, forKey: .phoneName)
        try container.encode(online, forKey: .online)
        try container.encode(linkPhase, forKey: .linkPhase)
        try container.encode(maxWindows, forKey: .maxWindows)
        try container.encodeIfPresent(displayId, forKey: .displayId)
    }
}

public enum WindowHostRejectReason: String, Codable, Equatable, Sendable, CaseIterable {
    case badVersion = "bad_version"
    case badToken = "bad_token"
    case unknownBundle = "unknown_bundle"
    case shuttingDown = "shutting_down"
}

/// The host's refusal: `reject`. Its `"t"` is `reject`, and a payload with
/// another `"t"`, or none, does not decode.
public struct WindowHostReject: Codable, Equatable, Sendable {
    public static let controlType: WindowHostControlType = .reject

    public var reason: WindowHostRejectReason

    private enum CodingKeys: String, CodingKey {
        case t, reason
    }

    public init(reason: WindowHostRejectReason) {
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try WindowHostControlDiscriminator.require(
            Self.controlType, in: container, forKey: .t)
        reason = try container.decode(WindowHostRejectReason.self, forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.controlType.rawValue, forKey: .t)
        try container.encode(reason, forKey: .reason)
    }
}
