package app.contigua.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * The home screen's status card when "Keep running in the background" is off:
 * the service still runs with the task, so the card is information, not a
 * warning with a fix button.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class HomeScreenTest {

    @get:Rule
    val compose = createComposeRule()

    private fun shoot(
        state: DeckUiState,
        onExportDiagnostics: () -> Unit = {},
        onToggleAllowPageRead: (Boolean) -> Unit = {},
    ) {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                Surface(modifier = Modifier, color = MaterialTheme.colorScheme.background) {
                    HomeScreen(
                        state = state,
                        onToggleEnabled = {},
                        onOpenBatterySettings = {},
                        onToggleAllowConnections = {},
                        onToggleAllowPairings = {},
                        onStatusAction = {},
                        onForget = { "" },
                        onUndoForget = {},
                        onForgetAll = {},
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

    @Test
    fun `the forget all dialog names the companion device`() {
        // PHONE-18/PHONE-24: the association app windows need is the phone's one
        // lasting change, and the action that removes it says so.
        shoot(state(enabled = true).copy(paired = listOf(PairedMacUi("c1", "Studio", 0L))))
        compose.onNodeWithText("Forget All Macs…").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText(
            "Contigua will create a new identity for this phone and remove the companion device it uses " +
                "for app windows. Every Mac must pair again.",
        ).fetchSemanticsNode()
    }

    @Test
    fun `background off says the service stops with the task`() {
        shoot(state(enabled = false))
        compose.onNodeWithText("Stops when you close Contigua from recent apps.").fetchSemanticsNode()
        compose.onNodeWithText("Runs only while Contigua is open.").fetchSemanticsNode()
        compose.onNodeWithText("Ready").fetchSemanticsNode()
    }

    @Test
    fun `background on with the exemption says what it survives`() {
        shoot(state(enabled = true, batteryExempt = true))
        compose.onNodeWithText(
            "Keeps running after you swipe it away and starts when the phone restarts.",
        ).fetchSemanticsNode()
        compose.onNodeWithText("Open battery settings").assertDoesNotExist()
    }

    @Test
    fun `background on without the exemption says what is missing and offers the setting`() {
        shoot(state(enabled = true, batteryExempt = false))
        compose.onNodeWithText("Battery restriction still on — Android may stop it.").fetchSemanticsNode()
        compose.onNodeWithText("Open battery settings").fetchSemanticsNode()
    }

    @Test
    fun `background off has no turn-on button`() {
        shoot(state(enabled = false))
        compose.onNodeWithText("Turn on").assertDoesNotExist()
    }

    @Test
    fun `the card, the first switch label and the paired title share a left edge`() {
        shoot(state(enabled = true))
        val card = compose.onNodeWithTag("statusCard").getUnclippedBoundsInRoot().left.value
        val row = compose.onNodeWithText("Keep running in the background", useUnmergedTree = true)
            .getUnclippedBoundsInRoot().left.value
        val paired = compose.onNodeWithText("Paired Macs").getUnclippedBoundsInRoot().left.value
        assertEquals("switch row must not be indented inside the card's edge", card, row, 1f)
        assertEquals("Paired Macs title must share the same edge", card, paired, 1f)
    }

    @Test
    fun `the paired row overflow is named for its Mac`() {
        shoot(
            state(enabled = true).copy(
                paired = listOf(PairedMacUi("client-1", "Studio Mac", 5)),
            ),
        )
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
    fun `the overflow offers export diagnostics and keeps four switches`() {
        // [PHONE-25] One item behind the top bar's overflow; the home's
        // switches stay the four of PHONE-5 (PHONE-31 added the fourth).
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
        assertEquals(4, switches)
    }

    /** [PHONE-31] the webpage switch: its name, its supporting line, off by default, a tap reports the new value. */
    @Test
    fun `share open webpage is off by default and a tap turns it on`() {
        val toggles = mutableListOf<Boolean>()
        assertEquals(false, DeckUiState().allowPageRead)
        shoot(state(enabled = true), onToggleAllowPageRead = { toggles += it })
        compose.onNodeWithText("Lets your Mac offer the page open on this phone while it is unlocked.").fetchSemanticsNode()
        val row = compose.onNode(
            SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState) and hasText("Share open webpage"),
        )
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
        val row = compose.onNode(
            SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState) and hasText("Share open webpage"),
        )
        row.assertIsOn()
        row.performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(false), toggles)
    }

    /** [PHONE-31] with Allow connections off the switch is greyed out and keeps its value. */
    @Test
    fun `share open webpage is disabled while connections are off and keeps its value`() {
        shoot(state(enabled = true, allowConnections = false, allowPageRead = true))
        val row = compose.onNode(
            SemanticsMatcher.keyIsDefined(SemanticsProperties.ToggleableState) and hasText("Share open webpage"),
        )
        row.assertIsNotEnabled()
        row.assertIsOn()
    }

    @Test
    fun `a missing listener grant while the Mac asked shows the attention item`() {
        shoot(state(enabled = true, notifyNoAccess = true))
        compose.onNodeWithText("Notification access is off").fetchSemanticsNode()
        compose.onNodeWithText("Allow Contigua to read notifications on this phone.").fetchSemanticsNode()
        compose.onNodeWithText("Allow").fetchSemanticsNode()
    }

    @Test
    fun `a pairing prompt with notifications denied shows the attention item`() {
        shoot(state(enabled = true, pairNotifyMissing = true))
        compose.onNodeWithText("Notifications are off").fetchSemanticsNode()
        compose.onNodeWithText("Allow notifications so your Mac can ask to pair.").fetchSemanticsNode()
        compose.onNodeWithText("Allow").fetchSemanticsNode()
    }

    @Test
    fun `connections off still warns and offers turn on`() {
        shoot(state(enabled = true, allowConnections = false))
        compose.onNodeWithText("Connections are off").fetchSemanticsNode()
        compose.onNodeWithText("Turn on").fetchSemanticsNode()
    }

    /** Issue #287: root Shizuku that cannot reach the shell user names its fix. */
    @Test
    fun `a root shizuku that cannot reach the shell user says so and opens shizuku`() {
        shoot(state(enabled = true, shellRootFailed = true))
        compose.onNodeWithText("Shizuku is running as root").fetchSemanticsNode()
        compose.onNodeWithText(
            "Contigua couldn't switch to the shell user. Start Shizuku with Wireless debugging instead.",
        ).fetchSemanticsNode()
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
        compose.onNodeWithText("Install Shizuku to use Contigua.").fetchSemanticsNode()
        compose.onNodeWithText("Get Shizuku").fetchSemanticsNode()
        compose.onNodeWithText("Open Shizuku").assertDoesNotExist()
    }

    /** [PHONE-2] [PHONE-26] a registration that gave up says so, names the network and offers Try again. */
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
                    onToggleAllowConnections = {},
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
        compose.onNodeWithText("Not visible to Macs").fetchSemanticsNode()
        compose.onNodeWithText(
            "Contigua couldn't announce this phone on Home Wi-Fi. Try again, or check that your Mac is on the same network.",
        ).fetchSemanticsNode()
        compose.onNodeWithText("Visible to Macs on Home Wi-Fi").assertDoesNotExist()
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
                    onToggleAllowConnections = {},
                    onToggleAllowPairings = {},
                    onStatusAction = { actions += it },
                    onForget = { "" },
                    onUndoForget = {},
                    onForgetAll = {},
                    onDisconnect = {
                        disconnects += "disconnect"
                        "Disconnected. Allow connections is off."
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
    fun `PHONE-28 the connected card disconnects with a four second undo`() {
        val calls = mutableListOf<String>()
        quick(connected(), disconnects = calls)
        compose.mainClock.autoAdvance = false
        compose.onNodeWithText("Disconnect").performSemanticsAction(SemanticsActions.OnClick)
        compose.mainClock.advanceTimeBy(1_000)
        assertEquals(listOf("disconnect"), calls)
        compose.onNodeWithText("Disconnected. Allow connections is off.").fetchSemanticsNode()
        compose.onNodeWithText("Undo").performSemanticsAction(SemanticsActions.OnClick)
        compose.mainClock.advanceTimeBy(1_000)
        assertEquals(listOf("disconnect", "undo"), calls)
    }

    @Test
    fun `PHONE-28 the live Mac's overflow offers disconnect above forget`() {
        val calls = mutableListOf<String>()
        quick(connected(), disconnects = calls)
        compose.onNodeWithContentDescription("More options for Studio Mac")
            .performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        // The menu's items in their order: Disconnect, then Forget.
        val forget = compose.onNodeWithText("Forget").fetchSemanticsNode()
        val items = checkNotNull(forget.parent).children.map { node ->
            node.config.getOrElse(SemanticsProperties.Text) { emptyList() }.joinToString { it.text }
        }.filter { it.isNotEmpty() }
        assertEquals(listOf("Disconnect", "Forget"), items)
    }

    @Test
    fun `PHONE-28 a Mac that is not connected offers no disconnect`() {
        quick(connected())
        compose.onNodeWithContentDescription("More options for Mac mini")
            .performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Forget").fetchSemanticsNode()
        // Only the card's action: the idle Mac's menu has none.
        assertEquals(1, compose.onAllNodesWithText("Disconnect").fetchSemanticsNodes().size)
    }

    @Test
    fun `PHONE-28 a home with no live Mac offers no disconnect`() {
        quick(state(enabled = true).copy(paired = listOf(PairedMacUi("c2", "Mac mini", 5))))
        compose.onNodeWithText("Disconnect").assertDoesNotExist()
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
        compose.onNodeWithText("Connections are off").fetchSemanticsNode()
        compose.onNodeWithText("Back on at 8:00 AM.").fetchSemanticsNode()
        compose.onNodeWithText("Turn on Allow connections.").assertDoesNotExist()
        compose.onNodeWithText("Turn on now").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(listOf(AttentionKind.CONNECTIONS_OFF), actions)
    }

    @Test
    fun `PHONE-29 the overflow offers both pauses while connections are on`() {
        val pauses = mutableListOf<app.contigua.app.PauseLength>()
        quick(state(enabled = true), pauses = pauses)
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Pause connections for 1 hour").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Pause connections until tomorrow").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertEquals(
            listOf(app.contigua.app.PauseLength.ONE_HOUR, app.contigua.app.PauseLength.UNTIL_TOMORROW),
            pauses,
        )
    }

    @Test
    fun `PHONE-29 no pause is offered while connections are off`() {
        quick(state(enabled = true, allowConnections = false))
        compose.onNodeWithContentDescription("More options").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("Export diagnostics").fetchSemanticsNode()
        compose.onNodeWithText("Pause connections for 1 hour").assertDoesNotExist()
        compose.onNodeWithText("Pause connections until tomorrow").assertDoesNotExist()
    }
}
