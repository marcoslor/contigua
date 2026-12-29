package app.contigua.web

/**
 * One browser's connection, from its call to the phone server (docs/specs/web.md, "The gate"). Pure: the caller performs the
 * actions. A name is answered once, so what a proof covers holds for the connection's whole life (WEB-5).
 */
sealed interface GateState {
    /** A QR was scanned: its browser may call once. */
    data object Awaiting : GateState
    /** The library is connecting. [invited] by a QR, else called with a paired browser's key. */
    data class Connecting(val invited: Boolean) : GateState
    data class Proving(val invited: Boolean) : GateState
    data object HandedOver : GateState
    data object Closed : GateState
}

/** What a browser's proof showed. */
enum class ProofBy {
    /** The signature, the role or the pin is wrong, or it was no proof at all. */
    NOBODY,

    /** The paired browser whose key named the call, or on an invitation one this phone already pins. */
    PINNED,

    /** A browser this phone does not know. */
    STRANGER,
}

sealed interface GateEvent {
    data object Called : GateEvent
    data object ChannelsOpen : GateEvent
    /** The first message, judged. [direct]: the browser is on a network of this phone's own (WEB-7). */
    data class Proof(val by: ProofBy, val direct: Boolean) : GateEvent
    data object Late : GateEvent
    /** The connection failed, the phone server closed its end, or the card could not be left. */
    data object Lost : GateEvent
    /** Connections are off, this browser is forgotten, or the app's identity is gone. */
    data object Stop : GateEvent
}

enum class GateAction {
    /** With a new time to be late by. */
    ANSWER,
    PROVE,
    /** To the phone server; after an invitation with what a pairing's code needs (WEB-8). */
    HAND_OVER,
    SAY_NOT_LOCAL,
    CLOSE,
}

object GateMachine {
    /** A connection that has not proved itself by then ends (WEB-36). */
    const val LATE_MS = 15_000L
    /** A scan that brought no call by then: the two are not on one network (WEB-7). */
    const val AWAIT_MS = 20_000L
    const val MAX_TRYING = 3

    fun step(state: GateState, event: GateEvent): Pair<GateState, List<GateAction>> {
        fun closed(vararg first: GateAction) = GateState.Closed to first.toList() + GateAction.CLOSE
        val same = state to emptyList<GateAction>()
        return when (state) {
            GateState.Awaiting -> when (event) {
                GateEvent.Called -> GateState.Connecting(invited = true) to listOf(GateAction.ANSWER)
                GateEvent.ChannelsOpen, is GateEvent.Proof -> same // there is no connection yet
                GateEvent.Late, GateEvent.Lost, GateEvent.Stop -> closed()
            }
            is GateState.Connecting -> when (event) {
                GateEvent.Called -> same
                GateEvent.ChannelsOpen -> GateState.Proving(state.invited) to listOf(GateAction.PROVE)
                is GateEvent.Proof -> closed() // before the channels are open there is nobody to say it
                GateEvent.Late, GateEvent.Lost, GateEvent.Stop -> closed()
            }
            is GateState.Proving -> when (event) {
                GateEvent.Called, GateEvent.ChannelsOpen -> same
                is GateEvent.Proof -> when {
                    event.by == ProofBy.NOBODY || (event.by == ProofBy.STRANGER && !state.invited) -> closed()
                    event.by == ProofBy.PINNED || event.direct -> GateState.HandedOver to listOf(GateAction.HAND_OVER)
                    else -> closed(GateAction.SAY_NOT_LOCAL)
                }
                GateEvent.Late, GateEvent.Lost, GateEvent.Stop -> closed()
            }
            GateState.HandedOver -> when (event) {
                GateEvent.Called, GateEvent.ChannelsOpen, is GateEvent.Proof, GateEvent.Late -> same
                GateEvent.Lost, GateEvent.Stop -> closed()
            }
            GateState.Closed -> same
        }
    }
}
