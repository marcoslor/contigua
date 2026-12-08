package app.contigua.server

import app.contigua.proto.Frames
import app.contigua.proto.Json
import app.contigua.proto.PathCodec
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList

/**
 * [SHARE-21] Paste from Phone over the real session: `clip.pull` is answered
 * once with `clip.pull.result` while the Mac's clipboard gate stays off, the
 * phone's clip is never written, and the log carries the kind and a size only.
 */
class ClipPullSessionTest : SessionFixture() {

    private class Images(@Volatile var image: ClipImage? = null) : ClipboardImagePort {
        override fun readImage(): ClipImage? = image
    }

    private val logs = CopyOnWriteArrayList<String>()

    @Test
    fun `SHARE-21 a text pull answers once while the gate stays off`() {
        connect(log = { logs += it })
        platform.clipText = "synthetic-pull-text"

        send(mapOf("t" to "clip.pull", "seq" to 7, "text" to true, "image" to true))
        val result = readUntil("clip.pull.result")

        assertEquals(7L, result["seq"])
        assertEquals("text", result["kind"])
        assertEquals("synthetic-pull-text", result["text"])
        assertFalse("the pull turned the background sync on", session!!.clipboardGateOn)
        assertTrue("the pull wrote the phone's clipboard", platform.clipWrites.isEmpty())
        assertTrue("the text reached the log", logs.none { it.contains("synthetic-pull-text") })
        assertTrue("$logs", logs.any { it.contains("clip pull 7: text (19 bytes)") })
    }

    @Test
    fun `SHARE-21 after a pull a later copy still stays on the phone`() {
        connect()
        platform.clipText = "synthetic-pulled"
        send(mapOf("t" to "clip.pull", "seq" to 1))
        assertEquals("text", readUntil("clip.pull.result")["kind"])

        platform.changeClip("synthetic-copied-later")
        send(mapOf("t" to "ping", "ts" to 41))
        // Nothing may precede the pong: a clip.set here is the gate opening.
        assertEquals("pong", readJson()["t"])
    }

    @Test
    fun `SHARE-21 a sensitive copy answers sensitive and nothing of it`() {
        connect(log = { logs += it })
        platform.changeClip("synthetic-password", sensitive = true)

        send(mapOf("t" to "clip.pull", "seq" to 2))
        val result = readUntil("clip.pull.result")

        assertEquals("sensitive", result["kind"])
        assertEquals(setOf("t", "seq", "kind"), result.keys)
        assertTrue("the secret reached the log", logs.none { it.contains("synthetic-password") })
    }

    @Test
    fun `SHARE-21 an empty clipboard answers none`() {
        connect(clipImages = Images())

        send(mapOf("t" to "clip.pull", "seq" to 3))
        val result = readUntil("clip.pull.result")

        assertEquals("none", result["kind"])
        assertEquals(setOf("t", "seq", "kind"), result.keys)
    }

    @Test
    fun `SHARE-21 an image pull sends the result then the bytes and their end`() {
        val bytes = ByteArray(300_000) { (it % 251).toByte() }
        connect(clipImages = Images(ClipImage(bytes, "image/png")))

        send(mapOf("t" to "clip.pull", "seq" to 4))
        val result = readUntil("clip.pull.result")
        assertEquals("image", result["kind"])
        assertEquals("image/png", result["mime"])
        assertEquals(bytes.size.toLong(), result["size"])
        val id = (result["id"] as Number).toInt()

        val received = ByteArrayOutputStream()
        var end: Map<String, Any?>? = null
        while (end == null) {
            val frame = readFrame() ?: error("closed before clip.image.end")
            val inner = if (frame.type == PathCodec.TYPE_RELIABLE) PathCodec.decodeReliable(frame).inner else frame
            when (inner.type) {
                Frames.TYPE_CLIP_DATA -> {
                    assertEquals(id, inner.stream)
                    received.write(inner.payload)
                }
                Frames.TYPE_JSON -> {
                    val message = Json.parseObject(String(inner.payload))
                    assertTrue("a clip.image.start went out: $message", message["t"] != "clip.image.start")
                    if (message["t"] == "clip.image.end") end = message
                }
            }
        }
        assertArrayEquals(bytes, received.toByteArray())
        assertEquals(id.toLong(), end!!["id"])
        assertEquals(bytes.size.toLong(), end!!["size"])
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        assertEquals(digest, end!!["sha256"])
        assertFalse(session!!.clipboardGateOn)
    }

