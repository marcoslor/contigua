package app.contigua.server

import app.contigua.server.AppAbsence.Action
import app.contigua.server.AppAbsence.Event
import app.contigua.server.AppAbsence.State
import org.junit.Assert.assertEquals
import org.junit.Test

/** PHONE-36: every state and event of the wait for an app that went away. */
class AppAbsenceTest {

    private fun check(from: State, event: Event, last: Int, to: State, vararg actions: Action) =
        assertEquals(AppAbsence.Transition(to, actions.toList()), AppAbsence.transition(from, event, last))

    @Test
    fun `PHONE-36 an app that goes starts one wait`() {
        check(State.Here, Event.AppGone, 0, State.Away(1), Action.StartWait(1))
        check(State.Away(1), Event.AppGone, 1, State.Away(1))
    }

    @Test
    fun `PHONE-36 an app that comes back in time keeps the service`() {
        check(State.Away(1), Event.AppCame, 1, State.Here)
        check(State.Here, Event.WaitOver(1), 1, State.Here)
        check(State.Here, Event.AppCame, 1, State.Here)
    }

    @Test
    fun `PHONE-36 the wait that runs out ends the service once`() {
        check(State.Away(1), Event.WaitOver(1), 1, State.Over, Action.EndService)
        for (event in listOf(Event.AppCame, Event.AppGone, Event.WaitOver(1))) check(State.Over, event, 1, State.Over)
    }

    @Test
    fun `PHONE-36 an older wait never ends a newer absence`() {
        check(State.Here, Event.AppGone, 1, State.Away(2), Action.StartWait(2))
        check(State.Away(2), Event.WaitOver(1), 2, State.Away(2))
    }
}
