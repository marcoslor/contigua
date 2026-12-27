package app.contigua.ui.theme

import android.os.SystemClock
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.spring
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
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch

/** The most a drawer goes past its top. */
private val STRETCH = 12.dp

/** The most a throw adds to the spring that closes a drawer, in its heights a second. */
private const val THROW = 3f

/** Below this much of itself, a drawer let go of leaves. */
private const val LETS_GO = 0.6f
private const val FLICK_DP = 1200f

private const val DEPTH_SCALE = 0.08f
private const val DIM = 0.32f

/**
 * Where a drag of [delta] (a share of the drawer's height, up is positive)
 * takes a drawer at [open]. Past 1 it nears 1 + [room]: it starts at the
 * finger's own speed, so nothing knocks at the top, and gives less and less.
 * Only the distance pulled counts, and the way back is the same.
 */
fun pulled(open: Float, delta: Float, room: Float): Float {
    val over = (open - 1).coerceIn(0f, room * 0.99f)
    val finger = if (open > 1) 1 + room * over / (room - over) else open
    val to = (finger + delta).coerceAtLeast(0f)
    return if (to <= 1) to else 1 + room * (to - 1) / (to - 1 + room)
}

/**
 * [velocity], held to what a spring of [stiffness] without a bounce can stop
 * within [distance]: it goes on at the finger's speed and never past its place.
 */
fun stoppable(velocity: Float, distance: Float, stiffness: Float): Float =
    velocity.coerceIn(0f, sqrt(stiffness) * distance.coerceAtLeast(0f))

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

    /** How much of the drawer shows: 0 gone, 1 all of it, a hair more while pulled past its top. */
    val depth: Float get() = open * (1 - back.value)

    internal suspend fun settle(target: Float, spec: SpringSpec<Float>, velocity: Float = thrown) {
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
    internal fun letGo(px: Float, density: Density, scope: CoroutineScope, spec: SpringSpec<Float>, onLeave: () -> Unit) {
        if (!isDragged) return
        val speed = if (height == 0f) 0f else -px / height
        if (letsGo(open, -px / density.density)) {
            thrown = speed.coerceIn(-THROW, 0f)
            onLeave()
        } else {
            thrown = stoppable(speed, 1 - open, spec.stiffness)
            scope.launch(start = CoroutineStart.UNDISPATCHED) { settle(1f, spec) }
        }
    }

    internal suspend fun followBack(progress: Float, velocity: Float) {
        back.snapTo(progress)
        thrown = -velocity.coerceIn(0f, THROW)
    }

    internal suspend fun backCalledOff(spec: SpringSpec<Float>) {
        thrown = 0f
        back.animateTo(0f, spec)
    }
}

/**
 * The scheme's slow spring without a bounce: a drawer is heavy. A spring ends
 * a hundredth short and jumps the rest, which on a page is 9 dp; this one
 * goes on until what is left is less than a pixel.
 */
@Composable
private fun drawerSpring(): SpringSpec<Float> {
    val slow = MaterialTheme.motionScheme.slowEffectsSpec<Float>() as SpringSpec<Float>
    return remember(slow) { spring(slow.dampingRatio, slow.stiffness, visibilityThreshold = 0.0003f) }
}

@Composable
fun rememberRise(open: Boolean = false): Rise = remember { Rise(if (open) 1f else 0f) }

/**
 * A drawer from the bottom, as tall as its content or, when [full], as the
 * screen. It goes down with a finger or the back gesture, stretches a little
 * past its top, all of a piece, and leaves without a bounce. It is composed only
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
    val spring = drawerSpring()
    LaunchedEffect(rise, visible) { rise.settle(if (visible) 1f else 0f, spring) }
    val shows by remember(rise) { derivedStateOf { rise.depth > 0f } }
    if (!visible && !shows) return

    val leave by rememberUpdatedState(onLeave)
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    RiseBackHandler(rise, visible, spring) { leave() }

    val pull = remember(rise, density, haptics, spring, visible) {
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
                rise.letGo(available.y, density, scope, spring) { leave() }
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
                    onDragStopped = { velocity -> rise.letGo(velocity, density, scope, spring) { leave() } },
                )
                .padding(bottom = STRETCH),
            content = content,
        )
    }
}

/**
 * Follows the system's back gesture into [rise]: [onBack] when it is let go,
 * and back to where it was when it is called off.
 */
@Composable
private fun RiseBackHandler(rise: Rise, enabled: Boolean, spec: SpringSpec<Float>, onBack: () -> Unit) {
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
                rise.followBack(event.progress, speed)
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
 * focus. The ground is drawn outside this, so no edge ever shows.
 */
fun Modifier.recedes(depth: () -> Float): Modifier = graphicsLayer {
    val far = depth().coerceIn(0f, 1f)
    scaleX = 1 - DEPTH_SCALE * far
    scaleY = 1 - DEPTH_SCALE * far
    val radius = 20.dp.toPx() * far
    renderEffect = if (radius < 0.5f) null else BlurEffect(radius, radius, TileMode.Decal)
}
