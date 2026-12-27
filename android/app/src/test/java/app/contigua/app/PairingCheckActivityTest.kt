package app.contigua.app

import android.app.Application
import android.app.KeyguardManager
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/** [PAIR-42]: after Allow the phone checks who is holding it, and nothing gets past that. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class PairingCheckActivityTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()
    private val real = PairingCheckActivity.check
    private var shown = 0
    private var result: ((Boolean) -> Unit)? = null

    @Before
    fun setUp() {
        PairingCheckActivity.check = { _, _, _, done ->
            shown++
            result = done
        }
        DeckState.pending = DeckState.PendingPairing("req-1", "Studio Mac", "482913")
        PairingDesk.open("req-1")
        locks(true)
    }

    @After
    fun tearDown() {
        PairingCheckActivity.check = real
        DeckState.pending = null
        PairingDesk.on("req-1", PairingCheckEvent.Ended)
    }

    private fun locks(secure: Boolean) = shadowOf(ctx.getSystemService(KeyguardManager::class.java)).setIsDeviceSecure(secure)

    private fun allow(requestId: String = "req-1"): ActivityController<PairingCheckActivity> =
        Robolectric.buildActivity(PairingCheckActivity::class.java, PairingCheckActivity.intent(ctx, requestId)).setup()

    /** The allow the service was asked for, if any. */
    private fun allowed(): String? = shadowOf(ctx).nextStartedService
        ?.takeIf { it.action == DeckForegroundService.ACTION_ALLOW }
        ?.getStringExtra(DeckForegroundService.EXTRA_REQUEST_ID)

    @Test
    fun `a passed check allows`() {
        val activity = allow()
        assertEquals(1, shown)
        assertNull("nothing is allowed before the check", allowed())

        result!!(true)
        assertEquals("req-1", allowed())
        assertTrue(activity.get().isFinishing)
    }

    @Test
    fun `a cancelled check goes back to asking, and Allow asks again`() {
        val first = allow()
        result!!(false)
        assertNull(allowed())
        assertTrue(first.get().isFinishing)
        assertNotNull("the card stays", DeckState.pending)
        assertEquals(PairingCheckState.ASKING, PairingDesk.state("req-1"))

        allow()
        assertEquals(2, shown)
        result!!(true)
        assertEquals("req-1", allowed())
    }

    @Test
    fun `a phone without a lock allows at once`() {
        locks(false)
        val activity = allow()
        assertEquals(0, shown)
        assertEquals("req-1", allowed())
        assertTrue(activity.get().isFinishing)
    }

    @Test
    fun `a check that cannot be shown does not allow`() {
        PairingCheckActivity.check = { _, _, _, _ -> error("no prompt") }
        val activity = allow()
        assertNull(allowed())
        assertTrue(activity.get().isFinishing)
        assertEquals(PairingCheckState.ASKING, PairingDesk.state("req-1"))
    }

    @Test
    fun `the Mac hanging up closes the check, and a late pass allows nothing`() {
        val activity = allow()
        PairingDesk.on("req-1", PairingCheckEvent.Ended)
        DeckState.pending = null
        DeckState.notifyChanged()
        assertTrue(activity.get().isFinishing)

        result!!(true)
        assertNull(allowed())
    }

    @Test
    fun `leaving the check does not allow`() {
        val activity = allow()
        activity.pause().stop().destroy()
        assertNull(allowed())
        assertEquals(PairingCheckState.ASKING, PairingDesk.state("req-1"))
    }

    @Test
    fun `a request that is not open closes at once`() {
        val activity = allow("req-0")
        assertEquals(0, shown)
        assertNull(allowed())
        assertTrue(activity.get().isFinishing)
    }

    /** The service itself refuses an allow the check did not pass. */
    @Test
    fun `an allow without the check is not carried out`() {
        val service = Robolectric.buildService(DeckForegroundService::class.java).create()
        try {
            DeckState.pending = DeckState.PendingPairing("req-1", "Studio Mac", "482913")
            val intent = Intent(ctx, DeckForegroundService::class.java)
                .setAction(DeckForegroundService.ACTION_ALLOW)
                .putExtra(DeckForegroundService.EXTRA_REQUEST_ID, "req-1")

            service.get().onStartCommand(intent, 0, 1)
            assertNotNull("still waiting for an answer", DeckState.pending)

            PairingDesk.on("req-1", PairingCheckEvent.Allow(locks = false))
            service.get().onStartCommand(intent, 0, 2)
            assertNull(DeckState.pending)
        } finally {
            service.destroy()
        }
    }

    /** Deny needs no check, also while one is up. */
    @Test
    fun `deny is carried out at once`() {
        val service = Robolectric.buildService(DeckForegroundService::class.java).create()
        try {
            DeckState.pending = DeckState.PendingPairing("req-1", "Studio Mac", "482913")
            val activity = allow()
            service.get().onStartCommand(
                Intent(ctx, DeckForegroundService::class.java)
                    .setAction(DeckForegroundService.ACTION_DENY)
                    .putExtra(DeckForegroundService.EXTRA_REQUEST_ID, "req-1"),
                0,
                1,
            )
            assertNull(DeckState.pending)
            assertTrue(activity.get().isFinishing)
            assertFalse(PairingDesk.state("req-1") == PairingCheckState.ALLOWED)
        } finally {
            service.destroy()
        }
    }
}
