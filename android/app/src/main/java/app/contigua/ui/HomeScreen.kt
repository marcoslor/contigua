package app.contigua.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.text.format.DateUtils
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import app.contigua.R
import app.contigua.app.PauseLength
import app.contigua.app.formatResumeTime
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoMark
import app.contigua.ui.theme.CoMarkState
import app.contigua.ui.theme.CoShape
import app.contigua.ui.theme.Drawer
import app.contigua.ui.theme.Feel
import app.contigua.ui.theme.LocalHand
import app.contigua.ui.theme.ScallopedPill
import app.contigua.ui.theme.WideFamily
import app.contigua.ui.theme.clicks
import app.contigua.ui.theme.coGround
import app.contigua.ui.theme.dims
import app.contigua.ui.theme.feels
import app.contigua.ui.theme.flicksAway
import app.contigua.ui.theme.recedes
import app.contigua.ui.theme.rememberRise
import app.contigua.ui.theme.rememberSpin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** The question open over the home. */
private enum class HomeSheet { PAUSE, FORGET_ALL }

/** Home (docs/UX.md "Home", docs/DESIGN.md §2 Home). */
@Composable
fun HomeScreen(
    state: DeckUiState,
    onToggleEnabled: (Boolean) -> Unit,
    onOpenBatterySettings: () -> Unit,
    onToggleAllowPairings: (Boolean) -> Unit,
    onStatusAction: (AttentionKind) -> Unit,
    onForget: (PairedMacUi) -> String,
    onUndoForget: (PairedMacUi) -> Unit,
    onForgetAll: () -> Unit,
    /** PHONE-37: the phone's own camera, for a browser's code. */
    onOpenCamera: () -> Unit = {},
    /** PHONE-25: the overflow saves and shares the redacted report. */
    onExportDiagnostics: () -> Unit = {},
    /** PHONE-31: the web page switch (SHARE-25). */
    onToggleAllowPageRead: (Boolean) -> Unit = {},
    /** PHONE-28: turns connections off and returns the snackbar text. */
    onDisconnect: () -> String = { "" },
    /** PHONE-28: its Undo. */
    onUndoDisconnect: () -> Unit = {},
    /** PHONE-29: a pause with an end. */
    onPause: (PauseLength) -> Unit = {},
    relativeTime: (Long) -> String = { DateUtils.getRelativeTimeSpanString(it).toString() },
    /** PHONE-29: "Back at <time>"; null formats in the phone's own locale and zone. */
    resumeTime: ((Long) -> String)? = null,
    snackbarHostState: SnackbarHostState = remember { SnackbarHostState() },
    /** How far something outside this screen, the pairing card, pushes it back. */
    behind: () -> Float = { 0f },
) {
    val scope = rememberCoroutineScope()
    val look = homeLook(state.status)
    var showsMacs by rememberSaveable { mutableStateOf(false) }
    // What was up before the screen turned, or the app was put away, is up at once.
    val page = rememberRise(open = showsMacs)
    var showsAdd by rememberSaveable { mutableStateOf(false) }
    val adding = rememberRise(open = showsAdd)
    // Added: the list, with it in, is the answer (PHONE-37).
    var known by remember { mutableIntStateOf(state.paired.size) }
    LaunchedEffect(state.paired.size) {
        if (state.paired.size > known) showsAdd = false
        known = state.paired.size
    }
    var sheet by rememberSaveable { mutableStateOf<HomeSheet?>(null) }
    val question = rememberRise(open = sheet != null)
    val homeScroll = rememberScrollState()
    val undoLabel = stringResource(R.string.undo)
    val addCovers by remember { derivedStateOf { adding.depth >= 0.95f } }
    SystemBarIcons(dark = if (addCovers) CoLook.LOOKING.groundIsLight else look.groundIsLight)

    // PHONE-28: the pref flips at once (the session drops now); the snackbar
    // is PHONE-10's four-second Undo.
    fun turnOff() {
        val message = onDisconnect()
        scope.launch {
            val result = snackbarHostState.showSnackbar(message, undoLabel, duration = SnackbarDuration.Short)
            if (result == SnackbarResult.ActionPerformed) onUndoDisconnect()
        }
    }

    // What the sheet shows while it leaves: the question and the colour it had.
    var shown by remember { mutableStateOf(sheet) }
    var shownLook by remember { mutableStateOf(look) }
    if (sheet != null && shown != sheet) shown = sheet
    if (sheet != null && shownLook != look) shownLook = look
    // A pause is offered only while connections are on (PHONE-29).
    LaunchedEffect(sheet, state.allowConnections) {
        if (sheet == HomeSheet.PAUSE && !state.allowConnections) sheet = null
    }
    val pageCovers by remember { derivedStateOf { page.depth >= 1f } }
    val still = sheet != null || showsMacs
    // The grain stops only where the O is gone: no Mac can reach this phone.
    val alive = homeMark(state.status) != CoMarkState.GONE

    Scaffold(
        // The ground stays; only what is on it steps back.
        modifier = Modifier.coGround(look, moves = alive && !pageCovers),
        containerColor = Color.Transparent,
        contentColor = look.ink,
        contentWindowInsets = WindowInsets(0),
        snackbarHost = {
            SnackbarHost(snackbarHostState, Modifier.navigationBarsPadding()) {
                key(it) {
                    Snackbar(
                        it,
                        modifier = Modifier.flicksAway(it::dismiss),
                        containerColor = look.ink,
                        contentColor = look.ground,
                        actionColor = look.ground,
                    )
                }
            }
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            // Under a page that covers it the home is not drawn, and a screen
            // reader does not find it. It stays built, so the page neither
            // stumbles as it lands nor as it leaves.
            Box(
                Modifier
                    .fillMaxSize()
                    .drawWithContent { if (!pageCovers) drawContent() }
                    .dims { maxOf(question.depth, page.depth) }
                    .recedes { maxOf(behind(), question.depth, page.depth) }
                    .hiddenBehind(still, "home")
                    .safeDrawingPadding(),
            ) {
                HomePage(
                    state = state,
                    look = look,
                    scroll = homeScroll,
                    // To pause is to part: the O leaves as the question rises.
                    parts = { if (shown == HomeSheet.PAUSE) question.depth else 0f },
                    resumeTime = resumeTime,
                    onOpenMacs = { showsMacs = true },
                    onPause = { sheet = HomeSheet.PAUSE },
                    onStatusAction = onStatusAction,
                    onToggleEnabled = onToggleEnabled,
                    onOpenBatterySettings = onOpenBatterySettings,
                    onToggleAllowPairings = onToggleAllowPairings,
                    onToggleAllowPageRead = onToggleAllowPageRead,
                    onExportDiagnostics = onExportDiagnostics,
                )
            }
            Drawer(
                page,
                visible = showsMacs,
                title = stringResource(R.string.home_paired_title),
                onLeave = { showsMacs = false },
                full = true,
                surface = { it.coGround(look, moves = alive && !addCovers).dims { maxOf(question.depth, adding.depth) } },
            ) {
                Box(
                    Modifier
                        .fillMaxSize()
                        .hiddenBehind(sheet != null || showsAdd)
                        .recedes { maxOf(behind(), question.depth, adding.depth) }
                        .safeDrawingPadding(),
                ) {
                    MacsPage(
                        state = state,
                        look = look,
                        relativeTime = relativeTime,
                        onBack = { showsMacs = false },
                        onForget = onForget,
                        onUndoForget = onUndoForget,
                        onAdd = { showsAdd = true },
                        onForgetAll = { sheet = HomeSheet.FORGET_ALL },
                        snackbarHostState = snackbarHostState,
                        scope = scope,
                    )
                }
            }

            Drawer(
                adding,
                visible = showsAdd,
                title = stringResource(R.string.home_add),
                onLeave = { showsAdd = false },
                full = true,
                surface = { it.background(CoLook.LOOKING.ground) },
            ) {
                CompositionLocalProvider(LocalContentColor provides CoLook.LOOKING.ink) {
                    Box(Modifier.fillMaxSize().recedes(behind)) {
                        AddComputer(plays = showsAdd, onOpenCamera, onBack = { showsAdd = false })
                    }
                }
            }

            // An answer acts at once, and only once, while the sheet is on its way down.
            fun answer(act: () -> Unit) {
                if (sheet == null) return
                sheet = null
                act()
            }
            val forgets = shown == HomeSheet.FORGET_ALL
            val title = stringResource(
                when (shown) {
                    HomeSheet.FORGET_ALL -> R.string.home_forget_all_title
                    HomeSheet.PAUSE, null -> R.string.home_pause
                },
            )
            val line = when (shown) {
                HomeSheet.FORGET_ALL -> stringResource(R.string.home_forget_all_body)
                HomeSheet.PAUSE, null -> null
            }
            val sheetLook = if (forgets) CoLook.NEEDS_YOU else shownLook
            Drawer(
                question,
                visible = sheet != null,
                title = title,
                onLeave = { sheet = null },
                surface = { it.background(sheetLook.ink) },
            ) {
                CompositionLocalProvider(LocalContentColor provides sheetLook.ground) {
                    Question(title, line) {
                        if (forgets) {
                            // The other end of the trust: one action for every Mac at once, with a
                            // fresh identity so the old pins can never match again (PHONE-18).
                            CoButton(
                                stringResource(R.string.home_forget_all_confirm),
                                sheetLook,
                                onInk = true,
                            ) {
                                answer {
                                    showsMacs = false
                                    onForgetAll()
                                }
                            }
                            CoButton(
                                stringResource(R.string.home_forget_all_keep),
                                sheetLook,
                                onInk = true,
                                outlined = true,
                            ) { answer {} }
                        } else {
                            CoButton(
                                stringResource(R.string.home_pause_hour),
                                sheetLook,
                                onInk = true,
                            ) { answer { onPause(PauseLength.ONE_HOUR) } }
                            CoButton(
                                stringResource(R.string.home_pause_tomorrow),
                                sheetLook,
                                onInk = true,
                            ) { answer { onPause(PauseLength.UNTIL_TOMORROW) } }
                            CoButton(
                                stringResource(R.string.home_pause_open),
                                sheetLook,
                                onInk = true,
                                outlined = true,
                            ) { answer { turnOff() } }
                        }
                    }
                }
            }
        }
    }
}

