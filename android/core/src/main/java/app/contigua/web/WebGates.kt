package app.contigua.web

import app.contigua.proto.Crypto
import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import app.contigua.server.PathIo
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** The WebRTC library, seen from here (docs/design/web-client.md §6). Its three channels are 0 `ctl`, 1 `video`, 2 `audio`. */
interface RtcLibrary {
    /** Listens there alone. Throws when the port is taken, also by a connection of its own that is still ending. */
    fun listen(at: RtcDoor, calls: RtcCalls)
    fun hush()
    /** One connection for the call [name], from who calls itself [theirs]. [events] come on the library's own threads. */
    fun answer(name: String, theirs: String, password: String, events: RtcEvents): RtcPeer
}

/** Where to listen, and the certificate every connection there shows, in PEM. */
class RtcDoor(val address: String, val port: Int, val network: Long, val certificate: String, val key: String)

fun interface RtcCalls {
    /** A packet with a name no connection has, from anyone at all; on the library's thread, which must not wait. */
    fun called(name: String, theirs: String)
}

interface RtcEvents {
    /** All three channels are open. */
    fun opened()
    fun data(channel: Int, bytes: ByteArray)
    fun closed()
}

interface RtcPeer {
    /** Waits until at most [below] bytes wait in the library; false once the connection is over. */
    fun drained(below: Int): Boolean
    fun send(channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean
    /** The browser's address on the chosen path, 4 or 16 bytes; null while there is none. */
    fun remoteAddress(): ByteArray?
    /** The SHA-256 of the certificate the browser has shown on this connection; null before it has. */
    fun certificate(): ByteArray?
    fun close()
}

class PairedBrowser(val fingerprint: ByteArray, val key: WebKey)

/** What the phone shows browsers in DTLS (WEB-5). */
class WebCertificate(val certificate: String, val key: String, val fingerprint: ByteArray)

/** How a scan went, for the phone's own screen (WEB-2, WEB-7). */
enum class InviteEnd { CONNECTED, NOT_LOCAL, FAILED, STOPPED }

/** What the gate needs of the app around it. */
interface WebHost {
    /** Loads the library at its first call (WEB-10). */
    val library: RtcLibrary
    /** Null while the app has no identity. */
    fun identity(): WebIdentity?
    fun certificate(): WebCertificate
    fun browsers(): List<PairedBrowser>
    /** The port to listen on: the one that was kept, or [other] than that one. */
    fun port(other: Boolean): Int
    /** The browser at [address] is on such a network. */
    fun isLocal(address: ByteArray): Boolean
    /** To the phone server; this end of the pair, or null when nobody serves. */
    fun handOver(fingerprint: ByteArray, exporter: ByteArray?): PathIo?
    fun invitation(end: InviteEnd)
    /** Whether any connection is up or being made. */
    fun busy(on: Boolean)
    /** Where browsers can call from now on; null for nowhere. */
    fun door(card: WebCard?)
    fun log(line: String)
}

/** Every browser's connection, from its call to the phone server. One thread decides; each connection has two that carry. */
class WebGates(private val host: WebHost) {
    private val turn = ScheduledThreadPoolExecutor(1) { Thread(it, "contigua-web").apply { isDaemon = true } }.apply {
        setKeepAliveTime(10, TimeUnit.SECONDS)
        allowCoreThreadTimeOut(true)
        removeOnCancelPolicy = true
    }
    private val open = mutableListOf<Gate>()
    private val names = AtomicInteger()
    private var busy = false

    /** The keys given to browsers that have not finished pairing. */
    private val offered = LinkedHashMap<String, ByteArray>()

    // ---- the door --------------------------------------------------------------

    private var door: DoorState = DoorState.Closed
    private var certificate: WebCertificate? = null
    private var due: ScheduledFuture<*>? = null

    /** The names that were called, so a recorded call is none (WEB-5). */
    private val called = LinkedHashSet<String>()
    private val packets = AtomicInteger()

    /** [at] is where browsers may call; null for nowhere (WEB-10). */
    fun door(at: WebPlace?) = turn.execute { door(DoorEvent.Wanted(at)) }

    private fun door(event: DoorEvent) {
        val (next, actions) = DoorMachine.step(door, event)
        if (next != door) host.log("web: door ${token(door)} -> ${token(next)}")
        door = next
        for (action in actions) when (action) {
            is DoorAction.Listen -> listen(action)
            DoorAction.Hush -> {
                host.library.hush()
                host.door(null)
            }
            DoorAction.EndCalls -> for (gate in open.toList()) if (gate.connected) gate.on(GateEvent.Lost)
            is DoorAction.Wait -> due = turn.schedule({ door(DoorEvent.Due) }, action.ms, TimeUnit.MILLISECONDS)
            DoorAction.CancelWait -> due?.cancel(false)
        }
    }

