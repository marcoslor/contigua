package app.contigua.ui

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.compose.collectAsStateWithLifecycle

/**
 * The app's Compose tree: onboarding until it is finished, home after, with the
 * pairing prompt overlaid whenever one is pending.
 */
@Composable
fun DeckApp(deck: DeckViewModel) {
    val state by deck.state.collectAsStateWithLifecycle()
    val snackbarMessage by deck.snackbar.collectAsStateWithLifecycle()
    val snackbarHostState = remember { SnackbarHostState() }

    val notificationsLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { deck.onNotificationPermissionResult() }

    LaunchedEffect(snackbarMessage) {
        snackbarMessage?.let { message ->
            snackbarHostState.showSnackbar(message)
            deck.consumeSnackbar()
        }
    }

    if (state.onboardingDone) {
        HomeScreen(
            state = state,
            onToggleEnabled = deck::setEnabled,
            onOpenBatterySettings = deck::openBatterySettings,
            onToggleAllowConnections = deck::setAllowConnections,
            onToggleAllowPairings = deck::setAllowPairings,
            onToggleAllowPageRead = deck::setAllowPageRead,
            onStatusAction = { kind ->
                // The pairing prompt's notification needs the runtime
                // permission; an Activity owns the launcher (PAIR-6).
                if (kind == AttentionKind.PAIR_NOTIFY) {
                    notificationsLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else {
                    deck.runStatusAction(kind)
                }
            },
            onForget = deck::forget,
            onUndoForget = deck::undoForget,
            onForgetAll = deck::forgetAllMacs,
            onExportDiagnostics = deck::exportDiagnostics,
            onDisconnect = deck::disconnect,
            onUndoDisconnect = deck::undoDisconnect,
            onPause = deck::pauseConnections,
            snackbarHostState = snackbarHostState,
        )
    } else {
        OnboardingScreen(
            state = state,
            onGetShizuku = deck::getShizuku,
            onOpenShizuku = deck::openShizuku,
            onAllowShizuku = deck::allowShizuku,
            onAllowNotifications = {
                notificationsLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            },
            onKeepRunning = deck::keepRunningOn,
            onOpenBatterySettings = deck::openBatterySettings,
            onFinished = deck::finishOnboarding,
            snackbarHostState = snackbarHostState,
        )
    }

    state.pending?.let { pending ->
        PairingDialog(
            pending = pending,
            onAnswer = deck::answerPairing,
            // PAIR-6: with notifications off this card is the only prompt.
            notificationsOff = !state.notificationsGranted,
        )
    }
}