/** For a screen reader, what a drawer covers is not there; its [tag] still says where it is. */
private fun Modifier.hiddenBehind(covered: Boolean, tag: String = ""): Modifier =
    if (covered) clearAndSetSemantics { testTag = tag } else semantics { testTag = tag }

@Composable
private fun HomePage(
    state: DeckUiState,
    look: CoLook,
    scroll: ScrollState,
    parts: () -> Float,
    resumeTime: ((Long) -> String)?,
    onOpenMacs: () -> Unit,
    onPause: () -> Unit,
    onStatusAction: (AttentionKind) -> Unit,
    onToggleEnabled: (Boolean) -> Unit,
    onOpenBatterySettings: () -> Unit,
    onToggleAllowPairings: (Boolean) -> Unit,
    onToggleAllowPageRead: (Boolean) -> Unit,
    onExportDiagnostics: () -> Unit,
) {
    val context = LocalContext.current
    val formatResume = resumeTime ?: { formatResumeTime(context, it) }
    val pausesFromButton = state.status.state == StatusState.READY || state.status.state == StatusState.CONNECTED
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val inset = screenInset()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(scroll)
                .heightIn(min = maxHeight)
                .padding(horizontal = inset)
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            Column {
                Row(Modifier.fillMaxWidth().height(64.dp), verticalAlignment = Alignment.CenterVertically) {
                    MacsChip(state.connectedMac, look, onOpenMacs, Modifier.weight(1f))
                    Overflow(
                        look,
                        offersPause = state.allowConnections && !pausesFromButton,
                        onPause = onPause,
                        onExportDiagnostics = onExportDiagnostics,
                    )
                }
                Spacer(Modifier.height(24.dp))
                CoMark(
                    homeMark(state.status),
                    look.ink,
                    height = 104.dp,
                    looking = look == CoLook.LOOKING,
                    parts = parts,
                    // By hand: pull the O off to pause, put it back to end a pause (PHONE-34).
                    onPulledOff = onPause.takeIf { state.status.state == StatusState.CONNECTED },
                    onPutBack = { onStatusAction(AttentionKind.CONNECTIONS_OFF) }
                        .takeIf { state.status.pausedUntilMs != null },
                )
                Spacer(Modifier.height(28.dp))
                StatusWords(statusTitle(state), statusLine(state, formatResume), look)
                Spacer(Modifier.height(32.dp))
            }
            Column {
                Switches(state, look, onToggleEnabled, onToggleAllowPairings, onToggleAllowPageRead)
                if (state.keepRunning == KeepRunningState.ON_RESTRICTED) {
                    TextButton(
                        onClick = onOpenBatterySettings,
                        shapes = ButtonDefaults.shapes(),
                        colors = ButtonDefaults.textButtonColors(contentColor = look.ink),
                        modifier = Modifier.align(Alignment.CenterHorizontally).clicks(),
                    ) {
                        Text(stringResource(R.string.home_battery_limits))
                    }
                }
                if (app.contigua.server.DebugFlags.autoApprovePairing()) {
                    Text(
                        text = "Debug build: auto-approve pairing is on; any Mac on this network can connect",
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(vertical = 8.dp),
                    )
                }
                Spacer(Modifier.height(24.dp))
                if (pausesFromButton) {
                    CoButton(stringResource(R.string.home_pause), look, icon = R.drawable.ic_pause, onClick = onPause)
                } else {
                    val action = statusActionLabel(state.status.attention, state.shizuku, state.status.pausedUntilMs != null)
                    if (action != 0) {
                        CoButton(stringResource(action), look) { onStatusAction(state.status.attention) }
                    }
                }
            }
        }
    }
}