    private fun listen(action: DoorAction.Listen) {
        try {
            val mine = host.certificate()
            certificate = mine
            val port = host.port(action.otherPort)
            host.library.listen(RtcDoor(action.at.address, port, action.at.network, mine.certificate, mine.key), ::packet)
            host.door(WebCard(action.at.address, port, mine.fingerprint))
        } catch (e: Exception) {
            host.log("web: door: ${e.javaClass.simpleName}")
            host.door(null)
            door(DoorEvent.Failed)
        }
    }

    /** From anyone who can reach the port: few may wait, and most end at the first line of [call]. */
    private fun packet(name: String, theirs: String) {
        if (packets.incrementAndGet() > MAX_PACKETS) {
            packets.decrementAndGet()
            return
        }
        turn.execute {
            packets.decrementAndGet()
            call(name, theirs)
        }
    }

    private fun call(name: String, theirs: String) {
        if (name in called || !ICE_NAME.matches(theirs)) return
        val invited = open.find { it.awaits(name) }
        val browser = if (invited == null) host.browsers().find { it.key.named(name) } ?: return else null
        called += name
        while (called.size > MAX_CALLED) called.remove(called.first())
        if (open.count { it.trying } >= GateMachine.MAX_TRYING) return host.log("web: not now")
        if (invited != null) return invited.called(name, theirs)
        val me = host.identity() ?: return host.log("web: no identity")
        val gate = Gate(names.incrementAndGet(), me, browser!!.key, browser.fingerprint)
        open += gate
        gate.called(name, theirs)
        tell()
    }

    private fun tell() {
        val now = open.any { it.connected }
        if (now != busy) host.busy(now)
        busy = now
    }

    // ---- the browsers ------------------------------------------------------------

    /** The browser of the QR a person has scanned may call. */
    fun invited(key: WebKey) = turn.execute {
        val me = host.identity() ?: return@execute host.invitation(InviteEnd.FAILED)
        open += Gate(names.incrementAndGet(), me, key, null).apply { await() }
    }

    /** The key the browser with this fingerprint calls with later, once it has paired; asked for once (WEB-9). */
    fun takeKey(fingerprint: String): ByteArray? = synchronized(offered) { offered.remove(fingerprint) }

    /** Ends the connections of [browser], or all of them. */
    fun stop(browser: ByteArray? = null) = turn.execute {
        for (gate in open.toList()) if (browser == null || gate.who?.contentEquals(browser) == true) gate.on(GateEvent.Stop)
    }

    /** The person no longer wants what they scanned; one that is through to the phone server has its own card. */
    fun cancelInvitation() = turn.execute {
        for (gate in open.toList()) if (gate.invited && gate.pending) gate.on(GateEvent.Stop)
    }

