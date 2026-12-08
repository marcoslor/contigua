// Per-window frame freshness (MCP-20, docs/specs/mcp.md "Freshness"): the count
// of complete video access units a window has received and when the newest
// arrived. `FrameClock` is the pure value; `FrameClockStore` is the locked
// holder a window owns — written on the session queue, read on main and by the
// picture watchdog.

import Foundation

/// One counted access unit: its seq (from 1) and its arrival (systemUptime).
public struct FrameStamp: Equatable, Sendable {
    public let seq: Int
    public let at: TimeInterval
}

public struct FrameClock: Equatable {
    /// The newest counted access unit: 0 before the first, +1 each, never reset
    /// while the window lives.
    public private(set) var newest = 0
    /// When the newest arrived; nil before the first.
    public private(set) var lastAt: TimeInterval?

    /// One complete access unit arrived (a whole `VIDEO_FRAME` or a reassembled
    /// `VIDEO_CHUNK` set). Returns its seq, counting from 1.
    @discardableResult
    public mutating func received(atUptime now: TimeInterval) -> Int {
        newest += 1
        lastAt = now
        return newest
    }

    /// One access unit another process already counted (a window hosted in
    /// its app's shim): it keeps that process's seq, so MCP's `frame.seq`
    /// means the same frame on both sides; a seq that does not move forward
    /// still counts one.
    @discardableResult
    public mutating func received(seq: Int, atUptime now: TimeInterval) -> Int {
        newest = seq > newest ? seq : newest + 1
        lastAt = now
        return newest
    }

    /// Milliseconds since the newest frame arrived; nil before the first.
    public func age(now: TimeInterval) -> Int? {
        lastAt.map { FrameClock.ms(since: $0, now: now) }
    }

    public static func ms(since then: TimeInterval, now: TimeInterval) -> Int {
        Int((max(0, now - then) * 1000).rounded())
    }

    /// MCP-20's `frame` object: `{"seq": N, "ageMs": A}`, A null before the first.
    public static func object(seq: Int, ageMs: Int?) -> [String: Any] {
        ["seq": seq, "ageMs": ageMs.map { $0 as Any } ?? NSNull()]
    }
}

/// A window's `FrameClock`, fed from the session queue and read anywhere.
public final class FrameClockStore: @unchecked Sendable {
    private let lock = NSLock()
    private var clock = FrameClock()

    /// Count one access unit and return its stamp.
    @discardableResult
    public func note(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> FrameStamp {
        lock.lock()
        defer { lock.unlock() }
        return FrameStamp(seq: clock.received(atUptime: time), at: time)
    }

    /// Count one access unit the host already stamped (WindowHostWire's
    /// `seq` and `receivedAtUs`) and return its stamp.
    @discardableResult
    public func note(seq: Int, at time: TimeInterval) -> FrameStamp {
        lock.lock()
        defer { lock.unlock() }
        return FrameStamp(seq: clock.received(seq: seq, atUptime: time), at: time)
    }

    public var newest: Int {
        lock.lock()
        defer { lock.unlock() }
        return clock.newest
    }

    public var lastFrame: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return clock.lastAt
    }

    /// MCP-20's `frame` object, the seq and the age read together.
    public func object(now: TimeInterval) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return FrameClock.object(seq: clock.newest, ageMs: clock.age(now: now))
    }

    public init() {}
}
