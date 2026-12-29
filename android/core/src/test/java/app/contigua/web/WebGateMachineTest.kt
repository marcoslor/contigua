package app.contigua.web

import app.contigua.web.GateAction.ANSWER
import app.contigua.web.GateAction.CLOSE
import app.contigua.web.GateAction.HAND_OVER
import app.contigua.web.GateAction.PROVE
import app.contigua.web.GateAction.SAY_NOT_LOCAL
import app.contigua.web.GateEvent.Called
import app.contigua.web.GateEvent.ChannelsOpen
import app.contigua.web.GateEvent.Late
import app.contigua.web.GateEvent.Lost
import app.contigua.web.GateEvent.Proof
import app.contigua.web.GateEvent.Stop
import app.contigua.web.GateState.Awaiting
import app.contigua.web.GateState.Closed
import app.contigua.web.GateState.Connecting
import app.contigua.web.GateState.HandedOver
import app.contigua.web.GateState.Proving
import org.junit.Assert.assertEquals
import org.junit.Test

/** WEB-5, WEB-6, WEB-7, WEB-36: the gate's table, every pair of state and event. */
class WebGateMachineTest {
    private val proofs = ProofBy.entries.flatMap { listOf(Proof(it, true), Proof(it, false)) }
    private val events: List<GateEvent> = listOf(Called, ChannelsOpen, Late, Lost, Stop) + proofs

    private fun table(state: GateState, vararg rows: Pair<GateEvent, Pair<GateState, List<GateAction>>>) {
        val said = rows.toMap()
        for (event in events) assertEquals("$state $event", said[event] ?: (state to emptyList<GateAction>()), GateMachine.step(state, event))
    }

    private val ends = Closed to listOf(CLOSE)

    @Test
    fun aScanIsGoodForOneCall() = table(Awaiting, Called to (Connecting(invited = true) to listOf(ANSWER)), Late to ends, Lost to ends, Stop to ends)

    @Test
    fun connectingWaitsForTheChannels() {
        for (invited in listOf(true, false)) {
            val rows = proofs.map { it to ends } + listOf(ChannelsOpen to (Proving(invited) to listOf(PROVE)), Late to ends, Lost to ends, Stop to ends)
            table(Connecting(invited), *rows.toTypedArray())
        }
    }

    @Test
    fun aPairedBrowserHasToBeTheOneWhoseKeyItCalledWith() {
        val over = HandedOver to listOf(HAND_OVER)
        table(
            Proving(invited = false), Late to ends, Lost to ends, Stop to ends,
            Proof(ProofBy.PINNED, true) to over, Proof(ProofBy.PINNED, false) to over,
            Proof(ProofBy.STRANGER, true) to ends, Proof(ProofBy.STRANGER, false) to ends,
            Proof(ProofBy.NOBODY, true) to ends, Proof(ProofBy.NOBODY, false) to ends,
        )
    }

    @Test
    fun aStrangerPairsOnlyOnThePhonesOwnNetwork() {
        val over = HandedOver to listOf(HAND_OVER)
        table(
            Proving(invited = true), Late to ends, Lost to ends, Stop to ends,
            Proof(ProofBy.STRANGER, true) to over, Proof(ProofBy.STRANGER, false) to (Closed to listOf(SAY_NOT_LOCAL, CLOSE)),
            Proof(ProofBy.PINNED, true) to over, Proof(ProofBy.PINNED, false) to over,
            Proof(ProofBy.NOBODY, true) to ends, Proof(ProofBy.NOBODY, false) to ends,
        )
    }

    @Test
    fun afterTheHandOverOnlyAnEndCounts() {
        table(HandedOver, Lost to ends, Stop to ends)
        table(Closed)
    }
}