/** The headline, and the one line a few states need. */
@Composable
internal fun StatusWords(title: String, line: String?, look: CoLook) {
    val motion = MaterialTheme.motionScheme
    AnimatedContent(
        targetState = Triple(title, line, look),
        transitionSpec = {
            (fadeIn(motion.defaultEffectsSpec()) + slideInVertically(motion.defaultSpatialSpec()) { it / 4 }) togetherWith
                fadeOut(motion.fastEffectsSpec())
        },
        label = "status",
        modifier = Modifier.fillMaxWidth().testTag("status"),
    ) { (headline, supporting, at) ->
        Column {
            Text(headline, style = headlineStyle(headline, at.headline), color = at.ink, modifier = Modifier.semantics { heading() })
            if (supporting != null) {
                Spacer(Modifier.height(8.dp))
                Text(supporting, style = MaterialTheme.typography.titleMedium, color = at.ink)
            }
        }
    }
}

/** Wide and large; a step smaller when a long word would not fit a narrow phone. */
internal fun headlineStyle(text: String, weight: FontWeight): TextStyle {
    val long = text.split(' ').maxOf { it.length } > 9
    return TextStyle(
        fontFamily = WideFamily,
        fontWeight = weight,
        fontSize = if (long) 32.sp else 42.sp,
        lineHeight = if (long) 36.sp else 46.sp,
        letterSpacing = (-0.5).sp,
    )
}

