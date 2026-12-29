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
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.contigua.BuildConfig
import app.contigua.R
import app.contigua.ui.theme.CoLook
import app.contigua.web.WebNotice

private val SERVER = BuildConfig.MEET_ORIGIN.substringAfter("://")

/** What happened to a browser's QR (WEB-2, WEB-7): the pairing card's place and shape, which follows it when all is well. */
@Composable
fun WebCard(
    notice: WebNotice,
    onTurnOn: () -> Unit,
    onDismiss: () -> Unit,
    navigationBars: WindowInsets = WindowInsets.navigationBars,
) {
    val look = if (notice == WebNotice.CONNECTING) CoLook.LOOKING else CoLook.NEEDS_YOU
    val (title, line) = when (notice) {
        WebNotice.CONNECTING -> R.string.web_connecting to null
        WebNotice.CONNECTIONS_OFF -> R.string.web_connections_off to R.string.web_off_line
        WebNotice.PAIRINGS_OFF -> R.string.web_pairings_off to R.string.web_off_line
        WebNotice.NOT_LOCAL -> R.string.web_not_local to R.string.web_not_local_line
        WebNotice.NO_SERVER -> R.string.web_no_server to R.string.web_no_server_line
        WebNotice.FAILED -> R.string.web_failed to R.string.web_failed_line
    }
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        Box(Modifier.fillMaxSize()) {
            Surface(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .windowInsetsPadding(navigationBars)
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 16.dp)
                    .fillMaxWidth()
                    .testTag("webCard"),
                shape = RoundedCornerShape(32.dp),
                color = look.ink,
                contentColor = look.ground,
            ) {
                Column(Modifier.padding(24.dp)) {
                    val text = stringResource(title, SERVER)
                    Text(
                        text = text,
                        style = headlineStyle(text, FontWeight.Bold).copy(fontSize = 28.sp, lineHeight = 32.sp),
                        modifier = Modifier.semantics {
                            heading()
                            liveRegion = LiveRegionMode.Polite
                        },
                    )
                    if (line != null) {
                        Spacer(Modifier.height(8.dp))
                        Text(stringResource(line), style = MaterialTheme.typography.titleMedium)
                    }
                    Spacer(Modifier.height(24.dp))
                    val off = notice == WebNotice.CONNECTIONS_OFF || notice == WebNotice.PAIRINGS_OFF
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        CoButton(
                            stringResource(if (off) R.string.web_not_now else if (notice == WebNotice.CONNECTING) R.string.web_cancel else R.string.web_ok),
                            look, Modifier.weight(1f), onInk = true, outlined = off || notice == WebNotice.CONNECTING, onClick = onDismiss,
                        )
                        if (off) CoButton(stringResource(R.string.action_turn_on), look, Modifier.weight(1f), onInk = true, onClick = onTurnOn)
                    }
                }
            }
        }
    }
}
