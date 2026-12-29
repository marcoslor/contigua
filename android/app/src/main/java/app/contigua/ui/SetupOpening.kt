package app.contigua.ui

import android.animation.ValueAnimator
import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.BoxWithConstraintsScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.traversalIndex
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import app.contigua.R
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.Feel
import app.contigua.ui.theme.LocalHand
import app.contigua.ui.theme.WideFamily
import app.contigua.ui.theme.coGrain
import app.contigua.ui.theme.feels

/** A frame that took longer moves the film no further: coming back to the app skips nothing. */
private const val LONGEST_FRAME = 0.05f

/** How big the name may get on a wide screen, in sp. */
private const val LARGEST_NAME = 72f

/** Seconds after Get started until the O has taken the stickers in. */
private const val STICKERS_GONE = 0.22f

/**
 * The first two pages (PHONE-35, docs/DESIGN.md §"The first run"): the opening,
 * then how to add a computer ([AddComputer]), which its blue screen shrinks into.
 * [Film] draws both from a time, and [Toys] moves what a finger can play with;
 * this keeps the time, the touch, and the words and button over the opening.
 */
@Composable
internal fun SetupOpening(pairing: Boolean, onStart: () -> Unit, onLater: () -> Unit, onOpenCamera: () -> Unit, modifier: Modifier = Modifier) {
    BoxWithConstraints(modifier.fillMaxSize().testTag("opening")) {
        val unit = minOf(maxWidth / FILM_WIDTH, maxHeight / FILM_LEAST_HEIGHT)
        OpeningAndMac(OpeningPlan(maxWidth / unit, maxHeight / unit), unit, pairing, onStart, onLater, onOpenCamera)
    }
}

@Composable
private fun BoxWithConstraintsScope.OpeningAndMac(
    plan: OpeningPlan, unit: Dp, pairing: Boolean, onStart: () -> Unit, onLater: () -> Unit, onOpenCamera: () -> Unit,
) {
    val still = remember { !ValueAnimator.areAnimatorsEnabled() }
    var seen by rememberSaveable { mutableStateOf(false) }
    var t by remember { mutableFloatStateOf(if (still || seen || pairing) OpeningFilm.DONE else 0f) }
    // Seconds since Get started; below zero before it.
    var go by remember { mutableFloatStateOf(if (pairing) MacFilm.SETTLED else -1f) }
    val toys = remember(plan) { Toys(plan, calm = still).also { if (t >= OpeningFilm.JOIN) it.settle() } }
    // The toys are plain numbers; this is what a frame of them looks like to Compose.
    var frame by remember { mutableIntStateOf(0) }
    // Touches, for a phone whose animations are off: nothing runs there between them.
    var touches by remember { mutableIntStateOf(0) }
    val hand = LocalHand.current

    fun play(seconds: Float) {
        val next = (t + seconds).coerceAtMost(OpeningFilm.DONE)
        OpeningFilm.SCORE.between(t, next).forEach(hand::feels)
        if (OpeningFilm.joins(t, next)) toys.burst()
        t = next
        toys.step(seconds).forEach { hand.feels(it.feel, it.strength) }
        frame++
    }

    fun goes(seconds: Float) {
        val next = go + seconds
        MacFilm.SCORE.between(go, next).forEach(hand::feels)
        go = next.coerceAtMost(MacFilm.SETTLED)
    }

    LaunchedEffect(toys, pairing, if (still) touches else 0) {
        if (pairing) return@LaunchedEffect
        var last = withFrameNanos { it }
        fun passes(now: Long) {
            play(((now - last) / 1e9f).coerceAtMost(LONGEST_FRAME))
            last = now
        }
        while (if (still) toys.busy else t < OpeningFilm.DONE) withFrameNanos(::passes)
        seen = true
        while (!still) withInfiniteAnimationFrameNanos(::passes)
    }
    LaunchedEffect(pairing) {
        if (!pairing) return@LaunchedEffect
        t = OpeningFilm.DONE
        if (still) {
            go = MacFilm.SETTLED
            return@LaunchedEffect
        }
        go = maxOf(go, 0f)
        var last = withFrameNanos { it }
        while (go < MacFilm.SETTLED) {
            val now = withFrameNanos { it }
            goes(((now - last) / 1e9f).coerceAtMost(LONGEST_FRAME))
            last = now
        }
    }

    val lightGround by remember { derivedStateOf { if (go >= 0) true else OpeningFilm.groundIsLight(t) } }
    SystemBarIcons(dark = lightGround)

    val measurer = rememberTextMeasurer()
    val carries = Carries.entries.map { stringResource(it.word) }.joinToString()
    val words = FilmWords("", "")
    // Get started keeps its touches, whatever floats over it.
    var button by remember { mutableStateOf(Rect.Zero) }
    val plays = Modifier.pointerInput(toys, pairing) {
        if (pairing) return@pointerInput
        val scale = unit.toPx()
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            if (t < OpeningFilm.JOIN) {
                // Impatient: straight to the click.
                t = OpeningFilm.JOIN - 0.001f
                down.consume()
                return@awaitEachGesture
            }
            if (t < OpeningFilm.BUTTON) down.consume()
            if (t >= OpeningFilm.BUTTON && down.position in button || !toys.down(down.position / scale)) return@awaitEachGesture
            down.consume()
            touches++
            hand.feels(Feel.PRESS)
            try {
                while (true) {
                    val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: break
                    toys.move(change.position / scale)
                    change.consume()
                    if (!change.pressed) break
                }
            } finally {
                toys.up()
                hand.feels(Feel.RELEASE)
            }
        }
    }
    val film = { on: DrawScope, draw: Film.() -> Unit ->
        val px = with(on) { unit.toPx() }
        on.scale(px, pivot = Offset.Zero) { Film(this, plan.width, plan.height, measurer, words).draw() }
    }
    Box(Modifier.matchParentSize().then(plays)) {
        Canvas(
            Modifier.matchParentSize().semantics {
                // Read after the words and the button; the stickers are only for the eye and the finger.
                if (!pairing) {
                    contentDescription = carries
                    traversalIndex = 1f
                }
            },
        ) {
            frame
            if (go < 0) film(this) { opening(t, toys) }
        }
        // The film paints its own ground, so the grain lies over it.
        val leaves by remember { derivedStateOf { go >= 0 } }
        if (!leaves) Box(Modifier.matchParentSize().coGrain(moves = true))
        // Poster type: it is big enough already for a person who asks for larger.
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale.coerceAtMost(1.3f))) {
            val opened by remember { derivedStateOf { go < MacFilm.WORDS_GONE } }
            if (opened) {
                Column(
                    Modifier
                        .align(Alignment.BottomStart)
                        .fillMaxWidth()
                        .safeDrawingPadding()
                        .padding(horizontal = screenInset())
                        .padding(bottom = 16.dp)
                        .graphicsLayer { alpha = 1 - prog(go, 0f, MacFilm.WORDS_GONE) },
                ) {
                    Name(this@OpeningAndMac.maxWidth - screenInset() * 2) { prog(t, OpeningFilm.WORDS, OpeningFilm.WORDS + 0.36f) }
                    RisingWords(stringResource(R.string.setup_welcome), CoLook.CONNECTED.ink, FontWeight.Medium, 27f) { line ->
                        prog(t, OpeningFilm.WORDS + 0.12f + line * 0.08f, OpeningFilm.WORDS + 0.44f + line * 0.08f)
                    }
                    Box(
                        Modifier
                            .padding(top = 24.dp)
                            .onGloballyPositioned { button = it.boundsInRoot() }
                            .graphicsLayer { alpha = easeInOut(prog(t, OpeningFilm.BUTTON, OpeningFilm.DONE)) },
                    ) {
                        CoButton(stringResource(R.string.setup_get_started), CoLook.CONNECTED, onClick = onStart)
                    }
                }
            }
            if (leaves) {
                val arrived by remember { derivedStateOf { go >= MacFilm.SETTLED } }
                var here by remember { mutableStateOf(Offset.Zero) }
                var dock by remember { mutableStateOf<Pair<Offset, Float>?>(null) }
                Box(Modifier.matchParentSize().background(CoLook.LOOKING.ground).onGloballyPositioned { here = it.positionInRoot() }) {
                    CompositionLocalProvider(LocalContentColor provides CoLook.LOOKING.ink) {
                        AddComputer(
                            plays = arrived, onOpenCamera, onLater = onLater, go = { go },
                            onDock = { at, size -> dock = at to size },
                        ) {
                            if (!arrived) Canvas(Modifier.matchParentSize()) {
                                val px = unit.toPx()
                                val (at, size) = dock ?: return@Canvas
                                film(this) { arrives(go, (at - here) / px, size / px) }
                            }
                        }
                    }
                }
            }
        }
        // Over the words: a sticker thrown at them passes in front.
        Canvas(Modifier.matchParentSize()) {
            frame
            if (go < STICKERS_GONE) film(this) { stickers(toys, gone = easeIn(prog(go, 0f, STICKERS_GONE))) }
        }
    }
}

