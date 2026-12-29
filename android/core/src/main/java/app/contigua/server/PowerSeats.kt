package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList

/** What one Mac's session asks of the phone's power (docs/specs/controls.md CTRL-14). */
internal data class PowerWish(
    /** Its open app windows' displays, covered ones included. */
    val displays: List<Int> = emptyList(),
    val allPaused: Boolean = false,
    /** Its Phone Mirror is open, covered or not. */
    val mirrorOpen: Boolean = false,
    /** Its Phone Mirror is open and seen. */
    val mirroring: Boolean = false,
    /** It asked for Turn Off Phone Screen and has not taken that back. */
    val panelOff: Boolean = false,
    val ignorePower: Boolean = false,
) {
    val idle: Boolean get() = displays.isEmpty() && !mirrorOpen && !panelOff
}

/** The one wish the phone acts on, from every session's. */
internal fun combinePower(wishes: Collection<PowerWish>): PowerWish {
    val windows = wishes.filter { it.displays.isNotEmpty() }
    val askers = wishes.filter { it.panelOff }
    // A hold lasts while somebody who asked for it is looking: another Mac's
    // mirror neither keeps the screen dark nor lights it.
    val mirrors = askers.ifEmpty { wishes }
    return PowerWish(
        displays = windows.flatMap { it.displays }.distinct(),
        allPaused = windows.isNotEmpty() && windows.all { it.allPaused },
        mirrorOpen = mirrors.any { it.mirrorOpen },
        mirroring = mirrors.any { it.mirroring },
        panelOff = askers.isNotEmpty(),
        ignorePower = askers.any { it.ignorePower },
    )
}

/**
 * The phone's one [Power], shared by the sessions of several Macs (#558). Each
 * session gets a [seat] and uses it as if it were alone; the phone hears what
 * they want together, so a Mac that leaves takes only its own wish with it.
 */
class PowerSeats(private val power: Power) {

    /** Guards the wishes and keeps the calls into [power] in the order they were decided. */
    private val lock = Any()
    private val wishes = LinkedHashMap<Seat, PowerWish>()
    private var combined = PowerWish()

    /** The seats that hear `state.panel`; read without the lock. */
    private val listening = CopyOnWriteArrayList<Seat>()

    init {
        power.onPanelChanged = ::panelChanged
    }

    fun seat(): Power = Seat()

    /** The lock is held. */
    private fun change(seat: Seat, wish: PowerWish) {
        val before = combined
        settle(seat, wish)
        endHoldLeftBehind(before)
        push()
    }

    /** The lock is held. */
    private fun settle(seat: Seat, wish: PowerWish?) {
        if (wish == null) wishes.remove(seat) else wishes[seat] = wish
        combined = combinePower(wishes.values)
    }

    /**
     * An asker left the hold. With nobody's mirror open the closed window ends
     * it by itself; another Mac's open mirror would keep it, so it is ended here.
     */
    private fun endHoldLeftBehind(before: PowerWish) {
        if (!before.panelOff) return
        if (!combined.panelOff) {
            if (combined.mirrorOpen) power.setMirrorPanelOff(false)
        } else if (combined.ignorePower != before.ignorePower) {
            power.setMirrorPanelOff(true, combined.ignorePower)
        }
    }

    private fun push() {
        val now = combined
        power.setActiveStreams(now.displays, now.allPaused, now.mirroring, now.mirrorOpen)
    }

    /** A request changes whose mirrors count, and only that. The lock is held. */
    private fun pushIfMirrorsChanged(before: PowerWish) {
        if (combined.mirroring != before.mirroring || combined.mirrorOpen != before.mirrorOpen) push()
    }

    private fun panelChanged(off: Boolean) {
        synchronized(lock) {
            // Lit while an asker is looking, and by none of the calls above:
            // the person pressed the power button. The hold is over for all.
            if (!off && combined.panelOff && combined.mirroring) forgetRequests()
        }
        for (seat in listening) seat.onPanelChanged?.invoke(off)
    }

    /** The lock is held. */
    private fun forgetRequests() {
        for ((seat, wish) in wishes.toMap()) wishes[seat] = wish.copy(panelOff = false, ignorePower = false)
        combined = combinePower(wishes.values)
    }

    private inner class Seat : Power {
        private var ended = false

        private val wish: PowerWish get() = wishes[this] ?: PowerWish()

        override fun onInput(displayId: Int) = power.onInput(displayId)

        override fun wakeScreen(): WakeResult = power.wakeScreen()

        override val panelHeldOff: Boolean get() = power.panelHeldOff

        @Volatile
        override var onPanelChanged: ((off: Boolean) -> Unit)? = null
            set(value) {
                field = value
                if (value == null) listening.remove(this) else listening.addIfAbsent(this)
            }

        override fun setActiveStreams(
            displayIds: List<Int>,
            allPaused: Boolean,
            mirroring: Boolean,
            phoneWindowOpen: Boolean,
        ) {
            synchronized(lock) {
                if (ended) return
                val asked = wish
                change(
                    this,
                    PowerWish(
                        displays = displayIds,
                        allPaused = allPaused,
                        mirrorOpen = phoneWindowOpen,
                        mirroring = mirroring,
                        // Closing the mirror takes the request back.
                        panelOff = asked.panelOff && phoneWindowOpen,
                        ignorePower = asked.ignorePower && phoneWindowOpen,
                    ),
                )
            }
        }

        override fun setMirrorPanelOff(off: Boolean, ignorePower: Boolean): Boolean {
            synchronized(lock) {
                if (ended) return false
                val before = combined
                if (!off) {
                    forgetRequests()
                    val done = power.setMirrorPanelOff(false, ignorePower)
                    pushIfMirrorsChanged(before)
                    return done
                }
                val asked = wish
                settle(this, asked.copy(panelOff = true, ignorePower = ignorePower))
                pushIfMirrorsChanged(before)
                val done = power.setMirrorPanelOff(true, combined.ignorePower)
                if (!done) {
                    val refused = combined
                    settle(this, asked)
                    pushIfMirrorsChanged(refused)
                }
                return done
            }
        }

        override fun onSessionEnded() {
            synchronized(lock) {
                if (ended) return
                ended = true
                val before = combined
                settle(this, null)
                if (combined.idle) {
                    power.onSessionEnded()
                } else {
                    endHoldLeftBehind(before)
                    push()
                }
            }
        }
    }
}
