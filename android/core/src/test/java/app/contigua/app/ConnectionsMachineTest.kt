package app.contigua.app

import app.contigua.app.ConnectionsAction.ArmResume
import app.contigua.app.ConnectionsAction.CancelResume
import app.contigua.app.ConnectionsAction.Publish
import app.contigua.app.ConnectionsAction.Store
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * [PHONE-29] [PHONE-28] [PHONE-27]: the master gate's one state machine. Every
 * state × event pair is a case here; the platform side only performs actions.
 */
class ConnectionsMachineTest {

    private val now = 1_000_000L
    private val later = now + ConnectionsMachine.HOUR_MS
    private val paused = ConnectionsState.PausedUntil(later)

    private fun step(state: ConnectionsState, event: ConnectionsEvent) = ConnectionsMachine.step(state, event)

    // ---- reading the stored values ----------------------------------------

    @Test
    fun `[PHONE-29] the stored values read as on, off or paused`() {
        assertEquals(ConnectionsState.On, ConnectionsState.read(true, 0))
        assertEquals(ConnectionsState.Off, ConnectionsState.read(false, 0))
        assertEquals(paused, ConnectionsState.read(false, later))
        // On wins over a stale end: the pause is over once connections are on.
        assertEquals(ConnectionsState.On, ConnectionsState.read(true, later))
    }

    @Test
    fun `[PHONE-29] only on lets a Mac in, so a pause is off to the shell`() {
        assertTrue(ConnectionsState.On.allowsConnections)
        assertFalse(ConnectionsState.Off.allowsConnections)
        assertFalse(paused.allowsConnections)
    }

    @Test
    fun `[PHONE-29] log tokens carry no time`() {
        assertEquals("on", ConnectionsState.On.describe())
        assertEquals("off", ConnectionsState.Off.describe())
        assertEquals("paused", paused.describe())
        assertEquals("pause", ConnectionsEvent.Pause(later, now).describe())
        assertEquals("due", ConnectionsEvent.Due(now).describe())
        assertEquals("turn_on", ConnectionsEvent.TurnOn.describe())
        assertEquals("turn_off", ConnectionsEvent.TurnOff.describe())
    }

    // ---- On ------------------------------------------------------------------

    @Test
    fun `[PHONE-29] on - turn on changes nothing`() {
        assertEquals(ConnectionsStep(ConnectionsState.On, emptyList()), step(ConnectionsState.On, ConnectionsEvent.TurnOn))
    }