/** The Mac in touch, or "Your Computers": the way to the list. */
@Composable
private fun MacsChip(connected: String?, look: CoLook, onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val page = stringResource(R.string.home_paired_title)
    val touch = remember { MutableInteractionSource() }
    Box(modifier) {
        Row(
            modifier = Modifier
                .clip(MaterialTheme.shapes.extraLarge)
                .clicks()
                .clickable(touch, ripple(color = look.ink), onClickLabel = page, role = Role.Button, onClick = onOpen)
                .semantics { contentDescription = if (connected == null) page else "$page, $connected" }
                .testTag("homeMacs")
                .heightIn(min = 48.dp)
                .padding(end = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Badge(R.drawable.ic_laptop_mac, CoShape.COOKIE, alive = connected != null, look, size = 40, touch = touch)
            Spacer(Modifier.width(12.dp))
            Text(connected ?: page, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f, fill = false))
            Icon(painterResource(R.drawable.ic_chevron), contentDescription = null, modifier = Modifier.size(20.dp))
        }
    }
}

@Composable
private fun Overflow(look: CoLook, offersPause: Boolean, onPause: () -> Unit, onExportDiagnostics: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.testTag("home_overflow").clicks()) {
            Icon(painterResource(R.drawable.ic_more_vert), stringResource(R.string.home_more_actions))
        }
        CoMenu(open, look, onLeave = { open = false }) {
            // While something needs fixing the page's button is the fix, so
            // pausing waits here (PHONE-29).
            if (offersPause) {
                CoMenuItem(stringResource(R.string.home_pause), R.drawable.ic_pause, look) {
                    open = false
                    onPause()
                }
            }
            CoMenuItem(stringResource(R.string.diagnostics_export), R.drawable.ic_send_page, look) {
                open = false
                onExportDiagnostics()
            }
        }
    }
}

