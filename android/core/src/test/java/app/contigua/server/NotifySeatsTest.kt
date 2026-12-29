package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Test

/** [NOTIFY-32] one listener on the phone, a switch on each Mac. */
class NotifySeatsTest {

    private data class Told(val forward: Boolean, val reason: String?, val asker: String?)

    private val told = mutableListOf<Told>()
    private val seats = NotifySeats { forward, reason, asker -> told.add(Told(forward, reason, asker)) }

    private fun news(block: () -> Unit): List<Told> {
        told.clear()
        block()
        return told.toList()
    }

    @Test
    fun `NOTIFY-32 every pair of switches`() {
        for (a in NotifyGate.entries) for (b in NotifyGate.entries) {
            val answer = combineNotify(listOf(a, b))
            assertEquals("$a $b", a == NotifyGate.FORWARDING || b == NotifyGate.FORWARDING, answer.forward)
            assertEquals("$a $b", if (a == NotifyGate.NO_ACCESS || b == NotifyGate.NO_ACCESS) "no_access" else null, answer.reason)
        }
        assertEquals(NotifyAnswer(false, null), combineNotify(emptyList()))
    }

    @Test
    fun `NOTIFY-32 the active set is asked for by the Mac that turned it on`() {
        assertEquals(listOf(Told(true, null, "a")), news { seats.set("A", NotifyGate.FORWARDING, "a") })
        assertEquals(listOf(Told(true, null, "b")), news { seats.set("B", NotifyGate.FORWARDING, "b") })
        assertEquals("the same enable again, after a rejoin", listOf(Told(true, null, "a")),
            news { seats.set("A", NotifyGate.FORWARDING, "a") })
    }

    @Test
    fun `NOTIFY-32 one Mac that leaves does not stop the other`() {
        seats.set("A", NotifyGate.FORWARDING, "a")
        seats.set("B", NotifyGate.FORWARDING, "b")
        assertEquals(emptyList<Told>(), news { seats.set("A", NotifyGate.OFF, null) })
        assertEquals(listOf(Told(false, null, null)), news { seats.set("B", NotifyGate.OFF, null) })
    }

    @Test
    fun `NOTIFY-32 the missing grant is named while any Mac that asked needs it`() {
        seats.set("A", NotifyGate.NO_ACCESS, null)
        seats.set("B", NotifyGate.NO_ACCESS, null)
        assertEquals(emptyList<Told>(), news { seats.set("A", NotifyGate.OFF, null) })
        assertEquals(listOf(Told(false, "no_access", null)), news { seats.set("B", NotifyGate.NO_ACCESS, null) })
        assertEquals(listOf(Told(false, null, null)), news { seats.set("B", NotifyGate.OFF, null) })
    }
}
