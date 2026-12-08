// The Mac against the shared wire contract (issue #310): protocol/schema.json
// is docs/PROTOCOL.md as data, protocol/vectors/ the golden frames and
// messages. The phone (ProtocolVectorsTest.kt) and the fake phone
// (test_protocol_vectors.py) check the same files, so a byte, a `t` or a code
// the three disagree on fails here.

import Foundation
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class ProtocolVectorsTests: XCTestCase {
    // MARK: - Loading

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func load(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repoRoot.appendingPathComponent("protocol/\(path)"))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any], path)
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// A Mac source by file name: the app's folder (Sources/Contigua), else
    /// the pure core's (Sources/ContiguaCore). A name in neither throws.
    private func macSource(_ name: String) throws -> String {
        let app = "macos/Sources/Contigua/\(name)"
        let exists = FileManager.default.fileExists(atPath: Self.repoRoot.appendingPathComponent(app).path)
        return try source(exists ? app : "macos/Sources/ContiguaCore/\(name)")
    }

    private func objects(_ value: Any?) throws -> [[String: Any]] {
        try XCTUnwrap(value as? [[String: Any]])
    }

    private func strings(_ value: Any?) throws -> Set<String> {
        Set(try XCTUnwrap(value as? [String]))
    }

    private func int(_ value: Any?) throws -> Int { try XCTUnwrap(value as? NSNumber).intValue }
    private func u64(_ value: Any?) throws -> UInt64 { try XCTUnwrap(value as? NSNumber).uint64Value }
    private func float(_ value: Any?) throws -> Float { try XCTUnwrap(value as? NSNumber).floatValue }
    private func string(_ value: Any?) throws -> String { try XCTUnwrap(value as? String) }

    private func bytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            out.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return out
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func typeIds(_ schema: [String: Any]) throws -> [String: UInt8] {
        var out: [String: UInt8] = [:]
        for entry in try objects(schema["frameTypes"]) {
            out[try string(entry["name"])] = UInt8(try int(entry["id"]))
        }
        return out
    }

    private func errorCodes(_ schema: [String: Any]) throws -> [String: Set<String>] {
        let raw = try XCTUnwrap(schema["errorCodes"] as? [String: Any])
        return try raw.mapValues { try strings($0) }
    }

    /// Every frame in [wire], fed to the decoder three bytes at a time as a
    /// slow socket would.
    private func decodeAll(_ wire: [UInt8]) throws -> [Frame] {
        var decoder = FrameDecoder()
        var out: [Frame] = []
        var start = 0
        while start < wire.count {
            let end = min(start + 3, wire.count)
            out += try decoder.append(Array(wire[start..<end]))
            start = end
        }
        XCTAssertEqual(decoder.pending, 0)
        return out
    }

    private func decodeOne(_ wire: [UInt8]) throws -> Frame {
        let frames = try decodeAll(wire)
        XCTAssertEqual(frames.count, 1)
        return try XCTUnwrap(frames.first)
    }

    // MARK: - The schema's constants

    func testFrameTypesMatchTheSchema() throws {
        let schema = try load("schema.json")
        let ours: [String: UInt8] = [
            "JSON": MessageType.json.rawValue, "VIDEO_CONFIG": MessageType.videoConfig.rawValue,
            "VIDEO_FRAME": MessageType.videoFrame.rawValue, "AUDIO_CONFIG": MessageType.audioConfig.rawValue,
            "AUDIO_FRAME": MessageType.audioFrame.rawValue, "VIDEO_CHUNK": MessageType.videoChunk.rawValue,
            "TOUCH": MessageType.touch.rawValue, "SCROLL": MessageType.scroll.rawValue,
            "KEY": MessageType.key.rawValue, "HOVER": MessageType.hover.rawValue,
            "MOUSE": MessageType.mouse.rawValue,
            "APK_DATA": MessageType.apkData.rawValue, "SHARE_DATA": MessageType.shareData.rawValue,
            "DROP_DATA": MessageType.dropData.rawValue, "CLIP_DATA": MessageType.clipData.rawValue,
            "FS_DATA": MessageType.fsData.rawValue,
            "RELIABLE": PathCodec.reliableType, "ACK": PathCodec.ackType,
        ]
        XCTAssertEqual(try typeIds(schema), ours)
        for entry in try objects(schema["frameTypes"]) {
            let id = UInt8(try int(entry["id"]))
            let name = try string(entry["name"])
            XCTAssertEqual(PathCodec.isReliable(id), entry["reliable"] as? Bool, name)
            XCTAssertEqual(PathCodec.isBulk(id), entry["bulk"] as? Bool, name)
            XCTAssertEqual(String(format: "0x%02x", id), entry["hex"] as? String, name)
        }
    }

    func testLimitsAndValuesMatchTheSchema() throws {
        let schema = try load("schema.json")
        let limits = try XCTUnwrap(schema["limits"] as? [String: Any])
        XCTAssertEqual(Int(maxFrameSize), try int(limits["maxFrameBytes"]))
        XCTAssertEqual(Frame(type: .json, stream: 0, payload: []).encoded.count, try int(limits["headerBytes"]) + 4)
        XCTAssertEqual(PathCodec.wrapperBytes,
                       try int(limits["headerBytes"]) + int(limits["reliableWrapperBytes"]))
        XCTAssertEqual(PathCodec.maxInnerPayload, try int(limits["maxInnerPayloadBytes"]))
        XCTAssertEqual(VideoChunkData.maxBytes, try int(limits["videoChunkMaxBytes"]))
        XCTAssertEqual(VideoChunkData.maxChunks, try int(limits["videoChunkMaxChunks"]))
        XCTAssertEqual(ReplayBuffer.capacity, try int(limits["replayCapacityBytes"]))
        XCTAssertEqual(ReplayBuffer.bulkCapacity, try int(limits["replayBulkCapacityBytes"]))
        XCTAssertEqual(ReorderWindow.maxFrames, try int(limits["reorderMaxFrames"]))
        XCTAssertEqual(ReorderWindow.maxBytes, try int(limits["reorderMaxBytes"]))
        XCTAssertEqual(PathTimers.maxPaths, try int(limits["maxPaths"]))
        XCTAssertEqual(PathLayer.maxPaths, try int(limits["maxPaths"]))
        XCTAssertEqual(PathVersion.current, try int(schema["version"]))

        let codecs = try XCTUnwrap(schema["codecs"] as? [String: [String: Int]])
        XCTAssertEqual(codecs["video"], ["avc": Int(VideoConfig.codecH264), "hevc": Int(VideoConfig.codecHEVC)])
        XCTAssertEqual(codecs["audio"], ["opus": Int(AudioConfig.codecOpus), "aac": Int(AudioConfig.codecAAC)])
        let actions = try XCTUnwrap(schema["inputActions"] as? [String: [String: Int]])
        XCTAssertEqual(actions["touch"], ["down": Int(TouchAction.down.rawValue), "up": Int(TouchAction.up.rawValue),
                                          "move": Int(TouchAction.move.rawValue),
                                          "cancel": Int(TouchAction.cancel.rawValue)])
        XCTAssertEqual(actions["hover"], ["enter": Int(HoverAction.enter.rawValue),
                                          "move": Int(HoverAction.move.rawValue),
                                          "exit": Int(HoverAction.exit.rawValue)])
        XCTAssertEqual(actions["mouse"], ["down": Int(TouchAction.down.rawValue), "up": Int(TouchAction.up.rawValue),
                                          "move": Int(TouchAction.move.rawValue),
                                          "cancel": Int(TouchAction.cancel.rawValue)])
    }

    // MARK: - Golden frames

    func testFramesRoundTripByteForByte() throws {
        let schema = try load("schema.json")
        let frames = try load("vectors/frames.json")
        let ids = try typeIds(schema)
        for vector in try objects(frames["frames"]) {
            let name = try string(vector["name"])
            let wire = bytes(try string(vector["wire"]))
            let stream = UInt32(try int(vector["stream"]))
            let fields = try XCTUnwrap(vector["fields"] as? [String: Any])
            let frame = try decodeOne(wire)
            XCTAssertEqual(frame.type, ids[try string(vector["type"])], name)
            XCTAssertEqual(frame.stream, stream, name)
            XCTAssertEqual(hex(frame.payload), try string(vector["payload"]), name)
            let payload: [UInt8]
            switch try string(vector["type"]) {
            case "JSON":
                let text = try string(fields["text"])
                let message = try XCTUnwrap(JSONFrame.decode(payload: frame.payload), name)
                let expected = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                XCTAssertEqual(message.raw as NSDictionary, expected as NSDictionary, name)
                XCTAssertEqual(UInt32(message.int("stream") ?? 0), frame.stream, name)
                payload = Array(text.utf8)
            case "VIDEO_CONFIG":
                let config = try VideoConfig(payload: frame.payload)
                let expected = VideoConfig(codec: UInt8(try int(fields["codec"])), width: UInt16(try int(fields["width"])),
                                           height: UInt16(try int(fields["height"])),
                                           parameterSets: bytes(try string(fields["parameterSets"])))
                XCTAssertEqual(config, expected, name)
                payload = expected.payload
            case "VIDEO_FRAME":
                let expected = VideoFrameData(ptsUs: try u64(fields["ptsUs"]), flags: UInt8(try int(fields["flags"])),
                                              annexB: bytes(try string(fields["accessUnit"])))
                XCTAssertEqual(try VideoFrameData(payload: frame.payload), expected, name)
                payload = expected.payload
            case "VIDEO_CHUNK":
                let expected = VideoChunkData(ptsUs: try u64(fields["ptsUs"]), flags: UInt8(try int(fields["flags"])),
                                              index: UInt16(try int(fields["index"])),
                                              count: UInt16(try int(fields["count"])),
                                              data: bytes(try string(fields["data"])))
                XCTAssertEqual(try VideoChunkData(payload: frame.payload), expected, name)
                // The Mac only reads chunks; the phone's chunker is K1's.
                payload = frame.payload
            case "AUDIO_CONFIG":
                let expected = AudioConfig(codec: UInt8(try int(fields["codec"])),
                                           sampleRate: UInt32(try int(fields["sampleRate"])),
                                           channels: UInt8(try int(fields["channels"])),
                                           frameMs: UInt16(try int(fields["frameMs"])),
                                           setup: bytes(try string(fields["setup"])))
                XCTAssertEqual(try AudioConfig(payload: frame.payload), expected, name)
                payload = expected.payload
            case "AUDIO_FRAME":
                let expected = AudioFrameData(ptsUs: try u64(fields["ptsUs"]), packet: bytes(try string(fields["packet"])))
                XCTAssertEqual(try AudioFrameData(payload: frame.payload), expected, name)
                payload = expected.payload
            case "TOUCH":
                let action = try XCTUnwrap(TouchAction(rawValue: UInt8(try int(fields["action"]))), name)
                let expected = TouchEvent(action: action, pointerId: UInt8(try int(fields["pointerId"])),
                                          nx: try float(fields["nx"]), ny: try float(fields["ny"]))
                XCTAssertEqual(try TouchEvent(payload: frame.payload), expected, name)
                payload = expected.payload
            case "SCROLL":
                let expected = ScrollEvent(nx: try float(fields["nx"]), ny: try float(fields["ny"]),
                                           hscroll: try float(fields["hscroll"]), vscroll: try float(fields["vscroll"]))
                XCTAssertEqual(try ScrollEvent(payload: frame.payload), expected, name)
                payload = expected.payload
            case "KEY":
                let expected = KeyEvent(action: UInt8(try int(fields["action"])), keycode: UInt32(try int(fields["keycode"])),
                                        metaState: UInt32(try int(fields["metaState"])))
                XCTAssertEqual(try KeyEvent(payload: frame.payload), expected, name)
                payload = expected.payload
            case "HOVER":
                let action = try XCTUnwrap(HoverAction(rawValue: UInt8(try int(fields["action"]))), name)
                let expected = HoverEvent(action: action, nx: try float(fields["nx"]), ny: try float(fields["ny"]))
                XCTAssertEqual(try HoverEvent(payload: frame.payload), expected, name)
                payload = expected.payload
            case "MOUSE":
                let action = try XCTUnwrap(TouchAction(rawValue: UInt8(try int(fields["action"]))), name)
                let expected = MouseEvent(action: action, nx: try float(fields["nx"]), ny: try float(fields["ny"]))
                XCTAssertEqual(try MouseEvent(payload: frame.payload), expected, name)
                payload = expected.payload
            default:
                XCTAssertTrue(PathCodec.isBulk(frame.type), name)
                payload = bytes(try string(fields["data"]))
            }
            XCTAssertEqual(hex(Frame(type: frame.type, stream: stream, payload: payload).encoded),
                           try string(vector["wire"]), name)
        }
    }

    func testFramesDecodeBackToBack() throws {
        let schema = try load("schema.json")
        let vectors = try objects(try load("vectors/frames.json")["frames"])
        let ids = try typeIds(schema)
        let wire = try vectors.flatMap { bytes(try string($0["wire"])) }
        XCTAssertEqual(try decodeAll(wire).map(\.type), try vectors.map { ids[try string($0["type"])] ?? 0 })
    }

    func testReliableAndAckRoundTripByteForByte() throws {
        let schema = try load("schema.json")
        let frames = try load("vectors/frames.json")
        let ids = try typeIds(schema)
        for vector in try objects(frames["reliable"]) {
            let name = try string(vector["name"])
            let inner = try XCTUnwrap(vector["inner"] as? [String: Any])
            let frame = Frame(type: try XCTUnwrap(ids[try string(inner["type"])]), stream: UInt32(try int(inner["stream"])),
                              payload: bytes(try string(inner["payload"])))
            let seq = try u64(vector["seq"])
            XCTAssertEqual(hex(try PathCodec.encodeReliable(seq: seq, inner: frame).encoded), try string(vector["wire"]), name)
            let outer = try decodeOne(bytes(try string(vector["wire"])))
            XCTAssertEqual(try PathCodec.decodeReliable(outer), ReliableFrame(seq: seq, inner: frame), name)
        }
        for vector in try objects(frames["ack"]) {
            let ack = try u64(vector["ack"])
            XCTAssertEqual(hex(PathCodec.encodeAck(ack).encoded), try string(vector["wire"]))
            XCTAssertEqual(try PathCodec.decodeAck(try decodeOne(bytes(try string(vector["wire"])))), ack)
        }
        // docs/PROTOCOL.md's example bytes.
        XCTAssertEqual(hex(PathCodec.encodeAck(42).encoded), "0000000d3100000000000000000000002a")
    }

    func testVideoChunksReassembleByteForByte() throws {
        let frames = try load("vectors/frames.json")
        for vector in try objects(frames["videoChunking"]) {
            let name = try string(vector["name"])
            let stream = UInt32(try int(vector["stream"]))
            let whole = VideoFrameData(ptsUs: try u64(vector["ptsUs"]), flags: UInt8(try int(vector["flags"])),
                                       annexB: bytes(try string(vector["accessUnit"])))
            XCTAssertEqual(hex(Frame(type: .videoFrame, stream: stream, payload: whole.payload).encoded),
                           try string(vector["videoFrameWire"]), name)
            var assembler = VideoChunkAssembler()
            var results: [VideoChunkAssembler.Result] = []
            for chunk in try objects(vector["chunks"]) {
                let frame = try decodeOne(bytes(try string(chunk["wire"])))
                XCTAssertEqual(frame.messageType, .videoChunk, name)
                XCTAssertEqual(frame.stream, stream, name)
                let data = try VideoChunkData(payload: frame.payload)
                XCTAssertEqual(Int(data.index), try int(chunk["index"]), name)
                XCTAssertEqual(Int(data.count), try int(chunk["count"]), name)
                XCTAssertEqual(hex(data.data), try string(chunk["data"]), name)
                results.append(assembler.add(stream: frame.stream, chunk: data))
            }
            XCTAssertEqual(results.dropLast().map(\.frame), Array(repeating: nil, count: results.count - 1), name)
            XCTAssertEqual(results.last, VideoChunkAssembler.Result(discardedIncomplete: false, frame: whole), name)
        }
    }

    func testInvalidFramesAreRefused() throws {
        let schema = try load("schema.json")
        let frames = try load("vectors/frames.json")
        let ids = try typeIds(schema)
        var stages: Set<String> = []
        for vector in try objects(frames["invalidFrames"]) {
            let name = try string(vector["name"])
            let stage = try string(vector["stage"])
            stages.insert(stage)
            switch stage {
            case "read":
                let wire = bytes(try string(vector["wire"]))
                XCTAssertThrowsError(try decodeAll(wire), name) { error in
                    XCTAssertTrue(error is ProtocolError, "\(name): \(error)")
                }
            case "decodeReliable":
                let frame = try decodeOne(bytes(try string(vector["wire"])))
                XCTAssertThrowsError(try PathCodec.decodeReliable(frame), name) { error in
                    XCTAssertTrue(error is PathCodecError || error is ProtocolError, "\(name): \(error)")
                }
            case "decodeAck":
                let frame = try decodeOne(bytes(try string(vector["wire"])))
                XCTAssertThrowsError(try PathCodec.decodeAck(frame), name) { error in
                    XCTAssertTrue(error is PathCodecError, "\(name): \(error)")
                }
            case "encodeReliable":
                let inner = try XCTUnwrap(vector["inner"] as? [String: Any])
                let frame = Frame(type: try XCTUnwrap(ids[try string(inner["type"])]),
                                  stream: UInt32(try int(inner["stream"])), payload: bytes(try string(inner["payload"])))
                XCTAssertFalse(PathCodec.isReliable(frame.type), name)
                XCTAssertThrowsError(try PathCodec.encodeReliable(seq: 1, inner: frame), name) { error in
                    XCTAssertEqual(error as? PathCodecError, .notReliable(frame.type), name)
                }
            case "decodePayload":
                let payload = bytes(try string(vector["payload"]))
                let decode: ([UInt8]) throws -> Any
                switch try string(vector["type"]) {
                case "TOUCH": decode = { try TouchEvent(payload: $0) }
                case "SCROLL": decode = { try ScrollEvent(payload: $0) }
                case "KEY": decode = { try KeyEvent(payload: $0) }
                case "HOVER": decode = { try HoverEvent(payload: $0) }
                case "MOUSE": decode = { try MouseEvent(payload: $0) }
                case "VIDEO_CONFIG": decode = { try VideoConfig(payload: $0) }
                case "VIDEO_FRAME": decode = { try VideoFrameData(payload: $0) }
                case "VIDEO_CHUNK": decode = { try VideoChunkData(payload: $0) }
                case "AUDIO_CONFIG": decode = { try AudioConfig(payload: $0) }
                case "AUDIO_FRAME": decode = { try AudioFrameData(payload: $0) }
                default:
                    XCTFail("\(name): no decoder for \(vector["type"] ?? "")")
                    continue
                }
                XCTAssertThrowsError(try decode(payload), name) { error in
                    XCTAssertTrue(error is ProtocolError, "\(name): \(error)")
                }
            default:
                XCTFail("\(name): unknown stage \(stage)")
            }
        }
        XCTAssertEqual(stages, ["read", "decodeReliable", "decodeAck", "encodeReliable", "decodePayload"])
    }

    // MARK: - JSON messages

    /// Everything wrong with one vector against the schema; empty when valid.
    private func problems(_ vector: [String: Any], schema: [String: Any]) throws -> [String] {
        let msg = try XCTUnwrap(vector["msg"] as? [String: Any])
        let dir = try string(vector["dir"])
        guard let t = msg["t"] as? String else { return ["no string t"] }
        let messages = try XCTUnwrap(schema["messages"] as? [String: Any])
        guard let entry = messages[t] as? [String: Any] else { return ["unknown t \(t)"] }
        var out: [String] = []
        let direction = try string(entry["direction"])
        if dir != "mac_to_phone" && dir != "phone_to_mac" {
            out.append("bad dir \(dir)")
        } else if direction != "both" && direction != dir {
            out.append("\(t) travels \(direction), not \(dir)")
        }
        let shape = entry[dir] as? [String: Any] ?? entry
        let required = try strings(shape["required"])
        let allowed = required.union(try strings(shape["optional"])).union(["t"])
        out += required.filter { msg[$0] == nil }.sorted().map { "\(t) lacks \($0)" }
        out += msg.keys.filter { !allowed.contains($0) }.sorted().map { "\(t) carries unregistered \($0)" }
        if let codes = entry["codes"] as? [String: String], let field = codes["field"], let set = codes["set"],
           msg[field] != nil {
            let value = msg[field] as? String ?? ""
            let known = try errorCodes(schema)[set] ?? []
            let prefixes = (schema["errorCodePrefixes"] as? [String: [String]])?[set] ?? []
            if !known.contains(value) && !prefixes.contains(where: { value.hasPrefix($0) }) {
                out.append("\(t) \(field) \(value) is not in \(set)")
            }
        }
        return out
    }

    /// Equal JSON values. Numbers compare by value to 1e-12: Foundation writes a
    /// parsed `0.068` back as `0.068000000000000005`, which reads back as a
    /// different NSNumber although it is the same double on the wire.
    private func sameJSON(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case let (a as [String: Any], b as [String: Any]):
            return a.count == b.count && a.allSatisfy { key, value in b[key].map { sameJSON(value, $0) } ?? false }
        case let (a as [Any], b as [Any]):
            return a.count == b.count && zip(a, b).allSatisfy { sameJSON($0, $1) }
        case let (a as String, b as String):
            return a == b
        case let (a as NSNumber, b as NSNumber):
            return abs(a.doubleValue - b.doubleValue) <= 1e-12 * max(1, abs(b.doubleValue))
        case (is NSNull, is NSNull):
            return true
        default:
            return false
        }
    }

    func testJSONVectorsAreValidAndDecode() throws {
        let schema = try load("schema.json")
        var count = 0
        for file in ["handshake.json", "control.json", "ui_tree.json", "fs.json"] {
            for vector in try objects(try load("vectors/\(file)")["messages"]) {
                let name = "\(file)/\(try string(vector["name"]))"
                XCTAssertEqual(try problems(vector, schema: schema), [], name)
                let msg = try XCTUnwrap(vector["msg"] as? [String: Any])
                let stream = (msg["stream"] as? NSNumber)?.uint32Value ?? 0
                let payload = [UInt8](try JSONSerialization.data(withJSONObject: msg, options: [.sortedKeys]))
                let frame = try decodeOne(Frame(type: .json, stream: stream, payload: payload).encoded)
                XCTAssertEqual(frame.messageType, .json, name)
                XCTAssertEqual(frame.stream, stream, name)
                let decoded = try XCTUnwrap(JSONFrame.decode(payload: frame.payload), name)
                XCTAssertEqual(decoded.t, msg["t"] as? String, name)
                XCTAssertTrue(sameJSON(decoded.raw, msg), "\(name): \(decoded.raw) != \(msg)")
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 200)
    }

    func testValidatorRefusesMistakes() throws {
        let schema = try load("schema.json")
        func vector(_ dir: String, _ msg: [String: Any]) -> [String: Any] { ["name": "x", "dir": dir, "msg": msg] }
        XCTAssertEqual(try problems(vector("phone_to_mac", ["t": "error", "code": "busy"]), schema: schema), [])
        let bad: [[String: Any]] = [
            vector("phone_to_mac", ["t": "errror", "code": "busy"]),
            vector("phone_to_mac", ["t": "error", "code": "bussy"]),
            vector("phone_to_mac", ["t": "error"]),
            vector("phone_to_mac", ["t": "error", "code": "busy", "extra": 1]),
            vector("phone_to_mac", ["t": "window.open", "stream": 1, "w": 1, "h": 1, "dpi": 1]),
            vector("phone_to_mac", ["t": "ui.settle", "stream": 1, "seq": 1, "ok": false, "code": "no_a11y"]),
        ]
        for item in bad {
            XCTAssertFalse(try problems(item, schema: schema).isEmpty, "\(item)")
        }
    }

    func testVersionRefusalIsTheGoldenVector() throws {
        let vectors = try objects(try load("vectors/handshake.json")["messages"])
        let vector = try XCTUnwrap(vectors.first { $0["name"] as? String == "error_version" })
        let msg = try XCTUnwrap(vector["msg"] as? [String: Any])
        let refusal = PathVersion.refusal()
        XCTAssertEqual(refusal.messageType, .json)
        XCTAssertEqual(refusal.stream, 0)
        let decoded = try XCTUnwrap(JSONFrame.decode(payload: refusal.payload))
        XCTAssertEqual(decoded.raw as NSDictionary, msg as NSDictionary)
    }

    /// Every `ui.tree` reply parses into exactly the rows and fields it carries.
    func testUITreeRepliesParse() throws {
        var checked = 0
        for vector in try objects(try load("vectors/ui_tree.json")["messages"]) {
            let msg = try XCTUnwrap(vector["msg"] as? [String: Any])
            guard msg["t"] as? String == "ui.tree", vector["dir"] as? String == "phone_to_mac" else { continue }
            let name = try string(vector["name"])
            let tree = try XCTUnwrap(UITree(message: JSONMessage(raw: msg)), name)
            XCTAssertEqual(tree.ok, msg["ok"] as? Bool, name)
            XCTAssertEqual(tree.seq, try int(msg["seq"]), name)
            XCTAssertEqual(Int(tree.stream), try int(msg["stream"]), name)
            XCTAssertEqual(tree.code, msg["code"] as? String, name)
            XCTAssertEqual(tree.message, msg["message"] as? String, name)
            XCTAssertEqual(tree.displayId, (msg["displayId"] as? NSNumber)?.intValue, name)
            XCTAssertEqual(tree.size, (msg["size"] as? [NSNumber])?.map(\.intValue), name)
            XCTAssertEqual(tree.truncated, msg["truncated"] as? Bool ?? false, name)
            XCTAssertEqual(tree.loading, msg["loading"] as? Bool ?? false, name)
            XCTAssertEqual(tree.omitted, (msg["omitted"] as? NSNumber)?.intValue, name)
            XCTAssertEqual(tree.note, msg["note"] as? String, name)
            let layers = msg["layers"] as? [[String: Any]] ?? []
            XCTAssertEqual(tree.layers.count, layers.count, name)
            for (layer, raw) in zip(tree.layers, layers) {
                XCTAssertEqual(layer.index, try int(raw["i"]), name)
                XCTAssertEqual(layer.title, raw["title"] as? String, name)
                XCTAssertEqual(layer.type, raw["type"] as? String, name)
                XCTAssertEqual(layer.active, raw["active"] as? Bool ?? false, name)
            }
            let nodes = msg["nodes"] as? [[String: Any]] ?? []
            XCTAssertEqual(tree.nodes.count, nodes.count, name)
            for (node, raw) in zip(tree.nodes, nodes) {
                let row = "\(name) row \(node.index)"
                XCTAssertEqual(node.index, try int(raw["i"]), row)
                XCTAssertEqual(node.parent, (raw["p"] as? NSNumber)?.intValue, row)
                XCTAssertEqual(node.layer, (raw["l"] as? NSNumber)?.intValue ?? 0, row)
                XCTAssertEqual(node.role, raw["role"] as? String, row)
                XCTAssertEqual(node.text, raw["text"] as? String, row)
                XCTAssertEqual(node.desc, raw["desc"] as? String, row)
                XCTAssertEqual(node.id, raw["id"] as? String, row)
                XCTAssertEqual(node.box, (raw["box"] as? [NSNumber])?.map(\.intValue), row)
                let at = (raw["at"] as? [NSNumber])?.map(\.doubleValue)
                XCTAssertEqual(node.at, at.map { UITree.Point(x: $0[0], y: $0[1]) }, row)
                XCTAssertEqual(node.k, (raw["k"] as? NSNumber)?.intValue, row)
                XCTAssertEqual(node.ref, (raw["k"] as? NSNumber).map { "e\($0.intValue)" } ?? "", row)
                let covered = raw["covered"] as? String ?? (raw["covered"] as? NSNumber).map { "e\($0.intValue)" }
                XCTAssertEqual(node.covered, covered, row)
                XCTAssertEqual(node.hint, raw["hint"] as? Bool ?? false, row)
                XCTAssertEqual(node.hintText, raw["hintText"] as? String, row)
                XCTAssertEqual(node.hidden, (raw["hidden"] as? [NSNumber])?.map(\.intValue), row)
                XCTAssertEqual(node.off, raw["off"] as? Bool ?? false, row)
                XCTAssertEqual(node.whereOff, raw["where"] as? String, row)
                XCTAssertEqual(node.loading, raw["loading"] as? Bool ?? false, row)
                XCTAssertEqual(node.heading, raw["heading"] as? Bool ?? false, row)
                XCTAssertEqual(node.click, raw["click"] as? Bool ?? false, row)
                XCTAssertEqual(node.edit, raw["edit"] as? Bool ?? false, row)
                XCTAssertEqual(node.scroll, raw["scroll"] as? Bool ?? false, row)
                XCTAssertEqual(node.check, raw["check"] as? Bool, row)
                XCTAssertEqual(node.selected, raw["sel"] as? Bool ?? false, row)
                XCTAssertEqual(node.focused, raw["focus"] as? Bool ?? false, row)
                XCTAssertEqual(node.disabled, raw["disabled"] as? Bool ?? false, row)
                XCTAssertEqual(node.password, raw["pwd"] as? Bool ?? false, row)
            }
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 9)
    }

    // MARK: - The Mac's own names

    private func captures(_ pattern: String, in text: String) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
    }

    /// A renamed code the Mac acts on, or a `t` it sends or reads that the
    /// schema does not register, fails K2.
    func testMacNamesAreRegistered() throws {
        let schema = try load("schema.json")
        let codes = try errorCodes(schema)
        let messages = try XCTUnwrap(schema["messages"] as? [String: [String: Any]])
        let retired = try strings(schema["retired"])
        XCTAssertEqual(Session.sessionErrorCodes, codes["closesSession"])

        let failure = try macSource("ConnectionFailure.swift")
        let caseLines = failure.split(separator: "\n").filter { $0.contains("case \"") }.joined(separator: "\n")
        let named = try captures("\"([a-z][a-z_]*)\"", in: caseLines)
        XCTAssertGreaterThan(named.count, 10)
        XCTAssertEqual(named.subtracting(codes["sessionError"] ?? []), [])

        let session = try macSource("Session.swift")
        var sent = try captures("\"t\": \"([^\"]+)\"", in: session)
        for file in ["PathLayer.swift", "NotifyClick.swift", "NowPlaying.swift"] {
            sent.formUnion(try captures("\"t\": \"([^\"]+)\"", in: try macSource(file)))
        }
        XCTAssertGreaterThan(sent.count, 50)
        for t in sent {
            let direction = messages[t]?["direction"] as? String
            XCTAssertTrue(direction == "mac_to_phone" || direction == "both", "the Mac sends \(t) (\(direction ?? "unknown"))")
        }

        let start = try XCTUnwrap(session.range(of: "func receive(_ message: JSONMessage) {"))
        let end = try XCTUnwrap(session.range(of: "\n    }\n", range: start.upperBound..<session.endIndex))
        let receive = String(session[start.upperBound..<end.lowerBound])
        let handled = try captures("^        case \"([^\"]+)\"", in: receive)
        XCTAssertGreaterThan(handled.count, 50)
        for t in handled.subtracting(retired) {
            let direction = messages[t]?["direction"] as? String
            XCTAssertTrue(direction == "phone_to_mac" || direction == "both", "the Mac reads \(t) (\(direction ?? "unknown"))")
        }
    }
}
