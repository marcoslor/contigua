package app.contigua.app

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.contigua.ui.SendToSheet
import app.contigua.ui.theme.ContiguaTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.withTimeoutOrNull

/**
 * "Send to" (SHARE-39): with several Macs connected the person picks one, over
 * whatever they are sharing from. Nothing is sent until a tap; leaving in any
 * way sends nothing. It never shows over the lock screen.
 */
class SendToActivity : ComponentActivity() {

    private var held = 0
    private var connected by mutableStateOf(emptyList<ConnectedMac>())
    /** Client ids, the one used last first; null until the shell has said, or was too slow. */
    private var byLastUse by mutableStateOf<List<String>?>(null)
    private val follower: () -> Unit = { runOnUiThread { connected = DeckState.shareTargets } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        held = intent.getIntExtra(EXTRA_SHARE, 0)
        // The share lives in the process that opened it: a restored sheet has nothing to send.
        if (!PendingShares.waits(held)) return finish()
        // The sheet rises by itself: the window under it neither slides nor fades.
        overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
        overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        enableEdgeToEdge()
        connected = DeckState.shareTargets
        DeckState.addListener(follower)
        setContent {
            LaunchedEffect(Unit) { byLastUse = lastUse() }
            ContiguaTheme {
                SendToSheet(
                    macs = SendTarget.rows(connected, byLastUse.orEmpty()),
                    ready = byLastUse != null,
                    onPick = ::send,
                    onNobody = { ShareSending.toast(applicationContext, ShareIntent.NO_MAC) },
                    onGone = ::finish,
                )
            }
        }
    }

    /** A binder call of a few milliseconds; the sheet does not wait longer than [ORDER_MS] for it. */
    private suspend fun lastUse(): List<String> {
        val asked = CoroutineScope(SupervisorJob() + Dispatchers.IO).async {
            runCatching { ShizukuClient.current()?.connectedMacs()?.toList() }.getOrNull()
        }
        return withTimeoutOrNull(ORDER_MS) { asked.await() }.orEmpty()
    }

    private fun send(mac: ConnectedMac) {
        val share = PendingShares.take(held) ?: return
        ShareSending.send(this, share, SendTarget.To(mac, saysName = true))
    }

    override fun onStop() {
        super.onStop()
        // Left for another app: that is an answer too.
        if (!isFinishing && !isChangingConfigurations) finish()
    }

    override fun onDestroy() {
        DeckState.removeListener(follower)
        if (isFinishing) PendingShares.take(held)?.discard()
        super.onDestroy()
    }

    companion object {
        private const val EXTRA_SHARE = "share"
        private const val ORDER_MS = 200L

        fun intent(context: Context, share: PendingShare): Intent =
            Intent(context, SendToActivity::class.java).putExtra(EXTRA_SHARE, PendingShares.hold(share))
    }
}
