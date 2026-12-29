package app.contigua.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoMarkState
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** The home (docs/specs/phone-app.md): its words, its switches, its Macs and its questions. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class HomeScreenTest {

    @get:Rule
    val compose = createComposeRule()

    private fun shoot(
        state: DeckUiState,
        onExportDiagnostics: () -> Unit = {},
        onToggleAllowPageRead: (Boolean) -> Unit = {},
        onOpenCamera: () -> Unit = {},
    ) {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                Surface(modifier = Modifier, color = MaterialTheme.colorScheme.background) {
                    HomeScreen(
                        state = state,
                        onToggleEnabled = {},
                        onOpenBatterySettings = {},
                        onToggleAllowPairings = {},
                        onStatusAction = {},
                        onForget = { "" },
                        onUndoForget = {},
                        onForgetAll = {},
                        onOpenCamera = onOpenCamera,
                        onExportDiagnostics = onExportDiagnostics,
                        onToggleAllowPageRead = onToggleAllowPageRead,
                        relativeTime = { "5 minutes ago" },
                    )
                }
            }
        }
        compose.waitForIdle()
    }

    private fun state(
        enabled: Boolean,
        allowConnections: Boolean = true,
        notifyNoAccess: Boolean = false,
        pairNotifyMissing: Boolean = false,
        shizukuInstalled: Boolean = true,
        shizukuRunning: Boolean = true,
        batteryExempt: Boolean = true,
        shellRootFailed: Boolean = false,
        allowPageRead: Boolean = false,
    ) = DeckUiState(
        onboardingDone = true,
        enabled = enabled,
        keepRunning = keepRunningState(enabled, batteryExempt),
        allowConnections = allowConnections,
        allowPageRead = allowPageRead,
        shizukuInstalled = shizukuInstalled,
        shizukuRunning = shizukuRunning,
        shizukuGranted = shizukuRunning,
        port = if (shizukuRunning) 4711 else -1,
        wifiName = "Home Wi-Fi",
        shizuku = shizukuUiState(shizukuInstalled, shizukuRunning, shizukuRunning),
        status = mapStatus(
            StatusInput(
                enabled = enabled,
                shizukuRunning = shizukuRunning,
                shizukuGranted = shizukuRunning,
                port = if (shizukuRunning) 4711 else -1,
                connectedMac = null,
                allowConnections = allowConnections,
                notifyNoAccess = notifyNoAccess,
                pairNotifyMissing = pairNotifyMissing,
                shellRootFailed = shellRootFailed,
            ),
        ),
    )

    private fun open(text: String) {
        compose.onNodeWithText(text).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    private fun switch(name: String) = compose.onNode(
        SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState) and hasContentDescription(name),
    )

    private fun hears(name: String): String =
        switch(name).fetchSemanticsNode().config[SemanticsProperties.StateDescription]

    @Test
    fun `PHONE-18 forget all names the companion device and asks first`() {
        // PHONE-24: the association app windows need is the phone's one lasting
        // change, and the action that removes it says so.
        shoot(state(enabled = true).copy(paired = listOf(PairedMacUi("c1", "Studio", 0L))))
        open("Your Computers")
        open("Forget all")
        compose.onNodeWithText("Forget all computers?").fetchSemanticsNode()
        compose.onNodeWithText(
            "Contigua will create a new identity for this phone and remove the companion device it uses " +
                "for app windows. Every computer must pair again.",
        ).fetchSemanticsNode()
        open("Keep")
        compose.onNodeWithText("Forget all computers?").assertDoesNotExist()
    }

    @Test
    fun `PHONE-37 a computer can be added, with none paired and with some`() {
        var cameras = 0
        shoot(state(enabled = true), onOpenCamera = { cameras++ })
        open("Your Computers")
        open("Add a computer")
        compose.onNodeWithText("choose this phone", substring = true).fetchSemanticsNode()
        compose.onNodeWithText("Open web.contigua.app and scan its code.", substring = true).fetchSemanticsNode()
        assertEquals(0, cameras)
        open("Open camera")
        assertEquals(1, cameras)
        compose.onNodeWithContentDescription("Back").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Open camera").assertDoesNotExist()
        compose.onNodeWithText("None yet").fetchSemanticsNode()
    }

    @Test
    fun `PHONE-37 a new computer takes the page away`() {
        var now by mutableStateOf(state(enabled = true))
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                HomeScreen(
                    state = now, onToggleEnabled = {}, onOpenBatterySettings = {}, onToggleAllowPairings = {}, onStatusAction = {},
                    onForget = { "" }, onUndoForget = {}, onForgetAll = {}, relativeTime = { "5 minutes ago" },
                )
            }
        }
        compose.waitForIdle()
        open("Your Computers")
        open("Add a computer")
        now = now.copy(paired = listOf(PairedMacUi("c1", "Safari on Mac", 5)))
        compose.waitForIdle()
        compose.onNodeWithText("Open camera").assertDoesNotExist()
        compose.onNodeWithText("Safari on Mac").fetchSemanticsNode()
    }

    @Test
    fun `PHONE-18 an empty list has nothing to forget`() {
        shoot(state(enabled = true))
        open("Your Computers")
        compose.onNodeWithText("None yet").fetchSemanticsNode()
        compose.onNodeWithText("Forget all").assertDoesNotExist()
    }

    @Test
    fun `PHONE-19 the background switch tells a screen reader what it means`() {
        shoot(state(enabled = false))
        assertEquals("Off. Runs only while Contigua is open.", hears("Keep running in the background"))
        compose.onNodeWithText("Ready").fetchSemanticsNode()
    }

    @Test
    fun `PHONE-19 background on with the exemption says what it survives`() {
        shoot(state(enabled = true, batteryExempt = true))
        assertEquals(
            "On. Keeps running after you swipe it away and starts when the phone restarts.",
            hears("Keep running in the background"),
        )
        compose.onNodeWithText("Fix battery limits").assertDoesNotExist()
    }

    @Test
    fun `PHONE-19 background on without the exemption offers the setting`() {
        shoot(state(enabled = true, batteryExempt = false))
        assertEquals(
            "On. Battery restriction still on — Android may stop it.",
            hears("Keep running in the background"),
        )
        compose.onNodeWithText("Fix battery limits").assertHasClickAction()
    }

    @Test
    fun `background off has no turn-on button`() {
        shoot(state(enabled = false))
        compose.onNodeWithText("Turn on").assertDoesNotExist()
    }

    @Test
    fun `the paired row overflow is named for its Mac`() {
        shoot(
            state(enabled = true).copy(
                paired = listOf(PairedMacUi("client-1", "Studio Mac", 5)),
            ),
        )
        open("Your Computers")
        compose.onNodeWithContentDescription("More options for Studio Mac")
            .fetchSemanticsNode()
    }

    @Test
    fun `the phone's home has no notification sharing switch`() {
        // The Mac's per-phone switch is the only one (docs/design/notify.md).
        shoot(state(enabled = true))
        compose.onNodeWithText("Share notifications and Now Playing").assertDoesNotExist()
    }

    @Test
    fun `the overflow offers export diagnostics and keeps three switches`() {
        // [PHONE-25] One item behind the top bar's overflow; the home's
        // switches stay the three of PHONE-5.
        var exports = 0
        shoot(state(enabled = true), onExportDiagnostics = { exports++ })
        compose.onNodeWithText("Export diagnostics").assertDoesNotExist()
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Export diagnostics").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(1, exports)
        compose.onNodeWithText("Export diagnostics").assertDoesNotExist()
        val switches = compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState))
            .fetchSemanticsNodes().size
        assertEquals(3, switches)
    }

    /** [PHONE-31] the webpage switch: its name, its hint, off by default, a tap reports the new value. */
    @Test
    fun `share open webpage is off by default and a tap turns it on`() {
        val toggles = mutableListOf<Boolean>()
        assertEquals(false, DeckUiState().allowPageRead)
        shoot(state(enabled = true), onToggleAllowPageRead = { toggles += it })
        assertEquals(
            "Off. Lets your Mac offer the page open on this phone while it is unlocked.",
            hears("Share open webpage"),
        )
        val row = switch("Share open webpage")
        row.assertIsOff()
        row.assertIsEnabled()
        row.performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(true), toggles)
    }

    /** [PHONE-31] an on switch shows on and a tap reports off. */
    @Test
    fun `share open webpage on shows on and a tap turns it off`() {
        val toggles = mutableListOf<Boolean>()
        shoot(state(enabled = true, allowPageRead = true), onToggleAllowPageRead = { toggles += it })
        val row = switch("Share open webpage")
        row.assertIsOn()
        row.performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(false), toggles)
    }

    /** [PHONE-31] with Allow connections off the switch is greyed out and keeps its value. */
    @Test
    fun `share open webpage is disabled while connections are off and keeps its value`() {
        shoot(state(enabled = true, allowConnections = false, allowPageRead = true))
        val row = switch("Share open webpage")
        row.assertIsNotEnabled()
        row.assertIsOn()
    }

    @Test
    fun `a missing listener grant while the Mac asked shows the attention item`() {
        shoot(state(enabled = true, notifyNoAccess = true))
        compose.onNodeWithText("Can't read notifications").fetchSemanticsNode()
        compose.onNodeWithText("Allow").fetchSemanticsNode()
    }

    @Test
    fun `a pairing prompt with notifications denied shows the attention item`() {
        shoot(state(enabled = true, pairNotifyMissing = true))
        compose.onNodeWithText("Can't show pairing requests").fetchSemanticsNode()
        compose.onNodeWithText("Allow").fetchSemanticsNode()
    }

    @Test
    fun `connections off still warns and offers turn on`() {
        shoot(state(enabled = true, allowConnections = false))
        compose.onNodeWithText("Turned off").fetchSemanticsNode()
        compose.onNodeWithText("Turn on").fetchSemanticsNode()
    }

    /** Issue #287: root Shizuku that cannot reach the shell user names its fix. */
    @Test
    fun `a root shizuku that cannot reach the shell user says so and opens shizuku`() {
        shoot(state(enabled = true, shellRootFailed = true))
        compose.onNodeWithText("Shizuku runs as root").fetchSemanticsNode()
        compose.onNodeWithText("Start it with Wireless debugging.").fetchSemanticsNode()
        compose.onNodeWithText("Open Shizuku").fetchSemanticsNode()
        compose.onNodeWithText("Try again").assertDoesNotExist()
    }

    /**
     * A phone without Shizuku is a different state from a Shizuku that is not
     * running: the one control has to be the one that can fix it (misses.md M6).
     */
    @Test
    fun `a phone without Shizuku offers to get it`() {
        shoot(state(enabled = true, shizukuInstalled = false, shizukuRunning = false))
        compose.onNodeWithText("Shizuku isn't installed").fetchSemanticsNode()
        compose.onNodeWithText("Get Shizuku").fetchSemanticsNode()
        compose.onNodeWithText("Open Shizuku").assertDoesNotExist()
    }

    /** [PHONE-2] [PHONE-26] a registration that gave up says so and offers Try again. */
    @Test
    fun `an advertisement that gave up says not visible and offers try again`() {
        val base = state(enabled = true)
        val actions = mutableListOf<AttentionKind>()
        val gaveUp = base.copy(
            status = mapStatus(
                StatusInput(
                    enabled = true,
                    shizukuRunning = true,
                    shizukuGranted = true,
                    port = 4711,
                    connectedMac = null,
                    notVisible = true,
                ),
            ),
        )
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                HomeScreen(
                    state = gaveUp,
                    onToggleEnabled = {},
                    onOpenBatterySettings = {},
                    onToggleAllowPairings = {},
                    onStatusAction = { kind: AttentionKind -> actions += kind },
                    onForget = { "" },
                    onUndoForget = {},
                    onForgetAll = {},
                    relativeTime = { "5 minutes ago" },
                )
            }
        }
        compose.waitForIdle()
        compose.onNodeWithText("Macs can't see this phone").fetchSemanticsNode()
        compose.onNodeWithText("Ready").assertDoesNotExist()
        compose.onNodeWithText("Try again").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(AttentionKind.NOT_VISIBLE), actions)
    }

    /** [PAIR-16] the home lists the paired Macs and offers no other way to pair (#384). */
    @Test
    fun `the home offers no pair new Mac button`() {
        shoot(state(enabled = true))
        compose.onNodeWithText("Pair new Mac").assertDoesNotExist()
        compose.onNodeWithText("Scan QR code").assertDoesNotExist()
    }

    /** A home with the quick controls' callbacks recorded. */
    private fun quick(
        state: DeckUiState,
        disconnects: MutableList<String> = mutableListOf(),
        pauses: MutableList<app.contigua.app.PauseLength> = mutableListOf(),
        actions: MutableList<AttentionKind> = mutableListOf(),
    ) {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                HomeScreen(
                    state = state,
                    onToggleEnabled = {},
                    onOpenBatterySettings = {},
                    onToggleAllowPairings = {},
                    onStatusAction = { actions += it },
                    onForget = { "" },
                    onUndoForget = {},
                    onForgetAll = {},
                    onDisconnect = {
                        disconnects += "disconnect"
                        "Turned off"
                    },
                    onUndoDisconnect = { disconnects += "undo" },
                    onPause = { pauses += it },
                    relativeTime = { "5 minutes ago" },
                    resumeTime = { "8:00 AM" },
                )
            }
        }
        compose.waitForIdle()
    }

    private fun connected(): DeckUiState = state(enabled = true).copy(
        connectedMac = "Studio Mac",
        windows = 1,
        paired = listOf(
            PairedMacUi("c1", "Studio Mac", 5, connected = true),
            PairedMacUi("c2", "Mac mini", 5),
        ),
        status = DeckStatus(StatusState.CONNECTED, AttentionKind.NONE),
    )

    @Test
    fun `PHONE-28 pausing until I turn it on disconnects with a four second undo`() {
        val calls = mutableListOf<String>()
        quick(connected(), disconnects = calls)
        open("Pause")
        compose.mainClock.autoAdvance = false
        compose.onNodeWithText("Until I turn it on").performSemanticsAction(SemanticsActions.OnClick)
        compose.mainClock.advanceTimeBy(1_000)
        assertEquals(listOf("disconnect"), calls)
        compose.onNodeWithText("Turned off").fetchSemanticsNode()
        compose.onNodeWithText("Undo").performSemanticsAction(SemanticsActions.OnClick)
        compose.mainClock.advanceTimeBy(1_000)
        assertEquals(listOf("disconnect", "undo"), calls)
    }

    @Test
    fun `PHONE-9 the Macs page says who is in touch and goes back`() {
        quick(connected())
        compose.onNodeWithText("In touch").fetchSemanticsNode()
        open("Studio Mac")
        compose.onNodeWithText("In touch").fetchSemanticsNode()
        compose.onNodeWithText("5 minutes ago").fetchSemanticsNode()
        compose.onNodeWithContentDescription("Back").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Pause").fetchSemanticsNode()
    }

    @Test
    fun `PHONE-2 each status has its colour and its mark`() {
        fun at(state: StatusState, kind: AttentionKind = AttentionKind.NONE, until: Long? = null) =
            DeckStatus(state, kind, pausedUntilMs = until).let { homeLook(it) to homeMark(it) }
        assertEquals(CoLook.CONNECTED to CoMarkState.JOINED, at(StatusState.CONNECTED))
        assertEquals(CoLook.LOOKING to CoMarkState.APART, at(StatusState.READY))
        assertEquals(CoLook.NEEDS_YOU to CoMarkState.APART, at(StatusState.ERROR, AttentionKind.RETRY))
        assertEquals(CoLook.PAUSED to CoMarkState.APART, at(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF, 42L))
        assertEquals(CoLook.PAUSED to CoMarkState.GONE, at(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF))
        assertEquals(CoLook.NEEDS_YOU to CoMarkState.GONE, at(StatusState.NEEDS_ATTENTION, AttentionKind.NOT_VISIBLE))
        for (kind in AttentionKind.entries - setOf(AttentionKind.CONNECTIONS_OFF, AttentionKind.NOT_VISIBLE)) {
            assertEquals("$kind", CoLook.NEEDS_YOU to CoMarkState.APART, at(StatusState.NEEDS_ATTENTION, kind))
        }
    }

    /** WCAG AA for every state's words on its colour, both ways round (a sheet swaps them). */
    @Test
    fun `PHONE-2 every ink reads on its ground`() {
        for (look in CoLook.entries) {
            val a = look.ground.luminance() + 0.05f
            val b = look.ink.luminance() + 0.05f
            val ratio = maxOf(a, b) / minOf(a, b)
            assertTrue("$look is $ratio", ratio >= 4.5f)
        }
    }

    @Test
    fun `PHONE-29 a pause says when connections come back and turns on now`() {
        val actions = mutableListOf<AttentionKind>()
        val paused = state(enabled = true, allowConnections = false).let {
            it.copy(
                connectionsPausedUntil = 42L,
                status = it.status.copy(pausedUntilMs = 42L),
            )
        }
        quick(paused, actions = actions)
        compose.onNodeWithText("On a break").fetchSemanticsNode()
        compose.onNodeWithText("Back at 8:00 AM").fetchSemanticsNode()
        compose.onNodeWithText("Turned off").assertDoesNotExist()
        compose.onNodeWithText("Turn on now").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(AttentionKind.CONNECTIONS_OFF), actions)
    }

    @Test
    fun `PHONE-29 Pause offers both ends while connections are on`() {
        val pauses = mutableListOf<app.contigua.app.PauseLength>()
        quick(state(enabled = true), pauses = pauses)
        open("Pause")
        open("An hour")
        open("Pause")
        open("Until tomorrow")
        assertEquals(
            listOf(app.contigua.app.PauseLength.ONE_HOUR, app.contigua.app.PauseLength.UNTIL_TOMORROW),
            pauses,
        )
    }

    @Test
    fun `PHONE-29 while something needs fixing the overflow still pauses`() {
        val pauses = mutableListOf<app.contigua.app.PauseLength>()
        quick(state(enabled = true, shizukuRunning = false), pauses = pauses)
        compose.onNodeWithText("Pause").assertDoesNotExist()
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        open("Pause")
        open("An hour")
        assertEquals(listOf(app.contigua.app.PauseLength.ONE_HOUR), pauses)
    }

    @Test
    fun `PHONE-29 no pause is offered while connections are off`() {
        quick(state(enabled = true, allowConnections = false))
        compose.onNodeWithText("Pause").assertDoesNotExist()
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Export diagnostics").fetchSemanticsNode()
        compose.onNodeWithText("Pause").assertDoesNotExist()
    }

    @Test
    fun `PHONE-5 new Macs is disabled while connections are off and keeps its value`() {
        shoot(state(enabled = true, allowConnections = false))
        switch("Allow new pairings").assertIsNotEnabled()
        switch("Allow new pairings").assertIsOn()
        switch("Keep running in the background").assertIsEnabled()
    }
}
