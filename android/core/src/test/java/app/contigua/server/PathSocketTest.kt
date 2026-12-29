package app.contigua.server

import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** PATH-56: a session over a connection the app made, with no TCP socket and no TLS under it. */
class PathSocketTest {

    /** One direction in memory: a few KiB, so a reader that stops holds the writer. */
    private class Pipe(private val room: Int = 4 * 1024) {
        private val lock = Object()
        private val bytes = ArrayDeque<Byte>()
        private var closed = false

        fun read(b: ByteArray, off: Int, len: Int, timeoutMs: Int): Int = synchronized(lock) {
            val end = System.nanoTime() + timeoutMs * 1_000_000L
            while (bytes.isEmpty()) {
                if (closed) return -1
                val left = if (timeoutMs == 0) 0 else (end - System.nanoTime()) / 1_000_000
                if (timeoutMs != 0 && left <= 0) throw SocketTimeoutException("nothing yet")
                lock.wait(left)
            }
            val n = minOf(len, bytes.size)
            for (i in 0 until n) b[off + i] = bytes.removeFirst()
            lock.notifyAll()
            n
        }

        fun write(b: ByteArray, off: Int, len: Int) = synchronized(lock) {
            for (i in 0 until len) {
                while (!closed && bytes.size >= room) lock.wait()
                if (closed) throw IOException("closed")
                bytes.addLast(b[off + i])
                lock.notifyAll()
            }
        }

        fun close() = synchronized(lock) {
            closed = true
            lock.notifyAll()
        }
    }

    private class End(private val from: Pipe, private val to: Pipe) : PathIo {
        override fun read(buffer: ByteArray, offset: Int, length: Int, timeoutMs: Int) =
            from.read(buffer, offset, length, timeoutMs)
        override fun write(buffer: ByteArray, offset: Int, length: Int) = to.write(buffer, offset, length)
        override fun close() {
            from.close()
            to.close()
        }
    }

    /** The browser's side of one handed-over connection. */
    private class Browser(fpHex: String) {
        private val up = Pipe()
        private val down = Pipe()
        val phoneSide = PathSocket(End(up, down), fpHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray(), null)
        val socket = PathSocket(End(down, up), ByteArray(0), null).apply { soTimeout = 3_000 }
        private val reader = FrameReader(socket.getInputStream())

        fun send(obj: Map<String, Any?>) = socket.getOutputStream().write(Frames.encodeJson(0, Json.encode(obj)))

        fun hello(path: String = "a1b2c3d4", join: String? = null, more: Map<String, Any?> = emptyMap()) = send(
            linkedMapOf<String, Any?>("t" to "hello", "v" to 4, "path" to path, "clientId" to "c1", "name" to "Chrome")
                .apply { if (join != null) put("join", join) } + more,
        )

        /** The next JSON message, or null once the phone closed. */
        fun next(): Map<String, Any?>? {
            while (true) {
                val frame = readPathFrame(reader) ?: return null
                if (frame.type == Frames.TYPE_JSON || frame.type == app.contigua.proto.PathCodec.TYPE_RELIABLE) return pathJson(frame)
            }
        }

        fun until(t: String): Map<String, Any?> {
            while (true) {
                val message = next() ?: error("closed before $t")
                if (message["t"] == t) return message
            }
        }
    }

    private val platform = FakePlatform().apply { clients.add(PairedClient("c1", "Chrome", TlsV2Fixture.MAC_FP_HEX)) }
    private var gates = GateSettings(true, true)
    private val server = Server(
        { socket, plain, hello ->
            Session(
                socket = socket, plainSocket = plain, display = platform, catalog = platform, launcher = platform,
                injector = platform, power = platform, device = platform, store = platform, callback = platform,
                handshakeTimeoutMs = 3_000, preReadHello = hello, gateProvider = { gates },
                tlsView = Session.TlsView.from(socket) { fail("no TLS here"); null },
            )
        },
        gateProvider = { gates },
        pinnedPeerFpsProvider = { listOf(TlsV2Fixture.MAC_FP_HEX) },
    ).apply { start() }

    @After
    fun stop() = server.stop()

    private fun connect(fpHex: String = TlsV2Fixture.MAC_FP_HEX) = Browser(fpHex).also { server.handOver(it.phoneSide) }

    @Test
    fun `PATH-56 a paired browser gets a session and opens an app`() {
        val browser = connect()
        browser.hello()
        assertEquals("welcome", browser.next()?.get("t"))
        browser.send(mapOf("t" to "ping", "ts" to 7))
        assertEquals(7L, browser.until("pong")["ts"])
        browser.send(mapOf("t" to "window.open", "stream" to 1, "w" to 640, "h" to 480, "dpi" to 160, "pkg" to "com.example"))
        assertEquals(1L, browser.until("window.opened")["stream"])
    }

