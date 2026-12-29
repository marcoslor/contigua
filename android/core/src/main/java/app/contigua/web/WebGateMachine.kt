package app.contigua.web

/**
 * One browser's connection, from its note to the phone server (docs/specs/web.md, "The gate"). Pure: the caller performs the
 * actions. A note never reaches a connection that has begun, so what a proof covers holds for its whole life (WEB-5).
 */
sealed interface GateState {
    /** The library is connecting. [invited] by a QR, else met with a paired browser's key. */
    data class Connecting(val invited: Boolean) : GateState
    data class Proving(val invited: Boolean) : GateState
    data object HandedOver : GateState
    data object Closed : GateState
}

/** What a browser's proof showed. */
enum class ProofBy {
    /** The signature, the role or the pin is wrong, or it was no proof at all. */
    NOBODY,

    /** The paired browser this note was from, or on an invitation one this phone already pins. */
    PINNED,

    /** A browser this phone does not know. */
    STRANGER,
}

sealed interface GateEvent {
    data object ChannelsOpen : GateEvent
    /** The first message, judged. [direct]: the browser is on a network of this phone's own (WEB-7). */
    data class Proof(val by: ProofBy, val direct: Boolean) : GateEvent
    data object Late : GateEvent
    /** The connection failed, or the phone server closed its end. */
    data object Lost : GateEvent
    /** Connections are off, this browser is forgotten, or the app's identity is gone. */
    data object Stop : GateEvent
}

enum class GateAction {
    PROVE,
    /** To the phone server; after an invitation with what a pairing's code needs (WEB-8). */
    HAND_OVER,
    SAY_NOT_LOCAL,
    CLOSE,
}

object GateMachine {
    /** A connection that has not proved itself by then ends (WEB-36). */
    const val LATE_MS = 15_000L
    const val MAX_TRYING = 3

    fun step(state: GateState, event: GateEvent): Pair<GateState, List<GateAction>> {
        fun closed(vararg first: GateAction) = GateState.Closed to first.toList() + GateAction.CLOSE
        val same = state to emptyList<GateAction>()
        return when (state) {
            is GateState.Connecting -> when (event) {
                GateEvent.ChannelsOpen -> GateState.Proving(state.invited) to listOf(GateAction.PROVE)
                is GateEvent.Proof -> closed() // before the channels are open there is nobody to say it
                GateEvent.Late, GateEvent.Lost, GateEvent.Stop -> closed()
            }
            is GateState.Proving -> when (event) {
                GateEvent.ChannelsOpen -> same
                is GateEvent.Proof -> when {
                    event.by == ProofBy.NOBODY || (event.by == ProofBy.STRANGER && !state.invited) -> closed()
                    event.by == ProofBy.PINNED || event.direct -> GateState.HandedOver to listOf(GateAction.HAND_OVER)
                    else -> closed(GateAction.SAY_NOT_LOCAL)
                }
                GateEvent.Late, GateEvent.Lost, GateEvent.Stop -> closed()
            }
            GateState.HandedOver -> when (event) {
                GateEvent.ChannelsOpen, is GateEvent.Proof, GateEvent.Late -> same
                GateEvent.Lost, GateEvent.Stop -> closed()
            }
            GateState.Closed -> same
        }
    }
}

/**
 * The one idle connection to the meeting server (WEB-10): only while a browser is paired and connections are on.
 */
sealed interface ListenState {
    data object Off : ListenState
    /** [failures] in a row before this try. */
    data class Connecting(val failures: Int) : ListenState
    data object Listening : ListenState
    data class Waiting(val failures: Int) : ListenState
}

sealed interface ListenEvent {
    data class Wanted(val on: Boolean) : ListenEvent
    data object Opened : ListenEvent
    data object Lost : ListenEvent
    data object Due : ListenEvent
    /** The phone has a network again, or another one: the old connection is dead or useless. */
    data object NetworkChanged : ListenEvent
}

sealed interface ListenAction {
    data object Connect : ListenAction
    data object Disconnect : ListenAction
    data class Wait(val ms: Long) : ListenAction
    data object CancelWait : ListenAction
}

object ListenMachine {
    private val WAITS = longArrayOf(1_000, 5_000, 15_000, 60_000, 300_000)

    fun wait(failures: Int): Long = WAITS[(failures - 1).coerceIn(0, WAITS.size - 1)]

    fun step(state: ListenState, event: ListenEvent): Pair<ListenState, List<ListenAction>> {
        val same = state to emptyList<ListenAction>()
        val off = event == ListenEvent.Wanted(false)
        fun failed(before: Int): Pair<ListenState, List<ListenAction>> =
            ListenState.Waiting(before + 1) to listOf(ListenAction.Wait(wait(before + 1)))
        val again = ListenState.Connecting(0) to listOf(ListenAction.Disconnect, ListenAction.Connect)
        return when (state) {
            ListenState.Off -> if (event == ListenEvent.Wanted(true)) ListenState.Connecting(0) to listOf(ListenAction.Connect) else same
            is ListenState.Connecting -> when {
                off -> ListenState.Off to listOf(ListenAction.Disconnect)
                event == ListenEvent.Opened -> ListenState.Listening to emptyList()
                event == ListenEvent.Lost -> failed(state.failures)
                event == ListenEvent.NetworkChanged -> again
                else -> same
            }
            ListenState.Listening -> when {
                off -> ListenState.Off to listOf(ListenAction.Disconnect)
                event == ListenEvent.Lost -> failed(0)
                event == ListenEvent.NetworkChanged -> again
                else -> same
            }
            is ListenState.Waiting -> when {
                off -> ListenState.Off to listOf(ListenAction.CancelWait)
                event == ListenEvent.Due -> ListenState.Connecting(state.failures) to listOf(ListenAction.Connect)
                event == ListenEvent.NetworkChanged -> ListenState.Connecting(0) to listOf(ListenAction.CancelWait, ListenAction.Connect)
                else -> same
            }
        }
    }
}
