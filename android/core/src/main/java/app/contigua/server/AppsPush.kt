package app.contigua.server

/**
 * DECK-35: while a session is up, a package change on the phone pushes one fresh
 * `apps` to the Mac, debounced, so the Deck and Spotlight follow an install or
 * an uninstall without a reconnect.
 *
 * One pure machine owns the watch's lifecycle and the debounce: the session
 * feeds it events with its own clock and performs the actions. A change waits
 * for [Timing.quietMs] of quiet, but never longer than [Timing.maxWaitMs] after
 * the first change of a burst. Every change schedules one wake at the burst's
 * due time, and that due time never moves earlier, so a tick before it is
 * stale and does nothing: the latest wake is still to come.
 */
class AppsPush(private val timing: Timing = Timing()) {

    data class Timing(val quietMs: Long = QUIET_MS, val maxWaitMs: Long = MAX_WAIT_MS)

    sealed interface State {
        /** Before `welcome`: nothing is watched. */
        object Off : State

        /** The session asked the platform for the watch and waits for its answer. */
        object Starting : State

        /** The watch is up and nothing is pending. */
        object Watching : State

        /** [changes] changes since [firstAtMs], the latest at [lastAtMs]; a push is due. */
        data class Pending(val firstAtMs: Long, val lastAtMs: Long, val changes: Int) : State

        /** The phone refused the watch: this session pushes nothing. */
        object Unavailable : State

        /** The session ended: terminal, nothing is pushed after it. */
        object Ended : State
    }

    sealed interface Event {
        /** `welcome` went out. */
        object Start : Event

        /** The platform's answer to [Action.Register]. */
        data class Registered(val ok: Boolean) : Event

        /** One package change, at the session's clock. */
        data class Changed(val nowMs: Long) : Event

        /** A wake the session scheduled for [Action.WakeAt]. */
        data class Tick(val nowMs: Long) : Event

        /** The session is ending. */
        object Stop : Event
    }

    sealed interface Action {
        /** Start the platform's package watch, then feed [Event.Registered]. */
        object Register : Action

        /** Stop the platform's package watch. */
        object Unregister : Action

        /** Feed [Event.Tick] at [atMs] on the session's clock. */
        data class WakeAt(val atMs: Long) : Action

        /** Read the list and send it when it differs from the last one sent. */
        data class Push(val changes: Int) : Action
    }

    fun step(state: State, event: Event): Pair<State, List<Action>> = when (state) {
        State.Off -> when (event) {
            Event.Start -> State.Starting to listOf(Action.Register)
            Event.Stop -> State.Ended to emptyList()
            is Event.Registered, is Event.Changed, is Event.Tick -> state to emptyList()
        }
        State.Starting -> when (event) {
            is Event.Registered ->
                (if (event.ok) State.Watching else State.Unavailable) to emptyList()
            // A change may beat the platform's answer: it is kept, not lost.
            is Event.Changed -> firstChange(event.nowMs)
            Event.Stop -> State.Ended to listOf(Action.Unregister)
            Event.Start, is Event.Tick -> state to emptyList()
        }
        State.Watching -> when (event) {
            is Event.Changed -> firstChange(event.nowMs)
            Event.Stop -> State.Ended to listOf(Action.Unregister)
            // A tick here is one a push already answered.
            Event.Start, is Event.Registered, is Event.Tick -> state to emptyList()
        }
        is State.Pending -> when (event) {
            is Event.Changed -> {
                val next = State.Pending(state.firstAtMs, event.nowMs, state.changes + 1)
                next to listOf(Action.WakeAt(due(next)))
            }
            is Event.Tick ->
                if (event.nowMs >= due(state)) {
                    State.Watching to listOf(Action.Push(state.changes))
                } else {
                    // A later wake is already scheduled for the due time.
                    state to emptyList()
                }
            Event.Stop -> State.Ended to listOf(Action.Unregister)
            Event.Start, is Event.Registered -> state to emptyList()
        }
        State.Unavailable -> when (event) {
            Event.Stop -> State.Ended to emptyList()
            Event.Start, is Event.Registered, is Event.Changed, is Event.Tick -> state to emptyList()
        }
        State.Ended -> state to emptyList()
    }

    private fun firstChange(nowMs: Long): Pair<State, List<Action>> {
        val pending = State.Pending(nowMs, nowMs, 1)
        return pending to listOf(Action.WakeAt(due(pending)))
    }

    /** The burst's push time: quiet after the latest change, capped after the first. */
    private fun due(pending: State.Pending): Long =
        minOf(pending.lastAtMs + timing.quietMs, pending.firstAtMs + timing.maxWaitMs)

    companion object {
        /** The quiet window after the last change of a burst. */
        const val QUIET_MS = 500L

        /** The longest a burst's first change waits for its push. */
        const val MAX_WAIT_MS = 2_000L
    }
}