    @Test
    fun `PATH-56 a second connection joins the same session`() {
        val first = connect()
        first.hello()
        val session = first.next()?.get("session") as String
        val second = connect()
        second.hello(path = "b2c3d4e5", join = session)
        assertEquals(session, second.next()?.get("session"))
        assertEquals(1, server.liveSessions().size)
    }

    @Test
    fun `PATH-56 connections off answers a paired browser and says nothing to another`() {
        gates = GateSettings(false, true)
        assertEquals("connections_off", connect().next()?.get("code"))
        assertNull(connect("ab".repeat(32)).next())
    }

    @Test
    fun `PATH-56 forgetting the browser cuts it while the session waits in a read`() {
        val browser = connect()
        browser.hello()
        assertEquals("welcome", browser.next()?.get("t"))
        val ended = CountDownLatch(1)
        thread(isDaemon = true) {
            browser.socket.soTimeout = 0
            while (browser.next() != null) Unit
            ended.countDown()
        }
        server.dropMacs(setOf(TlsV2Fixture.MAC_FP_HEX))
        assertTrue(ended.await(3, TimeUnit.SECONDS))
    }

    @Test
    fun `PATH-56 a listener that stopped takes nothing`() {
        server.stop()
        assertNull(connect().next())
    }

    @Test
    fun `PATH-56 a read that times out loses no byte`() {
        val there = Pipe()
        val back = Pipe()
        val phone = PathSocket(End(there, back), ByteArray(32), null).apply { soTimeout = 30 }
        try {
            phone.getInputStream().read()
            fail("no byte was there")
        } catch (_: SocketTimeoutException) {
        }
        there.write(byteArrayOf(1, 2, -1), 0, 3)
        assertArrayEquals(byteArrayOf(1, 2, -1), phone.getInputStream().readNBytes(3))
    }

    @Test
    fun `PATH-56 a peer that stops reading holds the writer until the close`() {
        val back = Pipe(room = 8)
        val phone = PathSocket(End(Pipe(), back), ByteArray(32), null)
        val threw = CountDownLatch(1)
        thread(isDaemon = true) {
            try {
                phone.getOutputStream().write(ByteArray(64))
            } catch (_: IOException) {
                threw.countDown()
            }
        }
        assertEquals(false, threw.await(100, TimeUnit.MILLISECONDS))
        phone.close()
        assertTrue(threw.await(3, TimeUnit.SECONDS))
    }

    @Test
    fun `PATH-56 a pairing reads the peer and its code from the connection`() {
        val shared = ByteArray(32) { it.toByte() }
        val view = Session.TlsView.from(PathSocket(End(Pipe(), Pipe()), ByteArray(32) { 9 }, shared)) { null }
        assertArrayEquals(ByteArray(32) { 9 }, view.peerFingerprint())
        assertArrayEquals(shared, view.exporter())
    }

    @Test
    fun `WEB-13 a browser that forgets the phone is forgotten by its pin`() {
        val browser = connect()
        browser.hello()
        assertEquals("welcome", browser.next()?.get("t"))
        browser.send(mapOf("t" to "web.forget"))
        browser.send(mapOf("t" to "ping", "ts" to 7))
        browser.until("pong")
        assertEquals(listOf(TlsV2Fixture.MAC_FP_HEX to false), platform.forgets.toList())
    }

    @Test
    fun `WEB-14 a temporary browser is marked at once and forgotten when its session ends`() {
        val browser = connect()
        browser.hello(more = mapOf("client" to "web", "temporary" to true))
        assertEquals("welcome", browser.next()?.get("t"))
        assertEquals(TlsV2Fixture.MAC_FP_HEX to true, platform.forgets.poll(5, TimeUnit.SECONDS))
        assertTrue(platform.forgets.isEmpty())
        server.dropSessions()
        assertEquals(TlsV2Fixture.MAC_FP_HEX to false, platform.forgets.poll(5, TimeUnit.SECONDS))
    }

    @Test
    fun `WEB-14 a browser that stays is not forgotten`() {
        val browser = connect()
        browser.hello(more = mapOf("client" to "web"))
        assertEquals("welcome", browser.next()?.get("t"))
        server.dropSessions()
        assertTrue(platform.sessionEnded.await(5, TimeUnit.SECONDS))
        assertTrue(platform.forgets.isEmpty())
    }
}
