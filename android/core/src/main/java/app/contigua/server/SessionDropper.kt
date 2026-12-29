package app.contigua.server

import java.io.InputStream
import java.net.Socket
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * A live session of a [Server], from the server's side
 * (docs/specs/pairing.md PAIR-20). It is a port, not a session type: the server's
 * slots, its drops and its pushes all go through these members, and
 * a test can hold a session whose close blocks.
 */
interface LiveSession {
    /** True once the session is gone: no byte can be served from it again. */
    val isClosed: Boolean

    /** This session's id after `welcome` (PATH-3); null before it. */
    val pathSessionId: String?

    /** Attaches a joined TLS socket as one more path of this session (PATH-3). */
    fun attachPath(pathId: String, socket: Socket, plain: Socket): AttachResult

    /** Authenticated and open: a share may go out. */
    val isReady: Boolean

    fun close()

    /** The authenticated Mac's client id; null before its hello/welcome. */
    val macClientId: String?

    /** PAIR-30: send `forgotten` on this still-authenticated session and end it. */
    fun forgotten()

    /** A browser takes no shares yet (docs/specs/web.md, Non-goals), so the phone never offers it one. */
    val takesShares: Boolean get() = true

    fun shareText(text: String): Int

    fun shareFile(name: String, mime: String, input: InputStream): Int

    fun listenerAccessChanged(granted: Boolean)

    fun onDeviceEvent(t: String, obj: Map<String, Any?>)

    fun applyGates()

    /** SHARE-25: the phone's webpage switch changed; a ready session sends `page.state`. */
    fun pageReadingChanged(on: Boolean) {}

    fun respondPairing(requestId: String, allow: Boolean)
}

/** What a join asked for (PATH-3/11/13). */
enum class AttachResult { ATTACHED, NO_SESSION, TOO_MANY, BUSY }

/** Why a Mac got no session: the wire's `busy` or `full` (PAIR-43). */
enum class AdoptRefusal { BUSY, FULL }

/**
 * The live sessions of one server and the one daemon thread that ends them. A drop
 * is a hand-off, never a wait: the caller can be the binder thread serving the
 * app's push — the app's UI thread for Forget All — and the platform TLS close
 * can wait on a peer that stopped reading (docs/specs/pairing.md PAIR-20).
 *
 * Who gets in is [Admission]'s rule over all the places; what happens in one is
 * [SessionSlot]'s machine (PAIR-21): a slot for each connected Mac the phone
 * pins, and one pairing place that holds no slot (PAIR-45). The states here are
 * the only record of which sessions are up: the sessions live in them, so no second
 * field can fall out of step. A hand-over that gives up leaves the old session in
 * its slot (`Live`) until its own teardown ends; that teardown frees the slot. A
 * drop always frees it.
 */
