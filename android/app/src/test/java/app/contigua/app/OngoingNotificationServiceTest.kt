package app.contigua.app

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.IDeckService
import app.contigua.R
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config

/**
 * [PHONE-6]: the ongoing notification is the service's own voice. It must say
 * what the card says and never flatter the state: connections off says so, and
 * a Shizuku that cannot serve is named instead of "Starting…" forever.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class OngoingNotificationServiceTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()

    private lateinit var controller: ServiceController<DeckForegroundService>
    private lateinit var service: DeckForegroundService

    @Before
    fun clean() {
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, true)
        Prefs.setAllowPairings(ctx, true)
        DeckState.port = -1
        DeckState.connected = emptyList()
        DeckState.shellFailure = null
        DeckState.shizukuRunning = false
        DeckState.shizukuGranted = false
        controller = Robolectric.buildService(DeckForegroundService::class.java).create()
        service = controller.get()
    }

    @After
    fun tearDown() {
        controller.destroy()
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, true)
        DeckState.port = -1
        DeckState.connected = emptyList()
        DeckState.shellFailure = null
        DeckState.shizukuRunning = false
        DeckState.shizukuGranted = false
    }

    /** The service's own state when Shizuku answers: what `onServiceReady` leaves. */
    private fun ready(port: Int = 4711) {
        service.onServiceReady(FakeDeckService(port))
        // This JVM has no Shizuku binder; the real phone's reading is what the
        // notification's Shizuku lines depend on.
        DeckState.shizukuRunning = true
        DeckState.shizukuGranted = true
        service.updateOngoing()
    }

    private fun text(): String = ongoing().extras.getCharSequence(Notification.EXTRA_TEXT).toString()

    private fun ongoing(): Notification {
        val posted = shadowOf(ctx.getSystemService(NotificationManager::class.java))
            .allNotifications.lastOrNull()
        assertNotNull("the service posted no notification", posted)
        return posted!!
    }

    /** The gate's own write must reach the notification, not just the server. */
    @Test
    fun `connections off says so instead of ready`() {
        ready()
        assertTrue(Prefs.isAllowConnections(ctx))
        Prefs.setAllowConnections(ctx, false)

        service.updateOngoing()

        assertEquals(ctx.getString(R.string.notif_connections_off), text())
    }

    @Test
    fun `connections off carries the one action that turns them on`() {
        Prefs.setAllowConnections(ctx, false)

        service.updateOngoing()

        val actions = ongoing().actions.orEmpty()
        assertEquals("the off state offers exactly its one fix", 1, actions.size)
        assertEquals(ctx.getString(R.string.action_turn_on), actions[0].title.toString())
    }

    /**
     * The action is the same write the card's Turn on makes: the pref flips and
     * the notification stops saying connections are off at once.
     */
    @Test
    fun `the turn-on action sets allow connections and updates the notification`() {
        ready()
        Prefs.setAllowConnections(ctx, false)
        service.updateOngoing()
        assertEquals(ctx.getString(R.string.notif_connections_off), text())

        var notified = 0
        val listener: () -> Unit = { notified++ }
        DeckState.addListener(listener)
        notified = 0
        try {
            service.onStartCommand(
                Intent(service, DeckForegroundService::class.java).setAction(DeckForegroundService.ACTION_ALLOW_CONNECTIONS),
                0,
                0,
            )
        } finally {
            DeckState.removeListener(listener)
        }

        assertTrue(Prefs.isAllowConnections(ctx))
        assertEquals(ctx.getString(R.string.notif_listening), text())
        assertTrue("the off state's action is gone", ongoing().actions.orEmpty().isEmpty())
        assertTrue("an open home must hear the gate change", notified >= 1)
    }

    /** A gate pushed from the home reaches the notification on the same turn. */
    @Test
    fun `a gate change pushed through the service action refreshes the notification`() {
        ready()
        assertEquals(ctx.getString(R.string.notif_listening), text())

        Prefs.setAllowConnections(ctx, false)
        service.onStartCommand(
            Intent(service, DeckForegroundService::class.java).setAction(DeckForegroundService.ACTION_GATES),
            0,
            0,
        )

        assertEquals(ctx.getString(R.string.notif_connections_off), text())
    }

    /**
     * The home's toggle path is `gatesChanged`, which posts ACTION_GATES to the
     * running service: that is the intent whose handling the test above proves.
     */
    @Test
    fun `the home's gate toggle posts the gate action to the running service`() {
        DeckState.serviceRunning = true
        shadowOf(ctx).clearStartedServices()

        DeckForegroundService.gatesChanged(ctx)

        val started = shadowOf(ctx).nextStartedService
        assertNotNull("the running service must hear the gate change", started)
        assertEquals(DeckForegroundService.ACTION_GATES, started!!.action)
        DeckState.serviceRunning = false
    }

    /** Issue #287: a root Shizuku that cannot switch users is named. */
    @Test
    fun `a root drop says shizuku is running as root`() {
        DeckState.shizukuRunning = true
        DeckState.shizukuGranted = true
        DeckState.shellFailure = ShellFailure(ShellFailure.SHELL_NO_SU)

        service.updateOngoing()

        assertEquals(ctx.getString(R.string.notif_root), text())
    }

    /** ISS-100/#287: a bind that never lands is named, not "Starting…" forever. */
    @Test
    fun `a bind failure says shizuku is not answering`() {
        DeckState.shizukuRunning = true
        DeckState.shizukuGranted = true
        DeckState.shellFailure = ShellFailure(ShellFailure.BIND_TIMEOUT)

        service.updateOngoing()

        assertEquals(ctx.getString(R.string.notif_shell_not_answering), text())
    }

    @Test
    fun `a connected Mac is named with its window count and no port`() {
        ready()
        service.handleSessionChanged(true, "1a2b3c4d", "Studio Mac", 2)

        assertEquals("Connected to Studio Mac · 2 windows", text())
        assertFalse("the notification must never carry a port", text().contains("4711"))
    }

    /** The session's own callback is one of the callers; one window is singular. */
    @Test
    fun `a session change refreshes the notification`() {
        ready()
        service.updateOngoing()

        service.handleSessionChanged(true, "1a2b3c4d", "Studio Mac", 1)

        assertEquals("Connected to Studio Mac · 1 window", text())
    }

    /** [PHONE-6] several Macs are counted, and so are all their windows. */
    @Test
    fun `PHONE-6 two connected Macs are counted with every window`() {
        ready()
        service.handleSessionChanged(true, "1a2b3c4d", "Studio Mac", 1)
        service.handleSessionChanged(true, "5e6f7a8b", "MacBook", 2)
        assertEquals("Connected to 2 computers · 3 windows", text())

        service.handleSessionChanged(false, "5e6f7a8b", null, 0)
        assertEquals("Connected to Studio Mac · 1 window", text())
    }

    /** A Mac that leaves returns the line to Ready without a second update call. */
    @Test
    fun `a session ending returns the notification to ready`() {
        ready()
        service.handleSessionChanged(true, "1a2b3c4d", "Studio Mac", 1)

        service.handleSessionChanged(false, "1a2b3c4d", null, 0)

        assertEquals(ctx.getString(R.string.notif_listening), text())
    }

    /** The shell service's smallest usable stand-in: one port and no traffic. */
    private class FakeDeckService(private val port: Int) : IDeckService.Stub() {
        override fun destroy() = Unit
        override fun startServer(): Int = port
        override fun stopServer() = Unit
        override fun setCallback(cb: app.contigua.IDeckCallback?) = Unit
        override fun setPairedClients(json: String?) = Unit
        override fun respondPairing(requestId: String?, allow: Boolean) = Unit
        override fun status(): String = "{}"
        override fun setBatteryState(percent: Int, charging: Boolean) = Unit
        override fun setLockedState(locked: Boolean) = Unit
        override fun shareText(text: String?, mac: String?): Int = 1
        override fun shareFile(name: String?, mime: String?, data: android.os.ParcelFileDescriptor?, mac: String?): Int = 1
        override fun listenerAccess(granted: Boolean) = Unit
        override fun pushDeviceEvent(json: String?, mac: String?) = Unit
        override fun setGates(allowConnections: Boolean, allowPairings: Boolean) = Unit
        override fun openNotification(id: String?, displayId: Int, intent: android.app.PendingIntent?) = Unit
        override fun openStaged(name: String?): android.os.ParcelFileDescriptor? = null
        override fun clipImageDone(id: String?, ok: Boolean) = Unit
        override fun routeShell(nonce: String?): Int = 0
        override fun shareFrontPage(page: Array<out String?>?): Int = 1
        override fun connectedMacs(): Array<String> = emptyArray()
        override fun setPageReading(on: Boolean) = Unit
        override fun handOver(end: android.os.ParcelFileDescriptor?, fingerprint: ByteArray?, exporter: ByteArray?) = Unit
    }
}