    private inner class Gate(
        private val name: Int,
        private val me: WebIdentity,
        private val key: WebKey,
        private val pin: ByteArray?,
    ) : RtcEvents {
        private var state: GateState = if (pin == null) GateState.Awaiting else GateState.Connecting(invited = false)
        val trying: Boolean get() = state is GateState.Connecting || state is GateState.Proving
        val connected: Boolean get() = trying || state == GateState.HandedOver
        val pending: Boolean get() = trying || state == GateState.Awaiting
        /** Who it proved to be; before that, whose key it called with. */
        var who: ByteArray? = pin
            private set
        val invited = pin == null
        private var peer: RtcPeer? = null
        private var ends: WebEnds? = null
        private var late: ScheduledFuture<*>? = null
        @Volatile private var io: PathIo? = null
        private val inbox = LinkedBlockingQueue<ByteArray>()
        private val waiting = AtomicInteger()
        private var call: Pair<String, String>? = null
        private var mine: ByteArray? = null

        fun await() = lateIn(GateMachine.AWAIT_MS)

        fun awaits(name: String): Boolean = state == GateState.Awaiting && key.named(name)

        fun called(name: String, theirs: String) {
            call = name to theirs
            if (invited) on(GateEvent.Called) else answer()
        }

        private fun lateIn(ms: Long) {
            late?.cancel(false)
            late = turn.schedule({ on(GateEvent.Late) }, ms, TimeUnit.MILLISECONDS)
        }

        private fun answer() {
            lateIn(GateMachine.LATE_MS)
            val (name, theirs) = call!!
            mine = certificate?.fingerprint
            try {
                peer = host.library.answer(name, theirs, key.password(name), this)
            } catch (e: Exception) {
                host.log("web ${this.name}: ${e.javaClass.simpleName}")
                on(GateEvent.Lost)
            }
        }

        // ---- from the library -------------------------------------------------

        override fun opened() = turn.execute { on(GateEvent.ChannelsOpen) }

        override fun closed() = turn.execute { on(GateEvent.Lost) }

        /** A browser says nothing on the other two channels. */
        override fun data(channel: Int, bytes: ByteArray) {
            if (channel != CTL || bytes.isEmpty()) return
            if (waiting.addAndGet(bytes.size) > MAX_WAITING) return closed()
            inbox.add(bytes)
        }

        // ---- the machine --------------------------------------------------------

        fun on(event: GateEvent) {
            val before = state
            val (next, actions) = GateMachine.step(before, event)
            state = next
            if (next != before) host.log("web $name: ${token(before)} -> ${token(next)}")
            if (before == GateState.Awaiting || before is GateState.Connecting || before is GateState.Proving) {
                if (!pending) late?.cancel(false)
                if (invited && !pending) {
                    host.invitation(
                        when {
                            next == GateState.HandedOver -> InviteEnd.CONNECTED
                            GateAction.SAY_NOT_LOCAL in actions -> InviteEnd.NOT_LOCAL
                            before == GateState.Awaiting && event == GateEvent.Late -> InviteEnd.NOT_LOCAL
                            event == GateEvent.Stop -> InviteEnd.STOPPED
                            else -> InviteEnd.FAILED
                        },
                    )
                }
            }
            actions.forEach(::perform)
            tell()
        }

        private fun perform(action: GateAction) {
            when (action) {
                GateAction.ANSWER -> answer()
                GateAction.PROVE -> prove()
                GateAction.HAND_OVER -> handOver()
                GateAction.SAY_NOT_LOCAL -> say(mapOf("t" to "error", "code" to "pair_not_local"))
                GateAction.CLOSE -> close()
            }
        }

        private fun prove() {
            val theirs = peer?.certificate() ?: return on(GateEvent.Lost)
            val ends = WebEnds(theirs, mine!!).also { this.ends = it }
            val fresh = if (invited) Crypto.randomBytes(KEY) else null
            say(WebProof.prove(me, ends, pin ?: key.invitation, if (fresh == null) emptyMap() else mapOf("key" to Crypto.toHex(fresh))))
            thread("in") { inbound(ends, fresh) }
        }

        /** The first message has to be the browser's proof; every byte after it is the session's. */
        private fun inbound(ends: WebEnds, fresh: ByteArray?) {
            val input = Inbox()
            val first = runCatching { input.first() }.getOrNull()
            val by = first?.let { WebProof.check(it, ends, if (invited) key.invitation else me.fingerprint, pin) }
            val direct = invited && peer?.remoteAddress()?.let(host::isLocal) == true
            turn.submit {
                val known = by != null && (pin != null || host.browsers().any { it.fingerprint.contentEquals(by) })
                if (by != null) who = by
                if (by != null && fresh != null) offer(Crypto.toHex(by), fresh)
                on(GateEvent.Proof(if (by == null) ProofBy.NOBODY else if (known) ProofBy.PINNED else ProofBy.STRANGER, direct))
            }.get()
            val io = io ?: return
            try {
                val buffer = ByteArray(BUFFER)
                while (true) {
                    val n = input.read(buffer, 0, buffer.size)
                    if (n < 0) break
                    io.write(buffer, 0, n)
                }
            } catch (_: java.io.IOException) {
                closed()
            }
        }

        private fun handOver() {
            val io = host.handOver(who!!, if (invited) ends!!.binding() else null)
            if (io == null) {
                if (invited) host.invitation(InviteEnd.FAILED)
                return on(GateEvent.Lost)
            }
            this.io = io
            thread("out") { outbound(io) }
        }

        /** While the library holds enough, nothing more is read: the phone server feels the link (WEB-19). */
        private fun outbound(io: PathIo) {
            val peer = peer!!
            val reader = FrameReader(object : InputStream() {
                override fun read(): Int = ByteArray(1).let { if (read(it, 0, 1) < 0) -1 else it[0].toInt() and 0xFF }
                override fun read(b: ByteArray, off: Int, len: Int): Int = io.read(b, off, len, 0)
            })
            try {
                while (true) {
                    val frame = reader.readFrame() ?: break
                    val channel = channelOf(frame.type)
                    val bytes = Frames.encode(frame.type, frame.stream, frame.payload)
                    val piece = if (channel == AUDIO) bytes.size else PIECE
                    for (at in bytes.indices step piece) {
                        if (!peer.drained(HELD) || !peer.send(channel, bytes, at, minOf(piece, bytes.size - at))) return closed()
                    }
                }
                // A refusal's last words reach the browser before the connection goes.
                peer.drained(0)
                Thread.sleep(LAST_WORDS_MS)
            } catch (_: Exception) {
                // The pair is closed, or what it carried was no frame: either way this path is over.
            }
            closed()
        }

        private fun say(message: Map<String, Any?>) {
            val bytes = Frames.encodeJson(0, Json.encode(message))
            peer?.send(CTL, bytes, 0, bytes.size)
        }

        private fun close() {
            open -= this
            inbox.add(END)
            io?.close()
            val peer = peer
            // Last words again; and the library may wait for its own threads.
            thread("end") {
                if (io == null) Thread.sleep(LAST_WORDS_MS)
                peer?.close()
            }
        }

        private fun thread(what: String, run: () -> Unit) =
            Thread(run, "contigua-web-$what").apply { isDaemon = true }.start()

        private inner class Inbox : InputStream() {
            private var now = ByteArrayInputStream(ByteArray(0))

            /** The first frame as JSON; a longer one than any proof is none. */
            fun first(): Map<String, Any?>? {
                val head = ByteArray(4)
                if (!full(head)) return null
                val length = java.nio.ByteBuffer.wrap(head).int
                if (length !in 6..MAX_PROOF) return null
                val body = ByteArray(length)
                if (!full(body) || body[0].toInt() != Frames.TYPE_JSON) return null
                return Json.parseObject(String(body, 5, length - 5, Charsets.UTF_8))
            }

            private fun full(into: ByteArray): Boolean {
                var at = 0
                while (at < into.size) at += read(into, at, into.size - at).also { if (it < 0) return false }
                return true
            }

            override fun read(): Int = ByteArray(1).let { if (read(it, 0, 1) < 0) -1 else it[0].toInt() and 0xFF }

            override fun read(b: ByteArray, off: Int, len: Int): Int {
                while (now.available() == 0) {
                    val next = inbox.take()
                    if (next === END) return -1
                    now = ByteArrayInputStream(next)
                }
                return now.read(b, off, len).also { waiting.addAndGet(-it) }
            }
        }
    }

