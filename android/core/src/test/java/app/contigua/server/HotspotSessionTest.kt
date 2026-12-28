package app.contigua.server

import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * `phone.hotspot`, `hotspot.join` and `state.hotspot` (docs/PROTOCOL.md
 * "Personal Hotspot") over a real session: the network goes out before the
 * radio moves, the state follows the phone, and nothing is said unasked.
 */
class HotspotSessionTest {

    private lateinit var platform: FakePlatform
    private lateinit var serverSocket: ServerSocket
    private lateinit var client: Socket
    private lateinit var reader: FrameReader
    private lateinit var radio: FakeRadio
    private lateinit var control: HotspotControl
    private val logs = CopyOnWriteArrayList<String>()

    private class FakeRadio : HotspotPlatform {
        @Volatile var on: Boolean? = false
        @Volatile var network: HotspotNetwork? = HotspotNetwork("4d7920686f6d65", "correct horse")
        @Volatile var startAnswer: Boolean? = true
        @Volatile var starts = 0
        @Volatile var mobile = MobileData.READY
        @Volatile var internet: Boolean? = true
        val checks = LinkedBlockingQueue<(Boolean) -> Unit>()
        @Volatile var wifiHeld = false
        @Volatile var remembered = false
        @Volatile var recovered = false
        @Volatile var holdStop = false
        val stops = LinkedBlockingQueue<() -> Unit>()
        val pending = LinkedBlockingQueue<(Boolean) -> Unit>()
        private val listeners = CopyOnWriteArrayList<(Boolean) -> Unit>()

        override fun saved() = network
        override fun isOn() = on
        override fun start(done: (Boolean) -> Unit) {
            starts++
            val ok = startAnswer ?: return run { pending.add(done) }
            if (ok) set(true)
            done(ok)
        }
        override fun stop(done: () -> Unit) {
            if (on != false) set(false)
            if (holdStop) stops.add(done) else done()
        }
        @Volatile var wifiUp = true
        override fun sharesWifi() = wifiUp
        override fun onWifi() = wifiUp && !wifiHeld
        override fun mobileData() = mobile
        override fun checkInternet(done: (Boolean) -> Unit) { internet?.let(done) ?: checks.add(done) }
        override fun wifiOff(): Boolean { wifiHeld = true; return true }
        override fun wifiBack() { wifiHeld = false }
        override fun remember(held: Boolean) { remembered = held }
        override fun recover() { recovered = true }
        override fun listen(onChange: (Boolean) -> Unit): AutoCloseable {
            listeners.add(onChange)
            onChange(on == true)
            return AutoCloseable { listeners.remove(onChange) }
        }

        fun set(next: Boolean) {
            on = next
            listeners.forEach { it(next) }
        }
    }

    @Before
    fun setUp() {
        platform = FakePlatform()
        radio = FakeRadio()
        control = HotspotControl(radio, { true }, { logs.add(it) })
    }

    @After
    fun tearDown() {
        control.close()
        runCatching { client.close() }
        runCatching { serverSocket.close() }
    }

    private fun connect(withHotspot: Boolean = true) {
        if (withHotspot) platform.deviceState = platform.deviceState.copy(hotspot = control.status())
        serverSocket = ServerSocket(0)
        val accept = Thread {
            val socket = serverSocket.accept()
            socket.tcpNoDelay = true
            val session = Session(
                socket = socket,
                display = platform,
                catalog = platform,
                launcher = platform,
                injector = platform,
                power = platform,
                device = platform,
                store = platform,
                callback = platform,
                clipboard = platform,
                now = { 1_000L },
                log = { message -> logs.add(message) },
                handshakeTimeoutMs = 3_000,
                pairDecisionTimeoutMs = 30_000,
                autoApprovePairing = true,
                tlsView = TlsV2Fixture.view,
                gateProvider = { GateSettings(true, true) },
                hotspot = if (withHotspot) control else null,
            )
            session.run()
        }
        accept.isDaemon = true
        accept.start()
        client = Socket("127.0.0.1", serverSocket.localPort)
        client.soTimeout = 5_000
        reader = FrameReader(client.getInputStream())
    }

    private fun send(obj: Map<String, Any?>) {
        val out = client.getOutputStream()
        out.write(Frames.encodeJson(0, Json.encode(obj)))
        out.flush()
    }

    private fun readJson(): Map<String, Any?> {
        val frame = readPathFrame(reader) ?: error("connection closed; logs: $logs")
        return pathJson(frame)
    }

    private fun readUntil(t: String): Map<String, Any?> {
        repeat(60) {
            val message = readJson()
            if (message["t"] == t) return message
        }
        error("never received '$t'; logs: $logs")
    }

