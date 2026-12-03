package app.contigua.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.app.Prefs
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * [PHONE-11] [PHONE-19]: the onboarding pager never dead-ends. Every step but
 * Welcome is a permission the person may refuse, so Steps 2 and 3 carry one
 * "Skip for now" that lands them on Home, where the status card already names
 * what is missing (PHONE-1, PHONE-2).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class OnboardingScreenTest {

    @get:Rule
    val compose = createComposeRule()

    private val skip = "Skip for now"

    /** Onboarding until the person finishes, then the real Home. */
    private fun app(state: DeckUiState, page: Int) {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                Surface(modifier = Modifier, color = MaterialTheme.colorScheme.background) {
                    var done by remember { mutableStateOf(state.onboardingDone) }
                    if (done) {
                        HomeScreen(
                            state = state.copy(onboardingDone = true),
                            onToggleEnabled = {},
                            onOpenBatterySettings = {},
                            onToggleAllowConnections = {},
                            onToggleAllowPairings = {},
                            onStatusAction = {},
                            onForget = { "" },
                            onUndoForget = {},
                            onForgetAll = {},
                            onPairNew = {},
                            relativeTime = { "5 minutes ago" },
                        )
                    } else {
                        OnboardingScreen(
                            state = state.copy(onboardingDone = false),
                            onGetShizuku = {},
                            onOpenShizuku = {},
                            onAllowShizuku = {},
                            onAllowNotifications = {},
                            onKeepRunning = {},
                            onOpenBatterySettings = {},
                            onScanQr = {},
                            onFinished = { done = true },
                            initialPage = page,
                            autoAdvance = false,
                        )
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun stepState(keepRunning: KeepRunningState = KeepRunningState.OFF) = DeckUiState(
        enabled = keepRunning != KeepRunningState.OFF,
        keepRunning = keepRunning,
        shizukuInstalled = true,
        shizukuRunning = true,
        shizukuGranted = true,
        notificationsGranted = false,
        batteryRequested = true,
        shizuku = ShizukuUiState.READY,
        wifiName = "Home Wi-Fi",
        status = mapStatus(
            StatusInput(
                enabled = true,
                shizukuRunning = true,
                shizukuGranted = true,
                port = 4711,
                connectedMac = null,
            ),
        ),
    )

    @Test
    fun `skip for now on the shizuku step reaches home`() {
        app(stepState(), page = OnboardingStep.SHIZUKU.ordinal)

        compose.onNodeWithText(skip).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()

        // Home, not another onboarding page: the card and the switches are there.
        compose.onNodeWithText("Paired Macs").fetchSemanticsNode()
        compose.onNodeWithText(skip).assertDoesNotExist()
    }

    @Test
    fun `skip for now on the notifications step reaches home`() {
        app(stepState(), page = OnboardingStep.NOTIFICATIONS.ordinal)

        compose.onNodeWithText(skip).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()

        compose.onNodeWithText("Paired Macs").fetchSemanticsNode()
        compose.onNodeWithText(skip).assertDoesNotExist()
    }

    /**
     * The person's path out: onboarding done is what the switch stores, so a
     * skip is the same store the pager's own finish uses.
     */
    @Test
    fun `skip for now stores onboarding done through the finish action`() {
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.app.Application>()
        Prefs.setOnboardingDone(ctx, false)
        var finished = 0
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                OnboardingScreen(
                    state = stepState(),
                    onGetShizuku = {},
                    onOpenShizuku = {},
                    onAllowShizuku = {},
                    onAllowNotifications = {},
                    onKeepRunning = {},
                    onOpenBatterySettings = {},
                    onScanQr = {},
                    onFinished = { finished++ },
                    initialPage = OnboardingStep.NOTIFICATIONS.ordinal,
                    autoAdvance = false,
                )
            }
        }
        compose.waitForIdle()

        compose.onNodeWithText(skip).performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()

        assertTrue("the skip must use the pager's one finish action", finished == 1)
    }
}
