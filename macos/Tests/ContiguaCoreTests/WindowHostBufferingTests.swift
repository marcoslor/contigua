// The host's GOP buffer and bounded writer: the reference-chain breaks and
// overflows they must turn into a keyframe request [WIN-33] [WIN-62], the wire
// fields a drain replays, and the frames a closed stream leaves behind.

import XCTest
@testable import ContiguaCore

final class WindowHostBufferingTests: XCTestCase {
    private let picture = PictureRect(x: 0, y: 0, w: 100, h: 200)
    private let config = VideoConfig(width: 100, height: 200, parameterSets: [0x67])

    private func frame(bytes: Int = 10, key: Bool = false, pts: UInt64 = 1) -> VideoFrameData {
        VideoFrameData(ptsUs: pts, flags: key ? 0x01 : 0, annexB: [UInt8](repeating: 0x42, count: bytes))
    }

    private func videoFrame(
        stream: UInt32, key: Bool = false, bytes: Int = 10, seq: UInt64 = 1
    ) -> WindowHostFrame {
        .videoData(stream: stream, seq: seq, receivedAtUs: 2, frame: frame(bytes: bytes, key: key))
    }

    private func configFrame(stream: UInt32) -> WindowHostFrame {
        .videoConfig(stream: stream, picture: picture, config: config)
    }

