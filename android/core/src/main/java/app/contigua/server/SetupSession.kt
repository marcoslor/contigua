package app.contigua.server

import app.contigua.proto.Frame
import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import java.io.InputStream
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** The device record of a `setup` message; the rest of `welcome`'s needs the shell service. */
data class SetupDevice(val id: String, val name: String, val model: String)

/**
 * One Mac on the app's own listener (docs/specs/pairing.md PAIR-39, PAIR-40):
 * it can pair, and it is told what the phone still needs. It holds no display,
 * input, files, clipboard, notification or media seam, so there is nothing
 * here for any other message to reach: one ends the session with `protocol`.
 *
 * Threads: until [Phase.SETUP] the reader is the only writer, as in [Session]
 * (PATH-2); other threads leave it [work]. After that the reader sits in a
 * read with no timeout and [writer] is the only writer, so a phone that waits
 * days for Shizuku never wakes for this.
 */
internal class SetupSession(
    private val socket: Socket,
    private val plainSocket: Socket,
    private val hello: Map<String, Any?>,
    private val device: () -> SetupDevice,
    private val needs: () -> SetupNeeds,
    private val store: PairingStore,
    private val callback: DeckCallback,
    private val gates: () -> GateSettings?,
    private val tls: Session.TlsView,
    private val selfCert: () -> String,
    cooldown: PairCooldown,
    autoApprove: Boolean,
    /** A pairing began (true) or is over, its last frame written (false). */
    private val pairingChanged: (Boolean) -> Unit,
    private val log: (String) -> Unit,
    /** PAIR-45: takes a slot for this session once its pairing is allowed; false when none is left. */
    private val claimSlot: (SetupSession) -> Boolean = { true },
    private val handshakeTimeoutMs: Int = Server.ACCEPT_TIMEOUT_MS,
    decisionTimeoutMs: Long = PAIR_DECISION_MS,
) : ServedSession {

    private enum class Phase { HELLO, PAIR, SETUP }

    /** What another thread asks of the reader before [Phase.SETUP]. */
    private sealed interface Work {
        data class Pair(val answer: PairingRoom.Answer) : Work
        data class Refuse(val refusal: HelloVerdict.Refuse) : Work
    }

    private val clientId = Json.str(hello["clientId"]) ?: ""
    private val clientName = Json.str(hello["name"]) ?: "Mac"

    private val lock = Object()
    private val sendLock = Any()
    private val work = ArrayDeque<Work>()
    @Volatile private var phase = Phase.HELLO
    @Volatile private var pairingOpen = false
    private val teardown = AtomicReference(SessionTeardown.State.LIVE)
    private val finished = CountDownLatch(1)
    @Volatile private var lastNeeds: SetupNeeds? = null

    private val writer = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-setup-writer").apply { isDaemon = true }
    }

    private val pairing = PairingRoom(
        lock = lock,
        peerFingerprint = tls.peerFingerprint,
        selfFingerprint = { tls.selfFingerprint?.invoke() ?: selfFingerprint(selfCert()) },
        exporter = tls.exporter,
        store = store,
        callback = callback,
        cooldown = cooldown,
        decisionTimeoutMs = decisionTimeoutMs,
        autoApprove = autoApprove,
        log = log,
        send = ::send,
        refuse = ::finish,
        post = { work.addLast(Work.Pair(it)) },
        paired = {
            // WEB-14: the session proper forgets it at its end; the app remembers until then that it has to.
            if (Json.bool(hello["temporary"]) == true) runCatching { callback.onForget(it.macFpHex, true) }
            if (claimSlot(this)) enterSetup() else finishFull()
        },
    )

    override val isClosed: Boolean get() = teardown.get() != SessionTeardown.State.LIVE

    /** Never joined: one connection is all there is to it. */
    override val pathSessionId: String? get() = null

    override fun attachPath(pathId: String, socket: Socket, plain: Socket): AttachResult = AttachResult.NO_SESSION

    /** Authenticated, so a forget reaches the Mac (PAIR-30); nothing can be shared on it. */
    override val isReady: Boolean get() = phase == Phase.SETUP && !isClosed

    override val macClientId: String? get() = clientId.takeIf { phase == Phase.SETUP }

    override fun run() {
        try {
            socket.tcpNoDelay = true
            socket.soTimeout = handshakeTimeoutMs
            onHello()
            val reader = FrameReader(socket.getInputStream())
            while (!isClosed) {
                drainWork()
                if (isClosed) break
                val frame = try {
                    reader.readFrame()
                } catch (e: SocketTimeoutException) {
                    // A person is deciding; without a request there is nobody to wait for.
                    if (pairingOpen) continue
                    log("handshake timeout")
                    break
                } ?: break
                handle(frame)
            }
        } catch (e: Throwable) {
            log("setup reader ended: ${e.javaClass.simpleName}")
        } finally {
            shutdown()
        }
    }

    private fun onHello() {
        val verdict = HelloVerdict.judge(
            gates = gates(),
            clients = store.snapshot(),
            clientId = clientId,
            isPairing = Json.bool(hello["pair"]) == true,
            peerFingerprint = tls.peerFingerprint,
        )
        when (verdict) {
            is HelloVerdict.Refuse -> refuse(verdict)
            HelloVerdict.CloseSilent -> {
                log("refused: no pairing for this Mac, pairings off mac=${macIdHash(clientId)}")
                apply(SessionTeardown.Event.Stop)
            }
            HelloVerdict.Pair -> phase = Phase.PAIR
            is HelloVerdict.Known -> if (claimSlot(this)) enterSetup() else finishFull()
        }
    }

    private fun handle(frame: Frame) {
        val message = if (frame.type == Frames.TYPE_JSON) {
            runCatching { Json.parseObject(String(frame.payload, Charsets.UTF_8)) }.getOrNull()
        } else {
            null
        }
        val type = message?.let { Json.str(it["t"]) }
        when {
            message == null || type == null -> finish("protocol", "unexpected frame")
            phase == Phase.PAIR && type == "pair.request" -> pairing.request(clientId, clientName) {
                // Poll, so an answer from another thread is written at once.
                runCatching { socket.soTimeout = PAIR_POLL_MS }
                setPairingOpen(true)
            }
            phase == Phase.PAIR && type == "pair.nonce" -> pairing.nonce(message)
            // One rule for everything else, a whole session's messages included.
            else -> finish("protocol", "this phone is still being set up")
        }
    }

    private fun drainWork() {
        while (!isClosed) {
            when (val next = synchronized(lock) { work.removeFirstOrNull() } ?: return) {
                is Work.Pair -> {
                    pairing.settle(next.answer)
                    setPairingOpen(false)
                }
                is Work.Refuse -> refuse(next.refusal)
            }
        }
    }

    /**
     * `setup` where a session's `welcome` goes. From here [writer] writes, this
     * first one too: the phase is set before it, so a forget that lands while
     * it goes out still reaches the Mac (PAIR-30).
     */
    private fun enterSetup() {
        runCatching { socket.soTimeout = 0 }
        phase = Phase.SETUP
        val sent = CountDownLatch(1)
        onWriter {
            try {
                sendSetup()
            } finally {
                sent.countDown()
            }
        }
        sent.await()
        log("setup: ${lastNeeds?.token} mac=${macIdHash(clientId)}")
        // The state may have moved, or a gate closed, while the first one went out.
        needsChanged()
        applyGates()
        // Paired and told: the shell service may take the phone over now.
        setPairingOpen(false)
    }

    private fun sendSetup() {
        val now = needs()
        if (now == lastNeeds) return
        lastNeeds = now
        val d = device()
        send(mapOf(
            "t" to "setup",
            "device" to mapOf("id" to d.id, "name" to d.name, "model" to d.model),
            "needs" to now.token,
        ))
    }

    /** The phone's setup moved; a Mac past its `hello` hears it once per change. */
    fun needsChanged() {
        if (phase == Phase.SETUP) onWriter { sendSetup() }
    }

    override fun applyGates() {
        if (isClosed) return
        val now = gates()
        val decision = when {
            now?.allowConnections != true -> GateDecision.REFUSE_CONNECTIONS_OFF
            phase == Phase.PAIR && !now.allowPairings -> GateDecision.REFUSE_PAIRING_OFF
            else -> return
        }
        val refusal = HelloVerdict.refusal(decision) ?: return
        if (phase == Phase.SETUP) {
            onWriter { refuse(refusal) }
        } else {
            synchronized(lock) { work.addLast(Work.Refuse(refusal)) }
        }
    }

    /** PAIR-30. The caller is the one drop thread: it waits a moment for the notice, never for a stuck peer. */
    override fun forgotten() {
        if (!isReady) return
        log("forgotten: the person removed this Mac")
        onWriter { finish("forgotten", "the person forgot this Mac") }
        finished.await(1, TimeUnit.SECONDS)
    }

    override fun respondPairing(requestId: String, allow: Boolean) {
        if (!isClosed) pairing.answer(requestId, allow)
    }

    override fun close() = apply(SessionTeardown.Event.Drop)

    private fun refuse(refusal: HelloVerdict.Refuse) {
        log("refused: ${refusal.why} mac=${macIdHash(clientId)}")
        finish(refusal.code, refusal.message)
    }

    /** The last frame of this session. A reader blocked in its read ends with the socket. */
    private fun finish(code: String, message: String) {
        send(mapOf("t" to "error", "code" to code, "message" to message, "stream" to 0))
        apply(SessionTeardown.Event.Stop)
        if (phase == Phase.SETUP) closeTransport()
    }

    /** `full` (PAIR-43), right after `pair.ok`: the pin stays, and the Mac comes back by itself. */
    private fun finishFull() {
        log("refused: paired, but ${Admission.MAX_MACS} Macs are connected mac=${macIdHash(clientId)}")
        send(mapOf("t" to "error", "code" to "full", "max" to Admission.MAX_MACS,
            "message" to "already connected to ${Admission.MAX_MACS} Macs"))
        apply(SessionTeardown.Event.Stop)
    }

    private fun send(message: Map<String, Any?>) {
        if (isClosed) return
        val bytes = Frames.encodeJson(0, Json.encode(message))
        // The reader's one late write, a `protocol` refusal, may meet the writer's.
        synchronized(sendLock) {
            val out = socket.getOutputStream()
            out.write(bytes)
            out.flush()
        }
    }

    private fun onWriter(block: () -> Unit) {
        try {
            writer.execute {
                runCatching(block).onFailure {
                    log("setup writer failed: ${it.javaClass.simpleName}")
                    close()
                }
            }
        } catch (_: RejectedExecutionException) {
            // The session ended first: nothing is left to say.
        }
    }

    private fun setPairingOpen(open: Boolean) {
        if (pairingOpen == open) return
        pairingOpen = open
        pairingChanged(open)
    }

    private fun apply(event: SessionTeardown.Event) {
        while (true) {
            val before = teardown.get()
            val step = SessionTeardown.transition(before, event)
            if (!teardown.compareAndSet(before, step.to)) continue
            if (step.to != before) {
                log(
                    "setup teardown: ${SessionTeardown.describe(before)} " +
                        "--${SessionTeardown.describe(event)}--> ${SessionTeardown.describe(step.to)}",
                )
            }
            for (action in step.actions) {
                when (action) {
                    SessionTeardown.Action.ABORT -> {
                        // The plain socket first: it is what ends a stuck TLS read (PAIR-20).
                        runCatching { plainSocket.shutdownInput() }
                        runCatching { plainSocket.shutdownOutput() }
                        closeTransport()
                    }
                }
            }
            return
        }
    }

    private fun closeTransport() {
        runCatching { plainSocket.close() }
        if (plainSocket !== socket) Session.tlsCloser.execute { runCatching { socket.close() } }
    }

    private fun shutdown() {
        apply(SessionTeardown.Event.Ended)
        val abandoned = synchronized(lock) {
            work.clear()
            pairing.abandon().also { lock.notifyAll() }
        }
        // The Mac went away before anyone answered: the prompt must not linger.
        abandoned?.let { runCatching { callback.onPairingEnded(it) } }
        writer.shutdownNow()
        closeTransport()
        finished.countDown()
        setPairingOpen(false)
    }

    // What only a whole session can do.
    override fun shareText(text: String): Int = ShareStatus.NO_SESSION
    override fun shareFile(name: String, mime: String, input: InputStream): Int = ShareStatus.NO_SESSION
    override fun listenerAccessChanged(granted: Boolean) = Unit
    override fun onDeviceEvent(t: String, obj: Map<String, Any?>) = Unit

    companion object {
        private const val PAIR_POLL_MS = 250
        private const val PAIR_DECISION_MS = 120_000L
    }
}