    private fun offer(fingerprint: String, key: ByteArray) = synchronized(offered) {
        offered[fingerprint] = key
        while (offered.size > GateMachine.MAX_TRYING) offered.remove(offered.keys.first())
    }

    companion object {
        const val CTL = 0
        const val VIDEO = 1
        const val AUDIO = 2
        /** The library may hold this much; the spike's numbers (web-client.md §7). */
        const val HELD = 32 * 1024
        private const val PIECE = 16 * 1024
        private const val BUFFER = 16 * 1024
        private const val MAX_PROOF = 1024
        /** More than the protocol lets a peer have on its way. */
        private const val MAX_WAITING = 16 * 1024 * 1024
        private const val KEY = 32
        /** Names that were called, of 24 characters; and packets waiting to be judged. */
        private const val MAX_CALLED = 1024
        private const val MAX_PACKETS = 16
        private val ICE_NAME = Regex("[A-Za-z0-9+/]{4,256}")
        private const val LAST_WORDS_MS = 200L
        private val END = ByteArray(0)

        fun channelOf(type: Int): Int = when (type) {
            Frames.TYPE_VIDEO_CONFIG, Frames.TYPE_VIDEO_FRAME, Frames.TYPE_VIDEO_CHUNK -> VIDEO
            Frames.TYPE_AUDIO_FRAME -> AUDIO
            else -> CTL
        }

        private fun token(state: GateState): String = when (state) {
            GateState.Awaiting -> "awaiting"
            is GateState.Connecting -> if (state.invited) "connecting:invited" else "connecting"
            is GateState.Proving -> "proving"
            GateState.HandedOver -> "handed_over"
            GateState.Closed -> "closed"
        }

        private fun token(state: DoorState): String = when (state) {
            DoorState.Closed -> "closed"
            is DoorState.Open -> "open"
            is DoorState.Waiting -> "waiting"
        }
    }
}
