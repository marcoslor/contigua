package app.contigua.app

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * [PHONE-29] [PHONE-27]: the platform side of the gate's machine performs what
 * the machine returns — the two stored values, the one inexact resume alarm
 * and its cancellation — and the tile and the receiver are declared as the
 * spec says.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class ConnectionsControlTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()
    private val alarms get() = shadowOf(ctx.getSystemService(AlarmManager::class.java))

    @Before
    fun clean() {
        Prefs.setAllowConnections(ctx, true)
        DeckState.serviceRunning = false
    }

    @After
    fun tearDown() {
        ConnectionsControl.send(ctx, ConnectionsEvent.TurnOn)
        Prefs.setAllowConnections(ctx, true)
    }

    @Test
    fun `PHONE-29 a pause stores off with its end and arms one inexact alarm`() {
        val before = System.currentTimeMillis()

        val state = ConnectionsControl.pause(ctx, PauseLength.ONE_HOUR)

        assertTrue(state is ConnectionsState.PausedUntil)
        val until = (state as ConnectionsState.PausedUntil).untilMs
        assertTrue(until >= before + ConnectionsMachine.HOUR_MS)
        assertFalse(Prefs.isAllowConnections(ctx))
        assertEquals(until, Prefs.connectionsOffUntil(ctx))
        val alarm = checkNotNull(alarms.peekNextScheduledAlarm())
        assertEquals(1, alarms.scheduledAlarms.size)
        assertEquals(until, alarm.triggerAtMs)
        assertEquals(AlarmManager.RTC_WAKEUP, alarm.type)
        assertTrue("allowed while idle, so Doze cannot hold it forever", alarm.isAllowWhileIdle)
    }

    @Test
    fun `PHONE-29 turn on now ends the pause and cancels the alarm`() {
        ConnectionsControl.pause(ctx, PauseLength.UNTIL_TOMORROW)

        assertEquals(ConnectionsState.On, ConnectionsControl.send(ctx, ConnectionsEvent.TurnOn))

        assertTrue(Prefs.isAllowConnections(ctx))
        assertEquals(0L, Prefs.connectionsOffUntil(ctx))
        assertNull(alarms.peekNextScheduledAlarm())
    }

    @Test
    fun `PHONE-29 the switch turned off during a pause is off for good`() {
        ConnectionsControl.pause(ctx, PauseLength.ONE_HOUR)

        assertEquals(ConnectionsState.Off, ConnectionsControl.send(ctx, ConnectionsEvent.TurnOff))

        assertFalse(Prefs.isAllowConnections(ctx))
        assertEquals(0L, Prefs.connectionsOffUntil(ctx))
        assertNull(alarms.peekNextScheduledAlarm())
    }

    @Test
    fun `PHONE-29 the resume broadcast after the end turns connections on`() {
        // A pause that ended a minute ago, as a late alarm finds it.
        Prefs.setConnections(ctx, false, System.currentTimeMillis() - 60_000)

        ConnectionsResumeReceiver().onReceive(
            ctx,
            Intent(ctx, ConnectionsResumeReceiver::class.java).setAction(ConnectionsResumeReceiver.ACTION_RESUME),
        )

        assertTrue(Prefs.isAllowConnections(ctx))
        assertEquals(0L, Prefs.connectionsOffUntil(ctx))
    }

    @Test
    fun `PHONE-29 an early check re-arms the alarm a reboot cleared`() {
        val until = System.currentTimeMillis() + ConnectionsMachine.HOUR_MS
        Prefs.setConnections(ctx, false, until)
        assertNull(alarms.peekNextScheduledAlarm())

        val state = ConnectionsControl.checkDue(ctx)

        assertEquals(ConnectionsState.PausedUntil(until), state)
        assertFalse(Prefs.isAllowConnections(ctx))
        assertEquals(until, checkNotNull(alarms.peekNextScheduledAlarm()).triggerAtMs)
    }

    @Test
    fun `PHONE-29 a check with no pause changes nothing`() {
        Prefs.setAllowConnections(ctx, false)

        assertEquals(ConnectionsState.Off, ConnectionsControl.checkDue(ctx))

        assertFalse(Prefs.isAllowConnections(ctx))
        assertNull(alarms.peekNextScheduledAlarm())
    }

    @Test
    fun `PHONE-29 the resume receiver is not exported`() {
        val info = ctx.packageManager.getReceiverInfo(ComponentName(ctx, ConnectionsResumeReceiver::class.java), 0)
        assertFalse(info.exported)
    }

    @Test
    fun `PHONE-27 only the system binds the quick settings tile`() {
        val info = ctx.packageManager.getServiceInfo(
            ComponentName(ctx, ConnectionsTileService::class.java),
            PackageManager.GET_META_DATA,
        )
        assertEquals(Manifest.permission.BIND_QUICK_SETTINGS_TILE, info.permission)
        assertTrue(info.exported)
        assertTrue(info.metaData.getBoolean("android.service.quicksettings.TOGGLEABLE_TILE"))
    }
}
