package app.contigua.ui.theme

import android.os.SystemClock
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationSpec
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch

/** How far past its top a drawer can be pulled. */
private val STRETCH = 72.dp

/** Below this much of itself, a drawer let go of leaves. */
private const val LETS_GO = 0.6f
private const val FLICK_DP = 800f

private const val DEPTH_SCALE = 0.08f
private const val DIM = 0.32f

/**
 * Where a drag of [delta] (a share of the drawer's height, up is positive)
 * takes a drawer at [open]. Past 1 it gives less and less, up to [room].
 */
fun pulled(open: Float, delta: Float, room: Float): Float {
    if (delta <= 0) return (open + delta).coerceAtLeast(0f)
    val free = (1 - open).coerceIn(0f, delta)
    val over = (open + free - 1).coerceAtLeast(0f)
    val give = (1 - over / room).coerceIn(0f, 1f)
    return (open + free + (delta - free) * 0.5f * give * give).coerceAtMost(1 + room)
}

/** Whether a drawer let go of at [open], moving at [velocity] dp a second (up is positive), leaves. */
fun letsGo(open: Float, velocity: Float): Boolean = when {
    open >= 1f || velocity > FLICK_DP -> false
    velocity < -FLICK_DP -> true
    else -> open < LETS_GO
}

/**
 * One drawer over the home. A finger, the back gesture and the springs all move
 * the same [depth], and what is behind reads it (docs/DESIGN.md §2 Depth).
 */
@Stable
class Rise(open: Float = 0f) {
    private val lift = Animatable(open)
    private val back = Animatable(0f)
    private var held by mutableFloatStateOf(Float.NaN)

    /** The drawer's own height in pixels, once laid out. */
    internal var height by mutableFloatStateOf(0f)

    /** Shares of the height a second, handed from the finger to the spring that closes the drawer. */
    private var thrown = 0f

    private val open: Float get() = if (held.isNaN()) lift.value else held

    /** How much of the drawer shows: 0 gone, 1 all of it, a little more while stretched. */
    val depth: Float get() = open * (1 - back.value)

    /** How far it is stretched past its top, in pixels. */
    val stretch: Float get() = (depth - 1).coerceAtLeast(0f) * height

    internal suspend fun settle(target: Float, spec: AnimationSpec<Float>, velocity: Float = thrown) {
        thrown = 0f
        // The finger's place becomes the spring's start, in one frame.
        val from = depth
        held = from
        back.snapTo(0f)
        lift.updateBounds(lowerBound = 0f)
        lift.snapTo(from)
        held = Float.NaN
        lift.animateTo(target, spec, velocity)
    }

    internal fun drag(px: Float, density: Density, haptics: HapticFeedback) {
        if (height == 0f) return
        val before = open
        val after = pulled(before, -px / height, with(density) { STRETCH.toPx() } / height)
        held = after
        // The click is the promise: past here, letting go closes it.
        if ((before < LETS_GO) != (after < LETS_GO)) haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
    }

    internal val isDragged: Boolean get() = !held.isNaN()

    /** [px] a second, down is positive. */
    internal fun letGo(px: Float, density: Density, scope: CoroutineScope, spec: AnimationSpec<Float>, onLeave: () -> Unit) {
        if (!isDragged) return
        thrown = if (height == 0f) 0f else -px / height
        if (letsGo(open, -px / density.density)) {
            onLeave()
        } else {
            scope.launch(start = CoroutineStart.UNDISPATCHED) { settle(1f, spec) }
        }
    }

    internal suspend fun followBack(progress: Float, velocity: Float) {
        back.snapTo(progress)
        thrown = -velocity
    }

    internal suspend fun backCalledOff(spec: AnimationSpec<Float>) {
        thrown = 0f
        back.animateTo(0f, spec)
    }
}

@Composable
fun rememberRise(open: Boolean = false): Rise = remember { Rise(if (open) 1f else 0f) }

/**
 * A drawer from the bottom, as tall as its content or, when [full], as the
 * screen. It goes down with a finger or the back gesture, stretches a little
 * past its top, and leaves at the speed it was thrown. It is composed only
 * while some of it shows.
 */
