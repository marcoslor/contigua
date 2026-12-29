package app.contigua.ui.theme

import android.animation.ValueAnimator
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.GenericShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.toRect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.contigua.R
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The look both apps share (docs/design/one-look.md): one flat colour and one
 * ink per state, the same in light and in dark, and the same as the Mac's
 * `CoLook`. The state is always written too, never told by colour alone.
 */
enum class CoLook(val ground: Color, val ink: Color, val headline: FontWeight) {
    CONNECTED(Color(0xFF2A2BEB), Color(0xFFFFC4E9), FontWeight.ExtraBold),
    LOOKING(Color(0xFFBFE4FF), Color(0xFFA3190B), FontWeight.Medium),
    NEEDS_YOU(Color(0xFFFFD83D), Color(0xFF7B0F3A), FontWeight.Bold),
    PAUSED(Color(0xFFFFB5E1), Color(0xFF2420C4), FontWeight.Normal),
    ;

    /** Dark ink stands on a light ground: what the system bars' icons need. */
    val groundIsLight: Boolean get() = this != CONNECTED
}

/** Roboto Flex at its widest, one file with the weights 300 to 800 (SIL OFL, `res/raw`). */
@OptIn(ExperimentalTextApi::class)
val WideFamily: FontFamily = FontFamily(
    listOf(FontWeight.Light, FontWeight.Normal, FontWeight.Medium, FontWeight.Bold, FontWeight.ExtraBold).map {
        Font(
            R.font.roboto_flex_wide,
            weight = it,
            variationSettings = FontVariation.Settings(FontVariation.weight(it.weight)),
        )
    },
)

private const val SHAPE_POINTS = 120

/** The expressive shapes: circles whose radius swells [lobes] times. A plain circle is at rest. */
enum class CoShape(private val lobes: Int, private val depth: Float) {
    CIRCLE(0, 0f),
    COOKIE(9, 0.06f),
    CLOVER(4, 0.17f),
    BURST(10, 0.1f),
    FLOWER(8, 0.12f),
    PUFF(6, 0.11f),
    ;

    /** What this shape turns into under a finger. */
    val pressed: CoShape
        get() = when (this) {
            CIRCLE, COOKIE, BURST -> PUFF
            CLOVER -> FLOWER
            FLOWER -> CLOVER
            PUFF -> BURST
        }

    /**
     * The outline at [life] 0 (a circle) to 1 (the full shape), its lobes moved
     * on by [turn] radians. As [press] goes from 0 to 1 it becomes [into],
     * whose own lobes stand at [spin].
     */
    fun at(
        life: Float,
        turn: Float = 0f,
        press: Float = 0f,
        into: CoShape = pressed,
        spin: Float = 0f,
    ): Shape = GenericShape { size, _ ->
        outline(size.width / 2, size.height / 2, size.minDimension / 2, life, turn, press, into, spin)
    }

    /** The outline around [x], [y], for a canvas; the rest as in [at]. */
    fun path(x: Float, y: Float, radius: Float, life: Float, turn: Float, press: Float = 0f): Path =
        Path().apply { outline(x, y, radius, life, turn, press, pressed, turn) }

    private fun Path.outline(
        x: Float, y: Float, radius: Float, life: Float, turn: Float, press: Float, into: CoShape, spin: Float,
    ) {
        val swell = depth * life * (1 - press).coerceIn(0f, 1f)
        val other = into.depth * press.coerceIn(0f, 1.4f)
        for (index in 0 until SHAPE_POINTS) {
            val angle = index * 2 * PI.toFloat() / SHAPE_POINTS
            val r = radius * (1 - swell + swell * cos(lobes * (angle - turn)) - other + other * cos(into.lobes * (angle - spin)))
            if (index == 0) moveTo(x + r * cos(angle), y + r * sin(angle)) else lineTo(x + r * cos(angle), y + r * sin(angle))
        }
        close()
    }

    companion object {
        /** A pairing code's digit wears the same shape here and on the Mac (`CoShape.of`). */
        fun of(digit: Char): CoShape = entries[(digit - '0').mod(entries.size)]
    }
}

