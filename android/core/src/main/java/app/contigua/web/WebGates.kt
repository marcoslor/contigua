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
    /** One connection for one offer. [events] come on the library's own threads. */
    fun answer(offer: String, events: RtcEvents): RtcPeer
}

interface RtcEvents {
    /** This side's description, every candidate in it. */
    fun described(sdp: String)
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
    fun close()
}

class PairedBrowser(val fingerprint: ByteArray, val noteKey: ByteArray)

/** How a scan went, for the phone's own screen (WEB-2, WEB-7). */
enum class InviteEnd { CONNECTED, NOT_LOCAL, FAILED, STOPPED }

/** What the gate needs of the app around it. */
interface WebHost {
    /** Loads the library at its first call (WEB-10). */
    val library: RtcLibrary
    /** Null while the app has no identity. */
    fun identity(): WebIdentity?
    fun phoneId(): String
    fun browsers(): List<PairedBrowser>
    /** A Wi-Fi or Ethernet address of this phone's own. */
    fun isOwn(address: String): Boolean
    /** The browser at [address] is on such a network. */
    fun isLocal(address: ByteArray): Boolean
    /** To the phone server; this end of the pair, or null when nobody serves. */
    fun handOver(fingerprint: ByteArray, exporter: ByteArray?): PathIo?
    fun invitation(end: InviteEnd)
    fun log(line: String)
}

/** Every browser's connection, from a sealed note to the phone server. One thread decides; each connection has two that carry. */
class WebGates(private val host: WebHost) {
    private val turn = ScheduledThreadPoolExecutor(1) { Thread(it, "contigua-web").apply { isDaemon = true } }.apply {
        setKeepAliveTime(10, TimeUnit.SECONDS)
        allowCoreThreadTimeOut(true)
        removeOnCancelPolicy = true
    }
    private val open = mutableListOf<Gate>()
    private val names = AtomicInteger()

    /** The note keys given to browsers that have not finished pairing. */
    private val offered = LinkedHashMap<String, ByteArray>()

    /** A note a paired browser sent through the server; [reply] gets the sealed answer, off this thread. */
    fun arrived(sealed: ByteArray, reply: (ByteArray) -> Unit) = turn.execute {
        val address = host.phoneId()
        for (browser in host.browsers()) {
            val note = opened { WebSeal.open(browser.noteKey, WebSeal.OFFER, address, sealed) } ?: continue
            begin(note, browser.fingerprint) { reply(WebSeal.seal(browser.noteKey, WebSeal.ANSWER, address, it)) }
            return@execute
        }
        host.log("web: a note nobody here sent")
    }

    /** The offer of the invitation a person has scanned. */
    fun invited(invite: WebInvite, sealed: ByteArray, reply: (ByteArray) -> Unit) = turn.execute {
        val note = opened { WebSeal.open(invite.key, WebSeal.OFFER, WebSeal.INVITATION, sealed) }
        val begun = note != null && begin(note, null) { reply(WebSeal.seal(invite.key, WebSeal.ANSWER, WebSeal.INVITATION, it)) }
        if (!begun) host.invitation(InviteEnd.FAILED)
    }

    /** The key the browser with this fingerprint seals its later notes with, once it has paired; asked for once (WEB-9). */
    fun takeNoteKey(fingerprint: String): ByteArray? = synchronized(offered) { offered.remove(fingerprint) }

    /** Ends the connections of [browser], or all of them. */
    fun stop(browser: ByteArray? = null) = turn.execute {
        for (gate in open.toList()) if (browser == null || gate.who?.contentEquals(browser) == true) gate.on(GateEvent.Stop)
    }

    /** The person no longer wants what they scanned; one that is through to the phone server has its own card. */
    fun cancelInvitation() = turn.execute {
        for (gate in open.toList()) if (gate.invited && gate.trying) gate.on(GateEvent.Stop)
    }

    private fun opened(open: () -> WebNote?): WebNote? = try {
        open()
    } catch (e: WebException) {
        host.log("web: ${e.message}")
        null
    }

    private fun begin(note: WebNote, pin: ByteArray?, answer: (WebNote) -> Unit): Boolean {
        val me = host.identity()
        if (me == null || open.count { it.trying } >= GateMachine.MAX_TRYING) {
            host.log("web: not now")
            return false
        }
        val gate = Gate(names.incrementAndGet(), me, pin, note.fingerprint, answer)
        open += gate
        gate.start(note)
        return true
    }

