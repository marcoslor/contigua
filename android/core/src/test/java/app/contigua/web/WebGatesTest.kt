package app.contigua.web

import app.contigua.proto.Crypto
import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import app.contigua.server.PathIo
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.net.ServerSocket
import java.net.Socket
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** The gate around a stand-in library: what reaches it, what reaches the phone server, and what a browser hears. */
class WebGatesTest {
    private fun identity(): WebIdentity = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
        .generateKeyPair().let { WebIdentity(it.private, it.public as ECPublicKey) }

    private val phone = identity()
    private val phoneEnd = ByteArray(32) { 0xF0.toByte() }
    private val browserEnd = ByteArray(32) { 0xB1.toByte() }
    private val ends = WebEnds(browserEnd, phoneEnd)

    /** One connection as the browser sees it. */
    private inner class Peer(val offer: String, val events: RtcEvents) : RtcPeer {
        val sent = LinkedBlockingQueue<Pair<Int, ByteArray>>()
        val closed = AtomicBoolean()
        val gone = CountDownLatch(1)
        val room = LinkedBlockingQueue<Unit>()
        @Volatile var full = false

        fun describe() = events.described(
            "a=ice-ufrag:aB3+\r\na=ice-pwd:${"p".repeat(22)}\r\na=fingerprint:sha-256 ${phoneEnd.joinToString(":") { "%02X".format(it) }}\r\n" +
                "a=candidate:1 1 UDP 100 192.168.1.5 4000 typ host\r\na=candidate:2 1 UDP 90 10.1.1.1 4000 typ host\r\n",
        )

        fun say(message: Map<String, Any?>) = events.data(WebGates.CTL, Frames.encodeJson(0, Json.encode(message)))
        fun prove(who: WebIdentity, receiver: ByteArray?) = say(
            mapOf("t" to "web.auth", "point" to Crypto.toHex(who.point), "sig" to Crypto.toHex(who.sign(WebProof.signed(WebProof.BROWSER, ends, receiver)))),
        )

        fun hears(): Map<String, Any?>? = sent.poll(5, TimeUnit.SECONDS)?.let { (channel, bytes) ->
            assertEquals(WebGates.CTL, channel)
            Json.parseObject(String(FrameReader(ByteArrayInputStream(bytes)).readFrame()!!.payload))
        }

        override fun drained(below: Int): Boolean {
            if (full) room.take()
            return !closed.get()
        }
        override fun send(channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean =
            sent.add(channel to bytes.copyOfRange(offset, offset + length))
        override fun remoteAddress(): ByteArray = byteArrayOf(192.toByte(), 168.toByte(), 1, 9)
        override fun close() {
            closed.set(true)
            gone.countDown()
        }
    }

    /** What the phone server got: its own end of the pair. */
    private class HandedOver(val fingerprint: ByteArray, val exporter: ByteArray?, val end: Socket)

    private inner class Host : WebHost {
        val peers = LinkedBlockingQueue<Peer>()
        val loaded = AtomicInteger()
        var paired = listOf<PairedBrowser>()
        var local = true
        var serving = true
        val handed = LinkedBlockingQueue<HandedOver>()
        val ends = LinkedBlockingQueue<InviteEnd>()
        val lines = LinkedBlockingQueue<String>()
        override val library: RtcLibrary by lazy {
            loaded.incrementAndGet()
            object : RtcLibrary {
                override fun answer(offer: String, events: RtcEvents): RtcPeer = Peer(offer, events).also(peers::add)
            }
        }
        override fun identity() = phone
        override fun phoneId() = ID
        override fun browsers() = paired
        override fun isOwn(address: String) = address.startsWith("192.168.")
        override fun isLocal(address: ByteArray) = local
        override fun handOver(fingerprint: ByteArray, exporter: ByteArray?): PathIo? {
            if (!serving) return null
            val (mine, theirs) = pair()
            handed.add(HandedOver(fingerprint, exporter, theirs))
            return SocketIo(mine)
        }
        override fun invitation(end: InviteEnd) { ends.add(end) }
        override fun log(line: String) { lines.add(line) }
        fun peer(): Peer = peers.poll(5, TimeUnit.SECONDS)!!
        fun over(): HandedOver = handed.poll(5, TimeUnit.SECONDS)!!
        fun end(): InviteEnd? = ends.poll(5, TimeUnit.SECONDS)
    }

    private class SocketIo(private val socket: Socket) : PathIo {
        override fun read(buffer: ByteArray, offset: Int, length: Int, timeoutMs: Int): Int {
            socket.soTimeout = timeoutMs
            return socket.getInputStream().read(buffer, offset, length)
        }
        override fun write(buffer: ByteArray, offset: Int, length: Int) = socket.getOutputStream().write(buffer, offset, length)
        override fun close() = socket.close()
    }

    private val sockets = mutableListOf<Socket>()
    private fun pair(): Pair<Socket, Socket> = ServerSocket(0).use { s ->
        val a = Socket("127.0.0.1", s.localPort)
        (a to s.accept()).also { sockets += it.toList() }
    }

    @After
    fun tearDown() = sockets.forEach { it.close() }

    private val host = Host()
    private val gates = WebGates(host)
    private val invite = WebInvite("i".repeat(22), ByteArray(16) { 1 })
    private val answers = LinkedBlockingQueue<ByteArray>()
    private val offer = WebNote("aB3+", "p".repeat(22), browserEnd, listOf(WebCandidate("192.168.1.9", 5, 6)))

    private fun scan(): Peer {
        gates.invited(invite, WebSeal.seal(invite.key, WebSeal.OFFER, WebSeal.INVITATION, offer), answers::add)
        return host.peer()
    }
    private fun met(browser: PairedBrowser): Peer {
        gates.arrived(WebSeal.seal(browser.noteKey, WebSeal.OFFER, ID, offer), answers::add)
        return host.peer()
    }
    private fun nothing(queue: LinkedBlockingQueue<*>) = assertNull(queue.poll(200, TimeUnit.MILLISECONDS))
    private fun over(peer: Peer) {
        assertTrue(peer.gone.await(5, TimeUnit.SECONDS))
    }

    @Test
    fun aScannedBrowserIsProvedAndHandedOverToPair() {
        val browser = identity()
        val peer = scan()
        assertTrue("192.168.1.9 5 typ host" in peer.offer)
        peer.describe()
        val answer = WebSeal.open(invite.key, WebSeal.ANSWER, WebSeal.INVITATION, answers.poll(5, TimeUnit.SECONDS)!!)!!
        assertEquals("only the phone's own network", listOf("192.168.1.5"), answer.candidates.map { it.address })
        assertArrayEquals(phoneEnd, answer.fingerprint)
        peer.events.opened()
        val proof = peer.hears()!!
        assertEquals(setOf("t", "point", "sig", "note", "phone"), proof.keys)
        assertEquals(ID, proof["phone"])
        peer.prove(browser, null)
        val over = host.over()
        assertArrayEquals(browser.fingerprint, over.fingerprint)
        assertArrayEquals(ends.binding(), over.exporter)
        assertEquals(InviteEnd.CONNECTED, host.end())
        assertEquals("WEB-9: the key it got, once", proof["note"], Crypto.toHex(gates.takeNoteKey(Crypto.toHex(browser.fingerprint))!!))
        assertNull(gates.takeNoteKey(Crypto.toHex(browser.fingerprint)))
    }

    @Test
    fun aPairedBrowserComesBackAndItsBytesArriveWholeBothWays() {
        val browser = identity()
        val known = PairedBrowser(browser.fingerprint, ByteArray(32) { 7 })
        host.paired = listOf(PairedBrowser(ByteArray(32), ByteArray(32) { 6 }), known)
        val peer = met(known)
        peer.describe()
        assertNotNull(WebSeal.open(known.noteKey, WebSeal.ANSWER, ID, answers.poll(5, TimeUnit.SECONDS)!!))
        peer.events.opened()
        assertEquals("no key for one that has one", setOf("t", "point", "sig"), peer.hears()!!.keys)
        // The proof and the hello can come in one message, or in halves.
        val proof = Frames.encodeJson(0, Json.encode(mapOf(
            "t" to "web.auth", "point" to Crypto.toHex(browser.point),
            "sig" to Crypto.toHex(browser.sign(WebProof.signed(WebProof.BROWSER, ends, phone.fingerprint))),
        )))
        val hello = Frames.encodeJson(0, "{\"t\":\"hello\"}")
        val together = proof + hello
        peer.events.data(WebGates.CTL, together.copyOf(50))
        peer.events.data(WebGates.CTL, together.copyOfRange(50, together.size))
        val over = host.over()
        assertNull("nothing to pair with", over.exporter)
        val server = FrameReader(over.end.getInputStream())
        assertEquals("{\"t\":\"hello\"}", String(server.readFrame()!!.payload))

        val out = over.end.getOutputStream()
        val big = Frames.encode(Frames.TYPE_VIDEO_CHUNK, 3, ByteArray(40_000) { it.toByte() })
        out.write(Frames.encodeJson(0, "{\"t\":\"welcome\"}") + big + Frames.encode(Frames.TYPE_AUDIO_FRAME, 0, ByteArray(300)))
        assertEquals("welcome", peer.hears()!!["t"])
        val video = List(3) { peer.sent.poll(5, TimeUnit.SECONDS)!! }
        assertTrue(video.all { it.first == WebGates.VIDEO && it.second.size <= 16 * 1024 })
        assertArrayEquals(big, video.map { it.second }.reduce(ByteArray::plus))
        assertEquals(WebGates.AUDIO, peer.sent.poll(5, TimeUnit.SECONDS)!!.first)

        // The phone server's last words arrive before the connection goes.
        out.write(Frames.encodeJson(0, "{\"t\":\"bye\"}"))
        over.end.close()
        assertEquals("bye", peer.hears()!!["t"])
        over(peer)
    }

    @Test
    fun aNoteThatDoesNotOpenNeverReachesTheLibrary() {
        host.paired = listOf(PairedBrowser(ByteArray(32), ByteArray(32) { 7 }))
        gates.arrived(WebSeal.seal(ByteArray(32) { 8 }, WebSeal.OFFER, ID, offer), answers::add)
        gates.arrived(ByteArray(100), answers::add)
        gates.invited(invite, WebSeal.seal(ByteArray(16) { 2 }, WebSeal.OFFER, WebSeal.INVITATION, offer), answers::add)
        assertEquals(InviteEnd.FAILED, host.end())
        nothing(host.peers)
        assertEquals("WEB-10", 0, host.loaded.get())
        assertEquals(0, answers.size)
    }

    @Test
    fun aStrangerFromElsewhereIsToldAndNotHandedOver() {
        host.local = false
        val peer = scan()
        peer.describe(); peer.events.opened(); peer.hears()
        peer.prove(identity(), null)
        assertEquals(mapOf("t" to "error", "code" to "pair_not_local"), peer.hears())
        assertEquals(InviteEnd.NOT_LOCAL, host.end())
        nothing(host.handed)
        over(peer)
    }

    @Test
    fun aBadProofEndsWithoutAWord() {
        val browser = identity()
        val known = PairedBrowser(browser.fingerprint, ByteArray(32) { 7 })
        host.paired = listOf(known)
        val attempts = listOf<(Peer) -> Unit>(
            { it.prove(identity(), phone.fingerprint) }, { it.prove(browser, null) }, { it.say(mapOf("t" to "hello")) },
            { it.events.data(WebGates.CTL, byteArrayOf(127, 0, 0, 0)) }, { it.events.data(WebGates.CTL, ByteArray(4)) },
        )
        for (attempt in attempts) {
            val peer = met(known)
            peer.describe(); peer.events.opened(); peer.hears()
            attempt(peer)
            over(peer)
            assertEquals(0, peer.sent.size)
        }
        nothing(host.handed)
    }

    /** WEB-5: what a proof covers is the connection's for its whole life. */
    @Test
    fun aConnectionIsDescribedAndAnsweredOnce() {
        val peer = scan()
        peer.describe()
        assertNotNull(answers.poll(5, TimeUnit.SECONDS))
        peer.describe()
        nothing(answers)
    }

    @Test
    fun atMostThreeTryAtOnce() {
        val peers = List(3) { scan() }
        gates.invited(invite, WebSeal.seal(invite.key, WebSeal.OFFER, WebSeal.INVITATION, offer), answers::add)
        assertEquals(InviteEnd.FAILED, host.end())
        nothing(host.peers)
        peers[0].events.closed()
        assertEquals(InviteEnd.FAILED, host.end())
        over(peers[0])
        assertFalse(scan().closed.get())
    }

    @Test
    fun forgettingABrowserOrTurningConnectionsOffEndsIt() {
        val browser = identity()
        val known = PairedBrowser(browser.fingerprint, ByteArray(32) { 7 })
        host.paired = listOf(known)
        val mine = met(known)
        val other = scan()
        gates.stop(known.fingerprint)
        over(mine)
        assertFalse(other.closed.get())
        gates.stop()
        over(other)
    }

    @Test
    fun aCancelledScanEndsQuietlyAndLeavesPairedBrowsersAlone() {
        val browser = identity()
        val known = PairedBrowser(browser.fingerprint, ByteArray(32) { 7 })
        host.paired = listOf(known)
        val returning = met(known)
        val scanned = scan()
        gates.cancelInvitation()
        over(scanned)
        assertEquals(InviteEnd.STOPPED, host.end())
        assertFalse(returning.closed.get())
    }

    /** WEB-19 */
    @Test
    fun whileTheLibraryIsFullThePhoneServerIsNotRead() {
        val browser = identity()
        val known = PairedBrowser(browser.fingerprint, ByteArray(32) { 7 })
        host.paired = listOf(known)
        val peer = met(known)
        peer.describe(); peer.events.opened(); peer.hears()
        peer.prove(browser, phone.fingerprint)
        val over = host.over()
        peer.full = true
        val frame = Frames.encode(Frames.TYPE_VIDEO_CHUNK, 1, ByteArray(1000))
        over.end.getOutputStream().write(frame + frame)
        nothing(peer.sent)
        peer.room.add(Unit)
        assertEquals(1009, peer.sent.poll(5, TimeUnit.SECONDS)!!.second.size)
        nothing(peer.sent)
        peer.full = false
        peer.room.add(Unit)
        assertNotNull(peer.sent.poll(5, TimeUnit.SECONDS))
    }

    @Test
    fun withNobodyServingTheBrowserIsLetGo() {
        host.serving = false
        val peer = scan()
        peer.describe(); peer.events.opened(); peer.hears()
        peer.prove(identity(), null)
        over(peer)
    }

    @Test
    fun theLogNamesNobody() {
        aStrangerFromElsewhereIsToldAndNotHandedOver()
        val text = host.lines.joinToString("\n")
        assertTrue("web 1: connecting:invited -> proving" in text)
        assertFalse(Regex("[0-9a-f]{16}|\\d+\\.\\d+\\.\\d+|$ID|[A-Za-z0-9_-]{22}").containsMatchIn(text))
    }

    private companion object {
        val ID = "p".repeat(21) + "w"
    }
}