    @Test
    fun `SHARE-21 a pull without a seq is a bad request`() {
        connect()
        send(mapOf("t" to "clip.pull"))
        assertEquals("bad_request", readUntil("error")["code"])
    }

    // ---- ⌘C in an app window (SHARE-27) --------------------------------

    /** Opens window [stream] and answers its display id. */
    private fun window(stream: Int): Int {
        open(stream, "com.example.reader")
        readUntil("window.opened")
        return platform.opens.single { it.stream == stream }.displayId
    }

    @Test
    fun `SHARE-27 a copy pull presses Ctrl+C in the window and answers the new clip`() {
        connect(log = { logs += it })
        val display = window(3)
        platform.clipText = "synthetic-before"
        platform.onKey = { key ->
            if (key.keycode == CLIP_COPY_KEYCODE && key.action == 1) platform.changeClip("synthetic-selection")
        }

        send(mapOf("t" to "clip.pull", "seq" to 11, "copy" to true, "stream" to 3))
        val result = readUntil("clip.pull.result")

        assertEquals(11L, result["seq"])
        assertEquals("text", result["kind"])
        assertEquals("synthetic-selection", result["text"])
        val copy = platform.keys.filter { it.keycode == CLIP_COPY_KEYCODE }
        assertEquals("one down and one up", listOf(0, 1), copy.map { it.action })
        assertTrue("not Ctrl+C on the window's display: $copy",
            copy.all { it.displayId == display && it.metaState == CLIP_COPY_META })
        assertFalse("the copy turned the background sync on", session!!.clipboardGateOn)
        assertTrue("the copy wrote the phone's clipboard", platform.clipWrites.isEmpty())
        assertTrue("the text reached the log", logs.none { it.contains("synthetic-selection") })
    }

    @Test
    fun `SHARE-27 a copy pull that changes nothing answers none and never sends the old clip`() {
        connect(log = { logs += it })
        window(4)
        platform.clipText = "synthetic-older-copy"

        val started = System.nanoTime()
        send(mapOf("t" to "clip.pull", "seq" to 12, "copy" to true, "stream" to 4))
        val result = readUntil("clip.pull.result")
        val waitedMs = (System.nanoTime() - started) / 1_000_000

        assertEquals("none", result["kind"])
        assertEquals(setOf("t", "seq", "kind"), result.keys)
        assertTrue("answered before the wait ran out: $waitedMs ms", waitedMs >= CLIP_COPY_WAIT_MS - 50)
        assertEquals("the key was not pressed", 2, platform.keys.count { it.keycode == CLIP_COPY_KEYCODE })
        assertTrue("$logs", logs.any { it.contains("clip pull 12: copy changed nothing") })
    }

    @Test
    fun `SHARE-27 a copy pull for a window the session lacks answers unavailable and presses nothing`() {
        connect()
        platform.clipText = "synthetic-elsewhere"

        send(mapOf("t" to "clip.pull", "seq" to 13, "copy" to true, "stream" to 9))
        val result = readUntil("clip.pull.result")

        assertEquals("unavailable", result["kind"])
        assertTrue("a key went out", platform.keys.isEmpty())
    }

    @Test
    fun `SHARE-27 a copy pull without a stream is a bad request`() {
        connect()
        send(mapOf("t" to "clip.pull", "seq" to 14, "copy" to true))
        assertEquals("bad_request", readUntil("error")["code"])
        assertTrue("a key went out", platform.keys.isEmpty())
    }
}
