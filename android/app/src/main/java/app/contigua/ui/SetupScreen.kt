package app.contigua.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringArrayResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.contigua.R
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoMark
import app.contigua.ui.theme.CoMarkState
import app.contigua.ui.theme.CoShape
import app.contigua.ui.theme.coGround
import app.contigua.ui.theme.flicksAway
import app.contigua.ui.theme.recedes
import app.contigua.ui.theme.rememberSpin
import kotlinx.coroutines.delay

/** How long the last tick is seen before the home takes over. */
private const val LAST_TICK_MS = 900L

/** Between one line of the first page and the next. */
private const val GIVEN_STEP_MS = 70L

/**
 * The first run (PHONE-35, docs/design/one-look.md "Setup order"): hello, pair,
 * then what this phone still needs. One screen whose colour, mark and headline
 * change; what the phone reports decides which page is up, and every page but
 * the first can be left for later (PHONE-11).
 */
@Composable
fun SetupScreen(
    state: DeckUiState,
    onFix: (SetupItem) -> Unit,
    onFinished: () -> Unit,
    snackbarHostState: SnackbarHostState = remember { SnackbarHostState() },
    /** How far the pairing card pushes this screen back. */
    behind: () -> Float = { 0f },
) {
    var started by rememberSaveable { mutableStateOf(false) }
    var pairLater by rememberSaveable { mutableStateOf(false) }
    val page = setupPage(started, pairLater, state.setup)
    val finished by rememberUpdatedState(onFinished)
    LaunchedEffect(page == null) {
        if (page != null) return@LaunchedEffect
        delay(LAST_TICK_MS)
        finished()
    }
    // With nothing left the list stays up, all ticked, until the home is there.
    val shown = page ?: SetupPage.CHECKLIST
    val items = setupItems(state.setup)
    val left = items.count { !it.second }
    val current = items.firstOrNull { !it.second }?.first
    val look = when (shown) {
        SetupPage.WELCOME -> CoLook.PAUSED
        SetupPage.PAIR -> CoLook.LOOKING
        SetupPage.CHECKLIST -> if (left == 0) CoLook.LOOKING else CoLook.NEEDS_YOU
    }
    val title = when (shown) {
        SetupPage.WELCOME -> stringResource(R.string.setup_welcome)
        SetupPage.PAIR -> stringResource(R.string.setup_pair)
        SetupPage.CHECKLIST ->
            if (left == 0) stringResource(R.string.status_ready) else stringArrayResource(R.array.setup_to_go)[left - 1]
    }
    SystemBarIcons(dark = look.groundIsLight)

    Scaffold(
        modifier = Modifier.coGround(look, moves = true),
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
        BoxWithConstraints(
            Modifier.fillMaxSize().padding(padding).recedes(behind).safeDrawingPadding().testTag("setup"),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .heightIn(min = maxHeight)
                    .padding(horizontal = screenInset())
                    .padding(bottom = 16.dp),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Column {
                    Spacer(Modifier.height(88.dp))
                    CoMark(
                        // Pairing is what puts the O in the C.
                        if (state.paired.isEmpty()) CoMarkState.APART else CoMarkState.JOINED,
                        look.ink,
                        height = 104.dp,
                        looking = shown == SetupPage.PAIR,
                    )
                    Spacer(Modifier.height(28.dp))
                    StatusWords(title, line = null, look)
                    AnimatedVisibility(
                        shown == SetupPage.WELCOME,
                        enter = fadeIn(MaterialTheme.motionScheme.defaultEffectsSpec()),
                        exit = fadeOut(MaterialTheme.motionScheme.fastEffectsSpec()) +
                            shrinkVertically(MaterialTheme.motionScheme.defaultEffectsSpec()),
                    ) {
                        Column(Modifier.padding(top = 24.dp)) {
                            Given.entries.forEach { GivenRow(it, look) }
                        }
                    }
                    AnimatedVisibility(
                        shown == SetupPage.CHECKLIST,
                        enter = fadeIn(MaterialTheme.motionScheme.defaultEffectsSpec()) +
                            expandVertically(MaterialTheme.motionScheme.defaultEffectsSpec()),
                    ) {
                        Column(Modifier.padding(top = 24.dp)) {
                            items.forEach { (item, done) -> StepRow(item, done, current = item == current, look) }
                        }
                    }
                    Spacer(Modifier.height(32.dp))
                }
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    when (shown) {
                        SetupPage.WELCOME -> CoButton(stringResource(R.string.setup_get_started), look) { started = true }

                        SetupPage.PAIR ->
                            CoButton(stringResource(R.string.setup_later), look, outlined = true) { pairLater = true }

                        SetupPage.CHECKLIST -> if (current != null) {
                            CoButton(stringResource(setupAction(current)), look) { onFix(current) }
                            CoButton(stringResource(R.string.setup_later), look, outlined = true, onClick = onFinished)
                        }
                    }
                }
            }
        }
    }
}

/** What the two get from each other, on the first page: the headline says it is one thing, these say which. */
private enum class Given(val title: Int, val icon: Int, val shape: CoShape) {
    APPS(R.string.setup_gives_apps, R.drawable.ic_window, CoShape.COOKIE),
    NOTIFICATIONS(R.string.setup_gives_notifications, R.drawable.ic_bell, CoShape.CLOVER),
    PHOTOS(R.string.setup_gives_photos, R.drawable.ic_photo, CoShape.PUFF),
    CLIPBOARD(R.string.setup_gives_clipboard, R.drawable.ic_copy, CoShape.FLOWER),
}

