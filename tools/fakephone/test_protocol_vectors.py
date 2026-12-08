#!/usr/bin/env python3
"""The fake phone against the shared wire contract (issue #310).

protocol/schema.json is docs/PROTOCOL.md as data and protocol/vectors/ holds
the golden frames and messages; K1 (ProtocolVectorsTest.kt) and K2
(ProtocolVectorsTests.swift) check the same files. This test proves that
proto.py and paths.py carry the schema's constants, reproduce every golden
frame byte for byte, refuse every invalid one, and that every `t` and error
code fakephone.py sends or handles is a registered one.

    python3 -m unittest discover -s tools/fakephone -p 'test_protocol_vectors.py' -v
"""

import json
import os
import re
import struct
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import paths  # noqa: E402
import proto  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(HERE))
PROTOCOL = os.path.join(ROOT, "protocol")
JSON_VECTOR_FILES = ("handshake.json", "control.json", "ui_tree.json", "fs.json")

# Messages only the fake phone and deckctl speak (conformance hooks a real
# phone ignores as unknown `t` values); they never reach a real peer.
FAKE_ONLY = frozenset(["debug.paths", "debug.kill-path", "debug.pong", "paths.list", "notify.fake"])


def load(*parts):
    with open(os.path.join(PROTOCOL, *parts), "rb") as fh:
        return json.loads(fh.read().decode("utf-8"))


SCHEMA = load("schema.json")
FRAMES = load("vectors", "frames.json")
TYPE_IDS = {entry["name"]: entry["id"] for entry in SCHEMA["frameTypes"]}


def shape(schema, t, direction):
    """The required/optional pair for `t` travelling in `direction`."""
    entry = schema["messages"][t]
    return entry.get(direction, entry)


def problems(schema, vector):
    """Everything wrong with one JSON vector, as sentences; [] when it is valid."""
    out = []
    msg, direction = vector["msg"], vector["dir"]
    t = msg.get("t")
    if not isinstance(t, str):
        return ["no string t"]
    if t not in schema["messages"]:
        return ["unknown t %r" % t]
    entry = schema["messages"][t]
    if direction not in ("mac_to_phone", "phone_to_mac"):
        out.append("bad dir %r" % direction)
    elif entry["direction"] not in ("both", direction):
        out.append("%s travels %s, not %s" % (t, entry["direction"], direction))
    fields = shape(schema, t, direction)
    for name in fields["required"]:
        if name not in msg:
            out.append("%s lacks required %r" % (t, name))
    allowed = set(fields["required"]) | set(fields["optional"]) | {"t"}
    for name in msg:
        if name not in allowed:
            out.append("%s carries unregistered %r" % (t, name))
    codes = entry.get("codes")
    if codes and codes["field"] in msg:
        value = msg[codes["field"]]
        prefixes = schema.get("errorCodePrefixes", {}).get(codes["set"], [])
        if value not in schema["errorCodes"][codes["set"]] and not any(
                isinstance(value, str) and value.startswith(p) for p in prefixes):
            out.append("%s %s %r is not in %s" % (t, codes["field"], value, codes["set"]))
    return out


class _Feed(object):
    """A socket that hands FrameReader three bytes at a time."""

    def __init__(self, data):
        self.data = data

    def settimeout(self, _seconds):
        pass

    def recv(self, n):
        chunk, self.data = self.data[:min(n, 3)], self.data[min(n, 3):]
        return chunk


def read_all(data):
    reader = proto.FrameReader()
    feed = _Feed(data)
    out = []
    while True:
        frame = reader.read(feed)
        if frame is None:
            return out
        out.append(frame)