/** A menu in the state's ink, like a drawer: flat, with a drawer's round corners. */
@Composable
private fun CoMenu(open: Boolean, look: CoLook, onLeave: () -> Unit, items: @Composable () -> Unit) {
    DropdownMenu(
        expanded = open,
        onDismissRequest = onLeave,
        shape = RoundedCornerShape(28.dp),
        containerColor = look.ink,
        tonalElevation = 0.dp,
        shadowElevation = 0.dp,
    ) { items() }
}

@Composable
private fun CoMenuItem(text: String, icon: Int, look: CoLook, onClick: () -> Unit) {
    DropdownMenuItem(
        text = { Text(text, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) },
        leadingIcon = { Icon(painterResource(icon), contentDescription = null, modifier = Modifier.size(20.dp)) },
        colors = MenuDefaults.itemColors(textColor = look.ground, leadingIconColor = look.ground),
        contentPadding = PaddingValues(start = 20.dp, end = 28.dp),
        onClick = onClick,
        modifier = Modifier.clicks(),
    )
}

/** PHONE-5: the phone's own switches. On wears its shape, off is a plain circle. */
@Composable
private fun Switches(
    state: DeckUiState,
    look: CoLook,
    onToggleEnabled: (Boolean) -> Unit,
    onToggleAllowPairings: (Boolean) -> Unit,
    onToggleAllowPageRead: (Boolean) -> Unit,
) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        SwitchTile(
            label = stringResource(R.string.tile_keep_running),
            name = stringResource(R.string.home_keep_running),
            hint = stringResource(
                when (state.keepRunning) {
                    KeepRunningState.OFF -> R.string.home_keep_running_off
                    KeepRunningState.ON_EXEMPT -> R.string.home_keep_running_on
                    KeepRunningState.ON_RESTRICTED -> R.string.home_keep_running_restricted
                },
            ),
            icon = R.drawable.ic_keep_running,
            shape = CoShape.FLOWER,
            checked = state.keepRunning != KeepRunningState.OFF,
            enabled = true,
            look = look,
            onToggle = onToggleEnabled,
            modifier = Modifier.weight(1f),
        )
        SwitchTile(
            label = stringResource(R.string.tile_new_macs),
            name = stringResource(R.string.home_allow_pairings),
            hint = null,
            icon = R.drawable.ic_link,
            shape = CoShape.CLOVER,
            checked = state.allowPairings,
            enabled = state.allowConnections,
            look = look,
            onToggle = onToggleAllowPairings,
            modifier = Modifier.weight(1f),
        )
        // PHONE-31: off until the person turns it on.
        SwitchTile(
            label = stringResource(R.string.tile_web_page),
            name = stringResource(R.string.home_allow_page_read),
            hint = stringResource(R.string.home_allow_page_read_hint),
            icon = R.drawable.ic_web,
            shape = CoShape.PUFF,
            checked = state.allowPageRead,
            enabled = state.allowConnections,
            look = look,
            onToggle = onToggleAllowPageRead,
            modifier = Modifier.weight(1f),
        )
    }
}

/**
 * One switch. The page shows a short [label]; a screen reader hears the full
 * [name], on or off, and the [hint] the page no longer prints.
 */
