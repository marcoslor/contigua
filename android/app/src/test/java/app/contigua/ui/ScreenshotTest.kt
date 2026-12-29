package app.contigua.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.R
import app.contigua.app.ConnectedMac
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.ContiguaTheme
import app.contigua.web.WebNotice
import com.dropbox.differ.SimpleImageComparator
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.RoborazziOptions
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Roborazzi screenshots at phone size (412×915 dp). A fixed static color scheme
 * from the seed is used so pixels do not depend on the device's wallpaper.
 */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-420dpi")
class ScreenshotTest {

    @get:Rule
    val compose = createComposeRule()

    // ---- the first run (PHONE-35) ---------------------------------------

    @Test
    fun setupWelcomeLight() = shootSetup("setup_1_welcome_light", dark = false, after = 3_200)

    /** A sticker in the hand becomes another shape, and the others make way. */
    @Test
    fun setupStickerHeldLight() = shootSetup("setup_1_sticker_held_light", dark = false, after = 3_200) {
        compose.onNodeWithTag("opening").performTouchInput {
            // The clipboard's place, in the film's 390 units to the width.
            down(Offset(62f, 478f) * (width / FILM_WIDTH))
            moveTo(Offset(150f, 560f) * (width / FILM_WIDTH))
        }
        compose.mainClock.advanceTimeBy(400)
    }

    @Test
    fun setupPairLight() = shootSetup("setup_2_pair_light", dark = false, tap = "Get started", after = 6_000)

    @Test
    fun setupListLight() = shootSetup("setup_3_list_light", dark = false, state = pairedState(ShizukuUiState.NOT_RUNNING))

    /** The look is the same in the dark (PHONE-15). */
    @Test
    fun setupListDark() = shootSetup("setup_3_list_dark", dark = true, state = pairedState(ShizukuUiState.NOT_RUNNING))

    @Test
    fun setupLastLight() = shootSetup(
        "setup_4_last_light", dark = false,
        state = pairedState(ShizukuUiState.READY).copy(keepRunning = KeepRunningState.ON_EXEMPT),
    )

    // ---- home ----------------------------------------------------------

    @Test
    fun homeReadyLight() = shootHome("home_ready_light", dark = false, state = homeState())

    @Test
    fun homeReadyDark() = shootHome("home_ready_dark", dark = true, state = homeState())

    @Test
    fun homeConnectedLight() =
        shootHome("home_connected_light", false, homeState(connectedMac = "Studio Mac", liveClientId = "1a2b3c4d", windows = 2))

    @Test
    fun homeConnectedDark() =
        shootHome("home_connected_dark", true, homeState(connectedMac = "Studio Mac", liveClientId = "1a2b3c4d", windows = 2))

    @Test
    fun homeKeepRunningRestrictedLight() =
        shootHome("home_keep_running_restricted_light", false, homeState(batteryExempt = false))

    @Test
    fun homeKeepRunningRestrictedDark() =
        shootHome("home_keep_running_restricted_dark", true, homeState(batteryExempt = false))

    /** [PHONE-9] the Macs page: who is in touch, and when the others were. */
    @Test
    fun homeMacsLight() {
        // In touch holds the mark and the grain still, so the idle screen is one picture.
        setHome(dark = false, state = homeState(connectedMac = "Studio Mac", liveClientId = "1a2b3c4d"))
        compose.onNodeWithTag("homeMacs").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        compose.onNodeWithText("5 minutes ago").fetchSemanticsNode()
        compose.onRoot().captureRoboImage("src/test/screenshots/home_macs_light.png", roborazziOptions = VERIFY_OPTIONS)
    }

    /** [PHONE-37] how to add a computer: the Mac has found the phone, and a phone reads the browser's code. */
    @Test
    fun homeAddLight() = shootAdd("home_add_light", after = 6_600)

    /** [PHONE-37] the O is on its way from the phone into the page's C. */
    @Test
    fun homeAddLeapsLight() = shootAdd("home_add_leaps_light", after = 8_100)

    private fun shootAdd(name: String, after: Long) =
        capture(name, dark = false, after = after) {
            CompositionLocalProvider(LocalContentColor provides CoLook.LOOKING.ink) {
                Box(Modifier.fillMaxSize().background(CoLook.LOOKING.ground)) { AddComputer(plays = true, onOpenCamera = {}, onBack = {}) }
            }
        }

    /** [PHONE-29] the pause question over the home. */
    @OptIn(ExperimentalRoborazziApi::class)
    @Test
    fun homePauseSheetLight() {
        // In touch holds the mark and the grain still, so the idle screen is one picture.
        setHome(dark = false, state = homeState(connectedMac = "Studio Mac", liveClientId = "1a2b3c4d"))
        compose.onNodeWithText("Pause").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        captureScreenRoboImage("src/test/screenshots/home_pause_sheet_light.png", roborazziOptions = VERIFY_OPTIONS)
    }

    /** [SHARE-39] which Mac, over the app shared from. The look is the same in the dark (PHONE-15). */
    @Test
    fun sendToLight() = shootSendTo("send_to_light", dark = false)

    @Test
    fun sendToDark() = shootSendTo("send_to_dark", dark = true)

