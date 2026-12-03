package app.contigua.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.contigua.R
import app.contigua.app.PairingCountdown
import app.contigua.app.formatPairingCode
import app.contigua.ui.theme.pairingCodeStyle
import kotlinx.coroutines.delay

/**
 * In-app pairing prompt (docs/UX.md 3, docs/DESIGN.md §2 Pairing prompt). Shown
 * whenever a prompt is pending while the app is in the foreground; the
 * notification carries the same code with Allow/Deny actions.
 *
 * A floating card with 16 dp side margins and 16 dp above the navigation-bar
 * inset, rounded on all corners. It floats over the scrim; Deny/Allow keep the
 * AlertDialog's end-aligned button row.
 */
@Composable
fun PairingDialog(
    pending: PendingPairingUi,
    onAnswer: (Boolean) -> Unit,
    /** PAIR-6: the phone's notifications are off, so this card is the only prompt. */
    notificationsOff: Boolean = false,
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
    val spokenCode = stringResource(R.string.pairing_code_a11y, PairingCountdown.spokenDigits(pending.code))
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
                shape = MaterialTheme.shapes.extraLarge,
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                tonalElevation = 6.dp,
                shadowElevation = 6.dp,
            ) {
                Column(Modifier.padding(24.dp)) {
                    Icon(
                        painter = painterResource(R.drawable.ic_link),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.secondary,
                    )
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = stringResource(R.string.pairing_title, pending.macName),
                        style = MaterialTheme.typography.headlineSmall,
                    )
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = formatPairingCode(pending.code),
                        style = pairingCodeStyle(),
                        color = MaterialTheme.colorScheme.primary,
                        // PAIR-6: TalkBack reads "Pairing code 4 8 2 9 1 3", digit
                        // by digit, and announces it when the card appears.
                        modifier = Modifier
                            .testTag("pairingCode")
                            .semantics {
                                contentDescription = spokenCode
                                liveRegion = LiveRegionMode.Polite
                            },
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = stringResource(R.string.pairing_hint),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (expiresAt != null) {
                        Spacer(Modifier.height(4.dp))
                        // Words and digits, never colour alone (PHONE-15).
                        Text(
                            text = stringResource(
                                R.string.pairing_expires_in,
                                PairingCountdown.remaining(now, expiresAt),
                            ),
                            style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("pairingExpires"),
                        )
                    }
                    if (notificationsOff) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = stringResource(R.string.pairing_notify_off_hint),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.height(24.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.End,
                    ) {
                        TextButton(onClick = { onAnswer(false) }, shapes = ButtonDefaults.shapes()) {
                            Text(stringResource(R.string.deny))
                        }
                        Spacer(Modifier.width(8.dp))
                        TextButton(onClick = { onAnswer(true) }, shapes = ButtonDefaults.shapes()) {
                            Text(stringResource(R.string.allow))
                        }
                    }
                }
            }
        }
    }
}
