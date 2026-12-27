package app.contigua.server

import app.contigua.server.SharedChoice.OFF
import app.contigua.server.SharedChoice.ON
import app.contigua.server.SharedChoice.UNKNOWN
import app.contigua.server.SharedChoice.UNSET
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [NOTIFY-1] [NOTIFY-27] the switch the phone owns: every state and event, and the orders that matter. */
class SharedSwitchTest {

    private fun send(choice: SharedChoice) = SharedSwitchAction.SendState(choice)
    private fun tell(on: Boolean, ifUnset: Boolean = false) = SharedSwitchAction.NotifyApp(on, ifUnset)
    private fun step(state: SharedChoice, event: SharedSwitchEvent) = SharedSwitches.transition(state, event)

    /** [NOTIFY-1] only a stored or sent "on" is on. */
    @Test
    fun onlyOnIsOn() {
        assertEquals(listOf(ON), SharedChoice.values().filter { it.isOn })
        assertEquals(UNSET, SharedChoice.stored(null))
        assertEquals(OFF, SharedChoice.stored(false))
        assertEquals(ON, SharedChoice.stored(true))
        assertFalse("a fresh shell copy is off", SharedSwitch().isOn)
    }

    /** [NOTIFY-1] a welcome tells the Mac the phone's value and changes nothing. */
    @Test
    fun welcomeSendsTheValue() {
        for (state in SharedChoice.values()) {
            assertEquals(SharedSwitchStep(state, listOf(send(state))), step(state, SharedSwitchEvent.Welcome))
        }
    }

    /** [NOTIFY-1] the app's value replaces the copy from every state; the Mac hears a change once. */
    @Test
    fun thePhonesValueAlwaysWins() {
        for (state in SharedChoice.values()) {
            for (stored in listOf(null, false, true)) {
                val next = SharedChoice.stored(stored)
                val expected = if (next == state) emptyList() else listOf(send(next))
                assertEquals("$state $stored", SharedSwitchStep(next, expected), step(state, SharedSwitchEvent.PhoneSaid(stored)))
            }
        }
    }

    /** [NOTIFY-1] a person's flip on the Mac is taken from every state, told to the app on a change, always answered. */
    @Test
    fun theMacsFlipIsTakenAndAnswered() {
        for (state in SharedChoice.values()) {
            for (on in listOf(false, true)) {
                val next = SharedChoice.of(on)
                val expected = if (next == state) listOf(send(next)) else listOf(tell(on), send(next))
                assertEquals("$state $on", SharedSwitchStep(next, expected), step(state, SharedSwitchEvent.MacSaid(on)))
            }
        }
    }

    /** [NOTIFY-27] a Mac's older choice fills only an unset switch, from no other state. */
    @Test
    fun anOlderChoiceFillsOnlyAnUnsetSwitch() {
        assertEquals(
            SharedSwitchStep(ON, listOf(tell(true, ifUnset = true), send(ON))),
            step(UNSET, SharedSwitchEvent.MacSaid(true, ifUnset = true)),
        )
        assertEquals(
            SharedSwitchStep(OFF, listOf(tell(false, ifUnset = true), send(OFF))),
            step(UNSET, SharedSwitchEvent.MacSaid(false, ifUnset = true)),
        )
        for (state in listOf(UNKNOWN, OFF, ON)) {
            for (on in listOf(false, true)) {
                assertEquals("$state $on", SharedSwitchStep(state, listOf(send(state))), step(state, SharedSwitchEvent.MacSaid(on, ifUnset = true)))
            }
        }
    }

    /** [NOTIFY-27] the hand-over happens once: a later off on the phone stands at every reconnect. */
    @Test
    fun aHandOverNeverTurnsSharingOnAgain() {
        val switch = SharedSwitch()
        switch.apply(SharedSwitchEvent.PhoneSaid(null))
        switch.apply(SharedSwitchEvent.MacSaid(true, ifUnset = true))
        assertTrue(switch.isOn)
        switch.apply(SharedSwitchEvent.PhoneSaid(false))
        repeat(2) {
            assertEquals(listOf(send(OFF)), switch.apply(SharedSwitchEvent.Welcome))
            assertEquals(listOf(send(OFF)), switch.apply(SharedSwitchEvent.MacSaid(true, ifUnset = true)))
            assertFalse(switch.isOn)
        }
    }

    /** [NOTIFY-27] the hand-over crossed a flip on the phone: the app's stored off ends it. */
    @Test
    fun anOffMadeWhileTheHandOverWasOnItsWayWins() {
        val switch = SharedSwitch(UNSET)
        switch.apply(SharedSwitchEvent.MacSaid(true, ifUnset = true))
        assertEquals(listOf(send(OFF)), switch.apply(SharedSwitchEvent.PhoneSaid(false)))
        assertFalse(switch.isOn)
    }

    /** [NOTIFY-1] flipped on the phone while no Mac was there: the next welcome says so. */
    @Test
    fun aFlipWhileApartIsTheNextWelcome() {
        val switch = SharedSwitch(ON)
        switch.apply(SharedSwitchEvent.PhoneSaid(false))
        assertEquals(listOf(send(OFF)), switch.apply(SharedSwitchEvent.Welcome))
    }
}
