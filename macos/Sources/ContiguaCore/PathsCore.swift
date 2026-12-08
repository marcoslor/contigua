// The paths layer's pure core (docs/design/paths.md §3, §5, §8,
// docs/specs/transport.md PATH-4/10/19, docs/PROTOCOL.md § "Paths"): the
// RELIABLE/ACK codec, the replay buffer with credit, the reorder window, the
// ids and the protocol version.
//
// Nothing here touches a socket or a clock: the session machine drives it. The
// phone's `Paths.kt` mirrors these shapes and their golden vectors.

import Foundation

// MARK: - Version (PATH-1, PATH-2)

public enum PathVersion {
    /// `hello.v` and `welcome`'s protocol (docs/PROTOCOL.md "Versioning").
    public static let current = 4

    /// True when a peer's `v` (nil = a v3 peer that sends none) is not ours.
    public static func refused(_ peer: Int?) -> Bool { peer != current }

    /// The Mac's sentence for a phone that refused it (PATH-1): the phone's `v`
    /// below ours, or absent, means the phone is the older app.
    public static func macSentence(peer: Int?) -> String {
        if let peer, peer > current { return "Update Contigua on this Mac." }
        return "Update Contigua on your phone."
    }

    /// The phone's sentence for a Mac whose `hello` carried another `v`.
    public static func phoneSentence(mac: Int?) -> String {
        if let mac, mac > current { return "Update Contigua on your phone." }
        return "Update Contigua on this Mac."
    }

    /// The `error version` frame both sides send; `v` is the refusing side's own.
    public static func refusal(own: Int = current) -> Frame {
        Frame(type: .json, stream: 0, payload: JSONFrame.payload(["t": "error", "code": "version", "v": own]))
    }
}

/// PATH-2: there is no reduced transport. The session layer is the only one a
/// protocol-4 session has, and a version mismatch is a refusal, never a retry
/// as a single connection.
public enum NoFallback {
    public static let sessionLayerAlwaysOn = true

    public static func isRefusedAsAVersionMismatch(code: String) -> Bool { code == "version" }
}

// MARK: - Ids (PATH-3, PATH-19)

public enum PathIds {
    /// 128 random bits as 32 lowercase hex. Never derived from a device or a peer.
    public static func sessionId() -> String { randomHex(bytes: 16) }

    /// 8 lowercase hex, unique among `live` (the session's live path ids).
    public static func pathId(among live: Set<String>,
                       using generator: inout some RandomNumberGenerator) -> String {
        while true {
            let candidate = randomHex(bytes: 4, using: &generator)
            if !live.contains(candidate) { return candidate }
        }
    }

    public static func pathId(among live: Set<String>) -> String {
        var generator = SystemRandomNumberGenerator()
        return pathId(among: live, using: &generator)
    }

    public static func randomHex(bytes count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return randomHex(bytes: count, using: &generator)
    }

    public static func randomHex(bytes count: Int, using generator: inout some RandomNumberGenerator) -> String {
        var out = ""
        out.reserveCapacity(count * 2)
        for _ in 0..<count {
            out += String(format: "%02x", UInt8.random(in: 0...255, using: &generator))
        }
        return out
    }
}

// MARK: - Codec (PATH-4, PATH-9)

public enum PathCodecError: Error, Equatable {
    /// The inner payload cannot be wrapped: the wire's max is 8 MiB.
    case frameTooLarge(Int)
    /// The wrapped type is not a reliable type.
    case notReliable(UInt8)
    /// The outer `stream` disagreed with `innerStream`.
    case streamMismatch(outer: UInt32, inner: UInt32)
    case malformed
}

public enum PathCodec {
    public static let reliableType: UInt8 = 0x30
    public static let ackType: UInt8 = 0x31

    /// One RELIABLE payload is 8 (seq) + 1 (type) + 4 (stream) + n.
    public static let wrapperBytes = 18
    /// The largest inner payload the 8 MiB frame cap can carry.
    public static let maxInnerPayload = Int(maxFrameSize) - wrapperBytes

    /// Reliable types, wrapped in 0x30 (docs/design/paths.md §5.5).
    public static func isReliable(_ type: UInt8) -> Bool {
        switch type {
        case 0x01, 0x10, 0x11, 0x12, 0x14, 0x20, 0x21, 0x22, 0x23, 0x24: return true
        default: return false
        }
    }

