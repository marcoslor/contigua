package app.contigua.app

import android.app.PendingIntent
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import app.contigua.IDeckService
import app.contigua.server.PageShareStatus
import app.contigua.server.failureClasses
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The **Send Page to Mac** Quick Settings tile (SHARE-24, PHONE-30): the
 * webpage in front on the phone's own screen goes to the Mac as `share.text`.
 *
 * With several Macs connected the page is read first and [SendToActivity] then
 * asks which one gets it (SHARE-39).
 *
 * The phone stays locked: a locked phone shows the tile unavailable and a tap
 * sends nothing. This never calls `unlockAndRun()`, never dismisses the
 * keyguard and never wakes the screen. The send runs off the main thread
 * through the shell service, bound the way "Send to Mac" binds it.
 */
class SendPageTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.state = when (SendPageTile.look(isLocked)) {
            SendPageTile.Look.UNAVAILABLE -> Tile.STATE_UNAVAILABLE
            SendPageTile.Look.INACTIVE -> Tile.STATE_INACTIVE
        }
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        // Never unlockAndRun(): a locked phone refuses here and stays locked.
        if (SendPageTile.onTap(isLocked) == SendPageTile.Tap.REFUSE_LOCKED) return
        val app = applicationContext
        val service = AtomicReference<IDeckService?>()
        val bound = CountDownLatch(1)
        ShizukuClient.ensureBound(app) {
            service.set(it)
            bound.countDown()
        }
        Thread({
            bound.await(BIND_TIMEOUT_S, TimeUnit.SECONDS)
            val shell = service.get()
            // No shell, or a root shim that refuses the call: this phone's own
            // Shizuku is the fix (SHARE-15).
            val page = arrayOfNulls<String>(1)
            val status = if (shell == null) {
                PageShareStatus.NO_SHELL
            } else {
                runCatching { shell.shareFrontPage(page) }
                    .onFailure { Log.i(TAG, "send page failed: ${failureClasses(it)}") } // log-ok: exception classes only
                    .getOrDefault(PageShareStatus.NO_SHELL)
            }
            Log.i(TAG, "send page: status $status") // log-ok: a status code
            val url = page[0]
            if (status == PageShareStatus.CHOOSE && url != null) {
                Handler(Looper.getMainLooper()).post { ask(url) }
            } else {
                SendPageTile.message(status)?.let { ShareSending.toast(app, it) }
            }
        }, "contigua-send-page").start()
    }

    /** Locked since the tap: nothing is asked and nothing is sent. Never a request to unlock. */
    private fun ask(url: String) {
        if (isLocked) return
        val share = PendingShare(ShareItem.Text(url, isLink = true), page = true)
        startActivityAndCollapse(
            PendingIntent.getActivity(
                this,
                REQUEST_SEND_TO,
                SendToActivity.intent(this, share).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ),
        )
    }

    private companion object {
        const val TAG = "ContiguaApp"
        const val BIND_TIMEOUT_S = 5L

        /** Distinct from the app's other activity PendingIntents (0, 7, pairing hashes). */
        const val REQUEST_SEND_TO = 8
    }
}
