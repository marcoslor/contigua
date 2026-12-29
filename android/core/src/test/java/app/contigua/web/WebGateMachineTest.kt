package app.contigua.web

import app.contigua.web.GateAction.CLOSE
import app.contigua.web.GateAction.HAND_OVER
import app.contigua.web.GateAction.PROVE
import app.contigua.web.GateAction.SAY_NOT_LOCAL
import app.contigua.web.GateEvent.ChannelsOpen
import app.contigua.web.GateEvent.Late
import app.contigua.web.GateEvent.Lost
import app.contigua.web.GateEvent.Proof
import app.contigua.web.GateEvent.Stop
import app.contigua.web.GateState.Closed
import app.contigua.web.GateState.Connecting
import app.contigua.web.GateState.HandedOver
import app.contigua.web.GateState.Proving
import org.junit.Assert.assertEquals
import org.junit.Test

/** WEB-6, WEB-7, WEB-10, WEB-36: the gate's and the listener's tables, every pair of state and event. */
class WebGateMachineTest {
    private val proofs = ProofBy.entries.flatMap { listOf(Proof(it, true), Proof(it, false)) }
    private val events: List<GateEvent> = listOf(ChannelsOpen, Late, Lost, Stop) + proofs

    private fun table(state: GateState, vararg rows: Pair<GateEvent, Pair<GateState, List<GateAction>>>) {
        val said = rows.toMap()
        for (event in events) assertEquals("$state $event", said[event] ?: (state to emptyList<GateAction>()), GateMachine.step(state, event))
    }

    private val ends = Closed to listOf(CLOSE)

    @Test
    fun connectingWaitsForTheChannels() {
        for (invited in listOf(true, false)) {
            val rows = proofs.map { it to ends } + listOf(ChannelsOpen to (Proving(invited) to listOf(PROVE)), Late to ends, Lost to ends, Stop to ends)
            table(Connecting(invited), *rows.toTypedArray())
        }
    }

    @Test
    fun aPairedBrowserHasToBeTheOneItsNoteWasFrom() {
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

    @Test
    fun oneIdleConnectionWhileItIsWanted() {
        val on = ListenEvent.Wanted(true)
        val off = ListenEvent.Wanted(false)
        val all = listOf(on, off, ListenEvent.Opened, ListenEvent.Lost, ListenEvent.Due, ListenEvent.NetworkChanged)
        fun rows(state: ListenState, vararg rows: Pair<ListenEvent, Pair<ListenState, List<ListenAction>>>) {
            val said = rows.toMap()
            for (event in all) assertEquals("$state $event", said[event] ?: (state to emptyList<ListenAction>()), ListenMachine.step(state, event))
        }
        val connect = ListenAction.Connect
        val hangUp = ListenAction.Disconnect
        val again = ListenState.Connecting(0) to listOf(hangUp, connect)
        rows(ListenState.Off, on to (ListenState.Connecting(0) to listOf(connect)))
        rows(
            ListenState.Connecting(1), off to (ListenState.Off to listOf(hangUp)), ListenEvent.Opened to (ListenState.Listening to emptyList()),
            ListenEvent.Lost to (ListenState.Waiting(2) to listOf(ListenAction.Wait(5_000))), ListenEvent.NetworkChanged to again,
        )
        rows(
            ListenState.Listening, off to (ListenState.Off to listOf(hangUp)),
            ListenEvent.Lost to (ListenState.Waiting(1) to listOf(ListenAction.Wait(1_000))), ListenEvent.NetworkChanged to again,
        )
        rows(
            ListenState.Waiting(2), off to (ListenState.Off to listOf(ListenAction.CancelWait)),
            ListenEvent.Due to (ListenState.Connecting(2) to listOf(connect)),
            ListenEvent.NetworkChanged to (ListenState.Connecting(0) to listOf(ListenAction.CancelWait, connect)),
        )
        assertEquals(listOf(1_000L, 5_000L, 15_000L, 60_000L, 300_000L, 300_000L), (1..6).map(ListenMachine::wait))
    }
}