    /// Bulk producers share the 12 MiB budget; everything else is control.
    public static func isBulk(_ type: UInt8) -> Bool {
        switch type {
        case 0x20, 0x21, 0x22, 0x23, 0x24: return true
        default: return false
        }
    }

    public static func encodeReliable(seq: UInt64, inner: Frame) throws -> Frame {
        guard isReliable(inner.type) else { throw PathCodecError.notReliable(inner.type) }
        guard inner.payload.count <= maxInnerPayload else {
            throw PathCodecError.frameTooLarge(inner.payload.count)
        }
        var payload = [UInt8]()
        payload.reserveCapacity(wrapperBytes + inner.payload.count)
        payload.appendBE(seq)
        payload.append(inner.type)
        payload.appendBE(inner.stream)
        payload.append(contentsOf: inner.payload)
        return Frame(type: reliableType, stream: inner.stream, payload: payload)
    }

    public static func decodeReliable(_ frame: Frame) throws -> ReliableFrame {
        guard frame.type == reliableType else { throw PathCodecError.malformed }
        var reader = ByteReader(frame.payload)
        let seq = try reader.u64()
        let innerType = try reader.u8()
        let innerStream = try reader.u32()
        guard innerStream == frame.stream else {
            throw PathCodecError.streamMismatch(outer: frame.stream, inner: innerStream)
        }
        return ReliableFrame(seq: seq,
                             inner: Frame(type: innerType, stream: innerStream, payload: reader.rest()))
    }

    public static func encodeAck(_ ack: UInt64) -> Frame {
        var payload = [UInt8]()
        payload.appendBE(ack)
        return Frame(type: ackType, stream: 0, payload: payload)
    }

    public static func decodeAck(_ frame: Frame) throws -> UInt64 {
        guard frame.type == ackType, frame.stream == 0, frame.payload.count == 8 else {
            throw PathCodecError.malformed
        }
        var reader = ByteReader(frame.payload)
        return try reader.u64()
    }
}

public struct ReliableFrame: Equatable {
    public var seq: UInt64
    public var inner: Frame
}

// MARK: - Replay buffer and credit (PATH-10, PATH-15)

/// The per-direction send buffer. A producer asks [canAdmit] before it reads
/// the next chunk; [append] only ever sees a frame that fits, so the buffer
/// never overflows and no frame is dropped (docs/design/paths.md §8).
public struct ReplayBuffer {
    public static let capacity = 16 << 20
    public static let bulkCapacity = 12 << 20

    public struct Entry: Equatable {
        public var seq: UInt64
        public var frame: [UInt8]
        public var bulk: Bool

        public init(seq: UInt64, frame: [UInt8], bulk: Bool) {
            self.seq = seq
            self.frame = frame
            self.bulk = bulk
        }
    }

    /// Everything below this seq was received by the peer, in order.
    public private(set) var lastAck: UInt64 = 1
    /// The seq of the newest frame appended.
    public private(set) var lastSeq: UInt64 = 0
    public private(set) var heldBytes = 0
    public private(set) var bulkBytes = 0
    private var entries: [Entry] = []

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var nextSeq: UInt64 { lastSeq + 1 }

    /// True when a frame of [bytes] may be created now. Bulk producers are
    /// capped at 12 MiB so 4 MiB is always left for control; control may use
    /// the whole 16 MiB when no bulk runs. The wire's max is 8 MiB, so a frame
    /// larger than the buffer cannot exist.
    public func canAdmit(bytes: Int, bulk: Bool) -> Bool {
        // `bytes` is the encoded frame (its 4-byte length prefix included), so
        // the wire's 8 MiB `len` is at most `maxFrameSize + 4` bytes here.
        guard bytes >= 0, bytes <= Int(maxFrameSize) + 4 else { return false }
        guard heldBytes + bytes <= Self.capacity else { return false }
        if bulk { return bulkBytes + bytes <= Self.bulkCapacity }
        return true
    }

