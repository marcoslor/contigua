package app.contigua.ui

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.compose.collectAsStateWithLifecycle

/**
 * The app's Compose tree: setup until it is finished, home after, with the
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
    Crossfade(state.onboardingDone, animationSpec = MaterialTheme.motionScheme.slowEffectsSpec(), label = "setup") { done ->
        if (done) {
            HomeScreen(
                state = state,
                onToggleEnabled = deck::setEnabled,
                onOpenBatterySettings = deck::openBatterySettings,
                onToggleAllowPairings = deck::setAllowPairings,
                onToggleAllowPageRead = deck::setAllowPageRead,
                onToggleShareNotifications = deck::setShareNotifications,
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
            SetupScreen(
                state = state,
                onFix = { item ->
                    when (item) {
                        SetupItem.GET_SHIZUKU -> deck.getShizuku()
                        SetupItem.START_SHIZUKU -> deck.openShizuku()
                        SetupItem.ALLOW_CONTIGUA -> deck.allowShizuku()
                        SetupItem.KEEP_RUNNING -> deck.keepRunningOn()
                        SetupItem.NOTIFICATIONS -> notificationsLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                    }
                },
                onFinished = deck::finishOnboarding,
                snackbarHostState = snackbarHostState,
                behind = { depth.value },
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