    private fun authenticate(): Map<String, Any?> {
        send(mapOf("t" to "hello", "v" to 4, "path" to "a1b2c3d4", "clientId" to "c1", "name" to "Mac", "pair" to true))
        send(mapOf("t" to "pair.request"))
        readUntil("pair.commit")
        send(mapOf("t" to "pair.nonce", "n" to "0".repeat(32)))
        readUntil("welcome")
        return readUntil("state")
    }

    private fun hotspot(on: Any?, share: String? = "wifi") =
        send(mapOf("t" to "phone.hotspot", "on" to on, "share" to share))

    /** The next `state` whose hotspot is [value]; other state changes may come between. */
    private fun awaitHotspot(value: String) {
        repeat(10) { if (readUntil("state")["hotspot"] == value) return }
        error("no state with hotspot $value")
    }

    private fun awaitShare(value: String): Map<String, Any?> {
        repeat(10) { readUntil("state").let { if (it["hotspotShare"] == value) return it } }
        error("no state with share $value")
    }

    @Test
    fun `CTRL-19 on sends the saved network, then the state says on`() {
        connect()
        assertEquals("off", authenticate()["hotspot"])
        hotspot(true)
        val join = readUntil("hotspot.join")
        assertEquals("4d7920686f6d65", join["ssid"])
        assertEquals("correct horse", join["passphrase"])
        awaitHotspot("on")
        assertEquals(1, radio.starts)
        hotspot(false)
        awaitHotspot("off")
    }

    @Test
    fun `CTRL-19 the network goes out even when the phone never answers the start`() {
        radio.startAnswer = null
        connect()
        authenticate()
        hotspot(true)
        readUntil("hotspot.join")
    }

    @Test
    fun `CTRL-27 on again while it is stopping starts once the radio is down`() {
        // Seen on the emulator: the platform fails a start sent before that.
        radio.startAnswer = null
        radio.holdStop = true
        connect()
        authenticate()
        hotspot(true)
        readUntil("hotspot.join")
        hotspot(false)
        hotspot(true, "mobile")
        // The session has read the request, so the radio's answer comes after it.
        send(mapOf("t" to "ping", "ts" to 1))
        readUntil("pong")
        val first = checkNotNull(radio.pending.poll(5, TimeUnit.SECONDS))
        val stopped = checkNotNull(radio.stops.poll(5, TimeUnit.SECONDS))
        assertEquals("no start while the radio is stopping", 1, radio.starts)
        // The cancelled start fails late; it is not the next one's answer.
        first(false)
        stopped()
        // [CTRL-30] The check, and so the network, wait for the radio.
        readUntil("hotspot.join")
        val second = checkNotNull(radio.pending.poll(5, TimeUnit.SECONDS))
        assertTrue("[CTRL-26] mobile data has the Wi-Fi off", radio.wifiHeld)
        radio.set(true)
        second(true)
        awaitHotspot("on")
        assertFalse(logs.toString(), logs.any { it.contains("-> off") })
        radio.holdStop = false
    }

    @Test
    fun `CTRL-26 mobile data switches the Wi-Fi off and gives it back`() {
        connect()
        assertEquals(listOf("wifi", "mobile"), authenticate()["hotspotShares"])
        hotspot(true, "mobile")
        assertEquals("mobile", awaitShare("mobile")["hotspotShare"])
        assertTrue(radio.wifiHeld)
        assertTrue("written down for a service that dies", radio.remembered)
        hotspot(true, "wifi")
        awaitShare("wifi")
        assertFalse("[CTRL-26] a change of mind keeps the hotspot up", radio.wifiHeld)
        assertEquals(1, radio.starts)
        hotspot(true, "mobile")
        awaitShare("mobile")
        hotspot(false)
        awaitHotspot("off")
        control.close()
        assertFalse(radio.wifiHeld)
        assertFalse(radio.remembered)
    }

    @Test
    fun `CTRL-26 a share this phone cannot do is refused and changes nothing`() {
        radio.mobile = MobileData.OFF
        connect()
        val state = authenticate()
        assertEquals("[CTRL-29]", listOf("wifi"), state["hotspotShares"])
        assertEquals("[CTRL-29]", "off", state["hotspotMobile"])
        hotspot(true, "mobile")
        assertEquals("hotspot_failed", readUntil("error")["code"])
        hotspot(true, "satellite")
        assertEquals("bad_request", readUntil("error")["code"])
        assertEquals(0, radio.starts)
        assertFalse(radio.wifiHeld)
    }

    @Test
    fun `CTRL-30 mobile data with no internet changes nothing and sends no password`() {
        radio.internet = false
        connect()
        assertFalse(authenticate().containsKey("hotspotMobile"))
        hotspot(true, "mobile")
        repeat(60) {
            val message = readJson()
            assertFalse("the network went out", message["t"] == "hotspot.join")
            if (message["t"] == "error") {
                assertEquals("hotspot_no_internet", message["code"])
                assertEquals(0, radio.starts)
                assertFalse(radio.wifiHeld)
                return
            }
        }
        error("no answer")
    }

