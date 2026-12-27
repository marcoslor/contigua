package app.contigua.ui

import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.ComponentDialog
import androidx.activity.OnBackPressedDispatcher
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performSemanticsAction
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.ContiguaTheme
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog

/** [PHONE-33] what rises over the home pushes it back, and the back gesture moves both. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w411dp-h891dp-xxhdpi")
class DepthTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val behind = mutableFloatStateOf(0f)

    private val connectionsOn = mutableStateOf(true)
    private var pauses = 0

    private fun home() {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                HomeScreen(
                    state = DeckUiState(
                        onboardingDone = true,
                        allowConnections = connectionsOn.value,
                        status = DeckStatus(StatusState.CONNECTED, AttentionKind.NONE),
                        connectedMac = "Studio Mac",
                        paired = listOf(PairedMacUi("c1", "Studio Mac", 5, connected = true)),
                    ),
                    onToggleEnabled = {},
                    onOpenBatterySettings = {},
                    onToggleAllowPairings = {},
                    onStatusAction = {},
                    onForget = { "" },
                    onUndoForget = {},
                    onForgetAll = {},
                    onPause = { pauses++ },
                    behind = { behind.floatValue },
                )
            }
        }
        compose.waitForIdle()
    }

    /** The home's headline as drawn: narrower the further back it stands. */
    private fun width(): Float = compose.onNodeWithTag("status").fetchSemanticsNode().boundsInRoot.width

    private fun tap(text: String) {
        compose.onNodeWithText(text).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    private fun OnBackPressedDispatcher.pull(progress: Float) {
        compose.runOnUiThread {
            dispatchOnBackStarted(BackEventCompat(0f, 0f, 0f, BackEventCompat.EDGE_LEFT))
            dispatchOnBackProgressed(BackEventCompat(0f, 0f, progress, BackEventCompat.EDGE_LEFT))
        }
        compose.waitForIdle()
    }

    private fun sheetBack() = (ShadowDialog.getLatestDialog() as ComponentDialog).onBackPressedDispatcher

    @Test
    fun `PHONE-33 the home steps back under a sheet and returns with it`() {
        home()
        val near = width()
        tap("Pause")
        assertEquals(near * 0.92f, width(), 1f)
        tap("An hour")
        compose.onNodeWithText("An hour").assertDoesNotExist()
        assertEquals(near, width(), 1f)
    }

    @Test
    fun `PHONE-33 the back gesture lowers the sheet and brings the home all the way, and calling it off undoes both`() {
        home()
        val near = width()
        tap("Pause")
        val back = sheetBack()
        back.pull(0.5f)
        val half = width()
        assertTrue("$half is between", half > near * 0.92f + 1 && half < near - 1)
        compose.runOnUiThread { back.dispatchOnBackCancelled() }
        compose.waitForIdle()
        compose.onNodeWithText("An hour").fetchSemanticsNode()
        assertEquals(near * 0.92f, width(), 1f)
        back.pull(1f)
        assertEquals("whole again before the finger lifts", near, width(), 1f)
        compose.runOnUiThread { back.onBackPressed() }
        compose.waitForIdle()
        compose.onNodeWithText("An hour").assertDoesNotExist()
        assertEquals(near, width(), 1f)
    }

    @Test
    fun `PHONE-33 the Macs page covers the home and the back gesture shows it again`() {
        home()
        val near = width()
        compose.onNodeWithTag("homeMacs").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithTag("status").assertDoesNotExist()
        val back = compose.activity.onBackPressedDispatcher
        back.pull(0.5f)
        assertTrue("the home shows behind, still stepped back", width() < near - 1)
        compose.runOnUiThread { back.onBackPressed() }
        compose.waitForIdle()
        compose.onNodeWithText("Forget all").assertDoesNotExist()
        assertEquals(near, width(), 1f)
    }

    @Test
    fun `PHONE-29 the pause question leaves when connections go off somewhere else`() {
        home()
        tap("Pause")
        connectionsOn.value = false
        compose.waitForIdle()
        compose.onNodeWithText("An hour").assertDoesNotExist()
        assertEquals(0, pauses)
    }

    @Test
    fun `PHONE-29 a second tap while the sheet leaves is not a second answer`() {
        home()
        tap("Pause")
        compose.mainClock.autoAdvance = false
        repeat(2) { compose.onNodeWithText("An hour").performSemanticsAction(SemanticsActions.OnClick) }
        compose.mainClock.autoAdvance = true
        compose.waitForIdle()
        assertEquals(1, pauses)
    }

    /** What a person sees halfway through the gesture. */
    @OptIn(ExperimentalRoborazziApi::class)
    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `PHONE-33 halfway back from a sheet, in a picture`() {
        home()
        tap("Pause")
        sheetBack().pull(0.6f)
        captureScreenRoboImage("src/test/screenshots/home_pause_sheet_back.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `PHONE-33 halfway back from the Macs page, in a picture`() {
        home()
        compose.onNodeWithTag("homeMacs").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.activity.onBackPressedDispatcher.pull(0.6f)
        compose.onRoot().captureRoboImage("src/test/screenshots/home_macs_back.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    @Test
    fun `PHONE-33 the pairing card pushes the home back too`() {
        home()
        val near = width()
        behind.floatValue = 1f
        compose.waitForIdle()
        assertEquals(near * 0.92f, width(), 1f)
    }
}
