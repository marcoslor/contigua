package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [PHONE-26] The advertisement's lifecycle: every (state, event) pair, so the
 * card's "Visible to Macs" ([PHONE-1], [PHONE-2]) is only claimed after the
 * system confirmed the registration.
 */
class NsdMachineTest {

    private val register = listOf(NsdAction.Register)
    private val restart = listOf(NsdAction.CancelRetry, NsdAction.Register)
    private val stop = listOf(NsdAction.CancelRetry, NsdAction.Unregister)
    private val none = emptyList<NsdAction>()

    private val allEvents = listOf(
        NsdEvent.Start, NsdEvent.Stop, NsdEvent.Registered, NsdEvent.Failed(3),
        NsdEvent.RetryDue, NsdEvent.NetworkChanged, NsdEvent.Kick,
    )

    private fun assertStep(state: NsdState, event: NsdEvent, next: NsdState, actions: List<NsdAction>) {
        assertEquals("$state + $event", NsdStep(next, actions), NsdMachine.step(state, event))
    }

    // ---- Idle ----------------------------------------------------------

    @Test
    fun `PHONE-26 idle starts the first registration`() {
        assertStep(NsdState.Idle, NsdEvent.Start, NsdState.Registering(1), register)
    }

    @Test
    fun `PHONE-26 idle ignores everything but start`() {
        for (event in allEvents - NsdEvent.Start) assertStep(NsdState.Idle, event, NsdState.Idle, none)
    }

    // ---- Registering ---------------------------------------------------

    @Test
    fun `PHONE-26 a confirmed registration is advertised`() {
        assertStep(NsdState.Registering(2), NsdEvent.Registered, NsdState.Advertised, none)
    }

    @Test
    fun `PHONE-26 a failed registration schedules a doubling retry`() {
        assertStep(NsdState.Registering(1), NsdEvent.Failed(0), NsdState.Retrying(1),
            listOf(NsdAction.ScheduleRetry(2_000)))
        assertStep(NsdState.Registering(2), NsdEvent.Failed(0), NsdState.Retrying(2),
            listOf(NsdAction.ScheduleRetry(4_000)))
        assertStep(NsdState.Registering(3), NsdEvent.Failed(0), NsdState.Retrying(3),
            listOf(NsdAction.ScheduleRetry(8_000)))
    }

    @Test
    fun `PHONE-26 the last failed attempt gives up`() {
        assertStep(NsdState.Registering(NsdMachine.MAX_ATTEMPTS), NsdEvent.Failed(0), NsdState.GaveUp, none)
    }

    @Test
    fun `PHONE-26 registering restarts on start or a network change`() {
        assertStep(NsdState.Registering(3), NsdEvent.Start, NsdState.Registering(1), register)
        assertStep(NsdState.Registering(3), NsdEvent.NetworkChanged, NsdState.Registering(1), register)
    }

    @Test
    fun `PHONE-26 registering stops on stop`() {
        assertStep(NsdState.Registering(2), NsdEvent.Stop, NsdState.Idle, stop)
    }

    @Test
    fun `PHONE-26 registering waits for its own answer`() {
        assertStep(NsdState.Registering(2), NsdEvent.RetryDue, NsdState.Registering(2), none)
        assertStep(NsdState.Registering(2), NsdEvent.Kick, NsdState.Registering(2), none)
    }

    // ---- Advertised ----------------------------------------------------

    @Test
    fun `PHONE-26 advertised registers again on start or a network change`() {
        assertStep(NsdState.Advertised, NsdEvent.Start, NsdState.Registering(1), register)
        assertStep(NsdState.Advertised, NsdEvent.NetworkChanged, NsdState.Registering(1), register)
    }

    @Test
    fun `PHONE-26 advertised stops on stop`() {
        assertStep(NsdState.Advertised, NsdEvent.Stop, NsdState.Idle, stop)
    }

    @Test
    fun `PHONE-26 a registration dropped after it was confirmed is retried`() {
        assertStep(NsdState.Advertised, NsdEvent.Failed(0), NsdState.Retrying(1),
            listOf(NsdAction.ScheduleRetry(2_000)))
    }

    @Test
    fun `PHONE-26 advertised ignores a duplicate confirmation, a stale retry and a kick`() {
        assertStep(NsdState.Advertised, NsdEvent.Registered, NsdState.Advertised, none)
        assertStep(NsdState.Advertised, NsdEvent.RetryDue, NsdState.Advertised, none)
        assertStep(NsdState.Advertised, NsdEvent.Kick, NsdState.Advertised, none)
    }

