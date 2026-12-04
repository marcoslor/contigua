package app.contigua.ui

import android.text.format.DateUtils
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LargeTopAppBar
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import app.contigua.R
import app.contigua.app.PauseLength
import app.contigua.app.formatResumeTime
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Home (docs/UX.md "Home", docs/DESIGN.md §2 Home). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    state: DeckUiState,
    onToggleEnabled: (Boolean) -> Unit,
    onOpenBatterySettings: () -> Unit,
    onToggleAllowConnections: (Boolean) -> Unit,
    onToggleAllowPairings: (Boolean) -> Unit,
    onStatusAction: (AttentionKind) -> Unit,
    onForget: (PairedMacUi) -> String,
    onUndoForget: (PairedMacUi) -> Unit,
    onForgetAll: () -> Unit,
    /** PHONE-25: the top bar's overflow saves and shares the redacted report. */
    onExportDiagnostics: () -> Unit = {},
    /** PHONE-31: the "Share open webpage" switch (SHARE-24). */
    onToggleAllowPageRead: (Boolean) -> Unit = {},
    /** PHONE-28: turns Allow connections off and returns the snackbar text. */
    onDisconnect: () -> String = { "" },
    /** PHONE-28: Disconnect's Undo. */
    onUndoDisconnect: () -> Unit = {},
    /** PHONE-29: the top bar's pause items, while connections are on. */
    onPause: (PauseLength) -> Unit = {},
    relativeTime: (Long) -> String = { DateUtils.getRelativeTimeSpanString(it).toString() },
    /** PHONE-29: "Back on at <time>"; null formats in the phone's own locale and zone. */
    resumeTime: ((Long) -> String)? = null,
    snackbarHostState: SnackbarHostState = remember { SnackbarHostState() },
) {
    val scrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
    val scope = rememberCoroutineScope()
    val horizontal = if (LocalConfiguration.current.screenWidthDp >= 600) 24.dp else 16.dp
    var forgetAllOpen by remember { mutableStateOf(false) }
    var overflowOpen by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val formatResume: (Long) -> String = resumeTime ?: { formatResumeTime(context, it) }
    val undoLabel = stringResource(R.string.undo)

    // PHONE-28: the pref flips at once (the session drops now); the snackbar
    // is PHONE-10's four-second Undo.
    fun runDisconnect() {
        val message = onDisconnect()
        scope.launch {
            val result = snackbarHostState.showSnackbar(
                message = message,
                actionLabel = undoLabel,
                duration = SnackbarDuration.Short,
            )
            if (result == SnackbarResult.ActionPerformed) onUndoDisconnect()
        }
    }

    Scaffold(
        modifier = Modifier.nestedScroll(scrollBehavior.nestedScrollConnection),
        topBar = {
            LargeTopAppBar(
                title = { Text(stringResource(R.string.app_name)) },
                actions = {
                    // PHONE-25: support actions live behind the overflow, so the
                    // home keeps exactly its four switches (PHONE-5).
                    Box {
                        IconButton(
                            onClick = { overflowOpen = true },
                            modifier = Modifier.testTag("home_overflow"),
                        ) {
                            Icon(
                                painterResource(R.drawable.ic_more_vert),
                                contentDescription = stringResource(R.string.home_more_actions),
                            )
                        }
                        DropdownMenu(expanded = overflowOpen, onDismissRequest = { overflowOpen = false }) {
                            // PHONE-29: a pause is offered only while connections are on.
                            if (state.allowConnections) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.home_pause_hour)) },
                                    onClick = {
                                        overflowOpen = false
                                        onPause(PauseLength.ONE_HOUR)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.home_pause_tomorrow)) },
                                    onClick = {
                                        overflowOpen = false
                                        onPause(PauseLength.UNTIL_TOMORROW)
                                    },
                                )
                            }
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.diagnostics_export)) },
                                onClick = {
                                    overflowOpen = false
                                    onExportDiagnostics()
                                },
                            )
                        }
                    }
                },
                scrollBehavior = scrollBehavior,
            )
        },
        snackbarHost = { SnackbarHost(snackbarHostState) },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(top = horizontal)
                .padding(bottom = 16.dp),
        ) {
            StatusCard(
                state = state,
                onAction = onStatusAction,
                onDisconnect = { runDisconnect() },
                resumeTime = formatResume,
                modifier = Modifier.padding(horizontal = horizontal),
            )
            Spacer(Modifier.height(16.dp))
            KeepRunningRow(
                state = state.keepRunning,
                onToggle = onToggleEnabled,
                onOpenBattery = onOpenBatterySettings,
            )
            HorizontalDivider(Modifier.padding(horizontal = horizontal, vertical = 8.dp))
            SwitchRow(
                headline = stringResource(R.string.home_allow_connections),
                checked = state.allowConnections,
                onToggle = onToggleAllowConnections,
            )
            SwitchRow(
                headline = stringResource(R.string.home_allow_pairings),
                checked = state.allowPairings,
                enabled = state.allowConnections,
                onToggle = onToggleAllowPairings,
                supporting = if (!state.allowConnections) {
                    stringResource(R.string.home_allow_pairings_hint)
                } else {
                    null
                },
            )
            // PHONE-31: off until the person turns it on; greyed out with its
            // value kept while Allow connections is off, like the row above.
            SwitchRow(
                headline = stringResource(R.string.home_allow_page_read),
                checked = state.allowPageRead,
                enabled = state.allowConnections,
                onToggle = onToggleAllowPageRead,
                supporting = stringResource(R.string.home_allow_page_read_hint),
            )
            Spacer(Modifier.height(24.dp))
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = horizontal),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = stringResource(R.string.home_paired_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.weight(1f),
                )
                // The other end of the trust: one action for every Mac at once,
                // with a fresh identity so the old pins can never match again.
                if (state.paired.isNotEmpty()) {
                    TextButton(onClick = { forgetAllOpen = true }, shapes = ButtonDefaults.shapes()) {
                        Text(stringResource(R.string.home_forget_all))
                    }
                }
            }
            if (forgetAllOpen) {
                AlertDialog(
                    onDismissRequest = { forgetAllOpen = false },
                    title = { Text(stringResource(R.string.home_forget_all_title)) },
                    text = { Text(stringResource(R.string.home_forget_all_body)) },
                    confirmButton = {
                        TextButton(
                            onClick = {
                                forgetAllOpen = false
                                onForgetAll()
                            },
                            shapes = ButtonDefaults.shapes(),
                        ) {
                            Text(stringResource(R.string.home_forget_all_confirm))
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = { forgetAllOpen = false }, shapes = ButtonDefaults.shapes()) {
                            Text(stringResource(R.string.cancel))
                        }
                    },
                )
            }
            Spacer(Modifier.height(8.dp))
            if (state.paired.isEmpty()) {
                Text(
                    text = stringResource(R.string.home_no_paired),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = horizontal, vertical = 8.dp),
                )
            } else {
                // Relative times go stale while the screen stays visible: the
                // rows re-render on the next whole minute instead of on a timer
                // that keeps the UI busy between ticks.
                val now = rememberMinuteTick()
                state.paired.forEach { mac ->
                    key(mac.clientId) {
                        PairedMacRow(
                            mac = mac,
                            now = now,
                            relativeTime = relativeTime,
                            onForget = onForget,
                            onUndoForget = onUndoForget,
                            onDisconnect = { runDisconnect() },
                            snackbarHostState = snackbarHostState,
                            scope = scope,
                        )
                    }
                }
            }
            if (app.contigua.server.DebugFlags.autoApprovePairing()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    text = "Debug build: auto-approve pairing is on; any Mac on this network can connect",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = horizontal, vertical = 8.dp),
                )
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

