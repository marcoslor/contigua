package app.contigua.app

import app.contigua.app.PairingCheckEvent.Allow
import app.contigua.app.PairingCheckEvent.Deny
import app.contigua.app.PairingCheckEvent.Ended
import app.contigua.app.PairingCheckEvent.NotPassed
import app.contigua.app.PairingCheckEvent.Passed
import app.contigua.app.PairingCheckState.ALLOWED
import app.contigua.app.PairingCheckState.ASKING
import app.contigua.app.PairingCheckState.CHECKING
import app.contigua.app.PairingCheckState.DENIED
import app.contigua.app.PairingCheckState.ENDED
import org.junit.Assert.assertEquals
import org.junit.Test

/** [PAIR-42] every state against every event: only a passed check, or a phone without a lock, allows. */
class PairingCheckTest {

    private val table: Map<PairingCheckState, Map<PairingCheckEvent, PairingCheckState>> = mapOf(
        ASKING to mapOf(
            Allow(locks = true) to CHECKING,
            Allow(locks = false) to ALLOWED,
            Deny to DENIED,
            Passed to ASKING,
            NotPassed to ASKING,
            Ended to ENDED,
        ),
        CHECKING to mapOf(
            Allow(locks = true) to CHECKING,
            // A lock taken away meanwhile does not wave the open check through.
            Allow(locks = false) to CHECKING,
            Deny to DENIED,
            Passed to ALLOWED,
            NotPassed to ASKING,
            Ended to ENDED,
        ),
    )

    private val events = listOf(Allow(locks = true), Allow(locks = false), Deny, Passed, NotPassed, Ended)

    @Test
    fun `every transition`() {
        for (state in PairingCheckState.entries) {
            for (event in events) {
                // An answered or ended request stays as it is.
                val expected = table[state]?.getValue(event) ?: state
                assertEquals("$state $event", expected, PairingCheck.next(state, event))
            }
        }
    }

    @Test
    fun `cancel, then Allow again, still pairs`() {
        val end = listOf(Allow(true), NotPassed, Allow(true), Passed).fold(ASKING, PairingCheck::next)
        assertEquals(ALLOWED, end)
    }
}
