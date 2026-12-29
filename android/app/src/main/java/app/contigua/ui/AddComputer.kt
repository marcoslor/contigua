package app.contigua.ui

import android.animation.ValueAnimator
import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contigua.BuildConfig
import app.contigua.R
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.LocalHand
import app.contigua.ui.theme.clicks
import app.contigua.ui.theme.coGrain
import app.contigua.ui.theme.feels

/** A frame that took longer moves the pictures no further. */
private const val LONGEST = 0.05f

/** The room the words and the button take from a phone's height; the two pictures share the rest. */
private val WORDS_ROOM = 372.dp

/**
 * How a computer is added, in Your Computers and in setup (PHONE-35, PHONE-37): a picture for each way, a Mac and a browser.
 * [plays] is false while the page is on its way out or something is over it. Setup brings it in: [go] is [MacFilm]'s time,
 * [onDock] hears where the Mac's Dock icon goes, on the screen, and how large a film unit is there, and [over] draws on top.
 */
@Composable
internal fun AddComputer(
    plays: Boolean,
    onOpenCamera: () -> Unit,
    onBack: (() -> Unit)? = null,
    onLater: (() -> Unit)? = null,
    go: () -> Float = { MacFilm.SETTLED },
    onDock: (at: Offset, unit: Float) -> Unit = { _, _ -> },
    over: @Composable BoxScope.() -> Unit = {},
) {
    val look = CoLook.LOOKING
    val still = remember { !ValueAnimator.areAnimatorsEnabled() }
    // Read only while drawing.
    var t by remember { mutableFloatStateOf(0f) }
    val hand = LocalHand.current
    LaunchedEffect(plays) {
        if (!plays || still) return@LaunchedEffect
        var last = withFrameNanos { it }
        while (true) {
            withInfiniteAnimationFrameNanos { now ->
                val next = t + ((now - last) / 1e9f).coerceAtMost(LONGEST)
                last = now
                AddFilm.SCORE.between(t, next).forEach(hand::feels)
                t = AddFilm.wrap(next)
            }
        }
    }
    val words = FilmWords(
        stringResource(R.string.setup_mac_find), stringResource(R.string.setup_mac_found),
        BuildConfig.PAGE_HOST, stringResource(R.string.status_connected),
    )
    Box(Modifier.fillMaxSize()) {
        BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
            val inset = screenInset()
            val wide = maxWidth >= 600.dp
            val room = if (wide) maxWidth / 2 - inset else maxWidth
            val tall = if (wide) maxHeight - WORDS_ROOM / 2 else (maxHeight - WORDS_ROOM) / 2
            // As wide as the screen where there is the height, so nothing is cut that comes from its edge.
            val unit = minOf(room / FILM_WIDTH, tall / Film.PICTURE_HEIGHT).coerceIn(0.5.dp, 1.3.dp)
            // In setup the computers rise as the blue screen shrinks, and the words follow.
            val low = { (1 - easeOut(prog(go(), 0.2f, 0.6f))) * 420 }
            val said = Modifier.graphicsLayer { alpha = prog(go(), 0.7f, 1f) }
            val density = LocalDensity.current
            val mac = @Composable { modifier: Modifier ->
                Way(stringResource(R.string.home_add_mac), stringResource(R.string.home_add_mac_how), inset, said, modifier) {
                    val dock = Modifier.onGloballyPositioned {
                        val px = with(density) { unit.toPx() }
                        onDock(it.positionInRoot() + Film.dockIcon(it.size.width / px) * px, px)
                    }
                    Picture(unit, words, low, dock) {
                        mac(if (go() < MacFilm.SETTLED) -1f else if (still) AddFilm.STILL_MAC else AddFilm.mac(t))
                    }
                }
            }
            val browser = @Composable { modifier: Modifier ->
                Way(stringResource(R.string.home_add_browser), stringResource(R.string.home_add_browser_how, BuildConfig.PAGE_HOST), inset, said, modifier) {
                    Picture(unit, words, low) { browser(if (still) AddFilm.STILL_BROWSER else AddFilm.browser(t)) }
                }
            }
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).heightIn(min = maxHeight).padding(bottom = 16.dp),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Column {
                    Box(Modifier.height(if (onBack == null) 32.dp else 64.dp).padding(horizontal = inset - 12.dp), contentAlignment = Alignment.CenterStart) {
                        if (onBack != null) {
                            IconButton(onClick = onBack, modifier = Modifier.clicks()) {
                                Icon(painterResource(R.drawable.ic_back), stringResource(R.string.home_back))
                            }
                        }
                    }
                    val title = stringResource(R.string.home_add)
                    Box(Modifier.padding(horizontal = inset)) {
                        RisingWords(title, look.ink, look.headline, 32f, Modifier.semantics { heading() }) { line ->
                            prog(go(), 0.6f + line * 0.08f, 0.95f + line * 0.08f)
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                    if (wide) {
                        Row(verticalAlignment = Alignment.Top) {
                            mac(Modifier.weight(1f))
                            browser(Modifier.weight(1f))
                        }
                    } else {
                        mac(Modifier)
                        Spacer(Modifier.height(16.dp))
                        browser(Modifier)
                    }
                }
                Row(said.padding(horizontal = inset).padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (onLater != null) CoButton(stringResource(R.string.setup_later), look, Modifier.weight(1f), outlined = true, onClick = onLater)
                    CoButton(stringResource(R.string.home_add_camera), look, Modifier.weight(1f), onClick = onOpenCamera)
                }
            }
        }
        over()
        // Over the pictures too; it takes no touches.
        Box(Modifier.matchParentSize().coGrain(moves = plays))
    }
}

@Composable
private fun Way(name: String, how: String, inset: Dp, words: Modifier, modifier: Modifier, picture: @Composable () -> Unit) {
    Column(modifier) {
        picture()
        Column(words.padding(horizontal = inset).semantics(mergeDescendants = true) {}) {
            Text(name, style = headlineStyle("", CoLook.NEEDS_YOU.headline).copy(fontSize = 20.sp, lineHeight = 26.sp))
            Text(how, style = MaterialTheme.typography.bodyLarge)
        }
    }
}

/** One picture, [unit] to a film unit, in the middle of all the width there is. For the eye only: the words say it. */
@Composable
private fun Picture(unit: Dp, words: FilmWords, low: () -> Float, modifier: Modifier = Modifier, draw: Film.() -> Unit) {
    val measurer = rememberTextMeasurer()
    Canvas(modifier.fillMaxWidth().height(unit * Film.PICTURE_HEIGHT)) {
        val px = unit.toPx()
        scale(px, pivot = Offset.Zero) {
            translate(top = low()) { Film(this, this@Canvas.size.width / px, FILM_LEAST_HEIGHT, measurer, words).draw() }
        }
    }
}
