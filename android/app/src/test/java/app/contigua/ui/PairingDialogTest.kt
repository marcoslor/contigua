package app.contigua.ui

import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertContentDescriptionEquals
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/**
 * The pairing prompt on a gesture-nav phone: a floating card with 16 dp side
 * margins and 16 dp above the navigation-bar inset, not a bottom sheet under
 * the gesture handle. The dialog is edge-to-edge, so the card's window
 * coordinates are screen coordinates.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w411dp-h891dp-xxhdpi")
class PairingDialogTest {

    @get:Rule
    val compose = createComposeRule()

    @Test
    fun `the card floats 16dp above the navigation bar inset`() {
        var screenHeightDp = 0f
        compose.setContent {
            screenHeightDp = LocalConfiguration.current.screenHeightDp.toFloat()
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                PairingDialog(
                    pending = PendingPairingUi("req-1", "Studio Mac", "482913"),
                    onAnswer = {},
                    navigationBars = WindowInsets(0.dp, 0.dp, 0.dp, 48.dp),
                )
            }
        }
        compose.waitForIdle()

        val card = compose.onNodeWithTag("pairingCard").fetchSemanticsNode().boundsInWindow
        val decor = ShadowDialog.getLatestDialog()!!.window!!.decorView
        val location = IntArray(2).also { decor.getLocationOnScreen(it) }
        val cardBottomDp = (location[1] + card.bottom) / compose.density.density
        val expected = screenHeightDp - 48f - 16f

        // The reported bug: the sheet reaches under the gesture handle.
        assertTrue(
            "card bottom $cardBottomDp must stay above the nav inset and 16dp",
            cardBottomDp <= expected + 1f,
        )
        // And the wanted design: exactly 16dp above the inset, not centred.
        assertEquals(expected, cardBottomDp, 1f)
    }

    private fun showPrompt(expiresAtMs: Long?, nowMs: Long, notificationsOff: Boolean = false) {
        // The countdown loops once a second; a fixed clock and a held frame
        // clock keep the card still.
        compose.mainClock.autoAdvance = false
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                PairingDialog(
                    pending = PendingPairingUi("req-1", "Studio Mac", "482913", expiresAtMs),
                    onAnswer = {},
                    notificationsOff = notificationsOff,
                    clock = { nowMs },
                )
            }
        }
        compose.mainClock.advanceTimeBy(100)
        compose.waitForIdle()
    }

    /** [PHONE-8] the card says how long the prompt stays answerable, in monospaced m:ss. */
    @Test
    fun `the card counts down the time left`() {
        showPrompt(expiresAtMs = 1_120_000L, nowMs = 1_013_000L)
        compose.onNodeWithTag("pairingExpires").assertTextEquals("Expires in 1:47")
    }

    /** [PHONE-8] an expired prompt reads 0:00, never a negative time. */
    @Test
    fun `an expired prompt reads zero`() {
        showPrompt(expiresAtMs = 1_120_000L, nowMs = 1_200_000L)
        compose.onNodeWithTag("pairingExpires").assertTextEquals("Expires in 0:00")
    }

    /** [PHONE-8] no known deadline, no countdown (the screenshots' card). */
    @Test
    fun `a prompt with no deadline shows no countdown`() {
        showPrompt(expiresAtMs = null, nowMs = 0L)
        compose.onNodeWithTag("pairingExpires").assertDoesNotExist()
    }

    /** [PAIR-6] TalkBack reads the code digit by digit and announces it politely. */
    @Test
    fun `TalkBack reads the code digit by digit as a polite live region`() {
        showPrompt(expiresAtMs = null, nowMs = 0L)
        compose.onNodeWithTag("pairingCode")
            .assertContentDescriptionEquals("Pairing code 4 8 2 9 1 3")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.LiveRegion, LiveRegionMode.Polite))
    }

    /** [PAIR-6] with notifications off the card says it is the only prompt. */
    @Test
    fun `notifications off adds the hint`() {
        showPrompt(expiresAtMs = null, nowMs = 0L, notificationsOff = true)
        compose.onNodeWithText(
            "Notifications are off, so this request shows only while Contigua is open.",
        ).fetchSemanticsNode()
    }

    /** [PAIR-6] notifications on, no hint. */
    @Test
    fun `notifications on has no hint`() {
        showPrompt(expiresAtMs = null, nowMs = 0L, notificationsOff = false)
        compose.onNodeWithText(
            "Notifications are off, so this request shows only while Contigua is open.",
        ).assertDoesNotExist()
    }
}
