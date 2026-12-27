package app.contigua.ui.theme

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.VectorConverter
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitTouchSlopOrCancellation
import androidx.compose.foundation.gestures.drag
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch

/** How far a message is dragged, or how fast it is flicked, to be sent away. */
private val AWAY = 48.dp
private val AWAY_SPEED = 600.dp

/** Upwards there is nowhere to send it: it gives this much of the finger's way. */
private const val UP_GIVES = 0.15f

/**
 * A message a finger can send away, down or to either side (PHONE-28). It
 * follows the finger, fades as it goes, and comes back from a short drag.
 */
@Composable
fun Modifier.flicksAway(onAway: () -> Unit): Modifier {
    val scope = rememberCoroutineScope()
    val away by rememberUpdatedState(onAway)
    val spring = MaterialTheme.motionScheme.defaultEffectsSpec<Offset>()
    val rest = remember { Animatable(Offset.Zero, Offset.VectorConverter) }
    var held by remember { mutableStateOf<Offset?>(null) }
    return pointerInput(spring) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            var at = Offset.Zero
            val speed = VelocityTracker()
            val start = awaitTouchSlopOrCancellation(down.id) { change, over ->
                change.consume()
                at = over
            } ?: return@awaitEachGesture
            // One way at a time: down and up, or to the sides.
            val sideways = abs(at.x) > abs(at.y)
            fun place() = when {
                sideways -> Offset(at.x, 0f)
                at.y < 0 -> Offset(0f, at.y * UP_GIVES)
                else -> Offset(0f, at.y)
            }
            held = place()
            val lifted = drag(start.id) { change ->
                at += change.positionChange()
                speed.addPosition(change.uptimeMillis, change.position)
                change.consume()
                held = place()
            }
            val from = place()
            val velocity = speed.calculateVelocity().let { if (sideways) Offset(it.x, 0f) else Offset(0f, it.y) }
            val way = if (sideways) abs(from.x) else from.y
            val pace = if (sideways) velocity.x * (if (from.x < 0) -1 else 1) else velocity.y
            val leaves = lifted && (way > AWAY.toPx() && pace > -AWAY_SPEED.toPx() || pace > AWAY_SPEED.toPx())
            val exit = when {
                !leaves -> Offset.Zero
                sideways -> Offset(if (from.x < 0) -size.width * 1.2f else size.width * 1.2f, 0f)
                else -> Offset(0f, size.height * 2.5f)
            }
            scope.launch(start = CoroutineStart.UNDISPATCHED) {
                rest.snapTo(from)
                held = null
                rest.animateTo(exit, spring)
                if (leaves) away()
            }
        }
    }.graphicsLayer {
        val by = held ?: rest.value
        translationX = by.x
        translationY = by.y
        val gone = maxOf(abs(by.x) / size.width, by.y / (size.height * 2.5f))
        alpha = (1 - gone).coerceIn(0f, 1f)
    }
}