/** A pill whose edge gathers into scallops, the O's own, as [press] goes from 0 to 1. */
class ScallopedPill(private val press: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val radius = size.minDimension / 2
        if (abs(press) < 0.01f) return Outline.Rounded(RoundRect(size.toRect(), CornerRadius(radius)))
        val straight = size.width - 2 * radius
        val round = PI.toFloat() * radius
        val around = 2 * (straight + round)
        val waves = (around / with(density) { 28.dp.toPx() }).roundToInt().coerceAtLeast(8)
        val swell = with(density) { 2.dp.toPx() } * press.coerceIn(-0.5f, 1.5f)
        // They run on a little as they grow, so a press looks like a turn.
        val run = press * PI.toFloat() / 2
        val points = waves * 10
        val path = Path()
        for (index in 0 until points) {
            val along = around * index / points
            // The pill's edge at [along], clockwise from the top left, and the way out from it.
            val (at, out) = when {
                along < straight -> Offset(radius + along, 0f) to Offset(0f, -1f)
                along < straight + round -> {
                    val angle = (along - straight) / radius - PI.toFloat() / 2
                    val way = Offset(cos(angle), sin(angle))
                    Offset(size.width - radius, radius) + way * radius to way
                }
                along < 2 * straight + round -> Offset(size.width - radius - (along - straight - round), size.height) to Offset(0f, 1f)
                else -> {
                    val angle = (along - 2 * straight - round) / radius + PI.toFloat() / 2
                    val way = Offset(cos(angle), sin(angle))
                    Offset(radius, radius) + way * radius to way
                }
            }
            val point = at + out * (swell * (cos(2 * PI.toFloat() * waves * index / points - run) - 1))
            if (index == 0) path.moveTo(point.x, point.y) else path.lineTo(point.x, point.y)
        }
        path.close()
        return Outline.Generic(path)
    }
}

/** Where the phone's O sits beside the Mac's C (docs/DESIGN.md §3). */
enum class CoMarkState { JOINED, APART, GONE }

// The mark's own units, y down; the same numbers as the Mac's `CoMark`.
private const val MARK_LEFT = 11f
private const val MARK_TOP = 22f
private const val MARK_WIDTH = 108f
private const val MARK_HEIGHT = 58f
private const val MARK_STROKE = 12f
private const val APART_X = 29f
private const val APART_Y = -13f

private val macLine: Path by lazy {
    PathParser().parsePathString("M49,33.5A20.5,20.5 0 1 0 36,71H69").toPath()
}

private val phoneLine: Path by lazy { phoneLine(0f, 0f) }

/** The O: eight lobes at rest, five deeper ones, standing at [spin], when squeezed. */
private fun phoneLine(squeeze: Float, spin: Float) = Path().apply {
    for (index in 0 until SHAPE_POINTS) {
        val angle = index * 2 * PI.toFloat() / SHAPE_POINTS
        val r = 14f * (1 + 0.1f * (1 - squeeze) * cos(8 * angle) + 0.15f * squeeze * cos(5 * (angle - spin)))
        val x = 69f + r * cos(angle)
        val y = 57f + r * sin(angle)
        if (index == 0) moveTo(x, y) else lineTo(x, y)
    }
    close()
}

/** An angle that goes slowly round while [held], and stays where it got to: what makes a held shape squiggle. */
@Composable
fun rememberSpin(held: Boolean): State<Float> {
    val spin = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(held) {
        if (!held) return@LaunchedEffect
        val from = spin.floatValue
        animate(from, from + 2 * PI.toFloat(), animationSpec = infiniteRepeatable(tween(4_000, easing = LinearEasing))) { value, _ ->
            spin.floatValue = value
        }
    }
    return spin
}

/** How far from its place, in the mark's units, the O comes free of the C, and how near it goes back in. */
private const val SNAP = 16f

/** Joined, the C holds on: the O gives this much of the finger's way. */
private const val HOLD = 0.4f

/**
 * The mark, the C at the left edge so it stays put while the O moves. The O
 * drifts towards the C while [looking]. The words beside it say the same, so
 * it carries no description of its own. [parts] pulls a joined O away by hand,
 * 0 to 1, while the person is being asked whether to part.
 *
 * The O is a thing to touch (PHONE-34): it gives under a finger, follows it,
 * and springs back. Pulled far enough off the C it comes free, [onPulledOff];
 * brought back to it, it goes in, [onPutBack]. Buttons beside it do the same,
 * so a screen reader misses nothing.
 */