    // ---- Retrying ------------------------------------------------------

    @Test
    fun `PHONE-26 a due retry is the next attempt`() {
        assertStep(NsdState.Retrying(2), NsdEvent.RetryDue, NsdState.Registering(3), register)
    }

    @Test
    fun `PHONE-26 retrying tries at once with a fresh budget on start, a network change or a kick`() {
        assertStep(NsdState.Retrying(3), NsdEvent.Start, NsdState.Registering(1), restart)
        assertStep(NsdState.Retrying(3), NsdEvent.NetworkChanged, NsdState.Registering(1), restart)
        assertStep(NsdState.Retrying(3), NsdEvent.Kick, NsdState.Registering(1), restart)
    }

    @Test
    fun `PHONE-26 retrying stops on stop`() {
        assertStep(NsdState.Retrying(1), NsdEvent.Stop, NsdState.Idle, stop)
    }

    @Test
    fun `PHONE-26 retrying ignores stale registration callbacks`() {
        assertStep(NsdState.Retrying(1), NsdEvent.Registered, NsdState.Retrying(1), none)
        assertStep(NsdState.Retrying(1), NsdEvent.Failed(0), NsdState.Retrying(1), none)
    }

    // ---- GaveUp --------------------------------------------------------

    @Test
    fun `PHONE-26 gave up tries again on start, a network change or a kick`() {
        assertStep(NsdState.GaveUp, NsdEvent.Start, NsdState.Registering(1), register)
        assertStep(NsdState.GaveUp, NsdEvent.NetworkChanged, NsdState.Registering(1), register)
        assertStep(NsdState.GaveUp, NsdEvent.Kick, NsdState.Registering(1), register)
    }

    @Test
    fun `PHONE-26 gave up stops on stop`() {
        assertStep(NsdState.GaveUp, NsdEvent.Stop, NsdState.Idle, stop)
    }

    @Test
    fun `PHONE-26 gave up ignores stale callbacks and retries`() {
        assertStep(NsdState.GaveUp, NsdEvent.Registered, NsdState.GaveUp, none)
        assertStep(NsdState.GaveUp, NsdEvent.Failed(0), NsdState.GaveUp, none)
        assertStep(NsdState.GaveUp, NsdEvent.RetryDue, NsdState.GaveUp, none)
    }

    // ---- the whole run and the card ------------------------------------

    @Test
    fun `PHONE-1 four failures in a row reach gave up and only then the card says not visible`() {
        var state: NsdState = NsdState.Idle
        val delays = mutableListOf<Long>()
        state = NsdMachine.step(state, NsdEvent.Start).state
        repeat(NsdMachine.MAX_ATTEMPTS) {
            assertFalse("not visible before giving up", NsdMachine.notVisible(state))
            val failed = NsdMachine.step(state, NsdEvent.Failed(0))
            failed.actions.filterIsInstance<NsdAction.ScheduleRetry>().forEach { delays += it.delayMs }
            state = failed.state
            if (state is NsdState.Retrying) state = NsdMachine.step(state, NsdEvent.RetryDue).state
        }
        assertEquals(NsdState.GaveUp, state)
        assertTrue(NsdMachine.notVisible(state))
        assertEquals(listOf(2_000L, 4_000L, 8_000L), delays)
    }

    @Test
    fun `PHONE-2 only gave up is not visible`() {
        assertFalse(NsdMachine.notVisible(NsdState.Idle))
        assertFalse(NsdMachine.notVisible(NsdState.Registering(1)))
        assertFalse(NsdMachine.notVisible(NsdState.Advertised))
        assertFalse(NsdMachine.notVisible(NsdState.Retrying(2)))
        assertTrue(NsdMachine.notVisible(NsdState.GaveUp))
    }

    @Test
    fun `PHONE-26 the log token carries a state and an attempt only`() {
        assertEquals("idle", NsdMachine.token(NsdState.Idle))
        assertEquals("registering:2", NsdMachine.token(NsdState.Registering(2)))
        assertEquals("advertised", NsdMachine.token(NsdState.Advertised))
        assertEquals("retrying:1", NsdMachine.token(NsdState.Retrying(1)))
        assertEquals("gave_up", NsdMachine.token(NsdState.GaveUp))
    }
}
