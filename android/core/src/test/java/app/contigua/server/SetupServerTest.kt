package app.contigua.server

import app.contigua.e2ee.IdentityPin
import app.contigua.e2ee.PairingCodeV2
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
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLSocket

/**
 * [PAIR-39], [PAIR-40]: the app's own listener over real TLS: it pairs with the
 * same exchange as the shell service, says what setup needs, and does nothing else.
 */
class SetupServerTest {

    private val phone = TestTls.generate("Contigua Phone (setup)")
    private val macIdentity = TestTls.generate("Contigua Mac (setup)")
    private val macFp = IdentityPin.of(macIdentity.certPem)!!
    private val phoneFp = IdentityPin.of(phone.certPem)!!
    private val exported = ByteArray(32) { it.toByte() }

    @Volatile private var gates = GateSettings(allowConnections = true, allowPairings = true)
    @Volatile private var needs = SetupNeeds.SHIZUKU_STOPPED

    private val prompts = LinkedBlockingQueue<Pair<String, String>>()
    private val ended = LinkedBlockingQueue<String>()
    private val paired = CopyOnWriteArrayList<PairedClient>()
    private val pairing = LinkedBlockingQueue<Boolean>()

    private val callback = object : DeckCallback {
        override fun onPairingRequest(requestId: String, macName: String, code: String) {
            prompts.add(requestId to code)
        }

        override fun onPairingEnded(requestId: String) {
            ended.add(requestId)
        }

        override fun onPaired(clientId: String, name: String, keyHex: String) {
            paired.add(PairedClient(clientId, name, keyHex))
        }

        override fun onSessionChanged(connected: Boolean, clientId: String?, macName: String?, windows: Int) =
            throw AssertionError("a setup session is not a connected Mac")
    }

    /** Runs once, while a `setup` is on its way out. */
    private val whileSending = AtomicReference<(() -> Unit)?>(null)

    private val server = SetupServer(
        device = {
            whileSending.getAndSet(null)?.invoke()
            SetupDevice("0123456789abcdef", "Phone", "Model")
        },
        gates = { gates },
        needs = { needs },
        callback = callback,
        pairingChanged = { pairing.add(it) },
        exporter = { exported },
    )
    private var port = 0
    private val macs = mutableListOf<Mac>()

    @Before
    fun listen() {
        push()
        port = server.start()
    }

    @After
    fun stop() {
        macs.forEach { runCatching { it.socket.close() } }
        server.stop()
    }

    private fun push(vararg clients: PairedClient, identity: TestTls.Identity = phone) = server.push(
        AppLink.Event.AppPushed(IdentityPin.of(identity.certPem)!!, identity.certPem, identity.keyP8, clients.toList()),
    )

    private inner class Mac(identity: TestTls.Identity = macIdentity) {
        val socket: SSLSocket = TestTls.clientSocket(identity, phone.certPem, "127.0.0.1", port).also { macs.add(this) }
        private val reader = FrameReader(socket.getInputStream())

        fun send(vararg fields: Pair<String, Any?>): Mac = apply {
            socket.getOutputStream().write(Frames.encodeJson(0, Json.encode(mapOf(*fields))))
            socket.getOutputStream().flush()
        }

        fun hello(pair: Boolean = false, clientId: String = "c1"): Mac = send(
            "t" to "hello", "v" to 4, "path" to "a1b2c3d4", "clientId" to clientId, "name" to "MacBook",
            *(if (pair) arrayOf("pair" to true) else emptyArray()),
        )

        fun read(): Map<String, Any?>? =
            reader.readFrame()?.let { Json.parseObject(String(it.payload, Charsets.UTF_8)) }

        fun expect(type: String): Map<String, Any?> {
            val message = read()
            assertEquals(type, message?.get("t"))
            return message!!
        }

        fun expectError(code: String) {
            assertEquals(code, expect("error")["code"])
            expectClosed()
        }

        fun expectClosed() = assertNull(runCatching { read() }.getOrNull())

        /** Runs the exchange up to the prompt; the code is the one this Mac would show. */
        fun askToPair(): Pair<String, String> {
            hello(pair = true).send("t" to "pair.request")
            val commit = expect("pair.commit")["c"]
            val nonce = ByteArray(16) { 7 }
            send("t" to "pair.nonce", "n" to PairingCodeV2.hex(nonce))
            val phoneNonce = hexToBytes(expect("pair.reveal")["n"] as String)
            assertEquals(commit, PairingCodeV2.hex(PairingCodeV2.commit(phoneNonce, hexToBytes(phoneFp), hexToBytes(macFp))))
            val mine = PairingCodeV2.codeHex(
                PairingCodeV2.code(exported, hexToBytes(macFp), hexToBytes(phoneFp), nonce, phoneNonce),
            )
            val prompt = prompts.poll(3, TimeUnit.SECONDS)!!
            assertEquals("both screens show one code", mine, prompt.second)
            return prompt
        }
    }

