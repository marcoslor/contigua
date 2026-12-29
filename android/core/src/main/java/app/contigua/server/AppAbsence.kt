package app.contigua.server

/**
 * How long the shell service waits for an app that went away (PHONE-36, #503).
 *
 * The service outlives the app's process on purpose: an app that comes back
 * within the wait finds it again. One whose Shizuku server also ended is never
 * found again; Shizuku starts another beside it, and the old one would keep its
 * port and its process for good. Such a service ends itself.
 */
object AppAbsence {

    sealed interface State {
        /** The app holds the service, or has not come for it yet. */
        data object Here : State

        /** The app is gone; [wait] names the one timer that may end it. */
        data class Away(val wait: Int) : State

        /** The service is ending. */
        data object Over : State
    }

    sealed interface Event {
        data object AppCame : Event
        data object AppGone : Event

        /** The timer started for [wait] ran out. */
        data class WaitOver(val wait: Int) : Event
    }

    sealed interface Action {
        data class StartWait(val wait: Int) : Action
        data object EndService : Action
    }

    data class Transition(val state: State, val actions: List<Action>)

    /** Longer than the app's slowest retry for its binder (60 s, PHONE-23). */
    const val WAIT_MS = 150_000L

    /** [last] is the newest wait ever started, so a late timer never ends a newer absence. */
    fun transition(state: State, event: Event, last: Int): Transition = when (state) {
        State.Over -> Transition(state, emptyList())
        State.Here -> when (event) {
            Event.AppCame -> Transition(state, emptyList())
            Event.AppGone -> Transition(State.Away(last + 1), listOf(Action.StartWait(last + 1)))
            is Event.WaitOver -> Transition(state, emptyList())
        }
        is State.Away -> when (event) {
            Event.AppCame -> Transition(State.Here, emptyList())
            Event.AppGone -> Transition(state, emptyList())
            is Event.WaitOver ->
                if (event.wait == state.wait) Transition(State.Over, listOf(Action.EndService))
                else Transition(state, emptyList())
        }
    }

    fun describe(state: State): String = when (state) {
        State.Here -> "here"
        is State.Away -> "away"
        State.Over -> "over"
    }
}