    private func control(_ token: String) -> WindowHostFrame {
        .control(Data(#"{"t":"\#(token)"}"#.utf8))
    }

    // MARK: GOP buffer

    /// [WIN-62] A delta before the first keyframe has no references and is
    /// ignored; the keyframe starts the GOP.
    func testWIN62_ADeltaBeforeTheFirstKeyframeIsIgnored() {
        var buffer = WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        XCTAssertNotNil(buffer.snapshot)
        XCTAssertEqual(buffer.snapshot?.frames, [])

        XCTAssertEqual(buffer.append(frame()), .ignored)
        XCTAssertTrue(buffer.frames.isEmpty)
        XCTAssertFalse(buffer.needsKeyframe)

        XCTAssertEqual(buffer.append(frame(key: true, pts: 2)), .keyframe)
        XCTAssertEqual(buffer.append(frame(pts: 3)), .stored)
        XCTAssertEqual(buffer.frames.map(\.frame.ptsUs), [2, 3])
        XCTAssertTrue(buffer.hasKeyframe)
    }

    /// [WIN-62] A new IDR replaces the whole GOP rather than joining it.
    func testWIN62_A_NewIDRReplacesThePreviousGOP() {
        var buffer = WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(buffer.append(frame(key: true, pts: 1)), .keyframe)
        XCTAssertEqual(buffer.append(frame(pts: 2)), .stored)
        XCTAssertEqual(buffer.append(frame(key: true, pts: 3)), .keyframe)
        XCTAssertEqual(buffer.frames.map(\.frame.ptsUs), [3])
        XCTAssertEqual(buffer.bytes, frame(key: true).payload.count)
    }

    /// [WIN-33] The drain replays each `0x03` frame with the `seq` and
    /// `receivedAtUs` the host received it with, not a time read at drain.
    func testWIN33_ABufferedFrameKeepsItsSeqAndReceiveTime() {
        var buffer = WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(
            buffer.append(frame(key: true, pts: 1), seq: 40, receivedAtUs: 900), .keyframe)
        XCTAssertEqual(buffer.append(frame(pts: 2), seq: 41, receivedAtUs: 950), .stored)
        XCTAssertEqual(
            buffer.snapshot?.frames,
            [
                BufferedFrame(seq: 40, receivedAtUs: 900, frame: frame(key: true, pts: 1)),
                BufferedFrame(seq: 41, receivedAtUs: 950, frame: frame(pts: 2)),
            ])
        XCTAssertEqual(buffer.frames.map(\.seq), [40, 41])
        XCTAssertEqual(buffer.frames.map(\.receivedAtUs), [900, 950])

        // A frame buffered without the wire fields carries zeros, never a clock.
        var bare = WindowHostGopBuffer()
        bare.setConfig(config, picture: picture)
        XCTAssertEqual(bare.append(frame(key: true)), .keyframe)
        XCTAssertEqual(bare.frames.map(\.seq), [0])
        XCTAssertEqual(bare.frames.map(\.receivedAtUs), [0])
    }

    /// [WIN-33] Overflow drops the frames, keeps the latest config and marks
    /// the stream as needing a keyframe.
    func testWIN33_OverflowKeepsTheConfigAndNeedsAKeyframe() {
        var buffer = WindowHostGopBuffer(maxBytes: 40)
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(buffer.append(frame(key: true)), .keyframe)
        XCTAssertEqual(buffer.append(frame()), .stored)
        XCTAssertEqual(buffer.append(frame()), .overflowed)
        XCTAssertTrue(buffer.frames.isEmpty)
        XCTAssertEqual(buffer.bytes, 0)
        XCTAssertTrue(buffer.needsKeyframe)
        XCTAssertEqual(buffer.config, config)
        XCTAssertEqual(buffer.picture, picture)

        XCTAssertEqual(buffer.append(frame()), .ignored)
        XCTAssertEqual(buffer.append(frame(key: true, pts: 9)), .keyframe)
        XCTAssertFalse(buffer.needsKeyframe)
        XCTAssertEqual(buffer.frames.map(\.frame.ptsUs), [9])
    }

    /// A keyframe bigger than the whole budget cannot be buffered either.
    func testWIN33_AKeyframeOverTheLimitOverflows() {
        var buffer = WindowHostGopBuffer(maxBytes: 10)
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(buffer.append(frame(bytes: 10, key: true)), .overflowed)
        XCTAssertTrue(buffer.frames.isEmpty)
        XCTAssertTrue(buffer.needsKeyframe)
        XCTAssertEqual(buffer.config, config)
    }

    /// [WIN-62] An incomplete chunk or truncation drops every queued delta.
    func testWIN62_ChunkIncompleteAndTruncationBreakTheChain() {
        for note in [0, 1] {
            var buffer = WindowHostGopBuffer()
            buffer.setConfig(config, picture: picture)
            XCTAssertEqual(buffer.append(frame(key: true)), .keyframe)
            XCTAssertEqual(buffer.append(frame()), .stored)
            if note == 0 {
                buffer.noteChunkIncomplete()
            } else {
                buffer.noteTruncated()
            }
            XCTAssertTrue(buffer.frames.isEmpty)
            XCTAssertTrue(buffer.needsKeyframe)
            XCTAssertEqual(buffer.append(frame()), .ignored)
            XCTAssertEqual(buffer.append(frame(key: true, pts: 4)), .keyframe)
            XCTAssertEqual(buffer.frames.map(\.frame.ptsUs), [4])
        }
    }

    /// [WIN-62] A config change flushes the GOP the old config decoded.
    func testWIN62_AConfigChangeFlushesTheGOP() {
        var buffer = WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(buffer.append(frame(key: true)), .keyframe)
        let next = VideoConfig(width: 120, height: 200, parameterSets: [0x67])
        buffer.setConfig(next, picture: picture)
        XCTAssertTrue(buffer.frames.isEmpty)
        XCTAssertTrue(buffer.needsKeyframe)
        XCTAssertEqual(buffer.config, next)
        XCTAssertEqual(buffer.append(frame()), .ignored)
    }

    /// [WIN-62] Resetting a settled buffer forgets the keyframe requirement,
    /// though no frame is held.
    func testWIN62_ResetClearsTheBreak() {
        var buffer = WindowHostGopBuffer()
        buffer.setConfig(config, picture: picture)
        XCTAssertEqual(buffer.append(frame(key: true)), .keyframe)
        buffer.noteChunkIncomplete()
        XCTAssertTrue(buffer.needsKeyframe)
        buffer.reset()
        XCTAssertFalse(buffer.needsKeyframe)
        XCTAssertFalse(buffer.hasKeyframe)
        XCTAssertNotNil(buffer.snapshot)
    }

    // MARK: Write queue

    /// [WIN-33] Control frames leave before queued video, in their own order.
    func testWIN33_ControlFramesLeaveBeforeVideo() {
        var queue = WindowHostWriteQueue()
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true)), .enqueued)
        XCTAssertEqual(queue.enqueue(control("ping")), .enqueued)
        XCTAssertEqual(queue.enqueue(control("pong")), .enqueued)