    private inner class Gate(
        private val name: Int,
        private val me: WebIdentity,
        private val pin: ByteArray?,
        private val browserEnd: ByteArray,
        private val answer: (WebNote) -> Unit,
    ) : RtcEvents {
        private var state: GateState = GateState.Connecting(invited = pin == null)
        val trying: Boolean get() = state is GateState.Connecting || state is GateState.Proving
        /** Who it proved to be; before that, who its note was from. */
        var who: ByteArray? = pin
            private set
        val invited = pin == null
        private var peer: RtcPeer? = null
        private var ends: WebEnds? = null
        private var late: ScheduledFuture<*>? = null
        @Volatile private var io: PathIo? = null
        private val inbox = LinkedBlockingQueue<ByteArray>()
        private val waiting = AtomicInteger()

        fun start(note: WebNote) {
            late = turn.schedule({ on(GateEvent.Late) }, GateMachine.LATE_MS, TimeUnit.MILLISECONDS)
            try {
                peer = host.library.answer(note.toOffer(), this)
            } catch (e: Exception) {
                host.log("web $name: ${e.javaClass.simpleName}")
                on(GateEvent.Lost)
            }
        }

        // ---- from the library -------------------------------------------------

        override fun described(sdp: String) = turn.execute {
            if (state !is GateState.Connecting || ends != null) return@execute
            val mine = try {
                WebNote.fromSdp(sdp, host::isOwn)
            } catch (e: WebException) {
                host.log("web $name: ${e.message}")
                return@execute on(GateEvent.Lost)
            }
            ends = WebEnds(browserEnd, mine.fingerprint)
            answer(mine)
        }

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
            if (before is GateState.Connecting || before is GateState.Proving) {
                if (!trying) late?.cancel(false)
                if (invited && !trying) {
                    host.invitation(
                        when {
                            next == GateState.HandedOver -> InviteEnd.CONNECTED
                            GateAction.SAY_NOT_LOCAL in actions -> InviteEnd.NOT_LOCAL
                            event == GateEvent.Stop -> InviteEnd.STOPPED
                            else -> InviteEnd.FAILED
                        },
                    )
                }
            }
            actions.forEach(::perform)
        }

        private fun perform(action: GateAction) {
            when (action) {
                GateAction.PROVE -> prove()
                GateAction.HAND_OVER -> handOver()
                GateAction.SAY_NOT_LOCAL -> say(mapOf("t" to "error", "code" to "pair_not_local"))
                GateAction.CLOSE -> close()
            }
        }

        private fun prove() {
            // The channels cannot be open before both ends have been described.
            val ends = ends ?: return on(GateEvent.Lost)
            val key = if (invited) Crypto.randomBytes(NOTE_KEY) else null
            val more = if (key == null) emptyMap() else mapOf("note" to Crypto.toHex(key), "phone" to host.phoneId())
            say(WebProof.prove(me, ends, pin, more))
            thread("in") { inbound(ends, key) }
        }

        /** The first message has to be the browser's proof; every byte after it is the session's. */
        private fun inbound(ends: WebEnds, key: ByteArray?) {
            val input = Inbox()
            val first = runCatching { input.first() }.getOrNull()
            val by = first?.let { WebProof.check(it, ends, me.fingerprint, pin) }
            val direct = invited && peer?.remoteAddress()?.let(host::isLocal) == true
            turn.submit {
                val known = by != null && (pin != null || host.browsers().any { it.fingerprint.contentEquals(by) })
                if (by != null) who = by
                if (by != null && key != null) offer(Crypto.toHex(by), key)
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
        private const val NOTE_KEY = 32
        private const val LAST_WORDS_MS = 200L
        private val END = ByteArray(0)

        fun channelOf(type: Int): Int = when (type) {
            Frames.TYPE_VIDEO_CONFIG, Frames.TYPE_VIDEO_FRAME, Frames.TYPE_VIDEO_CHUNK -> VIDEO
            Frames.TYPE_AUDIO_FRAME -> AUDIO
            else -> CTL
        }

        private fun token(state: GateState): String = when (state) {
            is GateState.Connecting -> if (state.invited) "connecting:invited" else "connecting"
            is GateState.Proving -> "proving"
            GateState.HandedOver -> "handed_over"
            GateState.Closed -> "closed"
        }
    }
}