@Composable
private fun SwitchTile(
    label: String,
    name: String,
    hint: String?,
    icon: Int,
    shape: CoShape,
    checked: Boolean,
    enabled: Boolean,
    look: CoLook,
    onToggle: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val value = stringResource(if (checked) R.string.switch_on else R.string.switch_off)
    val touch = remember { MutableInteractionSource() }
    val hand = LocalHand.current
    Column(
        modifier = modifier
            .clip(MaterialTheme.shapes.extraLarge)
            .clicks(enabled, out = false)
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Switch,
                interactionSource = touch,
                indication = ripple(color = look.ink),
                onValueChange = {
                    hand.feels(if (it) Feel.ON else Feel.OFF)
                    onToggle(it)
                },
            )
            .semantics {
                contentDescription = name
                stateDescription = if (hint == null) value else "$value. $hint"
            }
            .alpha(if (enabled) 1f else 0.4f)
            .padding(vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Badge(icon, shape, alive = checked, look, size = 72, touch = touch)
        Spacer(Modifier.height(8.dp))
        Text(label, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
    }
}

/** An icon in a shape: full ink when alive, a faint plain circle at rest. */
@Composable
internal fun Badge(icon: Int, shape: CoShape, alive: Boolean, look: CoLook, size: Int, touch: InteractionSource? = null) {
    val life by animateFloatAsState(if (alive) 1f else 0f, MaterialTheme.motionScheme.fastSpatialSpec(), label = "badge")
    val source = touch ?: remember { MutableInteractionSource() }
    val press by rememberPress(source)
    val spin by rememberSpin(source.collectIsPressedAsState().value)
    // Chosen as the finger lands: what is off gives a taste of its own shape,
    // what is on becomes another, and neither changes its mind on the way.
    val lives by rememberUpdatedState(alive)
    var into by remember { mutableStateOf(shape) }
    LaunchedEffect(source, shape) {
        source.interactions.filterIsInstance<PressInteraction.Press>().collect { into = if (lives) shape.pressed else shape }
    }
    Box(
        modifier = Modifier
            .size(size.dp)
            .graphicsLayer {
                scaleX = 1 - 0.14f * press
                scaleY = scaleX
            }
            // It turns as it opens, and is upright once it has.
            .clip(shape.at(life.coerceIn(0f, 1.5f), turn = (life - 1) * 0.9f, press, into, spin))
            .background(if (alive) look.ink else look.ink.copy(alpha = 0.18f)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(icon),
            contentDescription = null,
            tint = if (alive) look.ground else look.ink,
            modifier = Modifier.size((size * 0.42f).dp),
        )
    }
}

/**
 * A full-width button in the state's two colours; [onInk] swaps them for a
 * sheet. Under a finger its edge gathers into the O's scallops and it gives a
 * little; let go, it springs smooth again.
 */
@Composable
internal fun CoButton(
    text: String,
    look: CoLook,
    modifier: Modifier = Modifier,
    onInk: Boolean = false,
    outlined: Boolean = false,
    icon: Int? = null,
    onClick: () -> Unit,
) {
    val front = if (onInk) look.ground else look.ink
    val back = if (onInk) look.ink else look.ground
    val touch = remember { MutableInteractionSource() }
    val press by rememberPress(touch)
    val size = modifier.clicks().fillMaxWidth().heightIn(min = 56.dp).graphicsLayer {
        scaleX = 1 - 0.03f * press
        scaleY = 1 - 0.05f * press
    }
    val shape = ScallopedPill(press)
    val label = @Composable {
        if (icon != null) {
            Icon(painterResource(icon), contentDescription = null, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(8.dp))
        }
        Text(text, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
    }
    if (outlined) {
        OutlinedButton(
            onClick = onClick,
            shape = shape,
            modifier = size,
            border = BorderStroke(2.dp, front),
            colors = ButtonDefaults.outlinedButtonColors(contentColor = front),
            interactionSource = touch,
        ) { label() }
    } else {
        Button(
            onClick = onClick,
            shape = shape,
            modifier = size,
            colors = ButtonDefaults.buttonColors(containerColor = front, contentColor = back),
            interactionSource = touch,
        ) { label() }
    }
}

/** 0 at rest, 1 under a finger, and a little past either on the way: a spring that bounces. */
@Composable
internal fun rememberPress(touch: InteractionSource): State<Float> {
    val press = remember(touch) { Animatable(0f) }
    val spring = MaterialTheme.motionScheme.fastSpatialSpec<Float>()
    LaunchedEffect(touch, spring) {
        var back: Job? = null
        touch.interactions.filterIsInstance<PressInteraction>().collect { interaction ->
            if (interaction is PressInteraction.Press) {
                // A finger that lands again is not let go of by the last one.
                back?.cancel()
                launch { press.animateTo(1f, spring) }
            } else {
                back = launch {
                    // A quick tap is over before the shape has moved: let it get there first.
                    snapshotFlow { press.value }.first { it > 0.9f }
                    press.animateTo(0f, spring)
                }
            }
        }
    }
    return press.asState()
}

/** A question's words and its [answers]. */
@Composable
private fun Question(title: String, line: String?, answers: @Composable () -> Unit) {
    Column(
        Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            title,
            style = headlineStyle(title, FontWeight.Bold).copy(fontSize = 28.sp, lineHeight = 32.sp),
            modifier = Modifier.semantics { heading() },
        )
        if (line != null) Text(line, style = MaterialTheme.typography.bodyLarge)
        Spacer(Modifier.height(4.dp))
        answers()
    }
}

/** Every paired computer (PHONE-9, PHONE-10, PHONE-18), and the way to add one (PHONE-37). */
@Composable
private fun MacsPage(
    state: DeckUiState,
    look: CoLook,
    relativeTime: (Long) -> String,
    onBack: () -> Unit,
    onForget: (PairedMacUi) -> String,
    onUndoForget: (PairedMacUi) -> Unit,
    onAdd: () -> Unit,
    onForgetAll: () -> Unit,
    snackbarHostState: SnackbarHostState,
    scope: CoroutineScope,
) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val inset = screenInset()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .heightIn(min = maxHeight)
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            Column {
                Box(Modifier.height(64.dp).padding(horizontal = inset - 12.dp), contentAlignment = Alignment.CenterStart) {
                    IconButton(onClick = onBack, modifier = Modifier.clicks()) {
                        Icon(painterResource(R.drawable.ic_back), stringResource(R.string.home_back))
                    }
                }
                Text(
                    stringResource(R.string.home_paired_title),
                    style = headlineStyle("", FontWeight.Bold),
                    modifier = Modifier.padding(horizontal = inset).semantics { heading() },
                )
                Spacer(Modifier.height(24.dp))
                if (state.paired.isEmpty()) {
                    Text(
                        stringResource(R.string.home_no_paired),
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.padding(horizontal = inset),
                    )
                }
                // Relative times go stale while the page stays open: the rows
                // re-render on the next whole minute, not on a busy timer.
                val now = rememberMinuteTick()
                state.paired.forEach { mac ->
                    key(mac.clientId) {
                        PairedMacRow(mac, look, now, relativeTime, onForget, onUndoForget, snackbarHostState, scope)
                    }
                }
            }
            Column(Modifier.padding(horizontal = inset).padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                CoButton(stringResource(R.string.home_add), look, onClick = onAdd)
                if (state.paired.isNotEmpty()) {
                    CoButton(stringResource(R.string.home_forget_all), look, outlined = true, onClick = onForgetAll)
                }
            }
        }
    }
}

