package app.contigua.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * [PHONE-35] [PHONE-11] [PHONE-19]: the first run, from what the phone
 * reports, with a way on from every page.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class SetupScreenTest {

    @get:Rule
    val compose = createComposeRule()

    private var state by mutableStateOf(DeckUiState())
    private val fixed = mutableListOf<SetupItem>()
    private var finished = 0

    private val mac = PairedMacUi("1a2b3c4d", "Studio Mac", 0L)

    private fun show(at: DeckUiState) {
        state = at
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                SetupScreen(state = state, onFix = { fixed += it }, onFinished = { finished++ })
            }
        }
        compose.waitForIdle()
    }

    private fun tap(text: String) {
        compose.onNodeWithText(text).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    private fun sees(text: String) {
        compose.onNodeWithText(text).fetchSemanticsNode()
    }

    private fun step(item: SetupItem, told: String) {
        compose.onNodeWithTag("setup-$item").assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, told))
    }

    /** [PHONE-35] hello, pair, the list: pairing moves on by itself. */
    @Test
    fun `pairing leads to the list`() {
        show(DeckUiState())
        sees("Contigua")
        sees("Continuity for Mac\u00A0and\u00A0Android")
        tap("Get started")
        // A Mac or a browser: either will do.
        sees("Add a computer")
        sees("On a Mac")
        sees("In any browser")

        state = state.copy(paired = listOf(mac))
        compose.waitForIdle()

        sees("Five to go")
        step(SetupItem.GET_SHIZUKU, "Next")
        step(SetupItem.START_SHIZUKU, "Not yet")
    }

    /** [PHONE-35] each fact the phone reports ticks its row, and the one button does the next. */
    @Test
    fun `the button does what is next`() {
        show(DeckUiState(paired = listOf(mac)))
        tap("Get Shizuku", "setup-GET_SHIZUKU")

        state = state.copy(shizuku = ShizukuUiState.NOT_RUNNING)
        compose.waitForIdle()
        sees("Four to go")
        step(SetupItem.GET_SHIZUKU, "Done")
        tap("Open Shizuku")

        state = state.copy(shizuku = ShizukuUiState.PERMISSION_NEEDED)
        compose.waitForIdle()
        sees("Three to go")
        tap("Allow")

        state = state.copy(shizuku = ShizukuUiState.READY)
        compose.waitForIdle()
        sees("Two to go")
        tap("Turn on")

        // [PHONE-19] the switch is the step; the battery limit is the home's to name.
        state = state.copy(keepRunning = KeepRunningState.ON_RESTRICTED)
        compose.waitForIdle()
        sees("Last one")
        tap("Allow")

        assertEquals(SetupItem.entries, fixed)
        assertEquals(0, finished)
    }

    /** The first step's row and its button carry the same words: take the one that is not the row. */
    private fun tap(text: String, notTag: String) {
        compose.onNode(
            SemanticsMatcher("$text, not $notTag") { node ->
                node.config.getOrElseNullable(SemanticsProperties.Text) { null }?.any { it.text == text } == true &&
                    node.config.getOrElseNullable(SemanticsProperties.TestTag) { null } != notTag
            },
        ).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    /** [PHONE-35] with nothing left the last tick is seen, then the home comes, once. */
    @Test
    fun `nothing left finishes`() {
        show(
            DeckUiState(
                paired = listOf(mac),
                shizuku = ShizukuUiState.READY,
                keepRunning = KeepRunningState.ON_EXEMPT,
            ),
        )
        sees("Last one")
        assertEquals(0, finished)

        state = state.copy(notificationsGranted = true)
        compose.mainClock.advanceTimeBy(2_000)
        compose.waitForIdle()

        sees("Ready")
        assertEquals(1, finished)
    }

    /** [PHONE-11] no page is a dead end: Later passes pairing, then the list. */
    @Test
    fun `later leaves pairing and then the list`() {
        show(DeckUiState())
        tap("Get started")
        tap("Later")
        sees("Five to go")
        assertEquals(0, finished)

        tap("Later")
        assertEquals(1, finished)
    }
}