/**
 * "Keep running in the background": the switch is the pref, and the supporting
 * line says what the pref plus the battery exemption actually mean
 * (docs/specs/phone-app.md PHONE-19). A missing exemption is one tap away.
 */
@Composable
private fun KeepRunningRow(
    state: KeepRunningState,
    onToggle: (Boolean) -> Unit,
    onOpenBattery: () -> Unit,
) {
    val supporting = when (state) {
        KeepRunningState.OFF -> stringResource(R.string.home_keep_running_off)
        KeepRunningState.ON_EXEMPT -> stringResource(R.string.home_keep_running_on)
        KeepRunningState.ON_RESTRICTED -> stringResource(R.string.home_keep_running_restricted)
    }
    ListItem(
        supportingContent = {
            Column {
                Text(supporting)
                if (state == KeepRunningState.ON_RESTRICTED) {
                    TextButton(
                        onClick = onOpenBattery,
                        shapes = ButtonDefaults.shapes(),
                        contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp),
                    ) {
                        Text(stringResource(R.string.action_open_battery_settings))
                    }
                }
            }
        },
        trailingContent = {
            Switch(
                checked = state != KeepRunningState.OFF,
                onCheckedChange = null,
            )
        },
        modifier = Modifier.toggleable(
            value = state != KeepRunningState.OFF,
            onValueChange = onToggle,
            role = androidx.compose.ui.semantics.Role.Switch,
        ),
    ) {
        Text(stringResource(R.string.home_keep_running))
    }
}

