package app.contigua.proto

import app.contigua.server.GateDecision
import app.contigua.server.PageCodes
import app.contigua.server.LinkNavigate
import app.contigua.server.PathHub
import app.contigua.server.PathTimers
import app.contigua.server.ResizeOutcome
import app.contigua.server.TextEntry
import app.contigua.server.UiCodes
import app.contigua.server.UiPress
import app.contigua.server.UiScroll
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The phone against the shared wire contract (issue #310): protocol/schema.json
 * is docs/PROTOCOL.md as data, protocol/vectors/ the golden frames and messages.
 * The fake phone (test_protocol_vectors.py) and the Mac (ProtocolVectorsTests)
 * check the same files, so a byte or a name the three disagree on fails here.
 */
class ProtocolVectorsTest {

    private val root: File = generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
        .firstOrNull { File(it, "protocol/schema.json").isFile }
        ?: error("no protocol/schema.json above ${System.getProperty("user.dir")}")

    private fun load(path: String): Map<String, Any?> = Json.parseObject(File(root, "protocol/$path").readText())

    private val schema = load("schema.json")
    private val frames = load("vectors/frames.json")
    private val jsonFiles = listOf("handshake.json", "control.json", "ui_tree.json", "fs.json")

    private fun obj(value: Any?): Map<String, Any?> = Json.asObject(value) ?: error("not an object: $value")
    private fun list(value: Any?): List<Any?> = Json.asList(value) ?: error("not a list: $value")
    private fun objects(value: Any?): List<Map<String, Any?>> = list(value).map { obj(it) }
    private fun strings(value: Any?): Set<String> = list(value).map { it as String }.toSet()
    private fun int(value: Any?): Int = Json.int(value) ?: error("not a number: $value")
    private fun long(value: Any?): Long = Json.long(value) ?: error("not a number: $value")
    private fun float(value: Any?): Float = (value as Number).toFloat()
    private fun str(value: Any?): String = value as String

    private fun hex(text: String): ByteArray = ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    private val frameTypes = objects(schema["frameTypes"])
    private val typeIds: Map<String, Int> = frameTypes.associate { str(it["name"]) to int(it["id"]) }
    private val limits = obj(schema["limits"])
    private val errorCodes: Map<String, Set<String>> = obj(schema["errorCodes"]).mapValues { strings(it.value) }
    private val messages = obj(schema["messages"])

    /** An input stream that hands the reader three bytes at a time, as a slow socket does. */
    private class Trickle(bytes: ByteArray) : InputStream() {
        private val inner = ByteArrayInputStream(bytes)
        override fun read(): Int = inner.read()
        override fun read(b: ByteArray, off: Int, len: Int): Int = inner.read(b, off, minOf(len, 3))
    }

    private fun readAll(wire: ByteArray): List<Frame> {
        val reader = FrameReader(Trickle(wire))
        return generateSequence { reader.readFrame() }.toList()
    }

    private fun readOne(wire: ByteArray): Frame = readAll(wire).single()

    // ---- the schema's constants ----------------------------------------

    @Test
    fun frameTypesMatchTheSchema() {
        val ours = mapOf(
            "JSON" to Frames.TYPE_JSON, "VIDEO_CONFIG" to Frames.TYPE_VIDEO_CONFIG,
            "VIDEO_FRAME" to Frames.TYPE_VIDEO_FRAME, "AUDIO_CONFIG" to Frames.TYPE_AUDIO_CONFIG,
            "AUDIO_FRAME" to Frames.TYPE_AUDIO_FRAME, "VIDEO_CHUNK" to Frames.TYPE_VIDEO_CHUNK,
            "TOUCH" to Frames.TYPE_TOUCH, "SCROLL" to Frames.TYPE_SCROLL, "KEY" to Frames.TYPE_KEY,
            "HOVER" to Frames.TYPE_HOVER, "MOUSE" to Frames.TYPE_MOUSE, "APK_DATA" to Frames.TYPE_APK_DATA,
            "SHARE_DATA" to Frames.TYPE_SHARE_DATA, "DROP_DATA" to Frames.TYPE_DROP_DATA,
            "CLIP_DATA" to Frames.TYPE_CLIP_DATA, "FS_DATA" to Frames.TYPE_FS_DATA,
            "RELIABLE" to PathCodec.TYPE_RELIABLE, "ACK" to PathCodec.TYPE_ACK,
        )
        assertEquals(18, frameTypes.size)
        assertEquals(typeIds, ours)
        for (entry in frameTypes) {
            val id = int(entry["id"])
            assertEquals(str(entry["name"]), entry["reliable"] as Boolean, PathCodec.isReliable(id))
            assertEquals(str(entry["name"]), entry["bulk"] as Boolean, PathCodec.isBulk(id))
            assertEquals("0x%02x".format(id), entry["hex"])
        }
    }

    @Test
    fun limitsMatchTheSchema() {
        assertEquals(int(limits["maxFrameBytes"]), Frames.MAX_FRAME)
        assertEquals(int(limits["headerBytes"]) + 4, Frames.encode(Frames.TYPE_JSON, 0, ByteArray(0)).size)
        assertEquals(int(limits["reliableWrapperBytes"]), PathCodec.WRAPPER_BYTES)
        assertEquals(int(limits["maxInnerPayloadBytes"]), PathCodec.MAX_INNER_PAYLOAD)
        assertEquals(int(limits["videoChunkMaxBytes"]), Frames.VIDEO_CHUNK_BYTES)
        assertEquals(int(limits["replayCapacityBytes"]), ReplayBuffer.CAPACITY)
        assertEquals(int(limits["replayBulkCapacityBytes"]), ReplayBuffer.BULK_CAPACITY)
        assertEquals(int(limits["reorderMaxFrames"]), ReorderWindow.MAX_FRAMES)
        assertEquals(int(limits["reorderMaxBytes"]), ReorderWindow.MAX_BYTES)
        assertEquals(int(limits["maxPaths"]), PathHub.MAX_PATHS)
        assertEquals(int(limits["maxPaths"]), PathTimers.MAX_PATHS)
        assertEquals(int(schema["version"]), PathVersion.CURRENT)
    }

    @Test
    fun videoChunkCountIsCapped() {
        val maxChunks = int(limits["videoChunkMaxChunks"])
        fun frame(bytes: Int) = Frames.encode(
            Frames.TYPE_VIDEO_FRAME, 1, Frames.encodeVideoFrame(VideoFramePayload(1, true, ByteArray(bytes))),
        )
        assertEquals(maxChunks, Frames.chunkVideoFrame(frame(maxChunks), maxBytes = 1)?.size)
        assertNull(Frames.chunkVideoFrame(frame(maxChunks + 1), maxBytes = 1))
    }

    @Test
    fun jsonDepthIsCapped() {
        val depth = int(limits["jsonMaxDepth"])
        assertNotNull(Json.parse("[".repeat(depth) + "]".repeat(depth)))
        assertThrows(JsonException::class.java) { Json.parse("[".repeat(depth + 1) + "]".repeat(depth + 1)) }
    }

    @Test
    fun codecsAndActionsMatchTheSchema() {
        val codecs = obj(schema["codecs"])
        assertEquals(mapOf("avc" to Frames.CODEC_H264, "hevc" to Frames.CODEC_HEVC), obj(codecs["video"]).mapValues { int(it.value) })
        assertEquals(mapOf("opus" to Frames.CODEC_OPUS, "aac" to Frames.CODEC_AAC), obj(codecs["audio"]).mapValues { int(it.value) })
        val actions = obj(schema["inputActions"])
        assertEquals(
            mapOf("down" to Frames.TOUCH_DOWN, "up" to Frames.TOUCH_UP, "move" to Frames.TOUCH_MOVE, "cancel" to Frames.TOUCH_CANCEL),
            obj(actions["touch"]).mapValues { int(it.value) },
        )
        assertEquals(mapOf("down" to Frames.ACTION_DOWN, "up" to Frames.ACTION_UP), obj(actions["key"]).mapValues { int(it.value) })
        assertEquals(
            mapOf("enter" to Frames.HOVER_ENTER, "move" to Frames.HOVER_MOVE, "exit" to Frames.HOVER_EXIT),
            obj(actions["hover"]).mapValues { int(it.value) },
        )
        assertEquals(
            mapOf("down" to Frames.TOUCH_DOWN, "up" to Frames.TOUCH_UP, "move" to Frames.TOUCH_MOVE, "cancel" to Frames.TOUCH_CANCEL),
            obj(actions["mouse"]).mapValues { int(it.value) },
        )
    }

    // ---- golden frames -------------------------------------------------

    @Test
    fun framesRoundTripByteForByte() {
        for (v in objects(frames["frames"])) {
            val name = str(v["name"])
            val wire = hex(str(v["wire"]))
            val stream = int(v["stream"])
            val f = obj(v["fields"])
            val frame = readOne(wire)
            assertEquals(name, typeIds[v["type"]], frame.type)
            assertEquals(name, stream, frame.stream)
            assertEquals(name, v["payload"], frame.payload.hex())
            val payload: ByteArray = when (v["type"]) {
                "JSON" -> {
                    val text = str(f["text"])
                    val message = Json.parseObject(String(frame.payload, Charsets.UTF_8))
                    assertEquals(name, Json.parseObject(text), message)
                    assertEquals(name, Json.int(message["stream"]) ?: 0, frame.stream)
                    assertEquals(name, text, Json.encode(message))
                    assertArrayEquals(name, wire, Frames.encodeJson(stream, text))
                    frame.payload
                }
                "VIDEO_CONFIG" -> {
                    val p = Frames.decodeVideoConfig(frame.payload)
                    assertEquals(name, listOf(int(f["codec"]), int(f["width"]), int(f["height"]), str(f["parameterSets"])),
                        listOf(p.codec, p.width, p.height, p.csd.hex()))
                    Frames.encodeVideoConfig(VideoConfigPayload(int(f["codec"]), int(f["width"]), int(f["height"]), hex(str(f["parameterSets"]))))
                }
                "VIDEO_FRAME" -> {
                    val p = Frames.decodeVideoFrame(frame.payload)
                    assertEquals(name, long(f["ptsUs"]), p.ptsUs)
                    assertEquals(name, int(f["flags"]), if (p.key) 1 else 0)
                    assertEquals(name, f["accessUnit"], p.data.hex())
                    Frames.encodeVideoFrame(VideoFramePayload(long(f["ptsUs"]), int(f["flags"]) and 1 != 0, hex(str(f["accessUnit"]))))
                }
                "VIDEO_CHUNK" -> {
                    // The phone only sends chunks (through chunkVideoFrame, checked
                    // below); this reads the layout the Mac reassembles.
                    val bb = ByteBuffer.wrap(frame.payload).order(ByteOrder.BIG_ENDIAN)
                    assertEquals(name, long(f["ptsUs"]), bb.long)
                    assertEquals(name, int(f["flags"]), bb.get().toInt() and 0xFF)
                    assertEquals(name, int(f["index"]), bb.short.toInt() and 0xFFFF)
                    assertEquals(name, int(f["count"]), bb.short.toInt() and 0xFFFF)
                    assertEquals(name, f["data"], frame.payload.copyOfRange(13, frame.payload.size).hex())
                    frame.payload
                }
                "AUDIO_CONFIG" -> {
                    val p = Frames.decodeAudioConfig(frame.payload)
                    assertEquals(name, listOf(int(f["codec"]), int(f["sampleRate"]), int(f["channels"]), int(f["frameMs"]), str(f["setup"])),
                        listOf(p.codec, p.sampleRate, p.channels, p.frameMs, p.setup.hex()))
                    Frames.encodeAudioConfig(AudioConfigPayload(int(f["codec"]), int(f["sampleRate"]), int(f["channels"]), int(f["frameMs"]), hex(str(f["setup"]))))
                }
                "AUDIO_FRAME" -> {
                    val p = Frames.decodeAudioFrame(frame.payload)
                    assertEquals(name, long(f["ptsUs"]), p.ptsUs)
                    assertEquals(name, f["packet"], p.data.hex())
                    Frames.encodeAudioFrame(AudioFramePayload(long(f["ptsUs"]), hex(str(f["packet"]))))
                }
                "TOUCH" -> {
                    val expected = TouchPayload(int(f["action"]), int(f["pointerId"]), float(f["nx"]), float(f["ny"]))
                    assertEquals(name, expected, Frames.decodeTouch(frame.payload))
                    Frames.encodeTouch(expected)
                }
                "SCROLL" -> {
                    val expected = ScrollPayload(float(f["nx"]), float(f["ny"]), float(f["hscroll"]), float(f["vscroll"]))
                    assertEquals(name, expected, Frames.decodeScroll(frame.payload))
                    Frames.encodeScroll(expected)
                }
                "KEY" -> {
                    val expected = KeyPayload(int(f["action"]), int(f["keycode"]), int(f["metaState"]))
                    assertEquals(name, expected, Frames.decodeKey(frame.payload))
                    Frames.encodeKey(expected)
                }
                "HOVER" -> {
                    val expected = HoverPayload(int(f["action"]), float(f["nx"]), float(f["ny"]))
                    assertEquals(name, expected, Frames.decodeHover(frame.payload))
                    Frames.encodeHover(expected)
                }
                "MOUSE" -> {
                    val expected = MousePayload(int(f["action"]), float(f["nx"]), float(f["ny"]))
                    assertEquals(name, expected, Frames.decodeMouse(frame.payload))
                    Frames.encodeMouse(expected)
                }
                else -> {
                    assertTrue(name, PathCodec.isBulk(frame.type))
                    hex(str(f["data"]))
                }
            }
            assertEquals(name, v["wire"], Frames.encode(frame.type, stream, payload).hex())
        }
    }

    @Test
    fun framesReadBackToBack() {
        val all = objects(frames["frames"])
        val wire = all.map { hex(str(it["wire"])) }.reduce { a, b -> a + b }
        assertEquals(all.map { typeIds[it["type"]] }, readAll(wire).map { it.type })
    }

    @Test
    fun reliableRoundTripsByteForByte() {
        for (v in objects(frames["reliable"])) {
            val name = str(v["name"])
            val inner = obj(v["inner"])
            val frame = Frame(typeIds.getValue(str(inner["type"])), int(inner["stream"]), hex(str(inner["payload"])))
            assertEquals(name, v["wire"], PathCodec.encodeReliable(long(v["seq"]), frame).hex())
            val outer = readOne(hex(str(v["wire"])))
            assertEquals(name, PathCodec.TYPE_RELIABLE, outer.type)
            val decoded = PathCodec.decodeReliable(outer)
            assertEquals(name, long(v["seq"]), decoded.seq)
            assertEquals(name, frame.type, decoded.inner.type)
            assertEquals(name, frame.stream, decoded.inner.stream)
            assertArrayEquals(name, frame.payload, decoded.inner.payload)
        }
    }

    @Test
    fun ackRoundTripsByteForByte() {
        for (v in objects(frames["ack"])) {
            assertEquals(v["name"] as String, v["wire"], PathCodec.encodeAck(long(v["ack"])).hex())
            assertEquals(v["name"] as String, long(v["ack"]), PathCodec.decodeAck(readOne(hex(str(v["wire"])))))
        }
        assertEquals("0000000d3100000000000000000000002a", PathCodec.encodeAck(42).hex()) // docs/PROTOCOL.md
    }

    @Test
    fun videoFramesChunkByteForByte() {
        for (v in objects(frames["videoChunking"])) {
            val name = str(v["name"])
            val whole = Frames.encode(
                Frames.TYPE_VIDEO_FRAME, int(v["stream"]),
                Frames.encodeVideoFrame(VideoFramePayload(long(v["ptsUs"]), int(v["flags"]) and 1 != 0, hex(str(v["accessUnit"])))),
            )
            assertEquals(name, v["videoFrameWire"], whole.hex())
            val chunks = Frames.chunkVideoFrame(whole, maxBytes = int(v["maxBytes"])) ?: throw AssertionError("$name: not chunked")
            assertEquals(name, objects(v["chunks"]).map { it["wire"] }, chunks.map { it.hex() })
            assertNull(name, Frames.chunkVideoFrame(whole, maxBytes = hex(str(v["accessUnit"])).size))
        }
    }

    @Test
    fun invalidFramesAreRefused() {
        val stages = mutableSetOf<String>()
        val skipped = mutableSetOf<String>()
        for (v in objects(frames["invalidFrames"])) {
            val name = str(v["name"])
            val stage = str(v["stage"])
            stages += stage
            when (stage) {
                "read" -> assertThrows(name, ProtocolException::class.java) { readAll(hex(str(v["wire"]))) }
                "decodeReliable" -> {
                    val frame = readOne(hex(str(v["wire"])))
                    assertThrows(name, PathException::class.java) { PathCodec.decodeReliable(frame) }
                }
                "decodeAck" -> {
                    val frame = readOne(hex(str(v["wire"])))
                    assertThrows(name, PathException::class.java) { PathCodec.decodeAck(frame) }
                }
                "encodeReliable" -> {
                    val inner = obj(v["inner"])
                    val frame = Frame(typeIds.getValue(str(inner["type"])), int(inner["stream"]), hex(str(inner["payload"])))
                    assertFalse(name, PathCodec.isReliable(frame.type))
                    assertThrows(name, PathException::class.java) { PathCodec.encodeReliable(1, frame) }
                }
                "decodePayload" -> {
                    val payload = hex(str(v["payload"]))
                    val decode: ((ByteArray) -> Any)? = when (v["type"]) {
                        "TOUCH" -> Frames::decodeTouch
                        "SCROLL" -> Frames::decodeScroll
                        "KEY" -> Frames::decodeKey
                        "HOVER" -> Frames::decodeHover
                        "MOUSE" -> Frames::decodeMouse
                        "VIDEO_CONFIG" -> Frames::decodeVideoConfig
                        "VIDEO_FRAME" -> Frames::decodeVideoFrame
                        "AUDIO_CONFIG" -> Frames::decodeAudioConfig
                        "AUDIO_FRAME" -> Frames::decodeAudioFrame
                        else -> null
                    }
                    if (decode == null) skipped += str(v["type"])
                    else assertThrows(name, ProtocolException::class.java) { decode(payload) }
                }
                else -> fail("$name: unknown stage $stage")
            }
        }
        assertEquals(setOf("read", "decodeReliable", "decodeAck", "encodeReliable", "decodePayload"), stages)
        // The phone sends VIDEO_CHUNK and never reads one; the Mac's decoder refuses these.
        assertEquals(setOf("VIDEO_CHUNK"), skipped)
    }

    // ---- JSON messages -------------------------------------------------

    /** Everything wrong with one vector against the schema; empty when valid. */
    private fun problems(vector: Map<String, Any?>): List<String> {
        val msg = obj(vector["msg"])
        val dir = str(vector["dir"])
        val t = msg["t"] as? String ?: return listOf("no string t")
        val entry = Json.asObject(messages[t]) ?: return listOf("unknown t $t")
        val out = mutableListOf<String>()
        if (dir != "mac_to_phone" && dir != "phone_to_mac") out += "bad dir $dir"
        else if (entry["direction"] != "both" && entry["direction"] != dir) out += "$t travels ${entry["direction"]}, not $dir"
        val shape = Json.asObject(entry[dir]) ?: entry
        val required = strings(shape["required"])
        val allowed = required + strings(shape["optional"]) + "t"
        required.filter { it !in msg }.forEach { out += "$t lacks $it" }
        msg.keys.filter { it !in allowed }.forEach { out += "$t carries unregistered $it" }
        val codes = Json.asObject(entry["codes"])
        if (codes != null && str(codes["field"]) in msg) {
            val set = str(codes["set"])
            val value = msg[str(codes["field"])] as? String
            val prefixes = Json.asObject(schema["errorCodePrefixes"])?.get(set)?.let { strings(it) } ?: emptySet()
            if (value == null || (value !in errorCodes.getValue(set) && prefixes.none { value.startsWith(it) })) {
                out += "$t ${codes["field"]} $value is not in $set"
            }
        }
        return out
    }

    @Test
    fun jsonVectorsAreValidAndRoundTrip() {
        var count = 0
        for (file in jsonFiles) {
            for (vector in objects(load("vectors/$file")["messages"])) {
                val name = "$file/${vector["name"]}"
                assertEquals(name, emptyList<String>(), problems(vector))
                val msg = obj(vector["msg"])
                val text = Json.encode(msg)
                assertEquals(name, msg, Json.parseObject(text))
                val stream = Json.int(msg["stream"]) ?: 0
                val frame = readOne(Frames.encodeJson(stream, text))
                assertEquals(name, Frames.TYPE_JSON, frame.type)
                assertEquals(name, stream, frame.stream)
                assertEquals(name, msg, Json.parseObject(String(frame.payload, Charsets.UTF_8)))
                count++
            }
        }
        assertTrue(count > 200)
    }

    @Test
    fun validatorRefusesMistakes() {
        fun v(dir: String, vararg pairs: Pair<String, Any?>) = mapOf("name" to "x", "dir" to dir, "msg" to linkedMapOf(*pairs))
        assertEquals(emptyList<String>(), problems(v("phone_to_mac", "t" to "error", "code" to "busy")))
        listOf(
            v("phone_to_mac", "t" to "errror", "code" to "busy"),
            v("phone_to_mac", "t" to "error", "code" to "bussy"),
            v("phone_to_mac", "t" to "error"),
            v("phone_to_mac", "t" to "error", "code" to "busy", "extra" to 1L),
            v("mac_to_phone", "t" to "window.still", "stream" to 1L),
            v("phone_to_mac", "t" to "ui.type", "stream" to 1L, "seq" to 1L, "ok" to false, "code" to "gone"),
        ).forEach { assertTrue(it.toString(), problems(it).isNotEmpty()) }
    }

    @Test
    fun versionRefusalIsTheGoldenVector() {
        val vector = objects(load("vectors/handshake.json")["messages"]).single { it["name"] == "error_version" }
        assertArrayEquals(Frames.encodeJson(0, Json.encode(obj(vector["msg"]))), PathVersion.refusal())
        assertEquals(PathVersion.CURRENT, int(obj(vector["msg"])["v"]))
    }

    // ---- the phone's own names -----------------------------------------

    @Test
    fun phoneCodesAreRegistered() {
        assertTrue(errorCodes.getValue("closesSession").all { it in errorCodes.getValue("sessionError") })
        val gate = GateDecision.values().mapNotNull { it.code }.toSet()
        assertTrue(gate.isNotEmpty())
        assertTrue("$gate", errorCodes.getValue("sessionError").containsAll(gate))
        // MCP-119 / MCP-120: `locked` and `secure` refuse all three content-bearing requests.
        val common = setOf(UiCodes.NO_WINDOW, UiCodes.BUSY, UiCodes.FAILED, UiCodes.LOCKED, UiCodes.SECURE)
        assertEquals(errorCodes["uiTree"], setOf(UiCodes.NO_WINDOW, UiCodes.NO_DISPLAY, UiCodes.NOT_AVAILABLE, UiCodes.NO_A11Y, UiCodes.BUSY, UiCodes.FAILED, UiCodes.LOCKED, UiCodes.SECURE))
        assertEquals(errorCodes["uiSettle"], UiCodes.SETTLE)
        assertEquals(errorCodes["uiPress"], setOf(UiPress.GONE, UiPress.NOT_VISIBLE, UiPress.OFF_SCREEN, UiPress.COVERED, UiPress.CHANGED) + common)
        assertEquals(errorCodes["uiType"], setOf(TextEntry.NO_FIELD, TextEntry.NOT_SUPPORTED) + common)
        assertEquals(errorCodes["pageFront"], setOf(PageCodes.NO_WINDOW, PageCodes.NO_PAGE, PageCodes.BUSY, PageCodes.DISABLED, PageCodes.LOCKED, PageCodes.SCREEN_OFF, PageCodes.NOT_AVAILABLE))
        assertEquals(errorCodes["linkNavigate"], LinkNavigate.CODES) // [MCP-114]
        assertEquals(errorCodes["uiScroll"], setOf(UiScroll.GONE, UiScroll.NOT_SUPPORTED) + common) // [MCP-118]
        assertEquals(errorCodes["windowResizeAck"], ResizeOutcome.values().map { it.wire }.toSet())
    }

    /**
     * The phone's sources, scanned: a renamed `t` or code that misses the schema fails K1.
     * `server/` is split between the pure core and the app module; both halves are read.
     */
    @Test
    fun phoneSourcesNameOnlyRegisteredMessagesAndCodes() {
        val servers = listOf("android/core", "android/app")
            .map { File(root, "$it/src/main/java/app/contigua/server") }
        servers.forEach { assertTrue("$it", it.isDirectory) }
        val sources = servers.flatMap { dir -> dir.listFiles { f -> f.name.endsWith(".kt") }!!.toList() }
            .sortedBy { it.name }
        assertTrue(sources.any { it.name == "Session.kt" })
        val text = sources.joinToString("\n") { it.readText() }
        val session = sources.single { it.name == "Session.kt" }.readText()
        fun all(regex: String, source: String = text) = Regex(regex).findAll(source).map { it.groupValues[1] }.toSet()

        val sent = all("\"t\" to \"([^\"]+)\"")
        val handled = all("(?m)^\\s*\"([a-z][\\w]*\\.[\\w.]+)\" ->", session)
        assertTrue("$sent", sent.size > 40)
        assertTrue("$handled", handled.size > 50)
        assertEquals(emptySet<String>(), (sent + handled) - messages.keys)
        sent.forEach { assertTrue(it, obj(messages[it])["direction"] in setOf("phone_to_mac", "both")) }

        val sessionCodes = errorCodes.getValue("sessionError")
        val raised = all("sendError\\(\"([a-z_]+)\"") + all("FsFailure\\(\"([a-z_]+)\"") + all("\"(fs_[a-z_]+)\"")
        assertTrue("$raised", raised.size > 20)
        assertEquals(emptySet<String>(), raised - sessionCodes)
        val every = errorCodes.values.flatten().toSet()
        assertEquals(emptySet<String>(), all("\"code\" to \"([A-Za-z_]+)\"") - every)
        assertEquals(emptySet<String>(), all("\"reason\" to \"([a-z_]+)\"", session) - errorCodes.getValue("windowClosed"))
    }
}
