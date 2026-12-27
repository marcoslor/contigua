package app.contigua.ui

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.contigua.ui.theme.recedes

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

    // The pairing card rises over either screen, and either one steps back.
    val depth = animateFloatAsState(
        if (state.pending == null) 0f else 1f,
        MaterialTheme.motionScheme.defaultSpatialSpec(),
        label = "pairingDepth",
    )
    if (state.onboardingDone) {
        HomeScreen(
            state = state,
            onToggleEnabled = deck::setEnabled,
            onOpenBatterySettings = deck::openBatterySettings,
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
            behind = { depth.value },
        )
    } else {
        Box(
            Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).recedes { depth.value },
        ) {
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