class SessionDropper(
    private val log: (String) -> Unit = {},
    private val closer: Executor = daemonThread(),
    /** The bound on a hand-over's wait for the old teardown (PAIR-21). */
    private val handoffWaitMs: Long = HANDOFF_WAIT_MS,
) {
    private val lock = ReentrantLock()
    /** Signalled whenever a slot changes hands (a teardown ended, a drop). */
    private val changed = lock.newCondition()

    /** The connected Macs' slots by fingerprint, the last one to connect last; a free slot is absent. */
    private val slots = LinkedHashMap<String, SlotState<LiveSession>>()
    /** The one peer that is pairing, or that the phone does not pin. */
    private var pairing: SlotState<LiveSession> = SlotState.Free
    /** Ending slots a Mac without one waits for ([AdmissionAnswer.Await]). */
    private val awaited = HashSet<String>()

    /**
     * The app's drops, an epoch rather than a state: a Mac that is waiting when
     * the app drops everything, or just that Mac, answers busy instead of adopting,
     * and its slot is already free.
     */
    private var drops = 0L
    private val macDrops = HashMap<String, Long>()

    /**
     * A join's admission (PATH-3/11): only a live session's own pinned Mac
     * attaches; a pinned Mac without that session hears `no_session`, every
     * other peer `busy`.
     */
    fun attach(
        peerMac: String?,
        pinned: Boolean,
        joinId: String,
        pathId: String,
        socket: Socket,
        plain: Socket,
    ): AttachResult = lock.withLock {
        noticeEnded()
        when (decide(AdmissionEvent.Connect(peerMac?.lowercase(), pinned, join = true))) {
            AdmissionAnswer.OwnSlot -> Unit
            AdmissionAnswer.NoSession -> return@withLock AttachResult.NO_SESSION
            else -> return@withLock AttachResult.BUSY
        }
        val mac = peerMac?.lowercase()
        val live = slotOf(mac) as? SlotState.Live
        val event = SlotEvent.Connect(
            peerMac = peerMac.orEmpty(),
            samePinnedMac = true,
            join = true,
            joinMatches = live != null && live.session.pathSessionId == joinId,
            pinned = true,
        )
        when (step(mac, event).actions.firstOrNull()) {
            SlotAction.JOIN -> (slotOf(mac) as SlotState.Live).session.attachPath(pathId, socket, plain)
            SlotAction.NO_SESSION -> AttachResult.NO_SESSION
            else -> AttachResult.BUSY
        }
    }

    /**
     * PAIR-30: tell the sessions of forgotten Macs, then let each one's own
     * teardown drain the frame. Runs on the one drop daemon, so a [drop] queued
     * after it cannot cut the transport first. [macClientIds] null means every
     * Mac (an identity rotation). True when a session was told.
     */
    fun notifyForgotten(macClientIds: Set<String>?): Boolean {
        val told = live().filter { session ->
            session.isReady && (macClientIds == null || session.macClientId.let { it != null && it in macClientIds })
        }
        for (session in told) {
            closer.execute {
                runCatching { session.forgotten() }.onFailure {
                    log("session forgotten failed: ${it.javaClass.simpleName}")
                }
            }
        }
        return told.isNotEmpty()
    }

    /** Every session that is neither closed nor dropped, a pairing one included; the last to connect last. */
    fun live(): List<LiveSession> = lock.withLock {
        (listOf(pairing) + slots.values).mapNotNull { (it as? SlotState.Live)?.session?.takeIf { s -> !s.isClosed } }
    }

    /** The live session that connected last, if there is one. */
    fun current(): LiveSession? = live().lastOrNull()

    /**
     * Runs [create] only when the connecting Mac gets a place, so the decision
     * and the session's creation cannot race.
     *
     * [peerMac] is the connecting Mac's TLS fingerprint hex (null when the
     * socket cannot report one) and [pinned] says the phone pins it. Null means
     * it got none, and [refused] hears why: `full`, or `busy` for another
     * pairing or a teardown that outlived the bound.
     */
    fun <T : LiveSession> adopt(
        peerMac: String?,
        pinned: Boolean,
        refused: (AdoptRefusal) -> Unit = {},
        create: () -> T,
    ): T? {
        val mac = peerMac?.lowercase()?.takeIf { pinned }
        val answer = lock.withLock { admit(peerMac, mac, create) }
        val session = when (answer) {
            is Place.Adopted -> answer.session
            is Place.Refused -> {
                refused(answer.why)
                null
            }
            is Place.HandOver -> afterTeardown(answer, peerMac, mac, create).also {
                if (it == null) refused(AdoptRefusal.BUSY)
            }
        }
        return session
    }

    /**
     * PAIR-45: the pairing in the pairing place was allowed and its Mac is
     * pinned: it moves to a slot of its own. False when there is none left; a
     * session that has a slot already keeps it.
     */
    fun claimSlot(session: LiveSession, mac: String): Boolean = lock.withLock {
        if (slots.values.any { (it as? SlotState.Live)?.session === session }) return@withLock true
        if ((pairing as? SlotState.Live)?.session !== session) return@withLock false
        noticeEnded()
        val key = mac.lowercase()
        if (decide(AdmissionEvent.Paired(key)) != AdmissionAnswer.NewSlot) return@withLock false
        pairing = SlotState.Free
        slots[key] = SlotState.Live(key, session)
        log("session slot: paired, ${slots.size} of ${Admission.MAX_MACS} taken")
        changed.signalAll()
        true
    }

    /** The session's own run ended: free its place for the next Mac. */
    fun finished(session: LiveSession) {
        lock.withLock {
            for (mac in listOf<String?>(null) + slots.keys) {
                when (val state = slotOf(mac)) {
                    is SlotState.Live -> if (state.session === session) step(mac, SlotEvent.Ended)
                    is SlotState.Draining -> if (state.session === session) step(mac, SlotEvent.Ended)
                    is SlotState.Handing -> if (state.old === session) step(mac, SlotEvent.TeardownDone)
                    SlotState.Free -> Unit
                }
            }
            changed.signalAll()
        }
    }

    /** Drops every session without waiting; true when there was one. */
    fun drop(): Boolean {
        val sessions = lock.withLock {
            drops++
            (listOf<String?>(null) + slots.keys).flatMap(::cancel)
        }
        for (session in sessions.filterNotNull()) dropOnOwnThread(session)
        return sessions.isNotEmpty()
    }

    /** Drops these Macs' sessions only (their fingerprints, PAIR-30); true when there was one. */
    fun drop(macs: Set<String>): Boolean {
        val sessions = lock.withLock {
            macs.map { it.lowercase() }.flatMap { mac ->
                macDrops[mac] = (macDrops[mac] ?: 0) + 1
                cancel(mac)
            }
        }
        for (session in sessions.filterNotNull()) dropOnOwnThread(session)
        return sessions.isNotEmpty()
    }

    /**
     * Frees one place. Empty when it was free; the session to close, or null for a
     * hand-over, whose old session is already closing. The lock is held.
     */
    private fun cancel(mac: String?): List<LiveSession?> {
        val state = slotOf(mac)
        if (state is SlotState.Free) return emptyList()
        step(mac, SlotEvent.Cancelled)
        // A waiter wakes to a free slot and a drop it must not adopt after.
        changed.signalAll()
        return when (state) {
            is SlotState.Live -> listOf(state.session)
            is SlotState.Draining -> listOf(state.session)
            is SlotState.Handing -> listOf(null)
            SlotState.Free -> emptyList()
        }
    }

    /** What one locked admission decided. */
    private sealed interface Place<out T> {
        data class Adopted<T>(val session: T) : Place<T>
        data class Refused(val why: AdoptRefusal) : Place<Nothing>
        data class HandOver(val old: LiveSession, val epoch: Long) : Place<Nothing>
    }

    private fun epoch(mac: String?): Long = drops + (mac?.let { macDrops[it] } ?: 0)

    private fun slotOf(mac: String?): SlotState<LiveSession> =
        if (mac == null) pairing else slots[mac] ?: SlotState.Free

    private fun decide(event: AdmissionEvent): AdmissionAnswer {
        val state = AdmissionState(
            slots = slots.mapValues { (_, slot) ->
                when (slot) {
                    is SlotState.Draining -> SlotUse.DRAINING
                    is SlotState.Handing -> SlotUse.HANDING
                    is SlotState.Live, SlotState.Free -> SlotUse.LIVE
                }
            },
            // A pairing that is over only drains: the next one waits for it, as in a slot.
            pairing = pairing is SlotState.Live || pairing is SlotState.Handing,
            awaited = awaited.toSet(),
        )
        val answer = Admission.decide(state, event)
        if (answer != AdmissionAnswer.OwnSlot) {
            log("admission: ${Admission.describe(answer)}, ${slots.size} of ${Admission.MAX_MACS} taken")
        }
        return answer
    }

    /** A session that can serve nothing more is draining, not live. The lock is held. */
    private fun noticeEnded() {
        for (mac in listOf<String?>(null) + slots.keys) {
            val state = slotOf(mac)
            if (state is SlotState.Live && state.session.isClosed) step(mac, SlotEvent.Ending)
        }
    }

    /** One admission, decided under the lock; it may wait for an ending slot (PAIR-43). */
    private fun <T : LiveSession> admit(peerMac: String?, mac: String?, create: () -> T): Place<T> {
        val event = AdmissionEvent.Connect(mac, pinned = mac != null)
        noticeEnded()
        var answer = decide(event)
        if (answer is AdmissionAnswer.Await) {
            val epoch = epoch(mac)
            awaitSlot(answer.ending)
            if (epoch(mac) != epoch) return Place.Refused(AdoptRefusal.BUSY)
            noticeEnded()
            answer = decide(event)
        }
        return when (answer) {
            AdmissionAnswer.OwnSlot, AdmissionAnswer.NewSlot, AdmissionAnswer.PairingPlace ->
                connect(peerMac, mac, create)
            is AdmissionAnswer.Await, AdmissionAnswer.Full -> Place.Refused(AdoptRefusal.FULL)
            AdmissionAnswer.Busy, AdmissionAnswer.NoSession -> Place.Refused(AdoptRefusal.BUSY)
        }
    }

    /** Waits, bounded, until [ending]'s teardown is over. The lock is held and released meanwhile. */
    private fun awaitSlot(ending: String) {
        val waitedFor = slots[ending]
        awaited.add(ending)
        try {
            var leftNs = TimeUnit.MILLISECONDS.toNanos(handoffWaitMs)
            while (slots[ending] == waitedFor && leftNs > 0) leftNs = changed.awaitNanos(leftNs)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        } finally {
            awaited.remove(ending)
        }
    }

    /** The Mac has a place: that place's own machine decides (PAIR-21). */
    private fun <T : LiveSession> connect(peerMac: String?, mac: String?, create: () -> T): Place<T> {
        val same = mac != null && slotOf(mac) !is SlotState.Free
        return when (step(mac, SlotEvent.Connect(peerMac.orEmpty(), same, pinned = mac != null)).actions.firstOrNull()) {
            SlotAction.ADOPT -> Place.Adopted(adoptNow(mac, create()))
            SlotAction.DROP_OLD -> {
                log("session superseded")
                Place.HandOver((slotOf(mac) as SlotState.Handing).old, epoch(mac))
            }
            else -> Place.Refused(AdoptRefusal.BUSY)
        }
    }

    /**
     * Waits (bounded) for the hand-over's old session to finish, then adopts the
     * connecting Mac on the freed slot. A drop during the wait cancels it: the
     * app vouches for this Mac no more, and the slot it freed is left to a later
     * connect.
     */
    private fun <T : LiveSession> afterTeardown(
        start: Place.HandOver,
        peerMac: String?,
        mac: String?,
        create: () -> T,
    ): T? {
        // Never under the lock: a close may block on the peer (PAIR-20).
        dropOnOwnThread(start.old)
        return lock.withLock {
            var leftNs = TimeUnit.MILLISECONDS.toNanos(handoffWaitMs)
            while (true) {
                val state = slotOf(mac)
                if (state !is SlotState.Handing || state.old !== start.old) break
                if (leftNs <= 0) {
                    step(mac, SlotEvent.TeardownSlow)
                    log("session supersede gave up: teardown not done in ${handoffWaitMs}ms")
                    return@withLock null
                }
                leftNs = try {
                    changed.awaitNanos(leftNs)
                } catch (e: InterruptedException) {
                    // An interrupted waiter must not leave a hand-over running
                    // with nobody on it: the old session keeps the slot.
                    step(mac, SlotEvent.TeardownSlow)
                    Thread.currentThread().interrupt()
                    return@withLock null
                }
            }
            // The app dropped this Mac while it waited: it gets busy.
            if (epoch(mac) != start.epoch) return@withLock null
            // The freed slot is this Mac's to take back, unless others filled them all meanwhile.
            val answer = decide(AdmissionEvent.Connect(mac, pinned = mac != null))
            val free = answer == AdmissionAnswer.NewSlot || answer == AdmissionAnswer.PairingPlace
            if (!free || step(mac, SlotEvent.Connect(peerMac.orEmpty(), samePinnedMac = false, pinned = mac != null))
                    .actions.firstOrNull() != SlotAction.ADOPT
            ) {
                log("session supersede abandoned: the slot changed hands")
                return@withLock null
            }
            adoptNow(mac, create())
        }
    }

    /** Records the created session as its place's live one (the ADOPT action). */
    private fun <T : LiveSession> adoptNow(mac: String?, session: T): T {
        val from = slotOf(mac)
        put(mac, SessionSlot.adopt(from, mac, session))
        log("session slot: ${SessionSlot.describe(from)} --adopted--> ${SessionSlot.describe(slotOf(mac))}")
        return session
    }

    /** A free slot leaves the table; a Mac that connects goes to its end. */
    private fun put(mac: String?, state: SlotState<LiveSession>) {
        if (mac == null) {
            pairing = state
            return
        }
        if (state is SlotState.Free || slots[mac] == null) slots.remove(mac)
        if (state !is SlotState.Free) slots[mac] = state
    }

    /** Runs one transition of a place's slot machine and logs it. The lock is held. */
    private fun step(mac: String?, event: SlotEvent): SlotStep<LiveSession> {
        val from = slotOf(mac)
        val next = SessionSlot.transition(from, event)
        put(mac, next.next)
        if (next.next != from) {
            log("session slot: ${SessionSlot.describe(from)} --${SessionSlot.describe(event)}--> ${SessionSlot.describe(next.next)}")
        }
        return next
    }

    private fun dropOnOwnThread(session: LiveSession) {
        closer.execute {
            runCatching { session.close() }.onFailure {
                // Class only: never a message that could carry an address.
                log("session close failed: ${it.javaClass.simpleName}")
            }
        }
    }

    companion object {
        /**
         * The hand-over bound (PAIR-21): the old session's teardown normally
         * ends in well under a second; a slower one is answered `busy` and the
         * old session keeps the slot until its own teardown ends.
         */
        const val HANDOFF_WAIT_MS = 2_000L

        /** One daemon for every drop: a stuck TLS close must never cost a thread. */
        private fun daemonThread(): Executor = Executors.newSingleThreadExecutor { r ->
            Thread(r, "contigua-session-drop").apply { isDaemon = true }
        }
    }
}
