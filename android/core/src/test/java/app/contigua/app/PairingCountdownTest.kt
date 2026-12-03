package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [PHONE-8] [PAIR-6] the prompt's countdown and spoken code; [PAIR-17] the scanned QR's wait. */
class PairingCountdownTest {

    @Test
    fun `PHONE-8 the remaining time reads m ss and rounds up`() {
        assertEquals("2:00", PairingCountdown.remaining(0, PairingCountdown.PROMPT_TTL_MS))
        assertEquals("1:47", PairingCountdown.remaining(13_000, 120_000))
        // 106.2 s left still reads 1:47 until the whole second is gone.
        assertEquals("1:47", PairingCountdown.remaining(13_800, 120_000))
        assertEquals("0:05", PairingCountdown.remaining(115_000, 120_000))
        assertEquals("0:01", PairingCountdown.remaining(119_999, 120_000))
    }

    @Test
    fun `PHONE-8 an expired prompt reads zero, never a negative time`() {
        assertEquals(0, PairingCountdown.remainingSeconds(120_000, 120_000))
        assertEquals("0:00", PairingCountdown.remaining(150_000, 120_000))
        assertEquals("0:00", PairingCountdown.format(-3))
    }

    @Test
    fun `PAIR-6 TalkBack reads the code digit by digit`() {
        assertEquals("4 8 2 9 1 3", PairingCountdown.spokenDigits("482913"))
        assertEquals("4 8 2 9 1 3", PairingCountdown.spokenDigits("482 913"))
    }

    @Test
    fun `PAIR-17 the scanned QR's wait shrinks from one to zero over its five minutes`() {
        val ttl = QrPairing.PENDING_QR_TTL_MS
        assertEquals(1f, PairingCountdown.fractionLeft(1_000, 1_000, ttl), 0.0001f)
        assertEquals(0.5f, PairingCountdown.fractionLeft(1_000 + ttl / 2, 1_000, ttl), 0.0001f)
        assertEquals(0f, PairingCountdown.fractionLeft(1_000 + ttl, 1_000, ttl), 0.0001f)
        assertEquals(0f, PairingCountdown.fractionLeft(1_000 + ttl * 2, 1_000, ttl), 0.0001f)
        assertEquals(0f, PairingCountdown.fractionLeft(0, 0, 0), 0.0001f)
    }

    @Test
    fun `PAIR-17 the wait is live for exactly its five minutes`() {
        val ttl = QrPairing.PENDING_QR_TTL_MS
        assertTrue(PairingCountdown.isLive(5_000, 5_000, ttl))
        assertTrue(PairingCountdown.isLive(5_000 + ttl, 5_000, ttl))
        assertFalse(PairingCountdown.isLive(5_001 + ttl, 5_000, ttl))
        assertFalse("a clock that went back is not a live wait", PairingCountdown.isLive(4_000, 5_000, ttl))
    }
}