@Composable
private fun statusTitle(state: DeckUiState): String = stringResource(
    when (state.status.state) {
        StatusState.READY -> R.string.status_ready
        StatusState.CONNECTED -> R.string.status_connected
        StatusState.ERROR -> R.string.status_error
        StatusState.NEEDS_ATTENTION -> when (state.status.attention) {
            AttentionKind.CONNECTIONS_OFF ->
                if (state.status.pausedUntilMs != null) R.string.status_paused else R.string.status_connections_off
            // A phone without the app is a different fix from one that has it
            // stopped, and it is the same state until the install page opens.
            AttentionKind.SHIZUKU_NOT_RUNNING ->
                if (state.shizuku == ShizukuUiState.NOT_INSTALLED) {
                    R.string.status_shizuku_not_installed
                } else {
                    R.string.status_shizuku_not_running
                }

            AttentionKind.SHIZUKU_PERMISSION -> R.string.status_permission
            AttentionKind.NOTIFY_ACCESS -> R.string.status_notify_access
            AttentionKind.PAIR_NOTIFY -> R.string.status_pair_notify
            AttentionKind.VERSION -> R.string.status_version
            AttentionKind.SHELL_NOT_ANSWERING -> R.string.status_shell_not_answering
            AttentionKind.SHIZUKU_ROOT_FAILED -> R.string.status_shizuku_root_failed
            AttentionKind.NOT_VISIBLE -> R.string.status_not_visible
            AttentionKind.RETRY, AttentionKind.NONE -> R.string.status_ready
        }
    },
)

