package app.contigua.ui

import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedDispatcher
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.ContiguaTheme
import app.contigua.ui.theme.letsGo
import app.contigua.ui.theme.pulled
import app.contigua.ui.theme.stoppable
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** [PHONE-33] what rises over the home pushes it back, and the back gesture moves both. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w411dp-h891dp-xxhdpi")
// Real graphics: without them a rounded outline refuses every touch.
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class DepthTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val behind = mutableFloatStateOf(0f)

    private val connectionsOn = mutableStateOf(true)
    private val status = mutableStateOf(DeckStatus(StatusState.CONNECTED, AttentionKind.NONE))
    private val actions = mutableListOf<AttentionKind>()
    private val felt = mutableListOf<HapticFeedbackType>()
    private val hand = object : HapticFeedback {
        override fun performHapticFeedback(hapticFeedbackType: HapticFeedbackType) {
            felt += hapticFeedbackType
        }
    }
    private var pauses = 0

    private fun home(set: (@Composable () -> Unit) -> Unit = { compose.setContent(it) }) {
        set {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                CompositionLocalProvider(LocalHapticFeedback provides hand) {
                    HomeScreen(
                        state = DeckUiState(
                            onboardingDone = true,
                            allowConnections = connectionsOn.value,
                            status = status.value,
                            connectedMac = "Studio Mac",
                            paired = listOf(PairedMacUi("c1", "Studio Mac", 5, connected = true)),
                        ),
                        onToggleEnabled = {},
                        onOpenBatterySettings = {},
                        onToggleAllowPairings = {},
                        onStatusAction = { actions += it },
                        onForget = { "" },
                        onUndoForget = {},
                        onForgetAll = {},
                        onPause = { pauses++ },
                        onDisconnect = { "Connections are off" },
                        behind = { behind.floatValue },
                    )
                }
            }
        }
        compose.waitForIdle()
    }

    /** The home as drawn: narrower the further back it stands. */
    private fun width(): Float = compose.onNodeWithTag("home").fetchSemanticsNode().boundsInRoot.width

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

    private fun sheetBack() = compose.activity.onBackPressedDispatcher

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
        compose.onNodeWithTag("homeMacs").assertDoesNotExist()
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

    @Test
    fun `PHONE-33 past its top a drawer nears its room, by the distance pulled and not the speed`() {
        assertEquals(0.7f, pulled(0.5f, 0.2f, 0.1f), 0.001f)
        assertEquals(0f, pulled(0.1f, -0.5f, 0.1f), 0.001f)
        assertEquals("the finger's own speed at first", 1.001f, pulled(1f, 0.001f, 0.1f), 0.0001f)
        assertEquals("half of its room", 1.05f, pulled(1f, 0.1f, 0.1f), 0.001f)
        val slow = (1..50).fold(1f) { open, _ -> pulled(open, 0.01f, 0.1f) }
        assertEquals("one jerk goes as far as many small moves", pulled(1f, 0.5f, 0.1f), slow, 0.001f)
        assertTrue(pulled(1f, 100f, 0.1f) < 1.1f)
        assertEquals("the way back is the same", 1f, pulled(slow, -0.5f, 0.1f), 0.001f)
    }

    @Test
    fun `PHONE-33 a drawer leaves when it is low or flicked down, and stays when flicked up or stretched`() {
        assertTrue(letsGo(0.5f, 0f))
        assertFalse(letsGo(0.7f, 0f))
        assertFalse("a quick swipe is not a throw", letsGo(0.95f, -900f))
        assertTrue(letsGo(0.95f, -1300f))
        assertFalse(letsGo(0.3f, 1300f))
        assertFalse(letsGo(1.05f, -1300f))
    }

    @Test
    fun `PHONE-33 a drawer goes on only as fast as it can stop in time`() {
        assertEquals(2f, stoppable(2f, 0.5f, 100f), 0f)
        assertEquals(5f, stoppable(9f, 0.5f, 100f), 0f)
        assertEquals(0f, stoppable(-3f, 0.5f, 100f), 0f)
        assertEquals("past its top there is nowhere to go", 0f, stoppable(9f, -0.01f, 100f), 0f)
    }

    private fun openMacs() {
        compose.onNodeWithTag("homeMacs").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    /** Down by [share] of the screen, slowly enough not to be a flick, and still held. */
    private fun SemanticsNodeInteraction.pullDown(share: Float) = performTouchInput {
        down(center.copy(y = 300f))
        repeat(40) {
            advanceEventTime(30)
            moveBy(Offset(0f, share * 2673 / 40))
        }
        advanceEventTime(200)
        move()
    }

    @Test
    fun `PHONE-33 Your Macs goes down with a finger, clicks where letting go closes it, and closes`() {
        home()
        val near = width()
        openMacs()
        val title = compose.onNodeWithText("Your Macs")
        compose.onRoot().pullDown(0.2f)
        compose.waitForIdle()
        assertTrue("the home shows behind", width() < near - 1)
        assertEquals(emptyList<HapticFeedbackType>(), felt)
        compose.onRoot().performTouchInput { up() }
        compose.waitForIdle()
        title.fetchSemanticsNode()
        compose.onNodeWithTag("homeMacs").assertDoesNotExist()

        compose.onRoot().pullDown(0.6f)
        assertEquals(listOf(HapticFeedbackType.GestureThresholdActivate), felt)
        compose.onRoot().performTouchInput { up() }
        compose.waitForIdle()
        compose.onNodeWithText("Forget all").assertDoesNotExist()
        assertEquals(near, width(), 1f)
    }

    @Test
    fun `PHONE-33 a sheet pulled up fast gives a little, all of a piece, and comes back without a bounce`() {
        home()
        tap("Pause")
        fun top(text: String) = compose.onNodeWithText(text).fetchSemanticsNode().boundsInRoot.top
        val words = listOf("Pause", "An hour", "Until tomorrow", "Until I turn it on")
        val rest = words.map(::top)
        compose.onNodeWithText("Pause").performTouchInput {
            down(center)
            repeat(6) {
                advanceEventTime(8)
                moveBy(Offset(0f, -150f))
            }
        }
        compose.waitForIdle()
        val given = words.mapIndexed { index, word -> rest[index] - top(word) }
        assertTrue("$given", given.first() > 5f && given.first() < 12 * 3f)
        given.forEach { assertEquals("no gap changes", given.first(), it, 1.5f) }
        compose.mainClock.autoAdvance = false
        compose.onNodeWithText("Pause").performTouchInput { up() }
        repeat(60) {
            compose.mainClock.advanceTimeByFrame()
            assertTrue("never higher than it was held", rest.first() - top("Pause") <= given.first() + 1f)
            assertTrue("never below its place", top("Pause") <= rest.first() + 1f)
        }
        compose.mainClock.autoAdvance = true
        compose.waitForIdle()
        assertEquals(rest, words.map(::top))
    }

    /** Where [text] is on each frame until it has been still for a while. */
    private fun frames(text: String, act: () -> Unit): List<Float> {
        compose.mainClock.autoAdvance = false
        act()
        val tops = mutableListOf<Float>()
        while (tops.size < 200 && (tops.size < 30 || tops.takeLast(12).distinct().size > 1)) {
            compose.mainClock.advanceTimeByFrame()
            compose.onAllNodesWithText(text).fetchSemanticsNodes().firstOrNull()?.let { tops += it.positionInRoot.y }
        }
        compose.mainClock.autoAdvance = true
        return tops
    }

    private fun List<Float>.steps() = zipWithNext { a, b -> a - b }

    @Test
    fun `PHONE-33 a drawer glides into its place, with no jump at the end`() {
        home()
        val page = frames("Your Macs") {
            compose.onNodeWithTag("homeMacs").performSemanticsAction(SemanticsActions.OnClick)
        }.steps().filter { it != 0f }
        assertTrue("the last step is ${page.last()} px", page.last() < 3f)
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
        val sheet = frames("Until tomorrow") {
            compose.onNodeWithText("Pause").performSemanticsAction(SemanticsActions.OnClick)
        }.steps().filter { it != 0f }
        assertTrue("the last step is ${sheet.last()} px", sheet.last() < 3f)
    }

    @Test
    fun `PHONE-33 a drawer pulled through its top slows down, with no knock`() {
        home()
        openMacs()
        val title = compose.onNodeWithText("Your Macs")
        compose.onRoot().pullDown(0.1f)
        compose.waitForIdle()
        val tops = (1..60).map {
            compose.onRoot().performTouchInput {
                advanceEventTime(16)
                moveBy(Offset(0f, -6f))
            }
            compose.waitForIdle()
            title.fetchSemanticsNode().positionInRoot.y
        }
        tops.steps().zipWithNext().forEach { (one, next) -> assertTrue("$one then $next px", one - next < 2f) }
        assertTrue("it does slow down", tops.steps().last() < 1f)
    }

    @Test
    fun `PHONE-33 a drawer let go of on its way up goes on at the finger's speed and stops at its place`() {
        home()
        openMacs()
        val rest = compose.onNodeWithText("Your Macs").fetchSemanticsNode().positionInRoot.y
        compose.onRoot().pullDown(0.3f)
        compose.waitForIdle()
        compose.onRoot().performTouchInput {
            repeat(8) {
                advanceEventTime(16)
                moveBy(Offset(0f, -30f))
            }
        }
        compose.waitForIdle()
        val tops = frames("Your Macs") { compose.onRoot().performTouchInput { up() } }
        val steps = tops.steps().filter { it != 0f }
        assertTrue("from 30 px a frame to ${steps.take(3)}", steps.first() > 20f)
        assertTrue("never past its place", tops.min() >= rest - 1f)
        assertTrue("the last step is ${steps.last()} px", steps.last() < 3f)
    }

    @Test
    fun `PHONE-29 a finger on an answer gives it`() {
        home()
        tap("Pause")
        compose.onNodeWithText("An hour").performTouchInput { click() }
        compose.waitForIdle()
        assertEquals(1, pauses)
        assertEquals(HapticFeedbackType.ContextClick, felt.last())
    }

    @Test
    fun `PHONE-33 a sheet the app was put away with is up from the first frame`() {
        val restore = StateRestorationTester(compose)
        home { restore.setContent(it) }
        tap("Pause")
        val rest = compose.onNodeWithText("An hour").fetchSemanticsNode().positionInRoot.y
        compose.mainClock.autoAdvance = false
        restore.emulateSavedInstanceStateRestore()
        assertEquals(rest, compose.onNodeWithText("An hour").fetchSemanticsNode().positionInRoot.y, 1f)
        compose.mainClock.autoAdvance = true
    }

    @Test
    fun `PHONE-33 a tap beside a sheet closes it`() {
        home()
        tap("Pause")
        compose.onRoot().performTouchInput { click(Offset(600f, 300f)) }
        compose.waitForIdle()
        compose.onNodeWithText("An hour").assertDoesNotExist()
        assertEquals(0, pauses)
    }

    private fun pullTheO(by: Offset) {
        compose.onNodeWithTag("mark").performTouchInput {
            down(center)
            repeat(10) {
                advanceEventTime(16)
                moveBy(by / 10f)
            }
            up()
        }
        compose.waitForIdle()
    }

    @Test
    fun `PHONE-34 pulling the O off the C asks for how long to pause, a short pull does not`() {
        home()
        pullTheO(Offset(60f, -30f))
        compose.onNodeWithText("An hour").assertDoesNotExist()
        assertEquals(listOf(HapticFeedbackType.SegmentTick), felt)
        pullTheO(Offset(300f, -150f))
        compose.onNodeWithText("An hour").fetchSemanticsNode()
        assertEquals(HapticFeedbackType.GestureThresholdActivate, felt.last())
        assertEquals("nothing is paused until it is answered", 0, pauses)
    }

    @Test
    fun `PHONE-34 on a break, putting the O back turns connections on, letting it go elsewhere does not`() {
        connectionsOn.value = false
        status.value = DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF, pausedUntilMs = 1_700_000_000_000L)
        home()
        pullTheO(Offset(100f, -60f))
        assertEquals(emptyList<AttentionKind>(), actions)
        pullTheO(Offset(-156f, 70f))
        assertEquals(listOf(AttentionKind.CONNECTIONS_OFF), actions)
        assertEquals(HapticFeedbackType.Confirm, felt.last())
    }

    @Test
    fun `PHONE-34 a quick tap is seen, lets go, and a second finger is not let go of by the first`() {
        val touch = MutableInteractionSource()
        lateinit var press: State<Float>
        compose.setContent { ContiguaTheme(darkTheme = false, dynamicColor = false) { press = rememberPress(touch) } }
        compose.waitForIdle()
        compose.mainClock.autoAdvance = false
        fun tap(): PressInteraction.Press = PressInteraction.Press(Offset.Zero).also { touch.tryEmit(it) }
        fun run(frames: Int) = (1..frames).maxOf {
            compose.mainClock.advanceTimeByFrame()
            press.value
        }
        touch.tryEmit(PressInteraction.Release(tap()))
        assertTrue("it gets there", run(60) > 0.9f)
        assertEquals("and back", 0f, press.value, 0.02f)

        touch.tryEmit(PressInteraction.Release(tap()))
        run(1)
        tap()
        run(60)
        assertEquals("still held", 1f, press.value, 0.02f)
    }

    @Test
    fun `PHONE-28 the message can be dragged away, and stays after a short drag`() {
        home()
        listOf(Offset(0f, 200f), Offset(500f, 0f), Offset(-500f, 0f)).forEach { away ->
            tap("Pause")
            tap("Until I turn it on")
            val message = compose.onNodeWithText("Connections are off")
            val rest = message.fetchSemanticsNode().positionInRoot
            fun drag(by: Offset) {
                message.performTouchInput {
                    down(center)
                    repeat(10) {
                        advanceEventTime(30)
                        moveBy(by / 10f)
                    }
                    advanceEventTime(200)
                    move()
                    up()
                }
                compose.waitForIdle()
            }
            drag(away / 5f)
            assertEquals("back in its place", rest.x, message.fetchSemanticsNode().positionInRoot.x, 1f)
            assertEquals("back in its place", rest.y, message.fetchSemanticsNode().positionInRoot.y, 1f)
            drag(away)
            message.assertDoesNotExist()
        }
    }

    /** The menus wear the state's colours too. */
    @OptIn(ExperimentalRoborazziApi::class)
    @Test
    fun `PHONE-15 a Mac's menu, in a picture`() {
        home()
        openMacs()
        compose.onNodeWithContentDescription("More options for Studio Mac").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Forget").fetchSemanticsNode()
        captureScreenRoboImage("src/test/screenshots/home_macs_menu.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    private fun pictureOf(node: SemanticsNodeInteraction, file: String) {
        node.performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(1_000)
        compose.onRoot().captureRoboImage("src/test/screenshots/$file.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    @Test
    fun `PHONE-34 a switch that is on becomes another shape under a finger, in a picture`() {
        home()
        pictureOf(compose.onNodeWithText("New Macs", useUnmergedTree = true), "home_tile_on_pressed")
    }

    @Test
    fun `PHONE-34 a switch that is off shows its shape under a finger, in a picture`() {
        home()
        pictureOf(compose.onNodeWithText("Web page", useUnmergedTree = true), "home_tile_off_pressed")
    }

    @Test
    fun `PHONE-34 the O changes shape under a finger, in a picture`() {
        home()
        pictureOf(compose.onNodeWithTag("mark"), "home_mark_pressed")
    }

    /** What a person sees with a finger on a button: the edge gathers. */
    @Test
    fun `PHONE-34 a button under a finger, in a picture`() {
        home()
        compose.onNodeWithText("Pause").performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(1_000)
        compose.onRoot().captureRoboImage("src/test/screenshots/home_button_pressed.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    /** What a person sees halfway through the gesture. */
    @OptIn(ExperimentalRoborazziApi::class)
    @Test
    fun `PHONE-33 halfway back from a sheet, in a picture`() {
        home()
        tap("Pause")
        sheetBack().pull(0.6f)
        captureScreenRoboImage("src/test/screenshots/home_pause_sheet_back.png", roborazziOptions = ScreenshotTest.VERIFY_OPTIONS)
    }

    @Test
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
