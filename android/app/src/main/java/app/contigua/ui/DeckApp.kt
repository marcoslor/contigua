package app.contigua.ui

import android.Manifest
import android.app.Activity
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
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

    val activity = LocalContext.current as? Activity
    val explains = { activity?.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS) == true }
    // Whether Android would have asked, and when it was told to.
    var asked by remember { mutableStateOf(false to 0L) }
    val notificationsLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val (explained, at) = asked
        deck.onNotificationPermissionResult(refusedUnseen(granted, explained, explains(), SystemClock.uptimeMillis() - at))
    }
    val askNotifications = {
        asked = explains() to SystemClock.uptimeMillis()
        notificationsLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    LaunchedEffect(snackbarMessage) {
        snackbarMessage?.let { message ->
            snackbarHostState.showSnackbar(message)
            deck.consumeSnackbar()
        }
    }

    // The pairing card rises over either screen, and either one steps back.
    val depth = animateFloatAsState(
        if (state.pending == null && state.web == null) 0f else 1f,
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
                onStatusAction = { kind ->
                    // The pairing prompt's notification needs the runtime
                    // permission; an Activity owns the launcher (PAIR-6).
                    if (kind == AttentionKind.PAIR_NOTIFY) {
                        askNotifications()
                    } else {
                        deck.runStatusAction(kind)
                    }
                },
                onForget = deck::forget,
                onUndoForget = deck::undoForget,
                onForgetAll = deck::forgetAllMacs,
                onOpenCamera = deck::openCamera,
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
                        SetupItem.NOTIFICATIONS -> askNotifications()
                    }
                },
                onFinished = deck::finishOnboarding,
                onOpenCamera = deck::openCamera,
                snackbarHostState = snackbarHostState,
                behind = { depth.value },
            )
        }
    }

    if (state.pending == null) {
        state.web?.let { WebCard(it, onTurnOn = deck::turnOnForBrowser, onDismiss = deck::dismissBrowser) }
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