/** The states whose headline and button cannot say the whole of it. */
@Composable
private fun statusLine(state: DeckUiState, resumeTime: (Long) -> String): String? = when (state.status.attention) {
    // PHONE-29: a pause says when it ends.
    AttentionKind.CONNECTIONS_OFF -> state.status.pausedUntilMs
        ?.let { stringResource(R.string.status_connections_paused_body, resumeTime(it)) }
    AttentionKind.VERSION -> state.versionSentence ?: stringResource(R.string.status_version_body)
    AttentionKind.SHIZUKU_ROOT_FAILED -> stringResource(R.string.status_shizuku_root_failed_body)
    else -> null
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

@Composable
internal fun screenInset() = if (LocalConfiguration.current.screenWidthDp >= 600) 32.dp else 24.dp

/** The status and navigation bars' icons follow the ground, not the phone's theme. */
@Composable
internal fun SystemBarIcons(dark: Boolean) {
    val view = LocalView.current
    DisposableEffect(view, dark) {
        view.context.activity()?.window?.let { window ->
            WindowCompat.getInsetsController(window, view).run {
                isAppearanceLightStatusBars = dark
                isAppearanceLightNavigationBars = dark
            }
        }
        onDispose {}
    }
}

private tailrec fun Context.activity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.activity()
    else -> null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PairedMacRow(
    mac: PairedMacUi,
    look: CoLook,
    now: Long,
    relativeTime: (Long) -> String,
    onForget: (PairedMacUi) -> String,
    onUndoForget: (PairedMacUi) -> Unit,
    snackbarHostState: SnackbarHostState,
    scope: CoroutineScope,
) {
    val undoLabel = stringResource(R.string.undo)
    val forgetLabel = stringResource(R.string.home_forget)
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

    // Only a moving row covers what is behind it; a resting one keeps the grain.
    val swiping = dismissState.dismissDirection != SwipeToDismissBoxValue.Settled
    SwipeToDismissBox(
        state = dismissState,
        enableDismissFromStartToEnd = false,
        onDismiss = onDismiss,
        backgroundContent = {
            if (!swiping) return@SwipeToDismissBox
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(CoLook.NEEDS_YOU.ink),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_delete),
                    contentDescription = null,
                    tint = CoLook.NEEDS_YOU.ground,
                    modifier = Modifier.padding(end = 24.dp),
                )
            }
        },
    ) {
        var menuOpen by remember { mutableStateOf(false) }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(if (swiping) look.ground else Color.Transparent)
                .padding(start = screenInset(), end = screenInset() - 12.dp)
                .padding(vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Badge(R.drawable.ic_laptop_mac, CoShape.COOKIE, alive = mac.connected, look, size = 64)
            Spacer(Modifier.width(16.dp))
            Column(Modifier.weight(1f)) {
                Text(mac.name, style = MaterialTheme.typography.titleLarge)
                when {
                    // The mark, joined: the same sign as the home's for a Mac in touch.
                    mac.connected -> Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_mark), contentDescription = null, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.status_connected), fontWeight = FontWeight.Bold)
                    }
                    // now is read so the row recomposes on the minute tick.
                    mac.lastConnected in 1..now -> Text(stringResource(R.string.home_last_connected, relativeTime(mac.lastConnected)))
                }
            }
            Box {
                IconButton(onClick = { menuOpen = true }, modifier = Modifier.clicks()) {
                    Icon(painterResource(R.drawable.ic_more_vert), contentDescription = moreOptionsLabel, tint = LocalContentColor.current)
                }
                CoMenu(menuOpen, look, onLeave = { menuOpen = false }) {
                    CoMenuItem(forgetLabel, R.drawable.ic_delete, look) {
                        menuOpen = false
                        runForget()
                    }
                }
            }
        }
    }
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

