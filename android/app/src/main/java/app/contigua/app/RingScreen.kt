package app.contigua.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.contigua.R

/**
 * The lock-screen face of `phone.ring` (docs/PROTOCOL.md "Ring", PHONE-14):
 * black, one headline, who asked, and one large Stop. It is deliberately its
 * own high-contrast surface rather than the system theme's: it is read at arm's
 * length over a lock screen, and a themed card could land on a light background
 * with a low-contrast button.
 *
 * [macName] is the Mac that asked, when the session could name it; null falls
 * back to the app's own sentence (PHONE-14: the person need not name the Mac to
 * answer it).
 */
@Composable
fun RingScreen(macName: String?, onStop: () -> Unit) {
    // One foreground pair on black, whatever the system theme (PHONE-15).
    val onDark = Color.White
    val buttonContainer = MaterialTheme.colorScheme.inversePrimary
    val buttonContent = MaterialTheme.colorScheme.onPrimaryContainer
    Surface(modifier = Modifier.fillMaxSize(), color = Color.Black) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black)
                .safeDrawingPadding()
                .padding(horizontal = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Text(
                text = stringResource(R.string.ring_title),
                style = MaterialTheme.typography.headlineMedium,
                color = onDark,
                textAlign = TextAlign.Center,
                // A screen reader lands on the reason first (PHONE-16).
                modifier = Modifier.semantics { heading() },
            )
            Box(modifier = Modifier.heightIn(min = 32.dp))
            Text(
                text = macName?.let { stringResource(R.string.ring_asked_by, it) }
                    ?: stringResource(R.string.ring_body),
                style = MaterialTheme.typography.bodyMedium,
                color = onDark,
                textAlign = TextAlign.Center,
            )
            Box(modifier = Modifier.heightIn(min = 32.dp))
            Button(
                onClick = onStop,
                // Round at rest, squarer under the finger (Material 3
                // Expressive's press morph, sized for the 64 dp button).
                shapes = ButtonDefaults.shapesFor(StopButtonHeight),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = StopButtonHeight),
                colors = ButtonDefaults.buttonColors(
                    containerColor = buttonContainer,
                    contentColor = buttonContent,
                ),
            ) {
                Text(
                    text = stringResource(R.string.ring_stop),
                    style = MaterialTheme.typography.titleLarge,
                )
            }
        }
    }
}

/** PHONE-14: the Stop button is at least 64 dp tall. */
private val StopButtonHeight = 64.dp
