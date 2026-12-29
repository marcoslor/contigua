package app.contigua.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contigua.R
import app.contigua.app.ConnectedMac
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.Drawer
import app.contigua.ui.theme.dims
import app.contigua.ui.theme.rememberRise
import kotlinx.coroutines.flow.first

/**
 * "Send to" (SHARE-39): one answer for each connected Mac, [macs]' first the
 * loud one. It rises once [ready], an answer acts at once while it leaves, and
 * a Mac that disconnects folds its row away under the others. [onGone] is
 * called when the last of it has left the screen.
 */
@Composable
fun SendToSheet(
    macs: List<ConnectedMac>,
    ready: Boolean,
    onPick: (ConnectedMac) -> Unit,
    onNobody: () -> Unit,
    onGone: () -> Unit,
) {
    val look = CoLook.CONNECTED
    val rise = rememberRise()
    var open by remember { mutableStateOf(true) }
    // The order it rose with stays: a row never moves under a finger.
    var rows by remember { mutableStateOf(emptyList<ConnectedMac>()) }
    if (ready && rows.isEmpty() && macs.isNotEmpty()) rows = macs
    val visible = ready && open && macs.isNotEmpty()

    val gone by rememberUpdatedState(onGone)
    LaunchedEffect(ready, open, macs.isEmpty()) {
        if (!ready || (open && macs.isNotEmpty())) return@LaunchedEffect
        if (open) {
            open = false
            onNobody()
        }
        snapshotFlow { rise.depth }.first { it <= 0f }
        gone()
    }

    Box(Modifier.fillMaxSize().dims { rise.depth }) {
        // Only the shade of what is behind: the app shared from shows through.
    }
    Drawer(
        rise,
        visible = visible,
        title = stringResource(R.string.send_to_title),
        onLeave = { open = false },
        surface = { it.background(look.ink) },
    ) {
        CompositionLocalProvider(LocalContentColor provides look.ground) {
            Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(24.dp)) {
                val title = stringResource(R.string.send_to_title)
                Text(
                    title,
                    style = headlineStyle(title, FontWeight.Bold).copy(fontSize = 28.sp, lineHeight = 32.sp),
                    modifier = Modifier.padding(bottom = 16.dp).semantics { heading() },
                )
                rows.forEachIndexed { place, mac ->
                    key(mac.clientId) {
                        AnimatedVisibility(
                            macs.any { it.clientId == mac.clientId },
                            exit = shrinkVertically(MaterialTheme.motionScheme.defaultSpatialSpec()) +
                                fadeOut(MaterialTheme.motionScheme.defaultEffectsSpec()),
                        ) {
                            CoButton(
                                mac.name,
                                look,
                                modifier = Modifier.padding(bottom = 12.dp),
                                onInk = true,
                                outlined = place > 0,
                                icon = R.drawable.ic_laptop_mac,
                            ) {
                                // One answer, and only while its Mac is there to take it.
                                if (open && macs.any { it.clientId == mac.clientId }) {
                                    open = false
                                    onPick(mac)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