@Composable
private fun SwitchRow(
    headline: String,
    checked: Boolean,
    onToggle: (Boolean) -> Unit,
    enabled: Boolean = true,
    supporting: String? = null,
) {
    ListItem(
        supportingContent = supporting?.let { text -> { Text(text) } },
        trailingContent = {
            Switch(checked = checked, onCheckedChange = null, enabled = enabled)
        },
        modifier = Modifier.toggleable(
            value = checked,
            enabled = enabled,
            onValueChange = onToggle,
            role = androidx.compose.ui.semantics.Role.Switch,
        ),
    ) {
        Text(headline)
    }
}

@Composable
private fun StatusCard(
    state: DeckUiState,
    onAction: (AttentionKind) -> Unit,
    onDisconnect: () -> Unit,
    resumeTime: (Long) -> String,
    modifier: Modifier = Modifier,
) {
    val status = state.status
    val (container, content, iconRes) = statusAppearance(status)
    val title = statusTitle(state)
    val subtitle = statusSubtitle(state, resumeTime)
    // PHONE-28: the Connected card's one action is Disconnect.
    val connected = status.state == StatusState.CONNECTED
    val actionLabel = if (connected) {
        R.string.action_disconnect
    } else {
        statusActionLabel(status.attention, state.shizuku, paused = status.pausedUntilMs != null)
    }

    ElevatedCard(
        modifier = modifier
            .fillMaxWidth()
            .testTag("statusCard"),
        shape = MaterialTheme.shapes.extraLarge,
        colors = CardDefaults.elevatedCardColors(containerColor = container, contentColor = content),
    ) {
        Column(modifier = Modifier.padding(20.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    painter = painterResource(iconRes),
                    contentDescription = null,
                    modifier = Modifier.size(40.dp),
                )
                Spacer(Modifier.width(16.dp))
                // Expressive springs (docs/DESIGN.md §2 Motion): the new line
                // fades and rises in, the old one fades out quickly.
                val motion = MaterialTheme.motionScheme
                AnimatedContent(
                    targetState = title to subtitle,
                    transitionSpec = {
                        (fadeIn(motion.defaultEffectsSpec()) +
                            slideInVertically(motion.defaultSpatialSpec()) { it / 4 }) togetherWith
                            fadeOut(motion.fastEffectsSpec())
                    },
                    label = "statusCard",
                    modifier = Modifier.weight(1f),
                ) { (headline, supporting) ->
                    Column {
                        Text(text = headline, style = MaterialTheme.typography.titleLarge)
                        Text(text = supporting, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
            if (actionLabel != 0) {
                Spacer(Modifier.height(16.dp))
                FilledTonalButton(
                    onClick = { if (connected) onDisconnect() else onAction(status.attention) },
                    shapes = ButtonDefaults.shapes(),
                ) {
                    Text(stringResource(actionLabel))
                }
            }
        }
    }
}

@Composable
private fun statusTitle(state: DeckUiState): String = when (state.status.state) {
    StatusState.READY -> stringResource(R.string.status_ready)
    StatusState.CONNECTED -> stringResource(R.string.status_connected, state.connectedMac.orEmpty())
    StatusState.NEEDS_ATTENTION -> when (state.status.attention) {
        AttentionKind.CONNECTIONS_OFF -> stringResource(R.string.status_connections_off)
        // A phone without the app is a different fix from one that has it
        // stopped, and it is the same state until the install page opens.
        AttentionKind.SHIZUKU_NOT_RUNNING -> stringResource(
            if (state.shizuku == ShizukuUiState.NOT_INSTALLED) {
                R.string.status_shizuku_not_installed
            } else {
                R.string.status_shizuku_not_running
            },
        )

        AttentionKind.SHIZUKU_PERMISSION -> stringResource(R.string.status_permission)
        AttentionKind.NOTIFY_ACCESS -> stringResource(R.string.status_notify_access)
        AttentionKind.PAIR_NOTIFY -> stringResource(R.string.status_pair_notify)
        AttentionKind.VERSION -> stringResource(R.string.status_version)
        AttentionKind.SHELL_NOT_ANSWERING -> stringResource(R.string.status_shell_not_answering)
        AttentionKind.SHIZUKU_ROOT_FAILED -> stringResource(R.string.status_shizuku_root_failed)
        AttentionKind.NOT_VISIBLE -> stringResource(R.string.status_not_visible)
        else -> stringResource(R.string.status_ready)
    }

    StatusState.ERROR -> stringResource(R.string.status_error)
}

@Composable
private fun statusSubtitle(state: DeckUiState, resumeTime: (Long) -> String): String = when (state.status.state) {
    StatusState.READY -> if (state.status.untilTaskClosed) {
        stringResource(R.string.status_ready_until_closed_body)
    } else {
        stringResource(
            R.string.status_visible_on,
            state.wifiName ?: stringResource(R.string.wifi_default),
        )
    }

    StatusState.CONNECTED -> if (state.windows == 1) {
        stringResource(R.string.status_windows_one)
    } else {
        stringResource(R.string.status_windows, state.windows)
    }

    StatusState.NEEDS_ATTENTION -> when (state.status.attention) {
        // PHONE-29: a pause says when it ends instead of asking for the switch.
        AttentionKind.CONNECTIONS_OFF -> state.status.pausedUntilMs
            ?.let { stringResource(R.string.status_connections_paused_body, resumeTime(it)) }
            ?: stringResource(R.string.status_connections_off_body)
        AttentionKind.SHIZUKU_NOT_RUNNING -> stringResource(
            if (state.shizuku == ShizukuUiState.NOT_INSTALLED) {
                R.string.status_shizuku_not_installed_body
            } else {
                R.string.status_shizuku_not_running_body
            },
        )

        AttentionKind.SHIZUKU_PERMISSION -> stringResource(R.string.status_permission_body)
        AttentionKind.NOTIFY_ACCESS -> stringResource(R.string.status_notify_access_body)
        AttentionKind.PAIR_NOTIFY -> stringResource(R.string.status_pair_notify_body)
        AttentionKind.VERSION -> state.versionSentence
            ?: stringResource(R.string.status_version_body)
        AttentionKind.SHELL_NOT_ANSWERING -> stringResource(R.string.status_shell_not_answering_body)
        AttentionKind.SHIZUKU_ROOT_FAILED -> stringResource(R.string.status_shizuku_root_failed_body)
        AttentionKind.NOT_VISIBLE -> stringResource(
            R.string.status_not_visible_body,
            state.wifiName ?: stringResource(R.string.wifi_default),
        )
        else -> ""
    }

    StatusState.ERROR -> stringResource(R.string.status_error_body)
}

@Composable
private fun statusAppearance(status: DeckStatus): Triple<Color, Color, Int> =
    when (status.state) {
        StatusState.READY -> Triple(
            MaterialTheme.colorScheme.secondaryContainer,
            MaterialTheme.colorScheme.onSecondaryContainer,
            R.drawable.ic_check_circle,
        )

        StatusState.CONNECTED -> Triple(
            MaterialTheme.colorScheme.primaryContainer,
            MaterialTheme.colorScheme.onPrimaryContainer,
            R.drawable.ic_desktop_mac,
        )

        StatusState.NEEDS_ATTENTION -> Triple(
            MaterialTheme.colorScheme.tertiaryContainer,
            MaterialTheme.colorScheme.onTertiaryContainer,
            R.drawable.ic_warning,
        )

        StatusState.ERROR -> Triple(
            MaterialTheme.colorScheme.errorContainer,
            MaterialTheme.colorScheme.onErrorContainer,
            R.drawable.ic_error,
        )
    }

private fun statusActionLabel(attention: AttentionKind, shizuku: ShizukuUiState, paused: Boolean): Int = when (attention) {
    AttentionKind.CONNECTIONS_OFF -> if (paused) R.string.action_turn_on_now else R.string.action_turn_on
    AttentionKind.SHIZUKU_NOT_RUNNING ->
        if (shizuku == ShizukuUiState.NOT_INSTALLED) R.string.shizuku_get else R.string.action_open_shizuku

    AttentionKind.SHIZUKU_PERMISSION -> R.string.action_allow
    AttentionKind.NOTIFY_ACCESS -> R.string.action_allow
    AttentionKind.PAIR_NOTIFY -> R.string.action_allow
    AttentionKind.VERSION -> 0
    AttentionKind.SHELL_NOT_ANSWERING -> R.string.action_try_again
    AttentionKind.SHIZUKU_ROOT_FAILED -> R.string.action_open_shizuku
    AttentionKind.NOT_VISIBLE -> R.string.action_try_again
    AttentionKind.RETRY -> R.string.action_retry
    AttentionKind.NONE -> 0
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PairedMacRow(
    mac: PairedMacUi,
    now: Long,
    relativeTime: (Long) -> String,
    onForget: (PairedMacUi) -> String,
    onUndoForget: (PairedMacUi) -> Unit,
    onDisconnect: () -> Unit,
    snackbarHostState: SnackbarHostState,
    scope: CoroutineScope,
) {
    val undoLabel = stringResource(R.string.undo)
    val forgetLabel = stringResource(R.string.home_forget)
    val disconnectLabel = stringResource(R.string.action_disconnect)
    val moreOptionsLabel = stringResource(R.string.home_more_options, mac.name)

    fun runForget() {
        val message = onForget(mac)
        scope.launch {
            val result = snackbarHostState.showSnackbar(
                message = message,
                actionLabel = undoLabel,
                duration = SnackbarDuration.Short,
            )
            if (result == SnackbarResult.ActionPerformed) onUndoForget(mac)
        }
    }

    val dismissState = rememberSwipeToDismissBoxState()
    // Only the end-to-start anchor exists (enableDismissFromStartToEnd = false), so no
    // veto is needed. The callback is kept stable: SwipeToDismissBox relaunches onDismiss
    // whenever the lambda changes, which would forget the Mac twice while the row is settled.
    val currentRunForget by rememberUpdatedState { runForget() }
    val onDismiss: (SwipeToDismissBoxValue) -> Unit = remember {
        { value: SwipeToDismissBoxValue -> if (value == SwipeToDismissBoxValue.EndToStart) currentRunForget() }
    }

    SwipeToDismissBox(
        state = dismissState,
        enableDismissFromStartToEnd = false,
        onDismiss = onDismiss,
        backgroundContent = {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clip(MaterialTheme.shapes.large)
                    .background(MaterialTheme.colorScheme.errorContainer),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_delete),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onErrorContainer,
                    modifier = Modifier.padding(end = 24.dp),
                )
            }
        },
    ) {
        var menuOpen by remember { mutableStateOf(false) }
        ListItem(
            leadingContent = { Icon(painterResource(R.drawable.ic_laptop_mac), contentDescription = null) },
            supportingContent = {
                when {
                    mac.connected -> Text(
                        text = stringResource(R.string.home_connected_now),
                        color = MaterialTheme.colorScheme.primary,
                    )
                    // now is read so the row recomposes on the minute tick.
                    mac.lastConnected in 1..now -> Text(
                        stringResource(R.string.home_last_connected, relativeTime(mac.lastConnected)),
                    )
                }
            },
            trailingContent = {
                Box {
                    IconButton(onClick = { menuOpen = true }) {
                        Icon(painterResource(R.drawable.ic_more_vert), contentDescription = moreOptionsLabel)
                    }
                    DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                        // PHONE-28: only the live Mac can be disconnected, above Forget.
                        if (mac.connected) {
                            DropdownMenuItem(
                                text = { Text(disconnectLabel) },
                                onClick = {
                                    menuOpen = false
                                    onDisconnect()
                                },
                            )
                        }
                        DropdownMenuItem(
                            text = { Text(forgetLabel) },
                            onClick = {
                                menuOpen = false
                                runForget()
                            },
                        )
                    }
                }
            },
        ) {
            Text(mac.name)
        }
    }
    HorizontalDivider(
        Modifier.padding(
            horizontal = if (LocalConfiguration.current.screenWidthDp >= 600) 24.dp else 16.dp,
        ),
    )
}

/**
 * Wakes on the next whole minute so "Last connected …" stays true while the
 * screen is open. Only the ticker's value changes; nothing polls between ticks.
 */
@Composable
private fun rememberMinuteTick(): Long {
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay((nextRelativeTick(System.currentTimeMillis()) - System.currentTimeMillis()).coerceAtLeast(1))
            now = System.currentTimeMillis()
        }
    }
    return now
}