    /// Appends one reliable frame. The caller has checked [canAdmit] with the
    /// same size and [seq] is the next seq. `force` is for the switch's marker
    /// only: one small control frame that never waits for credit (E-6).
    public mutating func append(seq: UInt64, frame: [UInt8], bulk: Bool,
                         force: Bool = false) throws {
        guard seq == nextSeq else { throw PathCodecError.malformed }
        guard force || canAdmit(bytes: frame.count, bulk: bulk) else {
            throw PathCodecError.frameTooLarge(frame.count)
        }
        entries.append(Entry(seq: seq, frame: frame, bulk: bulk))
        lastSeq = seq
        heldBytes += frame.count
        if bulk { bulkBytes += frame.count }
    }

    /// Releases everything the peer acknowledged. Returns the number released.
    /// An ack above [lastSeq] is a protocol error the session ends on.
    public mutating func ack(_ nextExpected: UInt64) -> Int {
        guard nextExpected > lastAck else { return 0 }
        lastAck = nextExpected
        var released = 0
        while let first = entries.first, first.seq < nextExpected {
            entries.removeFirst()
            heldBytes -= first.frame.count
            if first.bulk { bulkBytes -= first.frame.count }
            released += 1
        }
        return released
    }

    public func ackAboveSent(_ ack: UInt64) -> Bool { ack > lastSeq + 1 }

    /// The unacked frames from the peer's last ack, oldest first: what a switch
    /// replays.
    public var unacked: [Entry] { entries }

    public mutating func discardAll() {
        entries.removeAll(keepingCapacity: false)
        heldBytes = 0
        bulkBytes = 0
    }
}

// MARK: - Reorder window (PATH-4, PATH-9, PATH-10)

/// The receive side's out-of-order window: 64 frames / 4 MiB. When it is full
/// the caller stops reading that path (TCP backpressure); it never drops.
public struct ReorderWindow {
    public static let maxFrames = 64
    public static let maxBytes = 4 << 20

    public enum Result: Equatable {
        /// Frames ready to deliver, in order (one or more when a gap filled).
        case deliver([ReliableFrame])
        /// A seq below the next expected: dropped, ack immediately.
        case duplicate
        /// Stored above the gap; nothing to deliver yet.
        case buffered
        /// The window is full: stop reading the path until the gap fills.
        case full
    }

    public private(set) var expected: UInt64 = 1
    public private(set) var bufferedBytes = 0
    private var buffered: [UInt64: ReliableFrame] = [:]

    public var bufferedCount: Int { buffered.count }
    public var ack: UInt64 { expected }

    public mutating func receive(_ frame: ReliableFrame, payloadBytes: Int? = nil) -> Result {
        if frame.seq < expected { return .duplicate }
        if frame.seq == expected {
            var out = [frame]
            expected += 1
            while let next = buffered.removeValue(forKey: expected) {
                bufferedBytes -= next.inner.payload.count
                out.append(next)
                expected += 1
            }
            return .deliver(out)
        }
        if buffered[frame.seq] != nil { return .duplicate }
        let size = payloadBytes ?? frame.inner.payload.count
        if buffered.count >= Self.maxFrames || bufferedBytes + size > Self.maxBytes {
            return .full
        }
        buffered[frame.seq] = frame
        bufferedBytes += size
        return .buffered
    }

    public mutating func reset() {
        expected = 1
        buffered.removeAll()
        bufferedBytes = 0
    }
}

// MARK: - Provider interface (PATH-20, design §9)

public enum PathKind: String {
    case lan
    case direct
    case wan

    /// The declared floor, never measured (design §7.1). `direct` is scored at
    /// the 8 Mbit/s a 1080p60 mirror needs until P4 measures it.
    public var throughputClass: ThroughputClass {
        switch self {
        case .lan: return ThroughputClass(floorMbps: 100, typicalMbps: 209)
        case .direct: return ThroughputClass(floorMbps: 8, typicalMbps: nil)
        case .wan: return ThroughputClass(floorMbps: 2, typicalMbps: 8)
        }
    }
}

public struct ThroughputClass: Equatable {
    public var floorMbps: Int
    public var typicalMbps: Int?
}

public enum PathAvailability: Equatable {
    case ready
    /// Not usable yet, with a code the settings page explains.
    case needsSetup(String)
    /// Not usable on this machine/phone, with a code.
    case unavailable(String)

    public var isReady: Bool { self == .ready }
}

/// A dialable target for one phone, or a listener port on the phone's side.
public enum PathEndpoint: Equatable {
    case hostPort(host: String, port: UInt16)
    case service(String)
}