def encode_typed(vector):
    """The frame `vector` describes, built by proto.py from its fields only."""
    f, stream, kind = vector["fields"], vector["stream"], vector["type"]
    hx = bytes.fromhex
    if kind == "JSON":
        return proto.pack_json(json.loads(f["text"]), stream)
    if kind == "VIDEO_CONFIG":
        return proto.pack_video_config(stream, f["codec"], f["width"], f["height"], hx(f["parameterSets"]))
    if kind == "VIDEO_FRAME":
        return proto.pack_video_frame(stream, f["ptsUs"], f["flags"], hx(f["accessUnit"]))
    if kind == "VIDEO_CHUNK":
        return proto.pack_video_chunk(stream, f["ptsUs"], f["flags"], f["index"], f["count"], hx(f["data"]))
    if kind == "AUDIO_CONFIG":
        return proto.pack_audio_config(f["codec"], f["sampleRate"], f["channels"], f["frameMs"], hx(f["setup"]))
    if kind == "AUDIO_FRAME":
        return proto.pack_audio_frame(f["ptsUs"], hx(f["packet"]))
    if kind == "TOUCH":
        return proto.pack_touch(stream, f["action"], f["pointerId"], f["nx"], f["ny"])
    if kind == "SCROLL":
        return proto.pack_scroll(stream, f["nx"], f["ny"], f["hscroll"], f["vscroll"])
    if kind == "KEY":
        return proto.pack_key(stream, f["action"], f["keycode"], f["metaState"])
    if kind == "HOVER":
        return proto.pack_hover(stream, f["action"], f["nx"], f["ny"])
    if kind == "MOUSE":
        return proto.pack_mouse(stream, f["action"], f["nx"], f["ny"])
    return proto.pack_frame(TYPE_IDS[kind], stream, hx(f["data"]))


def decode_typed(frame):
    """The payload's fields as proto.py decodes them, in the vector's units."""
    kind = proto.TYPE_NAMES[frame.type]
    if kind == "JSON":
        return {"object": proto.unpack_json(frame)}
    if kind == "VIDEO_CONFIG":
        codec, w, h, ps = proto.unpack_video_config(frame)
        return {"codec": codec, "width": w, "height": h, "parameterSets": ps.hex()}
    if kind == "VIDEO_FRAME":
        pts, flags, au = proto.unpack_video_frame(frame)
        return {"ptsUs": pts, "flags": flags, "accessUnit": au.hex()}
    if kind == "VIDEO_CHUNK":
        pts, flags, index, count, data = proto.unpack_video_chunk(frame)
        return {"ptsUs": pts, "flags": flags, "index": index, "count": count, "data": data.hex()}
    if kind == "AUDIO_CONFIG":
        codec, rate, channels, ms, setup = proto.unpack_audio_config(frame)
        return {"codec": codec, "sampleRate": rate, "channels": channels, "frameMs": ms, "setup": setup.hex()}
    if kind == "AUDIO_FRAME":
        pts, packet = proto.unpack_audio_frame(frame)
        return {"ptsUs": pts, "packet": packet.hex()}
    if kind == "TOUCH":
        action, pid, nx, ny = proto.unpack_touch(frame)
        return {"action": action, "pointerId": pid, "nx": nx, "ny": ny}
    if kind == "SCROLL":
        nx, ny, hs, vs = proto.unpack_scroll(frame)
        return {"nx": nx, "ny": ny, "hscroll": hs, "vscroll": vs}
    if kind == "KEY":
        action, keycode, meta = proto.unpack_key(frame)
        return {"action": action, "keycode": keycode, "metaState": meta}
    if kind == "HOVER":
        action, nx, ny = proto.unpack_hover(frame)
        return {"action": action, "nx": nx, "ny": ny}
    if kind == "MOUSE":
        action, nx, ny = proto.unpack_mouse(frame)
        return {"action": action, "nx": nx, "ny": ny}
    return {"data": frame.payload.hex()}


PAYLOAD_DECODERS = {
    "TOUCH": proto.unpack_touch, "SCROLL": proto.unpack_scroll, "KEY": proto.unpack_key,
    "HOVER": proto.unpack_hover, "MOUSE": proto.unpack_mouse, "VIDEO_CONFIG": proto.unpack_video_config,
    "VIDEO_FRAME": proto.unpack_video_frame, "VIDEO_CHUNK": proto.unpack_video_chunk,
    "AUDIO_CONFIG": proto.unpack_audio_config, "AUDIO_FRAME": proto.unpack_audio_frame,
}


