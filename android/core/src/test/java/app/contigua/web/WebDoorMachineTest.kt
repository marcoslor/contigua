package app.contigua.web

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.net.InetAddress

/** WEB-10: where browsers can call and when they are told, every pair of state and event. */
class WebDoorMachineTest {
    private val here = WebPlace("192.168.1.20", 1)
    private val there = WebPlace("10.0.0.7", 1)
    /** The same address after the Wi-Fi came back. */
    private val again = WebPlace("192.168.1.20", 2)

    private fun door(state: DoorState, vararg rows: Pair<DoorEvent, Pair<DoorState, List<DoorAction>>>) {
        val said = rows.toMap()
        val all = listOf(null, here, there, again).map(DoorEvent::Wanted) + DoorEvent.Failed + DoorEvent.Due
        for (event in all) assertEquals("$state $event", said[event] ?: (state to emptyList<DoorAction>()), DoorMachine.step(state, event))
    }
    private fun open(at: WebPlace, vararg first: DoorAction) = DoorState.Open(at) to first.toList() + DoorAction.Listen(at, otherPort = false)

    @Test
    fun theDoorIsWhereThePhoneIs() {
        val over = arrayOf(DoorAction.Hush, DoorAction.EndCalls)
        door(DoorState.Closed, *listOf(here, there, again).map { DoorEvent.Wanted(it) to open(it) }.toTypedArray())
        door(
            DoorState.Open(here), DoorEvent.Wanted(null) to (DoorState.Closed to over.toList()),
            DoorEvent.Wanted(there) to open(there, *over), DoorEvent.Wanted(again) to open(again, *over),
            DoorEvent.Failed to (DoorState.Waiting(here, 1) to listOf(DoorAction.Wait(1_000))),
        )
        door(
            DoorState.Waiting(here, 1), DoorEvent.Wanted(null) to (DoorState.Closed to listOf(DoorAction.CancelWait)),
            DoorEvent.Wanted(there) to open(there, DoorAction.CancelWait), DoorEvent.Wanted(again) to open(again, DoorAction.CancelWait),
            // Browsers know its port: it is given up only when it stays taken.
            DoorEvent.Due to (DoorState.Open(here, 1) to listOf(DoorAction.Listen(here, otherPort = false))),
        )
        assertEquals(DoorState.Waiting(here, 2) to listOf(DoorAction.Wait(5_000)), DoorMachine.step(DoorState.Open(here, 1), DoorEvent.Failed))
        assertEquals(DoorState.Open(here, 2) to listOf(DoorAction.Listen(here, otherPort = true)), DoorMachine.step(DoorState.Waiting(here, 2), DoorEvent.Due))
        assertEquals(listOf(1_000L, 5_000L, 30_000L, 300_000L, 300_000L), (1..5).map(DoorMachine::wait))
    }

    private fun card(state: CardState, vararg rows: Pair<CardEvent, Pair<CardState, List<CardAction>>>) {
        val said = rows.toMap()
        for (event in listOf(CardEvent.Changed, CardEvent.Due, CardEvent.Written, CardEvent.Failed, CardEvent.Shut)) {
            assertEquals("$state $event", said[event] ?: (state to emptyList<CardAction>()), CardMachine.step(state, event))
        }
    }

    @Test
    fun theCardIsWrittenOnceThingsAreStill() {
        val settle = CardAction.Wait(2_000)
        val settling = CardState.Settling to listOf(settle)
        val anew = CardState.Settling to listOf(CardAction.CancelWait, settle)
        val shut = CardEvent.Shut to (CardState.Still to listOf(CardAction.CancelWait))
        card(CardState.Still, CardEvent.Changed to settling)
        card(CardState.Settling, CardEvent.Changed to anew, CardEvent.Due to (CardState.Writing(0) to listOf(CardAction.Write)), shut)
        card(
            CardState.Writing(1), CardEvent.Changed to (CardState.Writing(1, again = true) to emptyList()),
            CardEvent.Written to (CardState.Still to emptyList()), CardEvent.Failed to (CardState.Waiting(2) to listOf(CardAction.Wait(30_000))),
            CardEvent.Shut to (CardState.Still to emptyList()),
        )
        card(CardState.Writing(1, again = true), CardEvent.Written to settling, CardEvent.Failed to settling, CardEvent.Shut to (CardState.Still to emptyList()))
        card(CardState.Waiting(2), CardEvent.Changed to anew, CardEvent.Due to (CardState.Writing(2) to listOf(CardAction.Write)), shut)
        assertEquals(listOf(5_000L, 30_000L, 120_000L, 600_000L, 3_600_000L, 3_600_000L), (1..6).map(CardMachine::wait))
    }

    @Test
    fun theBestAddressIsAnIpv4OneAndStaysWhileItIsThere() {
        fun ip(vararg s: String) = s.map(InetAddress::getByName)
        val wifi = 7L to ip("fe80::1", "fd00::5", "169.254.3.4", "192.168.1.20")
        val cable = 8L to ip("10.0.0.7")
        assertEquals(WebPlace("192.168.1.20", 7), bestPlace(listOf(wifi), null))
        assertEquals("the one it has", WebPlace("10.0.0.7", 8), bestPlace(listOf(wifi, cable), WebPlace("10.0.0.7", 8)))
        assertEquals(WebPlace("192.168.1.20", 7), bestPlace(listOf(wifi), WebPlace("10.0.0.7", 8)))
        assertEquals(WebPlace("fd00:0:0:0:0:0:0:5", 7), bestPlace(listOf(7L to ip("fe80::1", "fd00::5")), null))
        assertNull(bestPlace(listOf(7L to ip("fe80::1", "169.254.3.4", "127.0.0.1")), null))
        assertNull(bestPlace(emptyList(), WebPlace("10.0.0.7", 8)))
    }
}
