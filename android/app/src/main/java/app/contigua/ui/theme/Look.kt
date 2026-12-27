package app.contigua.ui.theme

import android.animation.ValueAnimator
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.GenericShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.contigua.R
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlinx.coroutines.delay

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

    /** The outline at [life] 0 (a circle) to 1 (the full shape). */
    fun at(life: Float): Shape = GenericShape { size, _ ->
        val radius = size.minDimension / 2
        val swell = depth * life
        for (index in 0 until SHAPE_POINTS) {
            val angle = index * 2 * PI.toFloat() / SHAPE_POINTS
            val r = radius * (1 - swell + swell * cos(lobes * angle))
            val x = size.width / 2 + r * cos(angle)
            val y = size.height / 2 + r * sin(angle)
            if (index == 0) moveTo(x, y) else lineTo(x, y)
        }
        close()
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

private val phoneLine: Path by lazy {
    Path().apply {
        for (index in 0 until SHAPE_POINTS) {
            val angle = index * 2 * PI.toFloat() / SHAPE_POINTS
            val r = 14f * (1 + 0.1f * cos(8 * angle))
            val x = 69f + r * cos(angle)
            val y = 57f + r * sin(angle)
            if (index == 0) moveTo(x, y) else lineTo(x, y)
        }
        close()
    }
}

/**
 * The mark, the C at the left edge so it stays put while the O moves. The O
 * drifts towards the C while [looking]. The words beside it say the same, so
 * it carries no description of its own. [parts] pulls a joined O away by hand,
 * 0 to 1, while the person is being asked whether to part.
 */
@Composable
fun CoMark(state: CoMarkState, ink: Color, height: Dp, looking: Boolean, modifier: Modifier = Modifier, parts: () -> Float = { 0f }) {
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
    Canvas(modifier.height(height).aspectRatio(MARK_WIDTH / MARK_HEIGHT)) {
        val stroke = Stroke(MARK_STROKE, cap = StrokeCap.Round, join = StrokeJoin.Round)
        scale(size.height / MARK_HEIGHT, pivot = Offset.Zero) {
            translate(-MARK_LEFT, -MARK_TOP) {
                drawPath(macLine, ink, style = stroke)
                val away = maxOf(apart * (1 - drift), parts())
                translate(APART_X * away, APART_Y * away) {
                    drawPath(phoneLine, ink, alpha = there, style = stroke)
                }
            }
        }
    }
}

private const val GRAIN_SIDE = 200
private const val GRAIN_STRENGTH = 28

/** Light and dark specks from a fixed seed, so every screen and capture draws the same ones. */
private val grainTile: ImageBitmap by lazy {
    var state = 0x436F_6E74_6967_7561L
    val pixels = IntArray(GRAIN_SIDE * GRAIN_SIDE) {
        state = state * 6_364_136_223_846_793_005L + 1_442_695_040_888_963_407L
        val value = (state ushr 40 and 0xFFFF).toFloat() / 0xFFFF
        val alpha = (abs(value - 0.5f) * 2 * GRAIN_STRENGTH).toInt()
        (alpha shl 24) or if (value > 0.5f) 0xFFFFFF else 0
    }
    android.graphics.Bitmap.createBitmap(pixels, GRAIN_SIDE, GRAIN_SIDE, android.graphics.Bitmap.Config.ARGB_8888)
        .asImageBitmap()
}

/**
 * The state's flat colour under a fine grain. The grain jumps about eight times
 * a second while [moves] and the screen is in front, and holds still when the
 * phone's animations are off.
 */
@Composable
fun Modifier.coGround(look: CoLook, moves: Boolean): Modifier {
    val ground by animateColorAsState(look.ground, MaterialTheme.motionScheme.slowEffectsSpec(), label = "ground")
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
    return background(ground).drawBehind {
        // Two strides with no common factor with the tile, so it never seems to scroll.
        val x = (frame * 73 % GRAIN_SIDE).toFloat()
        val y = (frame * 127 % GRAIN_SIDE).toFloat()
        translate(-x, -y) { drawRect(specks, size = Size(size.width + GRAIN_SIDE, size.height + GRAIN_SIDE)) }
    }
}
