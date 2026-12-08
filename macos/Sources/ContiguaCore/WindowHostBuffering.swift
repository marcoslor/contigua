// The host's per-stream buffering around a shim connection:
//
// - WindowHostGopBuffer keeps the latest config and the frames from the latest
//   keyframe, so the host can hand a newly attached shim a decodable picture.
//   A buffer that overflows or loses a chunk keeps its config but drops every
//   frame and asks for a new keyframe (WIN-62's chain rule, WIN-33's bound).
// - WindowHostWriteQueue is the bounded writer: control frames are never
//   dropped individually and a full control lane is fatal, while a video
//   overflow drops that stream's queued frames and waits for a keyframe
//   (ChainGuard's invariant).

import Foundation

/// One buffered `0x03` frame: the payload plus the wire fields it travels
/// with, so a draining buffer replays the frame exactly as the host received
/// it (its `seq` and `receivedAtUs`, not a timer read at drain time).
public struct BufferedFrame: Equatable, Sendable {
    public var seq: UInt64
    public var receivedAtUs: UInt64
    public var frame: VideoFrameData

    public init(seq: UInt64 = 0, receivedAtUs: UInt64 = 0, frame: VideoFrameData) {
        self.seq = seq
        self.receivedAtUs = receivedAtUs
        self.frame = frame
    }
}

public struct WindowHostGopBuffer: Equatable, Sendable {
    public static let defaultMaxBytes = 4 * 1024 * 1024
    /// The default limit, for callers that build the buffer without choosing.
    public static let maxBytes = defaultMaxBytes

    /// What a newly attached shim is sent: the config then the GOP's frames,
    /// each with its own `seq` and `receivedAtUs`.
    public struct Snapshot: Equatable, Sendable {
        public var config: VideoConfig
        public var picture: PictureRect
        public var frames: [BufferedFrame]

        public init(config: VideoConfig, picture: PictureRect, frames: [BufferedFrame]) {
            self.config = config
            self.picture = picture
            self.frames = frames
        }
    }

    /// What one frame did.
    public enum Outcome: Equatable, Sendable {
        /// A delta joined the GOP.
        case stored
        /// A keyframe replaced the GOP.
        case keyframe
        /// A delta with no GOP to join, or one after a break.
        case ignored
        /// The GOP exceeded `maxBytes`; its frames were dropped and a keyframe
        /// is needed before deltas are stored again.
        case overflowed
    }

    public let maxBytes: Int
    public private(set) var config: VideoConfig?
    public private(set) var picture: PictureRect?
    public private(set) var frames: [BufferedFrame] = []
    /// The buffered frames' payload bytes.
    public private(set) var bytes = 0
    /// A keyframe is needed after an overflow or a lost chunk; deltas are
    /// ignored until it arrives.
    public private(set) var needsKeyframe = false

    public var hasKeyframe: Bool { !frames.isEmpty }

    public var snapshot: Snapshot? {
        guard let config, let picture else { return nil }
        return Snapshot(config: config, picture: picture, frames: frames)
    }

    public init(maxBytes: Int = WindowHostGopBuffer.defaultMaxBytes) {
        self.maxBytes = maxBytes
    }

    public mutating func setConfig(_ config: VideoConfig, picture: PictureRect) {
        let changed = config != self.config || picture != self.picture
        self.config = config
        self.picture = picture
        if changed, !frames.isEmpty {
            frames.removeAll()
            bytes = 0
            needsKeyframe = true
        }
    }

    /// `seq` and `receivedAtUs` are the host's fields for the frame it buffers:
    /// the window's receive count (MCP's `frame.seq`) and the continuous-clock
    /// microseconds when the access unit was assembled.
    public mutating func append(
        _ frame: VideoFrameData, seq: UInt64 = 0, receivedAtUs: UInt64 = 0
    ) -> Outcome {
        let buffered = BufferedFrame(seq: seq, receivedAtUs: receivedAtUs, frame: frame)
        if frame.isKeyframe {
            frames.removeAll()
            bytes = 0
            guard frame.payload.count <= maxBytes else {
                needsKeyframe = true
                return .overflowed
            }
            frames.append(buffered)
            bytes = frame.payload.count
            needsKeyframe = false
            return .keyframe
        }
        if needsKeyframe || frames.isEmpty { return .ignored }
        guard bytes + frame.payload.count <= maxBytes else {
            frames.removeAll()
            bytes = 0
            needsKeyframe = true
            return .overflowed
        }
        frames.append(buffered)
        bytes += frame.payload.count
        return .stored
    }

    /// VIDEO_CHUNK_INCOMPLETE: a chunked unit was thrown away, so every queued
    /// delta refers to pictures the shim will never receive.
    public mutating func noteChunkIncomplete() {
        breakChain()
    }

    /// A truncated frame payload: the same break as an incomplete chunk.
    public mutating func noteTruncated() {
        breakChain()
    }

    public mutating func reset() {
        frames.removeAll()
        bytes = 0
        needsKeyframe = false
    }

    private mutating func breakChain() {
        frames.removeAll()
        bytes = 0
        needsKeyframe = true
    }
}

public struct WindowHostWriteQueue: Equatable, Sendable {
    public static let maxVideoBytes = 8 * 1024 * 1024
    public static let maxControlFrames = 1024

    public enum Outcome: Equatable, Sendable {
        case enqueued
        /// The control lane is full: the connection must close, because a
        /// control message is never dropped on its own.
        case fatalOverflow
        /// The video overflowed; the stream's queued frames were dropped and
        /// the host must ask the shim for a keyframe.
        case requestKeyframe(stream: UInt32)
        /// A delta arrived while the stream was waiting for a keyframe.
        case droppedAwaitingKeyframe(stream: UInt32)
    }