    @OptIn(ExperimentalRoborazziApi::class)
    private fun shootSendTo(name: String, dark: Boolean) {
        compose.setContent {
            ContiguaTheme(darkTheme = dark, dynamicColor = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    SendToSheet(
                        listOf(ConnectedMac("c1", "Studio Mac"), ConnectedMac("c2", "MacBook"), ConnectedMac("c3", "Mac mini")),
                        ready = true, onPick = {}, onNobody = {}, onGone = {},
                    )
                }
            }
        }
        compose.waitForIdle()
        captureScreenRoboImage("src/test/screenshots/$name.png", roborazziOptions = VERIFY_OPTIONS)
    }

    @Test
    fun homeTurnedOffLight() = shootHome(
        "home_turned_off_light", false,
        homeState().copy(
            allowConnections = false,
            status = DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF),
        ),
    )

    /** [PHONE-29] a pause says when it ends and offers Turn on now. */
    @Test
    fun homePausedLight() = shootHome("home_paused_light", false, homeState(pausedUntil = 1_700_000_000_000L))

    @Test
    fun homePausedDark() = shootHome("home_paused_dark", true, homeState(pausedUntil = 1_700_000_000_000L))

    @Test
    fun homeShizukuNotRunningLight() =
        shootHome("home_shizuku_not_running_light", false, homeState(shizukuRunning = false))

    @Test
    fun homeShizukuNotRunningDark() =
        shootHome("home_shizuku_not_running_dark", true, homeState(shizukuRunning = false))

    @Test
    fun homeNotificationAccessDark() =
        shootHome("home_notify_access_dark", true, homeState(notifyNoAccess = true))

    @Test
    fun homeNotificationAccessLight() =
        shootHome("home_notify_access_light", false, homeState(notifyNoAccess = true))

    /** A phone without Shizuku: its own words and its own control (misses.md M6). */
    @Test
    fun homePairNotifyLight() = shootHome("home_pair_notify_light", false, homeState(pairNotifyMissing = true))

    @Test
    fun homePairNotifyDark() = shootHome("home_pair_notify_dark", true, homeState(pairNotifyMissing = true))

    @Test
    fun homeShizukuNotInstalledLight() = shootHome(
        "home_shizuku_not_installed_light", false,
        homeState(shizukuRunning = false).copy(shizukuInstalled = false, shizuku = ShizukuUiState.NOT_INSTALLED),
    )

    @Test
    fun homeShizukuNotInstalledDark() = shootHome(
        "home_shizuku_not_installed_dark", true,
        homeState(shizukuRunning = false).copy(shizukuInstalled = false, shizuku = ShizukuUiState.NOT_INSTALLED),
    )

    // ---- pairing dialog ------------------------------------------------

    @Test
    fun pairingDialogLight() = shootPairingDialog("pairing_dialog_light", dark = false)

    @Test
    fun pairingDialogDark() = shootPairingDialog("pairing_dialog_dark", dark = true)

    // ---- a browser's QR (WEB-2, WEB-7) ---------------------------------

    @Test
    fun webConnectingLight() = shootWebCard("web_connecting_light", dark = false, WebNotice.CONNECTING)

    @Test
    fun webPairingsOffDark() = shootWebCard("web_pairings_off_dark", dark = true, WebNotice.PAIRINGS_OFF)

    @Test
    fun webNotLocalLight() = shootWebCard("web_not_local_light", dark = false, WebNotice.NOT_LOCAL)

    // ---- app icon (docs/DESIGN.md §3) ----------------------------------

    @Test
    fun appIcon() = shootIcon("app_icon", monochrome = false)

    @Test
    fun appIconMonochrome() = shootIcon("app_icon_monochrome", monochrome = true)

    // --------------------------------------------------------------------

    private fun pairedState(shizuku: ShizukuUiState) = DeckUiState(
        shizuku = shizuku,
        paired = listOf(PairedMacUi("1a2b3c4d", "Studio Mac", 0L)),
    )

    private fun shootSetup(
        name: String, dark: Boolean, state: DeckUiState = DeckUiState(), tap: String? = null, after: Long = 1_200,
        then: () -> Unit = {},
    ) {
        capture(name, dark, tap, after, then) { SetupScreen(state = state, onFix = {}, onFinished = {}) }
    }

    private fun homeState(
        connectedMac: String? = null,
        liveClientId: String? = null,
        windows: Int = 0,
        shizukuRunning: Boolean = true,
        notifyNoAccess: Boolean = false,
        pairNotifyMissing: Boolean = false,
        batteryExempt: Boolean = true,
        pausedUntil: Long? = null,
    ): DeckUiState {
        val status = mapStatus(
            StatusInput(
                enabled = true,
                shizukuRunning = shizukuRunning,
                shizukuGranted = shizukuRunning,
                port = if (shizukuRunning) 4711 else -1,
                connectedMac = connectedMac,
                notifyNoAccess = notifyNoAccess,
                pairNotifyMissing = pairNotifyMissing,
                allowConnections = pausedUntil == null,
                connectionsPausedUntil = pausedUntil,
            ),
        )
        return DeckUiState(
            allowConnections = pausedUntil == null,
            connectionsPausedUntil = pausedUntil,
            onboardingDone = true,
            enabled = true,
            keepRunning = keepRunningState(true, batteryExempt),
            shizukuInstalled = true,
            shizukuRunning = shizukuRunning,
            shizukuGranted = shizukuRunning,
            port = 4711,
            connectedMac = connectedMac,
            windows = windows,
            paired = pairedRows(
                listOf(
                    PairedMacUi("1a2b3c4d", "Studio Mac", 1_700_000_000_000L),
                    PairedMacUi("5e6f7a8b", "Mac Studio", 1_699_000_000_000L),
                ),
                listOfNotNull(liveClientId),
            ),
            wifiName = "Home Wi-Fi",
            shizuku = shizukuUiState(true, shizukuRunning, shizukuRunning),
            status = status,
        )
    }

    private fun shootHome(name: String, dark: Boolean, state: DeckUiState) {
        capture(name, dark) { Home(state) }
    }

    private fun setHome(dark: Boolean, state: DeckUiState) = compose.setContent {
        ContiguaTheme(darkTheme = dark, dynamicColor = false) { Home(state) }
    }

    @Composable
    private fun Home(state: DeckUiState) {
        HomeScreen(
            state = state,
            onToggleEnabled = {},
            onOpenBatterySettings = {},
            onToggleAllowPairings = {},
            onStatusAction = {},
            onForget = { "" },
            onUndoForget = {},
            onForgetAll = {},
            relativeTime = { "5 minutes ago" },
            resumeTime = { "8:00 AM" },
        )
    }

    @OptIn(ExperimentalRoborazziApi::class)
    private fun shootPairingDialog(name: String, dark: Boolean) {
        compose.mainClock.autoAdvance = false
        compose.setContent {
            ContiguaTheme(darkTheme = dark, dynamicColor = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    PairingDialog(
                        pending = PendingPairingUi(
                            requestId = "req-1",
                            macName = "Studio Mac",
                            code = "482913",
                        ),
                        onAnswer = {},
                    )
                }
            }
        }
        compose.mainClock.advanceTimeBy(1_200)
        captureScreenRoboImage("src/test/screenshots/$name.png", roborazziOptions = VERIFY_OPTIONS)
    }

    @OptIn(ExperimentalRoborazziApi::class)
    private fun shootWebCard(name: String, dark: Boolean, notice: WebNotice) {
        compose.mainClock.autoAdvance = false
        compose.setContent {
            ContiguaTheme(darkTheme = dark, dynamicColor = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    WebCard(notice, onTurnOn = {}, onDismiss = {})
                }
            }
        }
        compose.mainClock.advanceTimeBy(1_200)
        captureScreenRoboImage("src/test/screenshots/$name.png", roborazziOptions = VERIFY_OPTIONS)
    }

    private fun shootIcon(name: String, monochrome: Boolean) {
        val tag = "appIcon"
        compose.mainClock.autoAdvance = false
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                Surface(color = Color(0xFFFBF8FF)) {
                    Box(
                        modifier = Modifier
                            .size(108.dp)
                            .testTag(tag),
                    ) {
                        if (!monochrome) {
                            Image(
                                painter = painterResource(R.drawable.ic_launcher_background),
                                contentDescription = null,
                                modifier = Modifier.fillMaxSize(),
                            )
                        } else {
                            Box(modifier = Modifier.fillMaxSize().background(Color(0xFF3B4279)))
                        }
                        Image(
                            painter = painterResource(
                                if (monochrome) R.drawable.ic_launcher_monochrome else R.drawable.ic_launcher_foreground,
                            ),
                            contentDescription = null,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        compose.mainClock.advanceTimeBy(500)
        compose.onNodeWithTag(tag).captureRoboImage("src/test/screenshots/$name.png", roborazziOptions = VERIFY_OPTIONS)
    }

    private fun capture(
        name: String, dark: Boolean, tap: String? = null, after: Long = 1_200, then: () -> Unit = {},
        content: @Composable () -> Unit,
    ) {
        compose.mainClock.autoAdvance = false
        compose.setContent {
            ContiguaTheme(darkTheme = dark, dynamicColor = false) {
                Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    content()
                }
            }
        }
        if (tap != null) {
            compose.mainClock.advanceTimeByFrame()
            compose.onNodeWithText(tap).performSemanticsAction(SemanticsActions.OnClick)
        }
        compose.mainClock.advanceTimeBy(after)
        then()
        compose.onRoot().captureRoboImage("src/test/screenshots/$name.png", roborazziOptions = VERIFY_OPTIONS)
    }

    companion object {
        // Cross-OS Skia/FreeType rounding between macOS and Linux CI is at most
        // 2/255 per channel (~0.008); allow up to 3/255 (0.012f) per pixel with
        // zero pixel-count slack so any real visual change still fails.
        internal val VERIFY_OPTIONS = RoborazziOptions(
            compareOptions = RoborazziOptions.CompareOptions(
                changeThreshold = 0f,
                imageComparator = SimpleImageComparator(maxDistance = 0.012f),
            ),
        )
    }
}