@Composable
fun CoMark(
    state: CoMarkState,
    ink: Color,
    height: Dp,
    looking: Boolean,
    modifier: Modifier = Modifier,
    parts: () -> Float = { 0f },
    onPulledOff: (() -> Unit)? = null,
    onPutBack: (() -> Unit)? = null,
) {
    val spec = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val apart by animateFloatAsState(if (state == CoMarkState.JOINED) 0f else 1f, spec, label = "markApart")
    val there by animateFloatAsState(
        if (state == CoMarkState.GONE) 0f else 1f,
        MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "markThere",
    )
    val drift = if (looking && state == CoMarkState.APART) {
        rememberInfiniteTransition(label = "markDrift").animateFloat(
            initialValue = 0f,
            targetValue = 0.5f,
            animationSpec = infiniteRepeatable(tween(900, easing = FastOutSlowInEasing), RepeatMode.Reverse),
            label = "markDrift",
        ).value
    } else {
        0f
    }

    val feeling = LocalHand.current
    val scope = rememberCoroutineScope()
    val springs = MaterialTheme.motionScheme.fastSpatialSpec<Offset>()
    val hand = remember { Animatable(Offset.Zero, Offset.VectorConverter) }
    var finger by remember { mutableStateOf<Offset?>(null) }
    val squeeze by animateFloatAsState(
        if (finger != null) 1f else 0f,
        MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "markSqueeze",
    )
    val spin by rememberSpin(finger != null)
    val current by rememberUpdatedState(state)
    val pulledOff by rememberUpdatedState(onPulledOff)
    val putBack by rememberUpdatedState(onPutBack)
    val touch = Modifier.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown()
            if (current == CoMarkState.GONE) return@awaitEachGesture
            val unit = size.height / MARK_HEIGHT
            var way = Offset.Zero
            var done = false
            finger = Offset.Zero
            feeling.feels(Feel.PRESS)
            val ribs = Ribs(3f)
            try {
                drag(down.id) { change ->
                    val by = change.positionChange() / unit
                    way += by
                    change.consume()
                    if (done) return@drag
                    val joined = current == CoMarkState.JOINED
                    finger = if (joined) way * HOLD else way
                    // Held in the C it strains, more the further it is pulled.
                    if (ribs.passes(by.getDistance())) {
                        feeling.feels(Feel.RIB, if (joined) (way.getDistance() * HOLD / SNAP).coerceIn(0.4f, 1f) else 0.6f)
                    }
                    if (joined && pulledOff != null && way.getDistance() * HOLD > SNAP) {
                        done = true
                        feeling.feels(Feel.FREED)
                        pulledOff?.invoke()
                    }
                }
                val home = Offset(APART_X, APART_Y)
                if (!done && current == CoMarkState.APART && putBack != null && (home + way).getDistance() < SNAP) {
                    feeling.feels(Feel.SNAP)
                    putBack?.invoke()
                } else if (!done) {
                    feeling.feels(Feel.RELEASE)
                }
            } finally {
                val from = finger ?: Offset.Zero
                scope.launch(start = CoroutineStart.UNDISPATCHED) {
                    hand.snapTo(from)
                    finger = null
                    hand.animateTo(Offset.Zero, springs)
                }
            }
        }
    }
    Canvas(modifier.height(height).aspectRatio(MARK_WIDTH / MARK_HEIGHT).then(touch).testTag("mark")) {
        val stroke = Stroke(MARK_STROKE, cap = StrokeCap.Round, join = StrokeJoin.Round)
        scale(size.height / MARK_HEIGHT, pivot = Offset.Zero) {
            translate(-MARK_LEFT, -MARK_TOP) {
                drawPath(macLine, ink, style = stroke)
                val away = maxOf(apart * (1 - drift), parts())
                val by = finger ?: hand.value
                translate(APART_X * away + by.x, APART_Y * away + by.y) {
                    // It turns a lobe as it is squeezed, and back as it is let go.
                    rotate(45f * squeeze, O_CENTRE) {
                        scale(1 - 0.12f * squeeze, O_CENTRE) {
                            val line = if (abs(squeeze) < 0.01f) phoneLine else phoneLine(squeeze, spin)
                            drawPath(line, ink, alpha = there, style = stroke)
                        }
                    }
                }
            }
        }
    }
}