    @Test
    fun `CTRL-30 a check that was taken back does not start a hotspot when it answers`() {
        radio.internet = null
        connect()
        authenticate()
        hotspot(true, "mobile")
        val late = checkNotNull(radio.checks.poll(5, TimeUnit.SECONDS))
        hotspot(true, "wifi")
        readUntil("hotspot.join")
        awaitShare("wifi")
        late(true)
        hotspot(false)
        awaitHotspot("off")
        assertFalse(logs.toString(), logs.any { it.contains("mobile") })
        assertFalse(radio.wifiHeld)
    }

    @Test
    fun `CTRL-26 the service undoes what a dead one left before it does anything`() {
        connect()
        authenticate()
        hotspot(true)
        awaitHotspot("on")
        assertTrue(radio.recovered)
    }

    @Test
    fun `CTRL-19 an open hotspot carries no passphrase`() {
        radio.network = HotspotNetwork("6f70656e", null)
        connect()
        authenticate()
        hotspot(true)
        assertFalse(readUntil("hotspot.join").containsKey("passphrase"))
    }

    @Test
    fun `CTRL-19 a hotspot the person started is joined, not started again`() {
        radio.on = true
        connect()
        val state = authenticate()
        assertEquals("on", state["hotspot"])
        assertEquals("[CTRL-21] the same report whoever turned it on", "wifi", state["hotspotShare"])
        hotspot(true, "wifi")
        readUntil("hotspot.join")
        assertEquals(0, radio.starts)
        assertFalse("[CTRL-26] nor is its Wi-Fi touched", radio.wifiHeld)
    }

    @Test
    fun `CTRL-26 the person's own hotspot can share mobile data instead, and the Wi-Fi comes back after it`() {
        radio.on = true
        connect()
        authenticate()
        hotspot(true, "mobile")
        readUntil("hotspot.join")
        awaitShare("mobile")
        assertEquals(0, radio.starts)
        assertTrue(radio.wifiHeld)
        hotspot(true, "wifi")
        awaitShare("wifi")
        assertFalse(radio.wifiHeld)
        assertEquals("still the person's, still on", true, radio.on)
        hotspot(true, "mobile")
        awaitShare("mobile")
        control.close()
        assertFalse("[CTRL-20] the Wi-Fi comes back", radio.wifiHeld)
        assertEquals("[CTRL-20] the hotspot stays", true, radio.on)
    }

    @Test
    fun `CTRL-21 with no Wi-Fi the hotspot shares mobile data and Wi-Fi is not on offer`() {
        radio.on = true
        radio.wifiUp = false
        connect()
        val state = authenticate()
        assertEquals("mobile", state["hotspotShare"])
        assertEquals(listOf("mobile"), state["hotspotShares"])
        hotspot(true, "wifi")
        assertEquals("hotspot_failed", readUntil("error")["code"])
    }

    @Test
    fun `CTRL-19 a refused start and an unreadable network answer hotspot_failed`() {
        radio.startAnswer = false
        connect()
        authenticate()
        hotspot(true)
        assertEquals("hotspot_failed", readUntil("error")["code"])
        radio.network = null
        hotspot(true)
        assertEquals("hotspot_failed", readUntil("error")["code"])
        assertEquals(1, radio.starts)
    }

    @Test
    fun `CTRL-18 a phone with no hotspot omits the state and refuses the command`() {
        radio.on = null
        connect()
        assertNull(authenticate()["hotspot"])
        hotspot(true)
        assertEquals("unsupported", readUntil("error")["code"])
    }

    @Test
    fun `CTRL-19 a request without a boolean is a bad request`() {
        connect()
        authenticate()
        hotspot("yes")
        assertEquals("bad_request", readUntil("error")["code"])
        assertEquals(0, radio.starts)
    }

    @Test
    fun `CTRL-21 a change on the phone arrives as the next state`() {
        connect()
        authenticate()
        radio.set(true)
        awaitHotspot("on")
    }

    @Test
    fun `CTRL-20 closing the service stops what Contigua started`() {
        connect()
        authenticate()
        hotspot(true)
        awaitHotspot("on")
        control.close()
        assertEquals(false, radio.on)
    }

    @Test
    fun `CTRL-22 no log line carries the name or the password`() {
        connect()
        authenticate()
        hotspot(true)
        awaitHotspot("on")
        assertTrue(logs.any { it.startsWith("hotspot:") })
        assertFalse(logs.any { it.contains("correct horse") || it.contains("4d7920686f6d65") || it.contains("My home") })
    }
}
