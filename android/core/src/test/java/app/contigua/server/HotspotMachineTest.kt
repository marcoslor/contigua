package app.contigua.server

import app.contigua.server.HotspotMachine.Action
import app.contigua.server.HotspotMachine.Event
import app.contigua.server.HotspotMachine.State
import app.contigua.server.HotspotMachine.Step
import app.contigua.server.HotspotShare.MOBILE
import app.contigua.server.HotspotShare.WIFI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/** The hotspot's machine, every state against every event (docs/specs/controls.md CTRL-18 to CTRL-30). */
class HotspotMachineTest {

    private fun check(from: State, event: Event, to: State, vararg actions: Action) =
        assertEquals("$from + $event", Step(to, actions.toList()), HotspotMachine.step(from, event))

    @Test
    fun `CTRL-19 off sends the network before it touches a radio, and leaves the person's own hotspot alone`() {
        check(State.Off, Event.MacOn(WIFI, null), State.Starting(WIFI),
            Action.SEND_NETWORK, Action.WIFI_BACK, Action.START_CLOCK, Action.START)
        check(State.Off, Event.MacOn(MOBILE, null), State.Checking(), Action.CHECK)
        for (share in HotspotShare.entries) check(State.Off, Event.MacOn(share, share), State.Off, Action.SEND_NETWORK)
        check(State.Off, Event.MacOff, State.Stopping(), Action.STOP)
        for (event in listOf(Event.Checked(true), Event.Started(true), Event.Started(false), Event.Stopped, Event.WentOff, Event.Tick(false))) {
            check(State.Off, event, State.Off)
        }
    }

    @Test
    fun `CTRL-30 mobile data is checked before the network goes out or a radio moves`() {
        check(State.Checking(), Event.Checked(true), State.Starting(MOBILE),
            Action.SEND_NETWORK, Action.WIFI_OFF, Action.START_CLOCK, Action.START)
        check(State.Checking(), Event.Checked(false), State.Off, Action.WIFI_BACK, Action.NO_INTERNET)
        check(State.Checking(), Event.MacOn(MOBILE, null), State.Checking(), Action.CHECK)
        check(State.Checking(), Event.MacOn(WIFI, null), State.Starting(WIFI),
            Action.SEND_NETWORK, Action.WIFI_BACK, Action.START_CLOCK, Action.START)
        check(State.Checking(), Event.MacOn(MOBILE, MOBILE), State.Off, Action.WIFI_BACK, Action.SEND_NETWORK)
        check(State.Checking(), Event.MacOff, State.Stopping(), Action.STOP)
        for (event in listOf(Event.Started(true), Event.Stopped, Event.WentOff, Event.Tick(true))) {
            check(State.Checking(), event, State.Checking())
        }
    }

    @Test
    fun `CTRL-30 a hotspot that shares Wi-Fi keeps it until mobile data is proven`() {
        for ((held, moved) in listOf<Pair<State, State>>(
            State.Starting(WIFI, 2) to State.Starting(MOBILE, 2),
            State.Unproven(WIFI, seen = 1) to State.Unproven(MOBILE, seen = 1),
            State.Proven(WIFI) to State.Proven(MOBILE),
        )) {
            check(held, Event.MacOn(MOBILE, WIFI), held, Action.CHECK)
            check(held, Event.Checked(true), moved, Action.SEND_NETWORK, Action.WIFI_OFF)
            check(held, Event.Checked(false), held, Action.NO_INTERNET)
            check(moved, Event.Checked(true), moved)
        }
    }

    @Test
    fun `CTRL-19 starting waits for the phone's answer, but not for ever`() {
        val starting = State.Starting(MOBILE, waited = 2)
        check(starting, Event.MacOn(MOBILE, null), starting, Action.SEND_NETWORK)
        check(starting, Event.MacOn(WIFI, null), State.Starting(WIFI, 2), Action.SEND_NETWORK, Action.WIFI_BACK)
        check(starting, Event.MacOff, State.Stopping(), Action.STOP_CLOCK, Action.STOP)
        check(starting, Event.Started(true), State.Unproven(MOBILE))
        check(starting, Event.Started(false), State.Off, Action.STOP_CLOCK, Action.WIFI_BACK, Action.REFUSE)
        check(starting, Event.Stopped, starting)
        check(starting, Event.WentOff, starting)
        check(starting, Event.Tick(true), State.Starting(MOBILE, 3))
        check(State.Starting(MOBILE, 5), Event.Tick(true), State.Stopping(), Action.STOP_CLOCK, Action.STOP)
    }

    @Test
    fun `CTRL-20 CTRL-26 every other event while held`() {
        for (share in HotspotShare.entries) {
            val other = HotspotShare.entries.first { it != share }
            for ((held, moved) in listOf<Pair<State, State>>(
                State.Unproven(share) to State.Unproven(other), State.Proven(share) to State.Proven(other),
            )) {
                check(held, Event.MacOn(share, WIFI), held, Action.SEND_NETWORK)
                if (other == WIFI) check(held, Event.MacOn(WIFI, WIFI), moved, Action.SEND_NETWORK, Action.WIFI_BACK)
                check(held, Event.MacOff, State.Stopping(), Action.STOP_CLOCK, Action.STOP)
                check(held, Event.Started(true), held)
                check(held, Event.Stopped, held)
                check(held, Event.WentOff, State.Off, Action.STOP_CLOCK, Action.WIFI_BACK)
            }
        }
    }

