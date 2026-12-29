package app.contigua.server

import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * Which of its windows each Mac hears (docs/design/audio.md "Several Macs").
 * One Mac hears what it always did. With more, each hears its own windows'
 * apps; an app two of them show, and the whole phone's sound, which only one
 * capture can carry, go to the Mac used last.
 */
internal object SoundShare {

    /**
     * @param wants what each Mac would hear alone, the one that asked last at the end
     * @param lastUsed the Mac used last, or null
     * @param mixes false once this phone refused to capture for two Macs at a time
     * @return the windows each Mac's capture follows; a Mac left with none is silent
     */
    fun <S> share(
        wants: Map<S, List<CaptureWindow>>,
        lastUsed: S?,
        mixes: Boolean,
        uidOf: (String) -> Int?,
    ): Map<S, List<CaptureWindow>> {
        val plans = wants.mapValues { (_, windows) -> AudioFollow.plan(windows, uidOf) }
            .filterValues { it !is FollowPlan.Idle }
        if (plans.size < 2) return wants
        // The first in line gets what cannot be shared.
        val line = plans.keys.reversed().sortedByDescending { it == lastUsed }
        if (!mixes || plans.values.any { it is FollowPlan.AllAudio }) {
            return wants.mapValues { (mac, windows) -> if (mac == line.first()) windows else emptyList() }
        }
        val owner = HashMap<Int, S>()
        for (mac in line) for (uid in (plans.getValue(mac) as FollowPlan.PerApp).uids) owner.putIfAbsent(uid, mac)
        return wants.mapValues { (mac, windows) ->
            windows.filter { window ->
                val uid = (window as? CaptureWindow.App)?.let { uidOf(it.pkg) }
                uid == null || owner[uid] == mac
            }
        }
    }
}

/**
 * The phone's sound, shared by the sessions of several Macs (#558). Each gets
 * a [seat] with a capture of its own; what a capture follows is cut to its share
 * ([SoundShare]) before it sees it. The one that loses something always lets go
 * before the one that gains it starts.
 */
class AudioSeats(
    /**
     * Builds one capture. It asks `alone` before it falls back to the whole phone's
     * sound, and calls `refused` instead when it may not.
     */
    private val make: (alone: () -> Boolean, refused: () -> Unit) -> AudioCaptureLayer,
    private val uidOf: (String) -> Int?,
    private val log: (String) -> Unit = {},
    /** Where a change of the Mac used last is settled: never the thread that reads its clicks. */
    private val background: Executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-audio-share").apply { isDaemon = true }
    },
) {
    private val lock = Any()
    /** The seats that want sound, in the order they asked. */
    private val wanting = LinkedHashMap<Seat, () -> List<CaptureWindow>>()
    private var shares: Map<Seat, List<CaptureWindow>> = emptyMap()
    private var mixes = true
    @Volatile private var lastUsed: Seat? = null

    fun seat(): Seat = Seat()

    /** The lock is held. */
    private fun decide() {
        val next = SoundShare.share(wanting.mapValues { it.value() }, lastUsed, mixes, uidOf)
        if (next.size > 1 && next != shares) {
            log("audio: ${next.values.count { it.isNotEmpty() }} of ${next.size} Macs hear their windows")
        }
        shares = next
    }

    /** Re-reads every share and moves the captures to it. The lock is held. */
    private fun settle() {
        val couldMix = mixes
        decide()
        val seats = wanting.keys.toList()
        // Who has less now lets go first.
        for (seat in seats.sortedBy { shares[it].orEmpty().size }) seat.layer.onWindowsChanged(seat.sink)
        // A capture was refused beside another: share again, one Mac at a time.
        if (couldMix && !mixes) settle()
    }

    inner class Seat internal constructor() : AudioCaptureLayer {
        internal val layer: AudioCaptureLayer = make({ synchronized(lock) { wanting.keys.none { it !== this && it.layer.isRunning } } }, {
            log("audio: this phone can't capture for two Macs at once")
            mixes = false
        })
        internal var sink: AudioSink? = null

        override val isRunning: Boolean get() = layer.isRunning

        override fun start(sink: AudioSink, preferredCodecs: List<Int>, windows: () -> List<CaptureWindow>) =
            synchronized(lock) {
                val couldMix = mixes
                this.sink = sink
                wanting.remove(this)
                wanting[this] = windows
                decide()
                for (seat in wanting.keys.toList()) {
                    if (seat !== this) seat.layer.onWindowsChanged(seat.sink)
                }
                layer.start(sink, preferredCodecs) { synchronized(lock) { shares[this].orEmpty() } }
                if (couldMix && !mixes) settle()
            }

        override fun onWindowsChanged(owner: AudioSink?) = synchronized(lock) {
            if (this in wanting) settle()
        }

        override fun stop() = synchronized(lock) {
            wanting.remove(this)
            if (lastUsed === this) lastUsed = null
            layer.stop()
            if (wanting.isNotEmpty()) settle() else shares = emptyMap()
        }

        /** The person clicked, typed or scrolled in one of this Mac's windows, or opened one. */
        fun used() {
            if (lastUsed === this) return
            lastUsed = this
            background.execute { synchronized(lock) { if (wanting.size > 1) settle() } }
        }
    }
}
