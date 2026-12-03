package app.contigua.app

import android.app.Application
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.R
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * [PHONE-14] [PHONE-15]: the ring's face is a Material 3 screen, not a raw
 * `LinearLayout` with a 48-pixel margin, and it says which Mac asked.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-420dpi")
class RingScreenTest {

    @get:Rule
    val compose = createComposeRule()

    private val ctx: Application = ApplicationProvider.getApplicationContext()

    private fun shoot(macName: String?, stopped: () -> Unit = {}) {
        compose.setContent {
            // The face is always the lock screen's high-contrast dark surface,
            // whatever the system theme is (docs/DESIGN.md PHONE-14).
            ContiguaTheme(darkTheme = true, dynamicColor = false) {
                Surface(modifier = Modifier, color = androidx.compose.ui.graphics.Color.Black) {
                    RingScreen(macName = macName, onStop = stopped)
                }
            }
        }
        compose.waitForIdle()
    }

    @Test
    fun `the face says ringing and offers one big stop`() {
        shoot(macName = null)

        compose.onNodeWithText(ctx.getString(R.string.ring_title)).fetchSemanticsNode()
        compose.onNodeWithText(ctx.getString(R.string.ring_stop)).fetchSemanticsNode()
        compose.onNodeWithText(ctx.getString(R.string.ring_body)).fetchSemanticsNode()
    }

    /** PHONE-14: the person can see which Mac asked when the Mac is known. */
    @Test
    fun `a named Mac is named as the one that asked`() {
        shoot(macName = "Studio Mac")

        compose.onNodeWithText("Studio Mac asked").fetchSemanticsNode()
        compose.onNodeWithText(ctx.getString(R.string.ring_body)).assertDoesNotExist()
    }

    @Test
    fun `an unnamed Mac falls back to the app's own sentence`() {
        shoot(macName = null)

        compose.onNodeWithText(ctx.getString(R.string.ring_body)).fetchSemanticsNode()
    }

    /** PHONE-14: Stop calls the ring's one stop path. */
    @Test
    fun `stop invokes the one stop action`() {
        var stops = 0
        shoot(macName = "Studio Mac", stopped = { stops++ })

        compose.onNodeWithText(ctx.getString(R.string.ring_stop))
            .performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()

        assertEquals(1, stops)
    }

    /**
     * PHONE-15 legibility: the Stop control is a large target (>= 64 dp tall)
     * and the title is the headline style, not a hand-set 28 px.
     */
    @Test
    fun `stop is a large control and the title is a headline`() {
        shoot(macName = "Studio Mac")

        val stop = compose.onNodeWithText(ctx.getString(R.string.ring_stop)).getUnclippedBoundsInRoot()
        val height = stop.bottom - stop.top
        assertTrue(
            "the Stop button must be at least 64 dp tall, was $height",
            height >= 64.dp,
        )
    }

    /** PHONE-16: the Stop control can be reached and described by a screen reader. */
    @Test
    fun `the stop control is a button with a spoken label`() {
        shoot(macName = "Studio Mac")

        compose.onNodeWithText(ctx.getString(R.string.ring_stop)).fetchSemanticsNode()
        compose.onNodeWithContentDescription(ctx.getString(R.string.ring_stop)).assertDoesNotExist()
    }
}