/** Each grows out of a circle, one after the other. */
@Composable
private fun GivenRow(given: Given, look: CoLook) {
    val motion = MaterialTheme.motionScheme
    val life = remember { Animatable(0f) }
    LaunchedEffect(Unit) {
        delay(GIVEN_STEP_MS * (given.ordinal + 1))
        life.animateTo(1f, motion.slowSpatialSpec())
    }
    Row(
        modifier = Modifier.fillMaxWidth().heightIn(min = 60.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Box(
            modifier = Modifier
                .size(44.dp)
                .graphicsLayer {
                    scaleX = 0.7f + 0.3f * life.value
                    scaleY = scaleX
                }
                .clip(given.shape.at(life.value.coerceIn(0f, 1.5f)))
                .background(look.ink),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(given.icon), contentDescription = null, tint = look.ground, modifier = Modifier.size(22.dp))
        }
        Text(stringResource(given.title), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium)
    }
}

/** One thing to do: ticked, next or still ahead, said in words to a screen reader. */
@Composable
private fun StepRow(item: SetupItem, done: Boolean, current: Boolean, look: CoLook) {
    val told = stringResource(if (done) R.string.setup_done else if (current) R.string.setup_next else R.string.setup_ahead)
    val there by animateFloatAsState(
        if (done || current) 1f else 0.75f,
        MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "stepThere",
    )
    val line = if (current) setupLine(item) else null
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 60.dp)
            .semantics(mergeDescendants = true) { stateDescription = told }
            .testTag("setup-$item"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        StepShape(done, current, look)
        Column(Modifier.alpha(there)) {
            Text(
                stringResource(setupTitle(item)),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = if (current) FontWeight.Bold else FontWeight.Medium,
            )
            if (line != null) Text(stringResource(line), style = MaterialTheme.typography.bodyMedium)
        }
    }
}

/** A tick in a cookie when done, a shape that will not sit still when it is next, a faint circle before that. */
@Composable
private fun StepShape(done: Boolean, current: Boolean, look: CoLook) {
    val haptics = LocalHapticFeedback.current
    val motion = MaterialTheme.motionScheme
    val life by animateFloatAsState(if (done || current) 1f else 0f, motion.defaultSpatialSpec(), label = "stepLife")
    val tick by animateFloatAsState(if (done) 1f else 0f, motion.fastSpatialSpec(), label = "stepTick")
    val pop = remember { Animatable(0f) }
    var was by remember { mutableStateOf(done) }
    LaunchedEffect(done) {
        val news = done && !was
        was = done
        if (!news) return@LaunchedEffect
        haptics.performHapticFeedback(HapticFeedbackType.Confirm)
        pop.snapTo(1f)
        pop.animateTo(0f, motion.defaultSpatialSpec())
    }
    val moves = current && !done
    val spin by rememberSpin(moves)
    val morph = if (moves) {
        rememberInfiniteTransition(label = "stepMorph").animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(tween(1_400, easing = FastOutSlowInEasing), RepeatMode.Reverse),
            label = "stepMorph",
        ).value
    } else {
        0f
    }
    Box(
        modifier = Modifier
            .size(44.dp)
            .graphicsLayer {
                scaleX = 1 + 0.18f * pop.value
                scaleY = scaleX
            }
            .clip((if (done) CoShape.COOKIE else CoShape.CLOVER).at(life.coerceIn(0f, 1.5f), turn = spin, press = morph, spin = spin))
            .background(if (done || current) look.ink else look.ink.copy(alpha = 0.18f)),
        contentAlignment = Alignment.Center,
    ) {
        if (done) {
            Icon(
                painterResource(R.drawable.ic_check),
                contentDescription = null,
                tint = look.ground,
                modifier = Modifier.size(24.dp).graphicsLayer {
                    scaleX = tick
                    scaleY = tick
                },
            )
        }
    }
}

private fun setupTitle(item: SetupItem): Int = when (item) {
    SetupItem.GET_SHIZUKU -> R.string.shizuku_get
    SetupItem.START_SHIZUKU -> R.string.setup_start_shizuku
    SetupItem.ALLOW_CONTIGUA -> R.string.setup_allow_contigua
    SetupItem.KEEP_RUNNING -> R.string.home_keep_running
    SetupItem.NOTIFICATIONS -> R.string.setup_notifications
}

/** Why, or how, in a few words: only where the title leaves a person guessing (PHONE-11). */
private fun setupLine(item: SetupItem): Int? = when (item) {
    SetupItem.GET_SHIZUKU -> R.string.setup_get_shizuku_line
    SetupItem.START_SHIZUKU -> R.string.setup_start_shizuku_line
    SetupItem.NOTIFICATIONS -> R.string.setup_notifications_line
    SetupItem.ALLOW_CONTIGUA, SetupItem.KEEP_RUNNING -> null
}

private fun setupAction(item: SetupItem): Int = when (item) {
    SetupItem.GET_SHIZUKU -> R.string.shizuku_get
    SetupItem.START_SHIZUKU -> R.string.action_open_shizuku
    SetupItem.ALLOW_CONTIGUA, SetupItem.NOTIFICATIONS -> R.string.action_allow
    SetupItem.KEEP_RUNNING -> R.string.action_turn_on
}
