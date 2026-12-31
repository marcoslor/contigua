package app.contigua.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.contigua.R
import app.contigua.app.PairingCountdown
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoShape
import app.contigua.ui.theme.WideFamily
import kotlinx.coroutines.delay

/**
 * In-app pairing prompt (PHONE-8, docs/DESIGN.md §2 Pairing prompt). Shown
 * whenever a prompt is pending while the app is in the foreground; the
 * notification carries the same code with Allow/Deny actions.
 *
 * A floating card with 16 dp side margins and 16 dp above the navigation-bar
 * inset, rounded on all corners, in the colours of being in touch.
 */
@Composable
fun PairingDialog(
    pending: PendingPairingUi,
    onAnswer: (Boolean) -> Unit,
    // Test seam: the real insets come from the window; tests pass a fake one.
    navigationBars: WindowInsets = WindowInsets.navigationBars,
    // Test seam: the countdown's clock; tests pass a fixed one.
    clock: () -> Long = System::currentTimeMillis,
) {
    // PHONE-8: the time left ticks once a second, only while a deadline is known.
    var now by remember { mutableLongStateOf(clock()) }
    val expiresAt = pending.expiresAtMs
    if (expiresAt != null) {
        LaunchedEffect(expiresAt) {
            while (now < expiresAt) {
                // Wake when the whole-second value next changes (1..1000 ms).
                delay((expiresAt - now - 1) % 1_000L + 1)
                now = clock()
            }
        }
    }
    val look = CoLook.CONNECTED
    Dialog(
        // The code stays up until Allow/Deny; dismissing would lose the prompt
        // that the notification is still offering to answer.
        onDismissRequest = {},
        // We place the card ourselves: the platform's dialog window inherits the
        // activity theme here and on API 36 edge-to-edge it lands under the
        // gesture bar. A full-screen window plus our own bottom alignment keeps
        // the same card on every OEM and nav mode.
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false,
        ),
    ) {
        Box(Modifier.fillMaxSize()) {
            Surface(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .windowInsetsPadding(navigationBars)
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 16.dp)
                    .fillMaxWidth()
                    .testTag("pairingCard"),
                shape = RoundedCornerShape(32.dp),
                color = look.ink,
                contentColor = look.ground,
            ) {
                Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp)) {
                    val title = stringResource(R.string.pairing_title, pending.macName)
                    Text(
                        text = title,
                        style = headlineStyle(title, FontWeight.Bold).copy(fontSize = 28.sp, lineHeight = 32.sp),
                        modifier = Modifier.semantics { heading() },
                    )
                    Spacer(Modifier.height(20.dp))
                    PairingCode(pending.code, look)
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = stringResource(R.string.pairing_hint),
                        style = MaterialTheme.typography.titleMedium,
                    )
                    if (expiresAt != null) {
                        Spacer(Modifier.height(4.dp))
                        // Words and digits, never colour alone (PHONE-15).
                        Text(
                            text = stringResource(
                                R.string.pairing_expires_in,
                                PairingCountdown.remaining(now, expiresAt),
                            ),
                            style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                            modifier = Modifier.testTag("pairingExpires"),
                        )
                    }
                    Spacer(Modifier.height(24.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        CoButton(
                            stringResource(R.string.deny),
                            look,
                            modifier = Modifier.weight(1f),
                            onInk = true,
                            outlined = true,
                        ) { onAnswer(false) }
                        CoButton(
                            stringResource(R.string.allow),
                            look,
                            modifier = Modifier.weight(1f),
                            onInk = true,
                        ) { onAnswer(true) }
                    }
                }
            }
        }
    }
}

/**
 * The code, three and three, each digit in the shape that is its own on both
 * screens: the digits are the check, and the shapes make a wrong one stand out.
 * They move in turn, the same on every screen ([PairingMoves]).
 */
@Composable
private fun PairingCode(code: String, look: CoLook) {
    val spoken = stringResource(R.string.pairing_code_a11y, PairingCountdown.spokenDigits(code))
    // Held at its end, where every digit stands still, when animations are off.
    val clock = rememberInfiniteTransition(label = "pairingCode").animateFloat(
        initialValue = 0f,
        targetValue = PairingMoves.CYCLE_MS.toFloat(),
        animationSpec = infiniteRepeatable(tween(PairingMoves.CYCLE_MS, easing = LinearEasing)),
        label = "pairingCode",
    )
    Row(
        // PAIR-6: TalkBack reads "Pairing code 4 8 2 9 1 3", digit by digit,
        // and announces it when the card appears.
        modifier = Modifier.fillMaxWidth().clearAndSetSemantics {
            testTag = "pairingCode"
            contentDescription = spoken
            liveRegion = LiveRegionMode.Polite
        },
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        code.forEachIndexed { index, digit ->
            if (index == code.length / 2) Spacer(Modifier.width(8.dp))
            PairingDigit(digit, index, look, clock, Modifier.weight(1f))
        }
    }
}

/** A digit whose small circle grows into its shape as the card arrives, and then moves in that shape's way. */
@Composable
private fun PairingDigit(digit: Char, index: Int, look: CoLook, clock: State<Float>, modifier: Modifier) {
    val shape = CoShape.of(digit)
    val life = remember { Animatable(0f) }
    val spring = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    LaunchedEffect(Unit) {
        delay(PairingMoves.ARRIVE_STEP_MS * index)
        life.animateTo(1f, spring)
    }
    // Sized with its shape, not with the font scale: large print must not spill over.
    val print = with(LocalDensity.current) { 26.dp.toSp() }
    Box(
        // Read while drawing: a move never recomposes the card.
        modifier.aspectRatio(1f).graphicsLayer {
            val pose = PairingMoves.pose(shape, index, clock.value)
            val grown = PairingMoves.ARRIVE_SCALE + (1 - PairingMoves.ARRIVE_SCALE) * life.value
            translationX = pose.x * size.width
            translationY = pose.y * size.height
            scaleX = pose.scaleX * grown
            scaleY = pose.scaleY * grown
        }.drawBehind {
            val turn = Math.toRadians(PairingMoves.pose(shape, index, clock.value).turn.toDouble()).toFloat()
            drawPath(shape.path(center.x, center.y, size.minDimension / 2, life.value.coerceIn(0f, 1.5f), turn), look.ground)
        },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            digit.toString(),
            style = TextStyle(fontFamily = WideFamily, fontWeight = FontWeight.Bold, fontSize = print, lineHeight = print),
            color = look.ink,
        )
    }
}