private val O_CENTRE = Offset(69f, 57f)

private val macLength by lazy { PathMeasure().run { setPath(macLine, false); length } }

/**
 * The mark in its own units, from its top left: as much of the C as is [drawn],
 * and the O [away] from its place, [grown], turned [turn] degrees and squeezed.
 */
internal fun DrawScope.drawCo(ink: Color, drawn: Float, away: Offset, grown: Float, turn: Float, squeeze: Float) {
    translate(-MARK_LEFT, -MARK_TOP) {
        if (drawn > 0) {
            val dash = if (drawn < 1) PathEffect.dashPathEffect(floatArrayOf(macLength * drawn, macLength * 2)) else null
            drawPath(macLine, ink, style = Stroke(MARK_STROKE, cap = StrokeCap.Round, join = StrokeJoin.Round, pathEffect = dash))
        }
        translate(away.x, away.y) {
            rotate(turn, O_CENTRE) {
                scale(grown, O_CENTRE) {
                    val line = if (squeeze < 0.01f) phoneLine else phoneLine(squeeze, 0f)
                    drawPath(line, ink, style = Stroke(MARK_STROKE, join = StrokeJoin.Round))
                }
            }
        }
    }
}

/**
 * Nearly as wide as a phone and a prime: a small tile repeats often enough
 * for the eye to find it. The Mac's `CoGrainLayer` draws the same one.
 */
internal const val GRAIN_SIDE = 1009
private const val GRAIN_STRENGTH = 28

/** Light and dark specks from a fixed seed, so every screen and capture draws the same ones. */
internal fun grainPixels(): IntArray {
    var state = 0x436F_6E74_6967_7561L
    return IntArray(GRAIN_SIDE * GRAIN_SIDE) {
        state += -0x61c8_8646_80b5_83ebL
        var mixed = (state xor (state ushr 30)) * -0x40a7_b892_e31b_1a47L
        mixed = (mixed xor (mixed ushr 27)) * -0x6b2f_b644_ecce_ee15L
        val value = ((mixed xor (mixed ushr 31)) and 0xFFFF).toFloat() / 0xFFFF
        val alpha = (abs(value - 0.5f) * 2 * GRAIN_STRENGTH).toInt()
        (alpha shl 24) or if (value > 0.5f) 0xFFFFFF else 0
    }
}

private val grainTile: ImageBitmap by lazy {
    android.graphics.Bitmap.createBitmap(grainPixels(), GRAIN_SIDE, GRAIN_SIDE, android.graphics.Bitmap.Config.ARGB_8888)
        .asImageBitmap()
}

/** Builds the grain off the main thread, so the first screen does not wait for it. */
fun warmGrain() {
    thread(name = "grain") { grainTile.prepareToDraw() }
}

/**
 * The state's flat colour under a fine grain. The grain jumps about eight times
 * a second while [moves] and the screen is in front, and holds still when the
 * phone's animations are off.
 */
@Composable
fun Modifier.coGround(look: CoLook, moves: Boolean): Modifier {
    val ground by animateColorAsState(look.ground, MaterialTheme.motionScheme.slowEffectsSpec(), label = "ground")
    return background(ground).coGrain(moves)
}

/** The grain alone, over what is before it and what it is put on. */
@Composable
fun Modifier.coGrain(moves: Boolean): Modifier {
    var frame by remember { mutableIntStateOf(0) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    if (moves) {
        LaunchedEffect(lifecycle) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                while (ValueAnimator.areAnimatorsEnabled()) {
                    delay(125)
                    frame += 1
                }
            }
        }
    }
    val specks = remember { ShaderBrush(ImageShader(grainTile, TileMode.Repeated, TileMode.Repeated)) }
    return drawBehind {
        // Long strides, so it jumps and never seems to scroll.
        val x = (frame * 617L % GRAIN_SIDE).toFloat()
        val y = (frame * 383L % GRAIN_SIDE).toFloat()
        translate(-x, -y) { drawRect(specks, size = Size(size.width + GRAIN_SIDE, size.height + GRAIN_SIDE)) }
    }
}