    private fun known() = PairedClient("c1", "MacBook", macFp)

    @Test
    fun `PAIR-39 a new Mac pairs with the same exchange and is told what setup needs`() {
        val mac = Mac()
        val (request, _) = mac.askToPair()
        assertEquals("the shell service waits from here", true, pairing.poll(3, TimeUnit.SECONDS))
        assertNull("still open while a person decides", pairing.poll(300, TimeUnit.MILLISECONDS))

        server.respondPairing(request, true)

        val ok = mac.expect("pair.ok")
        assertEquals(phoneFp, ok["phoneFP"])
        assertEquals(macFp, ok["macFP"])
        val setup = mac.expect("setup")
        assertEquals("shizuku_stopped", setup["needs"])
        assertEquals(mapOf("id" to "0123456789abcdef", "name" to "Phone", "model" to "Model"), setup["device"])
        assertEquals(listOf(known()), paired)
        assertEquals("the Mac is pinned before the app stores it", listOf(known()), server.snapshot())
        assertEquals("over only once both frames are out", false, pairing.poll(3, TimeUnit.SECONDS))
    }

    @Test
    fun `PAIR-40 a paired Mac hears each change once and nothing in between`() {
        push(known())
        val mac = Mac().hello()
        assertEquals("shizuku_stopped", mac.expect("setup")["needs"])

        server.needsChanged()
        needs = SetupNeeds.SHIZUKU_PERMISSION
        server.needsChanged()
        server.needsChanged()
        assertEquals("shizuku_permission", mac.expect("setup")["needs"])
        needs = SetupNeeds.STARTING
        server.needsChanged()
        assertEquals("starting", mac.expect("setup")["needs"])
        assertTrue("a pairing nobody started", pairing.isEmpty())
    }

    @Test
    fun `PAIR-39 every message of a whole session ends a setup session`() {
        push(known())
        for (type in listOf("apps.list", "window.open", "text", "clip.set", "fs.list", "ping", "pair.request", "hello")) {
            val mac = Mac().hello()
            mac.expect("setup")
            mac.send("t" to type)
            mac.expectError("protocol")
        }
        // Input travels as binary frames, not as JSON.
        val mac = Mac().hello()
        mac.expect("setup")
        mac.socket.getOutputStream().write(byteArrayOf(0, 0, 0, 5, 0x10, 0, 0, 0, 1))
        mac.expectError("protocol")
    }

    @Test
    fun `PAIR-39 the hello is judged by the shell service's rules`() {
        Mac().hello().expectError("not_paired")
        push(known().copy(macFpHex = "ab".repeat(32)))
        Mac().hello().expectError("bad_pin")
        gates = GateSettings(allowConnections = true, allowPairings = false)
        Mac().hello(pair = true, clientId = "other").expectError("pairing_off")
        Mac().hello(clientId = "other").expectClosed()
        push(known())
        gates = GateSettings(allowConnections = false, allowPairings = true)
        Mac().expectError("connections_off")
    }