    public let videoBytesLimit: Int
    public let controlFramesLimit: Int
    public private(set) var controlFrames: [WindowHostFrame] = []
    public private(set) var videoFrames: [WindowHostFrame] = []
    public private(set) var queuedVideoBytes = 0
    public private(set) var awaitingKeyframe: Set<UInt32> = []

    public var maxVideoBytes: Int { videoBytesLimit }
    public var maxControlFrames: Int { controlFramesLimit }

    public init(
        maxVideoBytes: Int = WindowHostWriteQueue.maxVideoBytes,
        maxControlFrames: Int = WindowHostWriteQueue.maxControlFrames
    ) {
        self.videoBytesLimit = maxVideoBytes
        self.controlFramesLimit = maxControlFrames
    }

    public var queuedCount: Int { controlFrames.count + videoFrames.count }

    public func isAwaitingKeyframe(_ stream: UInt32) -> Bool {
        awaitingKeyframe.contains(stream)
    }

    @discardableResult
    public mutating func enqueue(_ frame: WindowHostFrame) -> Outcome {
        switch frame {
        case .videoConfig, .videoData, .videoChunkIncomplete:
            return enqueueVideo(frame)
        case .control, .inputEvent:
            guard controlFrames.count < controlFramesLimit else { return .fatalOverflow }
            controlFrames.append(frame)
            return .enqueued
        }
    }

    /// Control first: a closed frame is never dropped on its own, so it cannot
    /// wait behind video that the shim might never read.
    public mutating func dequeue() -> WindowHostFrame? {
        if !controlFrames.isEmpty {
            return controlFrames.removeFirst()
        }
        guard !videoFrames.isEmpty else { return nil }
        let frame = videoFrames.removeFirst()
        queuedVideoBytes -= frame.payload.count
        return frame
    }

    /// The stream ended (closed phone-side, the app exited): its config, data
    /// and incomplete frames leave the lane, the byte count follows, and a
    /// keyframe wait it was in ends, so nothing of it is written again.
    public mutating func removeStream(_ stream: UInt32) {
        var kept: [WindowHostFrame] = []
        var bytes = 0
        for frame in videoFrames where Self.stream(of: frame) != stream {
            kept.append(frame)
            bytes += frame.payload.count
        }
        videoFrames = kept
        queuedVideoBytes = bytes
        awaitingKeyframe.remove(stream)
    }

    private mutating func enqueueVideo(_ frame: WindowHostFrame) -> Outcome {
        let size = frame.payload.count
        switch frame {
        case .videoConfig(let stream, _, _):
            if queuedVideoBytes + size > videoBytesLimit {
                compact(stream: stream)
                awaitingKeyframe.insert(stream)
                videoFrames.append(frame)
                queuedVideoBytes += size
                return .requestKeyframe(stream: stream)
            }
            videoFrames.append(frame)
            queuedVideoBytes += size
            return .enqueued
        case .videoChunkIncomplete(let stream):
            awaitingKeyframe.insert(stream)
            if queuedVideoBytes + size > videoBytesLimit {
                compact(stream: stream)
                videoFrames.append(frame)
                queuedVideoBytes += size
                return .requestKeyframe(stream: stream)
            }
            videoFrames.append(frame)
            queuedVideoBytes += size
            return .enqueued
        case .videoData(let stream, _, _, let data):
            if awaitingKeyframe.contains(stream), !data.isKeyframe {
                return .droppedAwaitingKeyframe(stream: stream)
            }
            if queuedVideoBytes + size > videoBytesLimit {
                compact(stream: stream)
                // A fresh IDR that fits once the stream's deltas are gone is
                // exactly what the wait was for: enqueue it, never drop it.
                if data.isKeyframe, queuedVideoBytes + size <= videoBytesLimit {
                    videoFrames.append(frame)
                    queuedVideoBytes += size
                    awaitingKeyframe.remove(stream)
                    return .enqueued
                }
                awaitingKeyframe.insert(stream)
                return .requestKeyframe(stream: stream)
            }
            videoFrames.append(frame)
            queuedVideoBytes += size
            if data.isKeyframe { awaitingKeyframe.remove(stream) }
            return .enqueued
        case .control, .inputEvent:
            return .enqueued
        }
    }

    /// Drops the stream's queued deltas and incomplete signals, keeping the
    /// latest videoConfig so the next keyframe can be decoded.
    private mutating func compact(stream: UInt32) {
        var kept: [WindowHostFrame] = []
        var latestConfig: WindowHostFrame?
        var bytes = 0
        for frame in videoFrames {
            switch frame {
            case .videoConfig(let queuedStream, _, _) where queuedStream == stream:
                latestConfig = frame
            case .videoData(let queuedStream, _, _, _) where queuedStream == stream:
                continue
            case .videoChunkIncomplete(let queuedStream) where queuedStream == stream:
                continue
            default:
                kept.append(frame)
                bytes += frame.payload.count
            }
        }
        if let latestConfig {
            kept.append(latestConfig)
            bytes += latestConfig.payload.count
        }
        videoFrames = kept
        queuedVideoBytes = bytes
    }

    /// The stream a video-lane frame belongs to.
    private static func stream(of frame: WindowHostFrame) -> UInt32? {
        switch frame {
        case .videoConfig(let stream, _, _): return stream
        case .videoData(let stream, _, _, _): return stream
        case .videoChunkIncomplete(let stream): return stream
        case .control, .inputEvent: return nil
        }
    }
}
