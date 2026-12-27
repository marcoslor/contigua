package app.contigua.ui.theme

import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.launch

/**
 * One thing that rises over the home: a question's sheet or a page. What is
 * behind it steps back by [depth], so a tap, a drag and the back gesture all
 * move both together (docs/DESIGN.md §2 Depth).
 */
@Stable
class Rise(open: Float = 0f) {
    /** How far it is up: 0 away, 1 all the way. */
    var open by mutableFloatStateOf(open)

    /** How far the back gesture has pulled, 0 to 1. */
    val back = Animatable(0f)

    /**
     * The one value everything reads: how much of what rises still shows. The
     * gesture lowers it all the way, so at its end the home is whole again.
     */
    val depth: Float get() = open * (1 - back.value)
}

private const val DEPTH_SCALE = 0.08f
private const val DIM = 0.32f

/**
 * Follows the system's back gesture into [rise]: [onBack] when it is let go,
 * and back to where it was when it is called off.
 */
@Composable
fun RiseBackHandler(rise: Rise, enabled: Boolean = true, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    PredictiveBackHandler(enabled) { events ->
        try {
            events.collect { event ->
                rise.back.snapTo(event.progress)
            }
            onBack()
        } catch (e: CancellationException) {
            // This coroutine is over; the way back needs one of its own.
            scope.launch { rise.back.animateTo(0f) }
            throw e
        }
    }
}

@Composable
fun rememberRise(open: Boolean = false): Rise = remember { Rise(if (open) 1f else 0f) }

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
