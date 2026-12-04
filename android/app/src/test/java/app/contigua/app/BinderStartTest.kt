package app.contigua.app

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * [PHONE-32] issue #288: Shizuku's binder reaching the app's process starts
 * the deck by itself when the background switch is on and no deck runs. A
 * server that starts or restarts pushes the binder through the app's Shizuku
 * provider, which starts the process if it is gone; nothing else in such a
 * process would bind the shell service until the person opened the app.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class BinderStartTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()

    @Before
    fun setUp() {
        DeckState.serviceRunning = false
        while (shadowOf(ctx).nextStartedService != null) Unit
    }

    @After
    fun tearDown() {
        Prefs.setEnabled(ctx, false)
        DeckState.serviceRunning = false
    }

    @Test
    fun `PHONE-32 the process listens for the binder from its start`() {
        // The application registers the hook before any component runs: the
        // provider's push can be the first thing the process ever does.
        assertTrue(BinderStart.isListening())
    }

    @Test
    fun `PHONE-32 a binder reaching a process with no deck starts it when the switch is on`() {
        Prefs.setEnabled(ctx, true)

        BinderStart.onBinder(ctx)

        val started = shadowOf(ctx).nextStartedService
        assertEquals(DeckForegroundService::class.java.name, started?.component?.className)
    }

    @Test
    fun `PHONE-32 a binder starts nothing when the switch is off`() {
        Prefs.setEnabled(ctx, false)

        BinderStart.onBinder(ctx)

        assertNull(shadowOf(ctx).nextStartedService)
    }

    @Test
    fun `PHONE-32 a binder starts nothing when the deck already runs`() {
        Prefs.setEnabled(ctx, true)
        DeckState.serviceRunning = true

        BinderStart.onBinder(ctx)

        assertNull(shadowOf(ctx).nextStartedService)
    }
}