@Composable
fun Drawer(
    rise: Rise,
    visible: Boolean,
    title: String,
    onLeave: () -> Unit,
    modifier: Modifier = Modifier,
    full: Boolean = false,
    surface: @Composable (Modifier) -> Modifier,
    content: @Composable BoxScope.() -> Unit,
) {
    val rises = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val falls = MaterialTheme.motionScheme.slowEffectsSpec<Float>()
    LaunchedEffect(rise, visible) { rise.settle(if (visible) 1f else 0f, if (visible) rises else falls) }
    val shows by remember(rise) { derivedStateOf { rise.depth > 0f } }
    if (!visible && !shows) return

    val leave by rememberUpdatedState(onLeave)
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    RiseBackHandler(rise, visible, rises) { leave() }

    val pull = remember(rise, density, haptics, rises, visible) {
        object : NestedScrollConnection {
            // Off its place the drawer takes the drag first; at its place the content does.
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (!visible || source != NestedScrollSource.UserInput || !rise.isDragged || rise.depth == 1f) return Offset.Zero
                rise.drag(available.y, density, haptics)
                return Offset(0f, available.y)
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (!visible || source != NestedScrollSource.UserInput || available.y == 0f) return Offset.Zero
                rise.drag(available.y, density, haptics)
                return Offset(0f, available.y)
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (!visible || !rise.isDragged) return Velocity.Zero
                val moved = rise.depth != 1f
                rise.letGo(available.y, density, scope, rises) { leave() }
                return if (moved) available else Velocity.Zero
            }
        }
    }
    Box(modifier.fillMaxSize()) {
        // What is behind waits until the drawer is on its way out.
        if (visible) Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { leave() } })
        Box(
            surface(
                Modifier
                    .align(Alignment.BottomCenter)
                    .then(if (full) Modifier.fillMaxHeight().fillMaxWidth() else Modifier.widthIn(max = 640.dp).fillMaxWidth())
                    // The drawer goes on below the screen, so a stretch never shows its end.
                    .layout { measurable, constraints ->
                        val room = STRETCH.roundToPx()
                        val placeable = measurable.measure(
                            constraints.copy(
                                minHeight = if (constraints.hasFixedHeight) constraints.maxHeight + room else constraints.minHeight,
                                maxHeight = constraints.maxHeight + room,
                            ),
                        )
                        val height = placeable.height - room
                        rise.height = height.toFloat()
                        layout(placeable.width, height) { placeable.place(0, 0) }
                    }
                    .graphicsLayer {
                        translationY = (1 - rise.depth) * rise.height
                        val corner = if (full) 32.dp * ((1 - rise.depth) * 8).coerceIn(0f, 1f) else 32.dp
                        shape = RoundedCornerShape(topStart = corner, topEnd = corner)
                        clip = true
                    },
            )
                .semantics {
                    paneTitle = title
                    dismiss {
                        leave()
                        true
                    }
                }
                .nestedScroll(pull)
                .draggable(
                    rememberDraggableState { rise.drag(it, density, haptics) },
                    Orientation.Vertical,
                    enabled = visible,
                    onDragStopped = { velocity -> rise.letGo(velocity, density, scope, rises) { leave() } },
                )
                .padding(bottom = STRETCH),
            content = content,
        )
    }
}

/**
 * Trails behind a stretching drawer: 0 goes up with its top, 1 stays where it
 * was, so the things in it draw apart like the folds of an accordion.
 */
fun Modifier.trails(rise: Rise, share: Float): Modifier = graphicsLayer { translationY = rise.stretch * share }

/**
 * Follows the system's back gesture into [rise]: [onBack] when it is let go,
 * and back to where it was when it is called off.
 */
@Composable
private fun RiseBackHandler(rise: Rise, enabled: Boolean, spec: AnimationSpec<Float>, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    PredictiveBackHandler(enabled) { events ->
        var last = 0f
        var at = SystemClock.uptimeMillis()
        try {
            events.collect { event ->
                val now = SystemClock.uptimeMillis()
                val speed = if (now > at) (event.progress - last) * 1000 / (now - at) else 0f
                last = event.progress
                at = now
                rise.followBack(event.progress, speed.coerceIn(0f, 8f))
            }
            onBack()
        } catch (e: CancellationException) {
            // This coroutine is over; the way back needs one of its own.
            scope.launch { rise.backCalledOff(spec) }
            throw e
        }
    }
}

/** Darkens as it steps back, over the ground too. Its own modifier: the ground does not shrink. */
fun Modifier.dims(depth: () -> Float): Modifier = drawWithContent {
    drawContent()
    drawRect(Color.Black, alpha = DIM * depth().coerceIn(0f, 1f))
}

/**
 * Steps back like the wallpaper behind an opening app: smaller and out of
 * focus, and a touch smaller still while the drawer is stretched. The ground
 * is drawn outside this, so no edge ever shows.
 */
fun Modifier.recedes(depth: () -> Float): Modifier = graphicsLayer {
    val far = depth().coerceIn(0f, 1.5f)
    scaleX = 1 - DEPTH_SCALE * far
    scaleY = 1 - DEPTH_SCALE * far
    val radius = 20.dp.toPx() * far.coerceAtMost(1f)
    renderEffect = if (radius < 0.5f) null else BlurEffect(radius, radius, TileMode.Decal)
}
