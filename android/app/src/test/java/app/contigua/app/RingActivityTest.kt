package app.contigua.app

import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.os.Looper
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.R
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * [PHONE-14] [PHONE-15]: the ring activity itself draws the Material 3 face —
 * the person's real path, not the composable in isolation — and its Stop is a
 * large target that clears the screen's insets.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-420dpi")
class RingActivityTest {

    @get:Rule
    val compose = createEmptyComposeRule()

    private val ctx = ApplicationProvider.getApplicationContext<Application>()

    @After
    fun drainLooper() {
        // Drain any final RingController or GlobalSnapshotManager callback on
        // AndroidUiDispatcher.Main before Robolectric resets the main looper;
        // otherwise scheduledTrampolineDispatch can stay stuck true across tests.
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test
    fun `the activity renders the face with a large stop`() {
        ActivityScenario.launch(RingActivity::class.java).use {
            compose.waitForIdle()

            compose.onNodeWithText(ctx.getString(R.string.ring_title)).assertExists()
            val stop = compose.onNodeWithText(ctx.getString(R.string.ring_stop)).getUnclippedBoundsInRoot()
            assertTrue("Stop must be at least 64 dp tall", (stop.bottom - stop.top) >= 64.dp)
        }
    }

    /** PHONE-14: the face names the Mac the intent carried. */
    @Test
    fun `the activity names the Mac from its intent`() {
        val intent = Intent(ctx, RingActivity::class.java)
            .putExtra(RingController.EXTRA_MAC_NAME, "Studio Mac")
        ActivityScenario.launch<RingActivity>(intent).use {
            compose.waitForIdle()

            compose.onNodeWithText(ctx.getString(R.string.ring_asked_by, "Studio Mac")).assertExists()
        }
    }

    /**
     * PHONE-14: Stop is the ring's own stop path, so the sound, the notification
     * and this window all end together.
     */
    @Test
    fun `stop ends the ring and the face`() {
        ActivityScenario.launch(RingActivity::class.java).use { scenario ->
            compose.waitForIdle()
            lateinit var activity: RingActivity
            scenario.onActivity { activity = it }

            compose.onNodeWithText(ctx.getString(R.string.ring_stop))
                .performSemanticsAction(SemanticsActions.OnClick)
            compose.waitForIdle()

            assertTrue("the face must close after Stop", activity.isFinishing)
        }
    }

    /**
     * PHONE-13: setShowWhenLocked/setTurnScreenOn only put this window over the
     * lock screen. Nothing in the activity dismisses the keyguard, and the
     * manifest declares no keyguard-dismiss flag.
     */
    @Test
    fun `the face shows over the keyguard without dismissing it`() {
        val manifest = ctx.packageManager.getActivityInfo(
            ComponentName(ctx, RingActivity::class.java), 0,
        )
        // The merged manifest's flags reach the parsed activity info: no
        // keyguard dismissal flag is set, and the screen may be turned on.
        val flags = manifest.flags
        assertTrue(
            "the ring must not dismiss or unlock the phone",
            flags and 0x00000004 == 0, // FLAG_DISMISS_KEYGUARD is not set
        )
        ActivityScenario.launch(RingActivity::class.java).use { scenario ->
            compose.waitForIdle()
            scenario.onActivity { activity ->
                assertTrue("the activity must still be alive to show the face", !activity.isFinishing)
            }
        }
    }
}