/** The app's name, as wide as the page. */
@Composable
private fun Name(room: Dp, risen: () -> Float) {
    val name = stringResource(R.string.app_name)
    val style = risingStyle(CoLook.CONNECTED.headline, 50f)
    val measurer = rememberTextMeasurer()
    val roomPx = with(LocalDensity.current) { room.toPx() }
    val size = remember(name, roomPx, measurer) {
        (50f * 0.99f * roomPx / measurer.measure(name, style).size.width).coerceAtMost(LARGEST_NAME)
    }
    RisingWords(name, CoLook.CONNECTED.ink, CoLook.CONNECTED.headline, size, Modifier.semantics { heading() }) { risen() }
}

private fun risingStyle(weight: FontWeight, size: Float) = TextStyle(
    fontFamily = WideFamily,
    fontWeight = weight,
    fontSize = size.sp,
    lineHeight = (size * 1.18f).sp,
    letterSpacing = (-0.01f).em,
)

/** Words whose lines rise into place, each out of its own foot. */
@Composable
internal fun RisingWords(
    text: String, ink: Color, weight: FontWeight, size: Float, modifier: Modifier = Modifier, risen: (line: Int) -> Float,
) {
    var laid by remember { mutableStateOf<TextLayoutResult?>(null) }
    Text(
        text,
        style = risingStyle(weight, size),
        color = ink,
        onTextLayout = { laid = it },
        modifier = modifier.drawWithContent {
            val lines = laid ?: return@drawWithContent
            for (line in 0 until lines.lineCount) {
                val p = easeOut(risen(line))
                if (p <= 0f) continue
                val top = lines.getLineTop(line)
                val bottom = lines.getLineBottom(line)
                clipRect(top = top, bottom = bottom) {
                    translate(top = (bottom - top) * (1 - p)) {
                        clipRect(top = top, bottom = bottom) { this@drawWithContent.drawContent() }
                    }
                }
            }
        },
    )
}