class SchemaConstantsTest(unittest.TestCase):
    """proto.py and paths.py carry exactly the schema's numbers."""

    def test_frame_types(self):
        by_name = {entry["name"]: entry for entry in SCHEMA["frameTypes"]}
        self.assertEqual(len(by_name), 18)
        self.assertEqual({v: k for k, v in proto.TYPE_NAMES.items()}, TYPE_IDS)
        for name, entry in by_name.items():
            self.assertEqual(getattr(proto, "TYPE_" + name), entry["id"], name)
            self.assertEqual(entry["hex"], "0x%02x" % entry["id"], name)
        self.assertEqual(proto.RELIABLE_TYPES, {e["id"] for e in SCHEMA["frameTypes"] if e["reliable"]})
        self.assertEqual(proto.BULK_TYPES, {e["id"] for e in SCHEMA["frameTypes"] if e["bulk"]})

    def test_limits(self):
        limits = SCHEMA["limits"]
        self.assertEqual(proto.MAX_FRAME, limits["maxFrameBytes"])
        self.assertEqual(proto.HEADER, limits["headerBytes"])
        self.assertEqual(proto.RELIABLE_WRAPPER, limits["reliableWrapperBytes"])
        self.assertEqual(proto.MAX_INNER_PAYLOAD, limits["maxInnerPayloadBytes"])
        self.assertEqual(limits["maxInnerPayloadBytes"],
                         limits["maxFrameBytes"] - limits["headerBytes"] - limits["reliableWrapperBytes"])
        self.assertEqual(proto.VIDEO_CHUNK_BYTES, limits["videoChunkMaxBytes"])
        self.assertEqual(limits["videoChunkMaxChunks"], limits["maxFrameBytes"] // limits["videoChunkMaxBytes"])
        self.assertEqual(paths.ReplayBuffer.CAPACITY, limits["replayCapacityBytes"])
        self.assertEqual(paths.ReplayBuffer.BULK_CAPACITY, limits["replayBulkCapacityBytes"])
        self.assertEqual(paths.ReorderWindow.MAX_FRAMES, limits["reorderMaxFrames"])
        self.assertEqual(paths.ReorderWindow.MAX_BYTES, limits["reorderMaxBytes"])
        self.assertEqual(paths.MAX_PATHS, limits["maxPaths"])
        self.assertEqual(paths.CURRENT_VERSION, SCHEMA["version"])

    def test_codecs_and_actions(self):
        self.assertEqual({"avc": proto.CODEC_H264, "hevc": proto.CODEC_HEVC}, SCHEMA["codecs"]["video"])
        self.assertEqual({"opus": proto.CODEC_OPUS, "aac": proto.CODEC_AAC}, SCHEMA["codecs"]["audio"])
        actions = SCHEMA["inputActions"]
        self.assertEqual({"down": proto.TOUCH_DOWN, "up": proto.TOUCH_UP, "move": proto.TOUCH_MOVE,
                          "cancel": proto.TOUCH_CANCEL}, actions["touch"])
        self.assertEqual({"down": proto.KEY_DOWN, "up": proto.KEY_UP}, actions["key"])
        self.assertEqual({"enter": proto.HOVER_ENTER, "move": proto.HOVER_MOVE, "exit": proto.HOVER_EXIT},
                         actions["hover"])
        self.assertEqual({"down": proto.TOUCH_DOWN, "up": proto.TOUCH_UP, "move": proto.TOUCH_MOVE,
                          "cancel": proto.TOUCH_CANCEL}, actions["mouse"])


class SchemaShapeTest(unittest.TestCase):
    """The schema is consistent with itself and every message has a vector."""

    def test_message_entries(self):
        for t, entry in SCHEMA["messages"].items():
            self.assertIn(entry["direction"], ("mac_to_phone", "phone_to_mac", "both"), t)
            shapes = [entry[d] for d in ("mac_to_phone", "phone_to_mac") if d in entry] or [entry]
            for fields in shapes:
                self.assertFalse(set(fields["required"]) & set(fields["optional"]), t)
            if "codes" in entry:
                self.assertIn(entry["codes"]["set"], SCHEMA["errorCodes"], t)
        self.assertFalse(set(SCHEMA["retired"]) & set(SCHEMA["messages"]))
        self.assertFalse(FAKE_ONLY & set(SCHEMA["messages"]))

    def test_closing_codes_are_session_codes(self):
        codes = SCHEMA["errorCodes"]
        self.assertTrue(set(codes["closesSession"]) <= set(codes["sessionError"]))
        for name, values in codes.items():
            self.assertEqual(len(values), len(set(values)), name)

    def test_every_message_has_a_vector(self):
        seen = set()
        for name in JSON_VECTOR_FILES:
            seen.update(v["msg"]["t"] for v in load("vectors", name)["messages"])
        self.assertEqual(set(), set(SCHEMA["messages"]) - seen)

    def test_every_code_has_a_vector(self):
        """Every closed code a message names appears in some vector."""
        seen = {}
        for name in JSON_VECTOR_FILES:
            for vector in load("vectors", name)["messages"]:
                codes = SCHEMA["messages"][vector["msg"]["t"]].get("codes")
                if codes and codes["field"] in vector["msg"]:
                    seen.setdefault(codes["set"], set()).add(vector["msg"][codes["field"]])
        for name in ("sessionError", "uiTree", "uiSettle", "uiPress", "uiType", "windowClosed", "windowResizeAck",
                     "clipPull"):
            self.assertEqual(set(), set(SCHEMA["errorCodes"][name]) - seen.get(name, set()), name)


class FrameVectorsTest(unittest.TestCase):
    """protocol/vectors/frames.json, byte for byte."""

    def test_frames_round_trip(self):
        for vector in FRAMES["frames"]:
            with self.subTest(vector["name"]):
                wire = bytes.fromhex(vector["wire"])
                frames = read_all(wire)
                self.assertEqual(len(frames), 1)
                frame = frames[0]
                self.assertEqual(frame.type, TYPE_IDS[vector["type"]])
                self.assertEqual(frame.stream, vector["stream"])
                self.assertEqual(frame.payload.hex(), vector["payload"])
                fields = decode_typed(frame)
                if vector["type"] == "JSON":
                    obj = json.loads(vector["fields"]["text"])
                    self.assertEqual(fields["object"], obj)
                    self.assertEqual(obj.get("stream", 0), vector["stream"])
                    self.assertEqual(frame.payload, vector["fields"]["text"].encode("utf-8"))
                else:
                    self.assertEqual(fields, vector["fields"])
                self.assertEqual(encode_typed(vector).hex(), vector["wire"])

    def test_frames_back_to_back(self):
        wire = b"".join(bytes.fromhex(v["wire"]) for v in FRAMES["frames"])
        frames = read_all(wire)
        self.assertEqual([proto.TYPE_NAMES[f.type] for f in frames], [v["type"] for v in FRAMES["frames"]])

    def test_reliable(self):
        for vector in FRAMES["reliable"]:
            with self.subTest(vector["name"]):
                inner = vector["inner"]
                frame = proto.Frame(TYPE_IDS[inner["type"]], inner["stream"], bytes.fromhex(inner["payload"]))
                self.assertEqual(proto.pack_reliable(vector["seq"], frame).hex(), vector["wire"])
                (outer,) = read_all(bytes.fromhex(vector["wire"]))
                self.assertEqual(outer.type, proto.TYPE_RELIABLE)
                self.assertEqual(outer.stream, inner["stream"])
                seq, decoded = proto.unpack_reliable(outer)
                self.assertEqual(seq, vector["seq"])
                self.assertEqual((decoded.type, decoded.stream, decoded.payload.hex()),
                                 (frame.type, frame.stream, inner["payload"]))
                self.assertTrue(proto.is_reliable(decoded.type))

    def test_ack(self):
        for vector in FRAMES["ack"]:
            with self.subTest(vector["name"]):
                self.assertEqual(proto.pack_ack(vector["ack"]).hex(), vector["wire"])
                (frame,) = read_all(bytes.fromhex(vector["wire"]))
                self.assertEqual(proto.unpack_ack(frame), vector["ack"])
        golden = "00 00 00 0d 31 00 00 00 00 00 00 00 00 00 00 00 2a"  # docs/PROTOCOL.md
        self.assertEqual(proto.pack_ack(42), bytes.fromhex(golden.replace(" ", "")))

    def test_video_chunking(self):
        for vector in FRAMES["videoChunking"]:
            with self.subTest(vector["name"]):
                au = bytes.fromhex(vector["accessUnit"])
                whole = proto.pack_video_frame(vector["stream"], vector["ptsUs"], vector["flags"], au)
                self.assertEqual(whole.hex(), vector["videoFrameWire"])
                wires = proto.split_video_frame(vector["stream"], vector["ptsUs"], vector["flags"], au,
                                                max_bytes=vector["maxBytes"])
                self.assertEqual([w.hex() for w in wires], [c["wire"] for c in vector["chunks"]])
                assembler = proto.VideoAssembler()
                done = None
                for chunk in vector["chunks"]:
                    (frame,) = read_all(bytes.fromhex(chunk["wire"]))
                    _pts, _flags, index, count, data = proto.unpack_video_chunk(frame)
                    self.assertEqual((index, count, data.hex()), (chunk["index"], chunk["count"], chunk["data"]))
                    self.assertIsNone(done)
                    done = assembler.add(frame)
                self.assertEqual(done, (vector["stream"], vector["ptsUs"], vector["flags"], au))
                # A unit at or under the fragment size goes whole.
                self.assertEqual(proto.split_video_frame(1, 1, 0, au, max_bytes=len(au)),
                                 [proto.pack_video_frame(1, 1, 0, au)])

    def test_invalid_frames(self):
        stages = set()
        for vector in FRAMES["invalidFrames"]:
            stage = vector["stage"]
            stages.add(stage)
            with self.subTest(vector["name"]):
                if stage == "read":
                    with self.assertRaises(proto.ProtocolError):
                        read_all(bytes.fromhex(vector["wire"]))
                elif stage == "decodeReliable":
                    (frame,) = read_all(bytes.fromhex(vector["wire"]))
                    with self.assertRaises(proto.ProtocolError):
                        proto.unpack_reliable(frame)
                elif stage == "decodeAck":
                    (frame,) = read_all(bytes.fromhex(vector["wire"]))
                    with self.assertRaises(proto.ProtocolError):
                        proto.unpack_ack(frame)
                elif stage == "encodeReliable":
                    inner = vector["inner"]
                    frame = proto.Frame(TYPE_IDS[inner["type"]], inner["stream"], bytes.fromhex(inner["payload"]))
                    self.assertFalse(proto.is_reliable(frame.type))
                    with self.assertRaises(proto.ProtocolError):
                        proto.pack_reliable(1, frame)
                elif stage == "decodePayload":
                    frame = proto.Frame(TYPE_IDS[vector["type"]], 1, bytes.fromhex(vector["payload"]))
                    with self.assertRaises(proto.ProtocolError):
                        PAYLOAD_DECODERS[vector["type"]](frame)
                else:
                    self.fail("unknown stage %r" % stage)
        self.assertEqual(stages, {"read", "decodeReliable", "decodeAck", "encodeReliable", "decodePayload"})


class JsonVectorsTest(unittest.TestCase):
    """Every JSON vector is a valid message of the schema."""

    def test_vectors_are_valid(self):
        for name in JSON_VECTOR_FILES:
            for vector in load("vectors", name)["messages"]:
                with self.subTest(file=name, vector=vector["name"]):
                    self.assertEqual(problems(SCHEMA, vector), [])
                    # A JSON frame's header stream is the message's `stream`.
                    frame = proto.unpack_frame(proto.pack_json(vector["msg"], vector["msg"].get("stream", 0)))
                    self.assertEqual(proto.unpack_json(frame), vector["msg"])

    def test_validator_refuses(self):
        """The validator is not vacuous: each kind of mistake is caught."""
        ok = {"name": "x", "dir": "phone_to_mac", "msg": {"t": "error", "code": "busy"}}
        self.assertEqual(problems(SCHEMA, ok), [])
        bad = [
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "errror", "code": "busy"}},
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "error", "code": "bussy"}},
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "error"}},
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "error", "code": "busy", "extra": 1}},
            {"name": "x", "dir": "mac_to_phone", "msg": {"t": "window.opened", "stream": 1, "displayId": 2,
                                                         "w": 1, "h": 1, "taskId": 1}},
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "ui.press", "stream": 1, "seq": 1, "ok": False,
                                                         "code": "no_a11y"}},
            {"name": "x", "dir": "phone_to_mac", "msg": {"t": "challenge", "nonce": "00"}},
        ]
        for vector in bad:
            with self.subTest(vector["msg"]):
                self.assertNotEqual(problems(SCHEMA, vector), [])

    def test_version_refusal(self):
        (vector,) = [v for v in load("vectors", "handshake.json")["messages"] if v["name"] == "error_version"]
        self.assertEqual(vector["msg"], {"t": "error", "code": "version", "v": paths.CURRENT_VERSION})


