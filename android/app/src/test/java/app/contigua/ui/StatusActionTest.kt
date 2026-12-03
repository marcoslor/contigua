package app.contigua.ui

import android.app.Application
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.app.DeckForegroundService
import app.contigua.app.DeckState
import app.contigua.app.Prefs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * The two home switches are separate: "Keep running in the background" off no
 * longer stops the service while the task is open, and the status card's Turn
 * on touches only "Allow connections".
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class StatusActionTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()

    @Before
    fun clean() {
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, true)
        Prefs.setAllowPairings(ctx, true)
        DeckState.port = -1
        shadowOf(ctx).clearStartedServices()
    }

    @After
    fun tearDown() {
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, true)
        Prefs.setAllowPairings(ctx, true)
        DeckState.port = -1
    }

    @Test
    fun `turn on fixes only allow connections`() {
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, false)
        val vm = DeckViewModel(ctx)
        shadowOf(ctx).clearStartedServices()

        vm.runStatusAction(AttentionKind.CONNECTIONS_OFF)

        assertTrue(Prefs.isAllowConnections(ctx))
        assertFalse("the background switch must stay off", Prefs.isEnabled(ctx))
        assertNull("nothing should be started", shadowOf(ctx).nextStartedService)
    }

    @Test
    fun `turning the background switch off keeps the service running`() {
        Prefs.setEnabled(ctx, true)
        val vm = DeckViewModel(ctx)
        shadowOf(ctx).clearStartedServices()

        vm.setEnabled(false)

        assertFalse(Prefs.isEnabled(ctx))
        assertNull(shadowOf(ctx).nextStartedService)
    }

    @Test
    fun `turning the background switch on starts the service`() {
        Prefs.setEnabled(ctx, false)
        val vm = DeckViewModel(ctx)
        shadowOf(ctx).clearStartedServices()

        vm.setEnabled(true)

        assertTrue(Prefs.isEnabled(ctx))
        val started = shadowOf(ctx).nextStartedService
        assertNotNull(started)
        assertEquals(DeckForegroundService::class.java.name, started!!.component?.className)
    }

    @Test
    fun `the onboarding keep-running button does what the home switch does`() {
        // The reported bug: the onboarding button stored "asked" and never
        // turned the pref on, so tapping it did nothing visible.
        Prefs.setEnabled(ctx, false)
        val vm = DeckViewModel(ctx)
        shadowOf(ctx).clearStartedServices()

        vm.keepRunningOn()

        assertTrue("the pref must be on after the onboarding tap", Prefs.isEnabled(ctx))
        val started = shadowOf(ctx).nextStartedService
        assertNotNull("the service must start, as the home switch does", started)
        assertEquals(DeckForegroundService::class.java.name, started!!.component?.className)
    }

    /**
     * Issue #287: the root-Shizuku card's fix is in Shizuku itself. Its action
     * opens Shizuku (here not installed, so it says so) and never restarts
     * the service or the connection.
     */
    @Test
    fun `the root shizuku card opens shizuku`() {
        val vm = DeckViewModel(ctx)
        shadowOf(ctx).clearStartedServices()

        vm.runStatusAction(AttentionKind.SHIZUKU_ROOT_FAILED)

        assertEquals(ctx.getString(app.contigua.R.string.shizuku_missing), vm.snackbar.value)
        assertNull("nothing else may open", shadowOf(ctx).nextStartedActivity)
        assertNull("the service must not restart", shadowOf(ctx).nextStartedService)
    }

    /**
     * The Shizuku-not-running card's action has to fit the phone: with the
     * package absent, opening it cannot work and the store is the fix
     * (misses.md M6).
     */
    @Test
    fun `a phone without Shizuku offers its install page`() {
        val vm = DeckViewModel(ctx)

        vm.runStatusAction(AttentionKind.SHIZUKU_NOT_RUNNING)

        val started = shadowOf(ctx).nextStartedActivity
        assertNotNull("Get Shizuku must open the store", started)
        assertEquals(Intent.ACTION_VIEW, started!!.action)
        assertTrue(started.dataString.orEmpty().contains(DeckViewModel.SHIZUKU_PACKAGE))
    }

    /** [PHONE-26] Try again on "Not visible to Macs" asks the running service to register again. */
    @Test
    fun `try again on not visible re-advertises through the running service`() {
        val vm = DeckViewModel(ctx)
        DeckState.serviceRunning = true
        try {
            shadowOf(ctx).clearStartedServices()

            vm.runStatusAction(AttentionKind.NOT_VISIBLE)

            val started = shadowOf(ctx).nextStartedService
            assertNotNull("the service must be asked to re-advertise", started)
            assertEquals(DeckForegroundService.ACTION_READVERTISE, started!!.action)
        } finally {
            DeckState.serviceRunning = false
        }
    }

    /** [PHONE-26] no running service, nothing to re-advertise and nothing started. */
    @Test
    fun `try again with no running service starts nothing`() {
        val vm = DeckViewModel(ctx)
        DeckState.serviceRunning = false
        shadowOf(ctx).clearStartedServices()

        vm.runStatusAction(AttentionKind.NOT_VISIBLE)

        assertNull(shadowOf(ctx).nextStartedService)
    }

    /** [PHONE-28] Disconnect turns the gate off at once and keeps the pairing; Undo turns it on. */
    @Test
    fun `disconnect turns allow connections off and keeps the pairing, undo turns it on`() {
        val mac = Prefs.PairedMac("c-disconnect", "Studio Mac", "a".repeat(64), 5)
        Prefs.addPaired(ctx, mac)
        try {
            val vm = DeckViewModel(ctx)

            val message = vm.disconnect()

            assertEquals("Disconnected. Allow connections is off.", message)
            assertFalse(Prefs.isAllowConnections(ctx))
            assertEquals(0L, Prefs.connectionsOffUntil(ctx))
            assertTrue("the pin stays", Prefs.paired(ctx).any { it.clientId == mac.clientId && it.macFp == mac.macFp })
            assertEquals(AttentionKind.CONNECTIONS_OFF, vm.state.value.status.attention)

            vm.undoDisconnect()

            assertTrue(Prefs.isAllowConnections(ctx))
            assertTrue(Prefs.paired(ctx).any { it.clientId == mac.clientId })
        } finally {
            Prefs.forget(ctx, mac.clientId)
        }
    }

    /** [PHONE-29] the card's Turn on now ends a pause through the same action as Turn on. */
    @Test
    fun `turn on now ends a pause`() {
        val vm = DeckViewModel(ctx)
        vm.pauseConnections(app.contigua.app.PauseLength.ONE_HOUR)
        assertFalse(Prefs.isAllowConnections(ctx))
        assertNotNull(vm.state.value.status.pausedUntilMs)
        assertEquals(vm.state.value.connectionsPausedUntil, vm.state.value.status.pausedUntilMs)

        vm.runStatusAction(AttentionKind.CONNECTIONS_OFF)

        assertTrue(Prefs.isAllowConnections(ctx))
        assertEquals(0L, Prefs.connectionsOffUntil(ctx))
        assertNull(vm.state.value.status.pausedUntilMs)
    }
}
