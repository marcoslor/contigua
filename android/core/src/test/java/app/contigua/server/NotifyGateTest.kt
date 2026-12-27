package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The notification gate (docs/design/notify.md, NOTIFY-1): the phone's own
 * sharing switch opens it, and the phone's listener access decides whether it
 * can be honoured.
 */
class NotifyGateTest {

    @Test
    fun `the gate truth table`() {
        // Sharing off: nothing forwards, whichever way the listener grant stands.
        assertEquals(NotifyGate.OFF, notifyGate(sharingOn = false, listenerGranted = false))
        assertEquals(NotifyGate.OFF, notifyGate(sharingOn = false, listenerGranted = true))
        // Sharing on: forwarding only with the phone's access.
        assertEquals(NotifyGate.NO_ACCESS, notifyGate(sharingOn = true, listenerGranted = false))
        assertEquals(NotifyGate.FORWARDING, notifyGate(sharingOn = true, listenerGranted = true))
    }

    @Test
    fun `only no access carries a reason and never claims forwarding`() {
        val off = notifyStateMessage(NotifyGate.OFF)
        assertEquals(false, off["on"])
        assertNull(off["reason"])

        val noAccess = notifyStateMessage(NotifyGate.NO_ACCESS)
        assertEquals(false, noAccess["on"])
        assertEquals("no_access", noAccess["reason"])

        val forwarding = notifyStateMessage(NotifyGate.FORWARDING)
        assertEquals(true, forwarding["on"])
        assertNull(forwarding["reason"])
    }

    @Test
    fun `no access while sharing is on is the phone's attention item`() {
        assertTrue(needsNotificationAccessAttention(NotifyGate.NO_ACCESS))
        assertTrue(!needsNotificationAccessAttention(NotifyGate.OFF))
        assertTrue(!needsNotificationAccessAttention(NotifyGate.FORWARDING))
    }

    /** [NOTIFY-27] only a phone where nobody has chosen says `unset`. */
    @Test
    fun `only an unset switch says unset`() {
        for (choice in SharedChoice.values()) {
            val message = notifyStateMessage(NotifyGate.OFF, choice)
            assertEquals("$choice", if (choice == SharedChoice.UNSET) true else null, message["unset"])
            assertEquals(false, message["on"])
        }
    }
}