        XCTAssertEqual(queue.dequeue(), control("ping"))
        XCTAssertEqual(queue.dequeue(), control("pong"))
        XCTAssertEqual(queue.dequeue(), videoFrame(stream: 1, key: true))
        XCTAssertNil(queue.dequeue())
    }

    /// [WIN-33] The control lane is bounded without dropping individual frames.
    func testWIN33_AControlOverflowIsFatal() {
        var queue = WindowHostWriteQueue(maxControlFrames: 2)
        XCTAssertEqual(queue.enqueue(control("ping")), .enqueued)
        XCTAssertEqual(queue.enqueue(control("pong")), .enqueued)
        XCTAssertEqual(queue.enqueue(control("window.still")), .fatalOverflow)
        XCTAssertEqual(queue.controlFrames.count, 2)
        XCTAssertEqual(queue.dequeue(), control("ping"))
    }

    /// [WIN-33] A video overflow drops that stream's frames, keeps its config,
    /// leaves other streams alone and asks for a keyframe.
    func testWIN33_VideoOverflowDropsThatStreamAndKeepsItsConfig() {
        let limit =
            configFrame(stream: 1).payload.count
            + 2 * videoFrame(stream: 1, key: true, bytes: 60).payload.count
            + videoFrame(stream: 2, key: true).payload.count
        var queue = WindowHostWriteQueue(maxVideoBytes: limit)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 2, key: true)), .enqueued)
        XCTAssertEqual(queue.queuedVideoBytes, limit)

        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, bytes: 60)), .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))
        XCTAssertFalse(queue.isAwaitingKeyframe(2))
        XCTAssertTrue(queue.videoFrames.contains(configFrame(stream: 1)))
        XCTAssertTrue(queue.videoFrames.contains(videoFrame(stream: 2, key: true)))
        XCTAssertFalse(queue.videoFrames.contains(videoFrame(stream: 1, key: true, bytes: 60)))
        XCTAssertFalse(queue.videoFrames.contains(videoFrame(stream: 1, bytes: 60)))
    }

    /// [WIN-33] Deltas are dropped until the stream's next keyframe.
    func testWIN33_DeltasAreDroppedUntilTheNextKeyframe() {
        let limit =
            configFrame(stream: 1).payload.count
            + 2 * videoFrame(stream: 1, key: true, bytes: 1).payload.count
        var queue = WindowHostWriteQueue(maxVideoBytes: limit)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1)), .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))

        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1)), .droppedAwaitingKeyframe(stream: 1))
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 1)), .enqueued)
        XCTAssertFalse(queue.isAwaitingKeyframe(1))
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, bytes: 1)), .enqueued)
    }

    /// [WIN-33] A chunk-incomplete signal marks the stream but is delivered.
    func testWIN33_ChunkIncompleteMarksTheStreamAndIsQueued() {
        var queue = WindowHostWriteQueue()
        XCTAssertEqual(queue.enqueue(.videoChunkIncomplete(stream: 3)), .enqueued)
        XCTAssertTrue(queue.isAwaitingKeyframe(3))
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 3)), .droppedAwaitingKeyframe(stream: 3))
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 3, key: true)), .enqueued)
        XCTAssertFalse(queue.isAwaitingKeyframe(3))
        XCTAssertEqual(queue.dequeue(), .videoChunkIncomplete(stream: 3))
    }

    /// [WIN-33] A config arriving during the wait does not end it.
    func testWIN33_AConfigDoesNotClearTheKeyframeWait() {
        let limit =
            configFrame(stream: 1).payload.count
            + videoFrame(stream: 1, key: true).payload.count
        var queue = WindowHostWriteQueue(maxVideoBytes: limit)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1)), .requestKeyframe(stream: 1))
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertTrue(queue.isAwaitingKeyframe(1))
    }

    /// [WIN-33] A config that overflows still asks for a keyframe.
    func testWIN33_AConfigOverflowRequestsAKeyframe() {
        var queue = WindowHostWriteQueue(maxVideoBytes: 30)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 2)), .enqueued)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))
        XCTAssertTrue(queue.videoFrames.contains(configFrame(stream: 1)))
    }

    /// [WIN-33] A fresh IDR that fits once the stream's queued deltas are gone
    /// is written, not dropped: compaction exists to make room for it.
    func testWIN33_AFreshKeyframeThatFitsAfterCompactionIsQueued() {
        let configBytes = configFrame(stream: 1).payload.count
        let keyframeBytes = videoFrame(stream: 1, key: true, bytes: 60).payload.count
        let deltaBytes = videoFrame(stream: 1, bytes: 60).payload.count
        var queue = WindowHostWriteQueue(maxVideoBytes: configBytes + keyframeBytes + deltaBytes)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, bytes: 60)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, bytes: 60)), .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))

        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)), .enqueued)
        XCTAssertFalse(queue.isAwaitingKeyframe(1))
        XCTAssertEqual(
            queue.videoFrames,
            [
                configFrame(stream: 1),
                videoFrame(stream: 1, key: true, bytes: 60),
            ])
        XCTAssertEqual(queue.queuedVideoBytes, configBytes + keyframeBytes)
        // The chain is whole again: the next delta is written.
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, bytes: 1)), .enqueued)
    }

    /// [WIN-33] A keyframe that cannot fit even alone keeps the wait instead of
    /// overflowing memory for it.
    func testWIN33_AKeyframeThatStillCannotFitAsksAgain() {
        let configBytes = configFrame(stream: 1).payload.count
        let keyframeBytes = videoFrame(stream: 1, key: true, bytes: 60).payload.count
        var queue = WindowHostWriteQueue(maxVideoBytes: configBytes + keyframeBytes - 1)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)), .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))
        XCTAssertEqual(queue.videoFrames, [configFrame(stream: 1)])
        XCTAssertEqual(queue.queuedVideoBytes, configBytes)
        XCTAssertEqual(
            queue.enqueue(videoFrame(stream: 1, key: true, bytes: 60)),
            .requestKeyframe(stream: 1))
        XCTAssertTrue(queue.isAwaitingKeyframe(1))
    }

    /// [WIN-33] A stream that ends leaves no frame, byte or keyframe wait: its
    /// config, deltas and incomplete markers go, other streams stay.
    func testWIN33_RemoveStreamDropsOnlyThatStream() {
        var queue = WindowHostWriteQueue()
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true)), .enqueued)
        XCTAssertEqual(queue.enqueue(.videoChunkIncomplete(stream: 1)), .enqueued)
        XCTAssertEqual(queue.enqueue(control("ping")), .enqueued)
        XCTAssertEqual(queue.enqueue(configFrame(stream: 2)), .enqueued)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 2, key: true)), .enqueued)
        let streamTwoBytes =
            configFrame(stream: 2).payload.count + videoFrame(stream: 2, key: true).payload.count
        XCTAssertTrue(queue.isAwaitingKeyframe(1))

        queue.removeStream(1)
        XCTAssertEqual(
            queue.videoFrames, [configFrame(stream: 2), videoFrame(stream: 2, key: true)])
        XCTAssertEqual(queue.queuedVideoBytes, streamTwoBytes)
        XCTAssertFalse(queue.isAwaitingKeyframe(1))
        XCTAssertEqual(queue.controlFrames, [control("ping")])

        // An unknown stream changes nothing.
        queue.removeStream(9)
        XCTAssertEqual(
            queue.videoFrames, [configFrame(stream: 2), videoFrame(stream: 2, key: true)])
        XCTAssertEqual(queue.queuedVideoBytes, streamTwoBytes)
    }

    /// [WIN-33] Video byte accounting follows enqueue and dequeue.
    func testWIN33_QueuedVideoBytesTrackTheLane() {
        var queue = WindowHostWriteQueue()
        XCTAssertEqual(queue.enqueue(configFrame(stream: 1)), .enqueued)
        XCTAssertEqual(queue.queuedVideoBytes, configFrame(stream: 1).payload.count)
        XCTAssertEqual(queue.enqueue(videoFrame(stream: 1, key: true)), .enqueued)
        XCTAssertEqual(
            queue.queuedVideoBytes,
            configFrame(stream: 1).payload.count + videoFrame(stream: 1, key: true).payload.count)

        XCTAssertEqual(queue.dequeue(), configFrame(stream: 1))
        XCTAssertEqual(queue.queuedVideoBytes, videoFrame(stream: 1, key: true).payload.count)
        XCTAssertEqual(queue.dequeue(), videoFrame(stream: 1, key: true))
        XCTAssertEqual(queue.queuedVideoBytes, 0)
        XCTAssertEqual(queue.queuedCount, 0)
    }

    /// [WIN-33] A fatal control overflow leaves the lane untouched.
    func testWIN33_AFatalOverflowEnqueuesNothing() {
        var queue = WindowHostWriteQueue(maxControlFrames: 1)
        XCTAssertEqual(queue.enqueue(control("ping")), .enqueued)
        XCTAssertEqual(queue.enqueue(control("pong")), .fatalOverflow)
        XCTAssertEqual(queue.queuedCount, 1)
    }
}