    @Test
    fun `[PHONE-28] on - turn off stores off and publishes, so Disconnect drops the session`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.Off, listOf(Store(false, 0), Publish)),
            step(ConnectionsState.On, ConnectionsEvent.TurnOff),
        )
    }

    @Test
    fun `[PHONE-29] on - a pause stores its end, arms the alarm and publishes`() {
        assertEquals(
            ConnectionsStep(paused, listOf(Store(false, later), ArmResume(later), Publish)),
            step(ConnectionsState.On, ConnectionsEvent.Pause(later, now)),
        )
    }

    @Test
    fun `[PHONE-29] on - a pause that already ended is ignored`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.On, emptyList()),
            step(ConnectionsState.On, ConnectionsEvent.Pause(now, now)),
        )
        assertEquals(
            ConnectionsStep(ConnectionsState.On, emptyList()),
            step(ConnectionsState.On, ConnectionsEvent.Pause(now - 1, now)),
        )
    }

    @Test
    fun `[PHONE-29] on - due changes nothing`() {
        assertEquals(ConnectionsStep(ConnectionsState.On, emptyList()), step(ConnectionsState.On, ConnectionsEvent.Due(later)))
    }

    // ---- Off -----------------------------------------------------------------

    @Test
    fun `[PHONE-28] off - turn on stores on and publishes, which is Disconnect's Undo`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.On, listOf(Store(true, 0), Publish)),
            step(ConnectionsState.Off, ConnectionsEvent.TurnOn),
        )
    }

    @Test
    fun `[PHONE-29] off - turn off changes nothing`() {
        assertEquals(ConnectionsStep(ConnectionsState.Off, emptyList()), step(ConnectionsState.Off, ConnectionsEvent.TurnOff))
    }

    @Test
    fun `[PHONE-29] off - a pause never shortens the person's off`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.Off, emptyList()),
            step(ConnectionsState.Off, ConnectionsEvent.Pause(later, now)),
        )
    }

    @Test
    fun `[PHONE-29] off - due changes nothing`() {
        assertEquals(ConnectionsStep(ConnectionsState.Off, emptyList()), step(ConnectionsState.Off, ConnectionsEvent.Due(later)))
    }

    // ---- PausedUntil ---------------------------------------------------------

    @Test
    fun `[PHONE-29] paused - turn on now cancels the alarm and turns on`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.On, listOf(CancelResume, Store(true, 0), Publish)),
            step(paused, ConnectionsEvent.TurnOn),
        )
    }

    @Test
    fun `[PHONE-29] paused - turn off makes it off for good`() {
        assertEquals(
            ConnectionsStep(ConnectionsState.Off, listOf(CancelResume, Store(false, 0), Publish)),
            step(paused, ConnectionsEvent.TurnOff),
        )
    }

    @Test
    fun `[PHONE-29] paused - a new pause moves the end and the alarm`() {
        val tomorrow = later + 10 * ConnectionsMachine.HOUR_MS
        assertEquals(
            ConnectionsStep(
                ConnectionsState.PausedUntil(tomorrow),
                listOf(Store(false, tomorrow), ArmResume(tomorrow), Publish),
            ),
            step(paused, ConnectionsEvent.Pause(tomorrow, now)),
        )
    }

    @Test
    fun `[PHONE-29] paused - a pause that already ended is ignored`() {
        assertEquals(ConnectionsStep(paused, emptyList()), step(paused, ConnectionsEvent.Pause(now, now)))
    }

    @Test
    fun `[PHONE-29] paused - due at or after the end turns connections on`() {
        val back = ConnectionsStep(ConnectionsState.On, listOf(CancelResume, Store(true, 0), Publish))
        assertEquals(back, step(paused, ConnectionsEvent.Due(later)))
        assertEquals(back, step(paused, ConnectionsEvent.Due(later + 5 * 60_000)))
    }

    @Test
    fun `[PHONE-29] paused - an early due re-arms the alarm and stays paused`() {
        // A reboot clears every alarm; the boot, resume and start checks arm it again.
        assertEquals(
            ConnectionsStep(paused, listOf(ArmResume(later))),
            step(paused, ConnectionsEvent.Due(later - 1)),
        )
    }

    // ---- pause lengths -------------------------------------------------------

    @Test
    fun `[PHONE-29] one hour is sixty minutes from now`() {
        assertEquals(now + 3_600_000L, ConnectionsMachine.pauseEnd(PauseLength.ONE_HOUR, now, ZoneId.of("UTC")))
    }

    @Test
    fun `[PHONE-29] until tomorrow ends at eight in the morning on the next day`() {
        val zone = ZoneId.of("Europe/Lisbon")
        for (hour in listOf(0, 7, 8, 13, 23)) {
            val at = ZonedDateTime.of(2026, 12, 3, hour, 30, 0, 0, zone).toInstant().toEpochMilli()
            val end = ConnectionsMachine.pauseEnd(PauseLength.UNTIL_TOMORROW, at, zone)
            assertEquals(ZonedDateTime.of(2026, 12, 4, 8, 0, 0, 0, zone).toInstant().toEpochMilli(), end)
        }
    }

    @Test
    fun `[PHONE-29] until tomorrow follows a daylight saving change`() {
        // 2026-03-29 is the spring-forward night in Lisbon: the end is 08:00 local, not +24 h.
        val zone = ZoneId.of("Europe/Lisbon")
        val at = ZonedDateTime.of(2026, 3, 28, 22, 0, 0, 0, zone).toInstant().toEpochMilli()
        val end = ConnectionsMachine.pauseEnd(PauseLength.UNTIL_TOMORROW, at, zone)
        assertEquals(ZonedDateTime.of(2026, 3, 29, 8, 0, 0, 0, zone).toInstant().toEpochMilli(), end)
        assertEquals(9L * ConnectionsMachine.HOUR_MS, end - at)
    }

    // ---- the Quick Settings tile ---------------------------------------------

    @Test
    fun `[PHONE-27] the tile is active only while connections are on`() {
        assertEquals(TileUi(TileKind.ON), ConnectionsTile.ui(ConnectionsState.On))
        assertTrue(ConnectionsTile.ui(ConnectionsState.On).active)
        assertEquals(TileUi(TileKind.OFF), ConnectionsTile.ui(ConnectionsState.Off))
        assertFalse(ConnectionsTile.ui(ConnectionsState.Off).active)
        assertEquals(TileUi(TileKind.PAUSED, later), ConnectionsTile.ui(paused))
        assertFalse(ConnectionsTile.ui(paused).active)
    }

    @Test
    fun `[PHONE-27] a tap turns on connections off and off connections on`() {
        assertEquals(ConnectionsEvent.TurnOff, ConnectionsTile.tap(ConnectionsState.On, securelyLocked = false))
        assertEquals(ConnectionsEvent.TurnOn, ConnectionsTile.tap(ConnectionsState.Off, securelyLocked = false))
        assertEquals(ConnectionsEvent.TurnOn, ConnectionsTile.tap(paused, securelyLocked = false))
    }

    @Test
    fun `[PHONE-27] on a locked phone the tile only turns connections off`() {
        assertEquals(ConnectionsEvent.TurnOff, ConnectionsTile.tap(ConnectionsState.On, securelyLocked = true))
        assertNull(ConnectionsTile.tap(ConnectionsState.Off, securelyLocked = true))
        assertNull(ConnectionsTile.tap(paused, securelyLocked = true))
    }
}