class FakephoneRegistryTest(unittest.TestCase):
    """Every `t` and code fakephone.py speaks is in the schema, so renaming one
    in the fake without the doc and schema fails here."""

    @classmethod
    def setUpClass(cls):
        with open(os.path.join(HERE, "fakephone.py"), "rb") as fh:
            cls.source = fh.read().decode("utf-8")

    def test_message_types(self):
        sent = set(re.findall(r'"t":\s*"([^"]+)"', self.source))
        handled = set(re.findall(r'^\s*"([A-Za-z][\w.\-]*)":\s*self\._on_', self.source, re.M))
        handled |= set(re.findall(r'handlers\["([^"]+)"\]', self.source))
        self.assertGreater(len(sent), 40)
        self.assertGreater(len(handled), 50)
        known = set(SCHEMA["messages"]) | set(SCHEMA["retired"]) | FAKE_ONLY
        self.assertEqual(set(), (sent | handled) - known)
        # Each side of the fake speaks its own direction.
        for t in sent - FAKE_ONLY - set(SCHEMA["retired"]):
            self.assertIn(SCHEMA["messages"][t]["direction"], ("phone_to_mac", "both"), t)
        for t in handled - FAKE_ONLY:
            self.assertIn(SCHEMA["messages"][t]["direction"], ("mac_to_phone", "both"), t)

    def test_error_codes(self):
        codes = SCHEMA["errorCodes"]
        session = set(re.findall(r'\b_send_error\(\s*"([A-Za-z_]+)"', self.source))
        session |= set(re.findall(r'\b_refuse\(\s*"([A-Za-z_]+)"', self.source))
        session |= set(re.findall(r'\b_refuse_conn\(\s*\w+,\s*"([A-Za-z_]+)"', self.source))
        session |= set(re.findall(r'\bFsError\(\s*"([A-Za-z_]+)"', self.source))
        self.assertGreater(len(session), 20)
        self.assertEqual(set(), session - set(codes["sessionError"]))
        named = set(re.findall(r'"code":\s*"([A-Za-z_]+)"', self.source))
        named |= set(re.findall(r'(?<![\w.])refuse\(\s*"([A-Za-z_]+)"', self.source))
        every = set().union(*codes.values())
        prefixes = tuple(p for values in SCHEMA["errorCodePrefixes"].values() for p in values)
        self.assertEqual(set(), {c for c in named if c not in every and not c.startswith(prefixes)})


if __name__ == "__main__":
    unittest.main()