    @Test
    fun `PAIR-39 a denied prompt closes the pairing and the cooldown outlives the listener`() {
        val mac = Mac()
        val (request, _) = mac.askToPair()
        server.respondPairing(request, false)
        mac.expectError("pair_denied")
        assertEquals(true, pairing.poll(3, TimeUnit.SECONDS))
        assertEquals(false, pairing.poll(3, TimeUnit.SECONDS))
        assertTrue(paired.isEmpty())

        server.stop()
        port = server.start()
        Mac().hello(pair = true).send("t" to "pair.request").expectError("pair_cooldown")
        assertNull("a refused request holds nothing up", pairing.poll(300, TimeUnit.MILLISECONDS))
    }

    @Test
    fun `PAIR-39 a Mac that leaves mid-prompt takes the prompt with it`() {
        val mac = Mac()
        val (request, _) = mac.askToPair()
        mac.socket.close()
        assertEquals(request, ended.poll(3, TimeUnit.SECONDS))
        assertEquals(true, pairing.poll(3, TimeUnit.SECONDS))
        assertEquals(false, pairing.poll(3, TimeUnit.SECONDS))
    }

    @Test
    fun `PAIR-39 turning pairings off refuses the Mac at the prompt`() {
        val mac = Mac()
        mac.askToPair()
        gates = GateSettings(allowConnections = true, allowPairings = false)
        server.applyGates()
        mac.expectError("pairing_off")
        assertFalse(ended.poll(3, TimeUnit.SECONDS).isNullOrEmpty())
    }

    @Test
    fun `PAIR-39 turning connections off ends a waiting Mac by name`() {
        push(known())
        val mac = Mac().hello()
        mac.expect("setup")
        gates = GateSettings(allowConnections = false, allowPairings = true)
        server.applyGates()
        mac.expectError("connections_off")
    }

    @Test
    fun `PAIR-30 a Mac forgotten during setup is told, and so is everyone on forget all`() {
        push(known())
        val one = Mac().hello()
        one.expect("setup")
        push()
        one.expectError("forgotten")

        push(known())
        val all = Mac().hello()
        all.expect("setup")
        push(identity = TestTls.generate("Contigua Phone (rotated)"))
        all.expectError("forgotten")
    }

    @Test
    fun `PAIR-30 a Mac forgotten while its setup goes out is told too`() {
        push(known())
        whileSending.set {
            // From another thread, as the app does; it may have to wait for this very frame.
            Thread { push() }.apply { start() }.join(300)
        }
        val mac = Mac().hello()
        mac.expect("setup")
        mac.expectError("forgotten")
    }

    @Test
    fun `PAIR-39 stopping ends the session and frees the port`() {
        push(known())
        val mac = Mac().hello()
        mac.expect("setup")
        server.stop()
        mac.expectClosed()
        assertTrue("nothing listens any more", runCatching { Mac() }.isFailure)
        // The old listener's own end must not reach the machine as a pairing's.
        assertTrue(pairing.isEmpty())
    }

    @Test
    fun `PAIR-40 the first thing in the way is the one that is named`() {
        fun of(installed: Boolean, running: Boolean, granted: Boolean, failed: Boolean) =
            SetupNeeds.of(installed, running, granted, failed).token
        assertEquals("shizuku_missing", of(installed = false, running = false, granted = false, failed = false))
        assertEquals("shizuku_stopped", of(installed = true, running = false, granted = true, failed = true))
        assertEquals("shizuku_permission", of(installed = true, running = true, granted = false, failed = true))
        assertEquals("shell_failed", of(installed = true, running = true, granted = true, failed = true))
        assertEquals("starting", of(installed = true, running = true, granted = true, failed = false))
        // A live binder is Shizuku, whatever the package query says.
        assertEquals("starting", of(installed = false, running = true, granted = true, failed = false))
    }
}
