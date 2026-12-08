// WindowHostWire v1: the framing, every kind and input subkind, the decoder's
// split/coalesced/oversized cases, the socket path guard and the closed control
// tokens [WIN-33].

import XCTest
@testable import ContiguaCore

final class WindowHostProtocolTests: XCTestCase {
    private let picture = PictureRect(x: 1, y: 2, w: 3, h: 4)
    private let config = VideoConfig(width: 1792, height: 1200, parameterSets: [0x67, 0x42])
    private let video = VideoFrameData(ptsUs: 123_456_789, flags: 0x01, annexB: [0, 0, 1, 0x65, 9])

    // MARK: Layout

    /// [WIN-33] The header is a u32 payload length, then the kind byte.
    func testWIN33_ControlFrameLayoutIsExact() throws {
        let json = Data(#"{"t":"ping"}"#.utf8)
        let bytes = try WindowHostFrameCodec.encode(.control(json))
        XCTAssertEqual(Array(bytes[0..<4]), [0, 0, 0, 12])
        XCTAssertEqual(bytes[4], WindowHostFrameKind.control.rawValue)
        XCTAssertEqual(Array(bytes[5...]), [UInt8](json))
    }

    /// [WIN-33] A VIDEO_CONFIG payload is stream, the picture rect, then the
    /// phone wire's config bytes.
    func testWIN33_VideoConfigFrameLayoutIsExact() throws {
        let frame = WindowHostFrame.videoConfig(stream: 7, picture: picture, config: config)
        let bytes = try WindowHostFrameCodec.encode(frame)
        XCTAssertEqual(
            bytes,
            [
                0, 0, 0, 27, 2,
                0, 0, 0, 7,
                0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4,
                1, 7, 0, 4, 176, 0x67, 0x42,
            ])
    }

    /// [WIN-33] A VIDEO_DATA payload is stream, seq, receivedAtUs, then the
    /// phone wire's frame bytes.
    func testWIN33_VideoDataFrameLayoutIsExact() throws {
        let frame = WindowHostFrame.videoData(
            stream: 3, seq: 0x0102_0304_0506_0708,
            receivedAtUs: 0x1122_3344_5566_7788, frame: video)
        let bytes = try WindowHostFrameCodec.encode(frame)
        XCTAssertEqual(Array(bytes[0..<5]), [0, 0, 0, 34, 3])
        XCTAssertEqual(Array(bytes[5..<9]), [0, 0, 0, 3])
        XCTAssertEqual(Array(bytes[9..<17]), [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(Array(bytes[17..<25]), [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
        XCTAssertEqual(Array(bytes[25...]), video.payload)
    }

    /// [WIN-33] VIDEO_CHUNK_INCOMPLETE carries only its stream.
    func testWIN33_VideoChunkIncompleteLayoutIsExact() throws {
        let bytes = try WindowHostFrameCodec.encode(.videoChunkIncomplete(stream: 9))
        XCTAssertEqual(bytes, [0, 0, 0, 4, 4, 0, 0, 0, 9])
    }

    /// [WIN-33] Every input subkind has its documented byte and payload.
    func testWIN33_EveryInputSubkindRoundTrips() throws {
        let events: [WindowHostInputEvent] = [
            .touch(TouchEvent(action: .move, pointerId: 2, nx: 0.25, ny: 0.75)),
            .key(KeyEvent(action: 0, keycode: 66, metaState: 0x3000)),
            .scroll(ScrollEvent(nx: 0.5, ny: 0.5, hscroll: -1.5, vscroll: 2)),
            .hover(HoverEvent(action: .enter, nx: 0.25, ny: 0.5)),
            .nav(0xA5),
            .text("héllo"),
        ]
        for event in events {
            let frame = WindowHostFrame.inputEvent(stream: 4, event: event)
            let bytes = try WindowHostFrameCodec.encode(frame)
            XCTAssertEqual(bytes[4], WindowHostFrameKind.inputEvent.rawValue, "\(event)")
            XCTAssertEqual(Array(bytes[5..<9]), [0, 0, 0, 4], "\(event)")
            XCTAssertEqual(bytes[9], event.subkind.rawValue, "\(event)")
            XCTAssertEqual(Array(bytes[10...]), event.payload, "\(event)")

            var decoder = WindowHostFrameDecoder()
            XCTAssertEqual(try decoder.append(bytes), [frame], "\(event)")
        }
    }

    // MARK: Splits and coalescing

    /// [WIN-33] Every kind survives one-byte reads.
    func testWIN33_OneByteChunksReassembleEveryFrameKind() throws {
        let frames = sampleFrames()
        let bytes = try encoded(frames)
        let decoded = try decode(bytes, chunks: [1])
        XCTAssertEqual(decoded, frames)
    }

    /// [WIN-33] A single read holding many frames yields them all in order.
    func testWIN33_CoalescedFramesDecodeInOrder() throws {
        let frames = sampleFrames()
        let bytes = try encoded(frames)
        var decoder = WindowHostFrameDecoder()
        XCTAssertEqual(try decoder.append(bytes), frames)
        XCTAssertEqual(decoder.pending, 0)
    }

    /// [WIN-33] Random read sizes neither lose nor reorder a frame.
    func testWIN33_RandomChunkSplitsReassemble() throws {
        let frames = sampleFrames()
        let bytes = try encoded(frames)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var chunks: [Int] = []
        for _ in 0..<bytes.count {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            chunks.append(Int(seed % 11) + 1)
        }
        XCTAssertEqual(try decode(bytes, chunks: chunks), frames)
    }

    /// [WIN-33] A frame payload larger than 16 MiB cannot be written.
    func testWIN33_AFrameOverTheCapThrows() {
        let huge = WindowHostFrame.control(Data(count: WindowHostProtocol.maxPayloadBytes + 1))
        XCTAssertThrowsError(try WindowHostFrameCodec.encode(huge)) { error in
            XCTAssertEqual(error as? WindowHostWireError, .frameTooLarge)
        }
    }

    /// [WIN-33] A declared length over the cap is refused from its four header
    /// bytes, without waiting for or allocating the payload.
    func testWIN33_AnOversizedHeaderIsRejectedBeforeThePayload() {
        var decoder = WindowHostFrameDecoder()
        XCTAssertThrowsError(try decoder.append([0x01, 0x00, 0x00, 0x01])) { error in
            XCTAssertEqual(error as? WindowHostWireError, .frameTooLarge)
        }
        XCTAssertEqual(decoder.pending, 4)
    }

    /// [WIN-33] The cap itself is legal and waits for its payload.
    func testWIN33_ALengthAtTheCapIsAccepted() throws {
        var decoder = WindowHostFrameDecoder()
        let declared = UInt32(WindowHostProtocol.maxPayloadBytes)
        var header: [UInt8] = []
        header.appendBE(declared)
        XCTAssertEqual(try decoder.append(header), [])
        XCTAssertEqual(decoder.pending, 4)
    }

    /// [WIN-33] An unknown kind closes the connection.
    func testWIN33_AnUnknownKindIsRejected() {
        var decoder = WindowHostFrameDecoder()
        XCTAssertThrowsError(try decoder.append([0, 0, 0, 0, 0x7F])) { error in
            XCTAssertEqual(error as? WindowHostWireError, .unknownKind(0x7F))
        }
    }

    /// [WIN-33] Short or invalid payloads are refused, not guessed.
    func testWIN33_MalformedPayloadsAreRejected() {
        let cases: [(UInt8, [UInt8], WindowHostWireError)] = [
            (WindowHostFrameKind.videoConfig.rawValue, [], .malformedPayload),
            (WindowHostFrameKind.videoConfig.rawValue, [0, 0, 0, 1], .malformedPayload),
            (WindowHostFrameKind.videoData.rawValue, [0, 0, 0, 1], .malformedPayload),
            (WindowHostFrameKind.videoChunkIncomplete.rawValue, [0, 0, 0], .malformedPayload),
            (WindowHostFrameKind.videoChunkIncomplete.rawValue, [0, 0, 0, 1, 0], .malformedPayload),
            (WindowHostFrameKind.inputEvent.rawValue, [0, 0, 0, 1], .malformedPayload),
            (WindowHostFrameKind.inputEvent.rawValue, [0, 0, 0, 1, 99], .unknownInputSubkind(99)),
            (WindowHostFrameKind.inputEvent.rawValue, [0, 0, 0, 1, 5, 1, 2], .malformedPayload),
            (WindowHostFrameKind.inputEvent.rawValue, [0, 0, 0, 1, 6, 0xFF], .malformedPayload),
            (
                WindowHostFrameKind.inputEvent.rawValue,
                [0, 0, 0, 1, 1, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0], .malformedPayload
            ),
        ]
        for (kind, payload, expected) in cases {
            var decoder = WindowHostFrameDecoder()
            XCTAssertThrowsError(
                try decoder.append(rawFrame(kind: kind, payload: payload)),
                "\(kind) \(payload)"
            ) { error in
                XCTAssertEqual(error as? WindowHostWireError, expected)
            }
        }
    }

    /// [WIN-33] A decoder that threw does not hand out a frame from the tail.
    func testWIN33_AFailedFrameConsumesItsBytes() {
        var decoder = WindowHostFrameDecoder()
        let good = rawFrame(
            kind: WindowHostFrameKind.control.rawValue,
            payload: Array(#"{"t":"ping"}"#.utf8))
        let bad = rawFrame(kind: WindowHostFrameKind.videoData.rawValue, payload: [])
        XCTAssertThrowsError(try decoder.append(good + bad))
        XCTAssertEqual(decoder.pending, 0)
    }

    // MARK: Socket path

    func testSocketPathUsesTheProfileSupportFolder() {
        XCTAssertEqual(
            WindowHostSocketPath.path(profileSupportDir: "/tmp/profile"),
            "/tmp/profile/windowhost.sock")
        XCTAssertEqual(WindowHostProtocol.socketFileName, "windowhost.sock")
        XCTAssertEqual(WindowHostProtocol.sunPathMaxBytes, 104)
        XCTAssertEqual(WindowHostProtocol.directoryPermissions, 0o700)
        XCTAssertEqual(WindowHostProtocol.socketPermissions, 0o600)
    }

    /// The `sun_path` guard counts UTF-8 bytes and leaves room for the NUL.
    func testSocketPathGuardCountsUTF8Bytes() {
        XCTAssertTrue(WindowHostSocketPath.fits("/" + String(repeating: "a", count: 102)))
        XCTAssertFalse(WindowHostSocketPath.fits("/" + String(repeating: "a", count: 103)))
        XCTAssertTrue(WindowHostSocketPath.fits("/" + String(repeating: "é", count: 51)))
        XCTAssertFalse(WindowHostSocketPath.fits("/" + String(repeating: "é", count: 52)))
        XCTAssertFalse(WindowHostSocketPath.fits(""))
    }

    // MARK: Control messages

    func testWIN33_TheControlTokensAreTheClosedV1List() {
        let expected = [
            "hello", "window.openedAck", "window.closed", "window.focused", "window.resigned",
            "window.occluded", "window.resize", "window.keyframe", "window.pause", "window.resume",
            "window.openAdditional", "window.continueOnPhone", "window.pageFront",
            "window.pasteIntent", "window.dropFiles", "window.dropDrag", "window.frameDiscarded",
            "window.chromeState", "menu.pick", "app.reopen", "app.quit", "pong",
            "welcome", "reject", "window.attach", "window.detach", "window.raise", "window.close",
            "window.retitle", "window.still", "window.resizeAck", "window.pageFrontReply",
            "window.continueOnPhoneRefused", "window.agentHold", "window.dropPill",
            "window.dropFailure", "window.clipImageDone", "window.setContentSize",
            "session.state", "settings.sync", "menu.state", "icon.update", "debug.verb", "ping",
            "host.shutdown",
        ]
        XCTAssertEqual(WindowHostControlType.allCases.map(\.rawValue), expected)
        XCTAssertEqual(Set(expected).count, expected.count)
    }

    func testWIN33_TheFrameKindsAndInputSubkindsAreTheV1Values() {
        XCTAssertEqual(WindowHostFrameKind.control.rawValue, 0x01)
        XCTAssertEqual(WindowHostFrameKind.videoConfig.rawValue, 0x02)
        XCTAssertEqual(WindowHostFrameKind.videoData.rawValue, 0x03)
        XCTAssertEqual(WindowHostFrameKind.videoChunkIncomplete.rawValue, 0x04)
        XCTAssertEqual(WindowHostFrameKind.inputEvent.rawValue, 0x05)
        XCTAssertEqual(WindowHostInputSubkind.touch.rawValue, 1)
        XCTAssertEqual(WindowHostInputSubkind.key.rawValue, 2)
        XCTAssertEqual(WindowHostInputSubkind.scroll.rawValue, 3)
        XCTAssertEqual(WindowHostInputSubkind.hover.rawValue, 4)
        XCTAssertEqual(WindowHostInputSubkind.nav.rawValue, 5)
        XCTAssertEqual(WindowHostInputSubkind.text.rawValue, 6)
        XCTAssertEqual(WindowHostProtocol.version, 1)
        XCTAssertEqual(WindowHostProtocol.maxPayloadBytes, 16 * 1024 * 1024)
    }

    /// [WIN-33] Every handshake message carries its own `"t"` on the wire.
    func testWIN33_EveryHandshakeMessageCarriesItsControlType() throws {
        let hello = WindowHostHello(
            deviceId: "phone-1", pkg: "com.android.chrome", pid: 42,
            token: String(repeating: "a", count: 32),
            automatic: true, agent: false)
        XCTAssertEqual(WindowHostHello.controlType, .hello)
        XCTAssertEqual(try controlType(of: hello), "hello")

        let welcome = WindowHostWelcome(
            hostPid: 7, phoneName: "Phone", online: true,
            linkPhase: "ready", maxWindows: 4)
        XCTAssertEqual(WindowHostWelcome.controlType, .welcome)
        XCTAssertEqual(try controlType(of: welcome), "welcome")

        for reason in WindowHostRejectReason.allCases {
            let reject = WindowHostReject(reason: reason)
            XCTAssertEqual(WindowHostReject.controlType, .reject, "\(reason)")
            XCTAssertEqual(try controlType(of: reject), "reject", "\(reason)")
        }
    }

    /// [WIN-33] A handshake payload with another message's `"t"`, or none, is
    /// not this message: it fails as corrupted rather than decoding by shape.
    func testWIN33_AHandshakeMessageWithAWrongOrMissingControlTypeIsRejected() throws {
        let goodHello = Data(
            #"""
            {"t":"hello","v":1,"deviceId":"phone-1","pkg":"com.android.chrome","pid":42,
             "token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","automatic":false,"agent":true}
            """#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(WindowHostHello.self, from: goodHello).pid, 42)

        let wrongHello = Data(
            #"""
            {"t":"welcome","v":1,"deviceId":"phone-1","pkg":"com.android.chrome","pid":42,
             "token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","automatic":false,"agent":true}
            """#.utf8)
        try assertCorrupted(WindowHostHello.self, from: wrongHello)

        let noTagHello = Data(
            #"""
            {"v":1,"deviceId":"phone-1","pkg":"com.android.chrome","pid":42,
             "token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","automatic":false,"agent":true}
            """#.utf8)
        try assertCorrupted(WindowHostHello.self, from: noTagHello)

        let goodWelcome = Data(
            #"""
            {"t":"welcome","v":1,"hostPid":7,"phoneName":"Phone","online":true,
             "linkPhase":"ready","maxWindows":4}
            """#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(WindowHostWelcome.self, from: goodWelcome).maxWindows, 4)
        try assertCorrupted(
            WindowHostWelcome.self, from: replacing(goodWelcome, "welcome", with: "hello"))
        try assertCorrupted(
            WindowHostWelcome.self, from: replacing(goodWelcome, "\"t\":\"welcome\",", with: ""))

        let goodReject = Data(#"{"t":"reject","reason":"bad_token"}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(WindowHostReject.self, from: goodReject).reason, .badToken)
        try assertCorrupted(
            WindowHostReject.self, from: replacing(goodReject, "reject", with: "welcome"))
        try assertCorrupted(
            WindowHostReject.self, from: replacing(goodReject, "\"t\":\"reject\",", with: ""))
    }

    func testWIN33_TheHandshakePayloadsAreCodable() throws {
        let hello = WindowHostHello(
            deviceId: "phone-1", pkg: "com.android.chrome", pid: 42,
            token: String(repeating: "a", count: 32),
            automatic: true, agent: false)
        let helloData = try JSONEncoder().encode(hello)
        let helloObject = try XCTUnwrap(JSONSerialization.jsonObject(with: helloData) as? [String: Any])
        XCTAssertEqual(helloObject["t"] as? String, "hello")
        XCTAssertEqual(helloObject["v"] as? Int, 1)
        XCTAssertEqual(helloObject["deviceId"] as? String, "phone-1")
        XCTAssertEqual(helloObject["pkg"] as? String, "com.android.chrome")
        XCTAssertEqual(helloObject["pid"] as? Int, 42)
        XCTAssertEqual(helloObject["automatic"] as? Bool, true)
        XCTAssertEqual(helloObject["agent"] as? Bool, false)

        let decodedHello = try JSONDecoder().decode(WindowHostHello.self, from: helloData)
        XCTAssertEqual(decodedHello, hello)

        let wireHello = Data(
            #"""
            {"t":"hello","v":1,"deviceId":"phone-1","pkg":"com.android.chrome","pid":42,
             "token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","automatic":false,"agent":true}
            """#.utf8)
        let fromWire = try JSONDecoder().decode(WindowHostHello.self, from: wireHello)
        XCTAssertEqual(fromWire.deviceId, "phone-1")
        XCTAssertEqual(fromWire.agent, true)

        let welcome = WindowHostWelcome(
            hostPid: 7, phoneName: "Phone", online: true,
            linkPhase: "ready", maxWindows: 4)
        let welcomeObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(welcome)) as? [String: Any])
        XCTAssertEqual(welcomeObject["t"] as? String, "welcome")
        XCTAssertEqual(welcomeObject["v"] as? Int, 1)
        XCTAssertEqual(welcomeObject["hostPid"] as? Int, 7)
        XCTAssertEqual(welcomeObject["linkPhase"] as? String, "ready")
        XCTAssertNil(welcomeObject["displayId"])
        XCTAssertEqual(
            try JSONDecoder().decode(
                WindowHostWelcome.self,
                from: JSONEncoder().encode(welcome)), welcome)

        let displayed = WindowHostWelcome(
            hostPid: 7, phoneName: "Phone", online: true,
            linkPhase: "ready", maxWindows: 4, displayId: 2)
        XCTAssertEqual(
            try JSONDecoder().decode(
                WindowHostWelcome.self,
                from: JSONEncoder().encode(displayed)), displayed)
    }

    func testWIN33_EveryRejectReasonRoundTrips() throws {
        XCTAssertEqual(WindowHostRejectReason.badVersion.rawValue, "bad_version")
        XCTAssertEqual(WindowHostRejectReason.badToken.rawValue, "bad_token")
        XCTAssertEqual(WindowHostRejectReason.unknownBundle.rawValue, "unknown_bundle")
        XCTAssertEqual(WindowHostRejectReason.shuttingDown.rawValue, "shutting_down")
        for reason in WindowHostRejectReason.allCases {
            let reject = WindowHostReject(reason: reason)
            let data = try JSONEncoder().encode(reject)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["t"] as? String, "reject", "\(reason)")
            XCTAssertEqual(object["reason"] as? String, reason.rawValue, "\(reason)")
            XCTAssertEqual(try JSONDecoder().decode(WindowHostReject.self, from: data), reject)
        }
    }

    // MARK: Helpers

    private func controlType<T: Encodable>(of message: T) throws -> String? {
        let data = try JSONEncoder().encode(message)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return object["t"] as? String
    }

    private func assertCorrupted<T: Decodable>(
        _ type: T.Type, from data: Data, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        do {
            _ = try JSONDecoder().decode(type, from: data)
            XCTFail("expected dataCorrupted for \(type)", file: file, line: line)
        } catch let error as DecodingError {
            guard case .dataCorrupted = error else {
                XCTFail("expected dataCorrupted for \(type), got \(error)", file: file, line: line)
                return
            }
        } catch {
            XCTFail("expected dataCorrupted for \(type), got \(error)", file: file, line: line)
        }
    }

    private func replacing(_ data: Data, _ target: String, with replacement: String) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        return Data(text.replacingOccurrences(of: target, with: replacement).utf8)
    }

    private func sampleFrames() -> [WindowHostFrame] {
        [
            .control(Data(#"{"t":"window.resume","stream":3}"#.utf8)),
            .videoConfig(stream: 7, picture: PictureRect(x: -1, y: 2, w: 3, h: 4), config: config),
            .videoData(stream: 3, seq: UInt64.max, receivedAtUs: 0, frame: video),
            .videoChunkIncomplete(stream: 9),
            .inputEvent(stream: 1, event: .touch(TouchEvent(action: .down, nx: 0, ny: 1))),
            .inputEvent(stream: 1, event: .key(KeyEvent(action: 1, keycode: 4))),
            .inputEvent(
                stream: 2,
                event: .scroll(
                    ScrollEvent(
                        nx: 0.1, ny: 0.2, hscroll: 0.3,
                        vscroll: 0.4))),
            .inputEvent(stream: 2, event: .hover(HoverEvent(action: .exit, nx: 1, ny: 0))),
            .inputEvent(stream: 2, event: .nav(3)),
            .inputEvent(stream: 2, event: .text("copy")),
        ]
    }

    private func encoded(_ frames: [WindowHostFrame]) throws -> [UInt8] {
        var bytes: [UInt8] = []
        for frame in frames { bytes += try WindowHostFrameCodec.encode(frame) }
        return bytes
    }

    private func decode(_ bytes: [UInt8], chunks: [Int]) throws -> [WindowHostFrame] {
        var decoder = WindowHostFrameDecoder()
        var frames: [WindowHostFrame] = []
        var index = 0
        var chunk = 0
        while index < bytes.count {
            let size = min(chunks[chunk % chunks.count], bytes.count - index)
            frames += try decoder.append(Array(bytes[index..<(index + size)]))
            index += size
            chunk += 1
        }
        XCTAssertEqual(decoder.pending, 0)
        return frames
    }

    private func rawFrame(kind: UInt8, payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.appendBE(UInt32(payload.count))
        out.append(kind)
        out.append(contentsOf: payload)
        return out
    }
}