    @Test
    fun `CTRL-27 a start waits for the radio to be down, and the wifi comes back when nothing follows`() {
        check(State.Stopping(), Event.Stopped, State.Off, Action.WIFI_BACK)
        check(State.Stopping(), Event.MacOn(MOBILE, WIFI), State.Stopping(MOBILE))
        check(State.Stopping(MOBILE), Event.MacOn(WIFI, WIFI), State.Stopping(WIFI), Action.SEND_NETWORK)
        check(State.Stopping(MOBILE), Event.MacOff, State.Stopping())
        check(State.Stopping(MOBILE), Event.Stopped, State.Checking(), Action.CHECK)
        check(State.Stopping(WIFI), Event.Stopped, State.Starting(WIFI),
            Action.WIFI_BACK, Action.START_CLOCK, Action.START)
        for (event in listOf(Event.Started(true), Event.Started(false), Event.WentOff, Event.Tick(true))) {
            check(State.Stopping(WIFI), event, State.Stopping(WIFI))
        }
    }

    private fun ticks(from: State, session: Boolean, count: Int): Step =
        (1..count).fold(Step(from)) { step, _ -> HotspotMachine.step(step.state, Event.Tick(session)) }

    private val released = Step(State.Stopping(), listOf(Action.STOP_CLOCK, Action.STOP))

    @Test
    fun `CTRL-20 a hotspot no Mac comes back to goes off after 90 seconds`() {
        assertEquals(State.Unproven(MOBILE, missed = 5), ticks(State.Unproven(MOBILE), false, 5).state)
        assertEquals(released, ticks(State.Unproven(MOBILE), false, 6))
        assertEquals(90, HotspotMachine.UNPROVEN_MISSES * HotspotMachine.TICK_SECONDS)
    }

    @Test
    fun `CTRL-20 a session that is only lingering does not count as the Mac's return`() {
        // The old Wi-Fi session can look alive for a minute after the radio moved.
        val lingered = ticks(State.Unproven(WIFI), true, 5).state
        assertEquals(State.Unproven(WIFI, seen = 5), lingered)
        assertEquals(State.Unproven(WIFI, missed = 1), HotspotMachine.step(lingered, Event.Tick(false)).state)
        assertEquals(released, ticks(lingered, false, 6))
        assertEquals(State.Proven(WIFI), ticks(State.Unproven(WIFI), true, 6).state)
    }

    @Test
    fun `CTRL-20 after the Mac came back it goes off ten minutes after the Mac leaves`() {
        assertEquals(State.Proven(WIFI, 39), ticks(State.Proven(WIFI), false, 39).state)
        assertEquals(State.Proven(WIFI), HotspotMachine.step(State.Proven(WIFI, 39), Event.Tick(true)).state)
        assertEquals(released, ticks(State.Proven(WIFI), false, 40))
        assertEquals(600, HotspotMachine.PROVEN_MISSES * HotspotMachine.TICK_SECONDS)
    }

    @Test
    fun `CTRL-26 the person's own hotspot changes what it shares, and only its Wi-Fi is given back`() {
        val asked = State.Checking(own = true)
        check(State.Off, Event.MacOn(MOBILE, WIFI), asked, Action.CHECK)
        check(asked, Event.MacOn(MOBILE, WIFI), asked, Action.CHECK)
        check(asked, Event.MacOn(WIFI, WIFI), State.Off, Action.WIFI_BACK, Action.SEND_NETWORK)
        check(asked, Event.Checked(false), State.Off, Action.WIFI_BACK, Action.NO_INTERNET)
        check(asked, Event.Checked(true), State.Borrowed(), Action.SEND_NETWORK, Action.WIFI_OFF, Action.START_CLOCK)

        val borrowed = State.Borrowed(missed = 2)
        check(borrowed, Event.MacOn(MOBILE, MOBILE), borrowed, Action.SEND_NETWORK)
        check(borrowed, Event.MacOn(WIFI, MOBILE), State.Off, Action.STOP_CLOCK, Action.SEND_NETWORK, Action.WIFI_BACK)
        check(borrowed, Event.MacOff, State.Stopping(), Action.STOP_CLOCK, Action.STOP)
        check(borrowed, Event.WentOff, State.Off, Action.STOP_CLOCK, Action.WIFI_BACK)
        for (event in listOf(Event.Checked(true), Event.Started(true), Event.Stopped)) check(borrowed, event, borrowed)
        check(borrowed, Event.Tick(true), State.Borrowed())
        // With no Mac for ten minutes the hotspot stays, and the Wi-Fi comes back.
        assertEquals(Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK)), ticks(State.Borrowed(), false, 40))
    }

    @Test
    fun `CTRL-21 a share is named while Contigua holds the hotspot`() {
        assertEquals(MOBILE, HotspotMachine.share(State.Unproven(MOBILE)))
        assertEquals(WIFI, HotspotMachine.share(State.Proven(WIFI)))
        assertEquals(WIFI, HotspotMachine.share(State.Starting(WIFI)))
        assertEquals(MOBILE, HotspotMachine.share(State.Borrowed()))
        for (state in listOf(State.Off, State.Checking(), State.Stopping(WIFI))) assertNull(HotspotMachine.share(state))
    }

    @Test
    fun `CTRL-22 the network never prints itself`() {
        val text = HotspotNetwork("6d79", "secret-words").toString()
        assertFalse(text.contains("secret") || text.contains("6d79"))
    }
}
