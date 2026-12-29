package app.contigua.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.util.Log
import android.widget.Toast
import app.contigua.IDeckService
import app.contigua.server.ShareStatus
import app.contigua.server.failureClasses
import java.io.InputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * A share on its way (SHARE-22, SHARE-39): what to send, its files already open,
 * since the grant to read them ends with the activity that got it.
 */
class PendingShare(
    val item: ShareItem<*>,
    val files: List<OpenedFile> = emptyList(),
    /** The tile's webpage, which says its own sentences (SHARE-24). */
    val page: Boolean = false,
) {
    fun discard() = files.forEach { runCatching { it.input.close() } }
}

/** The one share waiting for the person to pick a Mac; a newer one replaces it. In this process only. */
object PendingShares {
    private var id = 0
    private var waiting: PendingShare? = null

    @Synchronized
    fun hold(share: PendingShare): Int {
        waiting?.discard()
        waiting = share
        return ++id
    }

    /** Whether [held] still waits: false once it was sent, left, or replaced. */
    @Synchronized
    fun waits(held: Int): Boolean = held == id && waiting != null

    @Synchronized
    fun take(held: Int): PendingShare? = waiting?.takeIf { held == id }?.also { waiting = null }
}

/** Sends one share through the shell service, off the caller's thread, and says how it went. */
object ShareSending {
    private const val TAG = "ContiguaApp"
    private const val BIND_TIMEOUT_S = 5L
    private const val PUMP_JOIN_MS = 2_000L

    fun send(context: Context, share: PendingShare, to: SendTarget.To?) {
        val app = context.applicationContext
        val name = to?.takeIf { it.saysName }?.mac?.name
        // SHARE-15: a large file takes a while; say so at once.
        ShareIntent.sendingToast(share.item, share.files.map { it.size }, name)?.let { toast(app, it) }
        val service = AtomicReference<IDeckService?>()
        val bound = CountDownLatch(1)
        ShizukuClient.ensureBound(app) {
            service.set(it)
            bound.countDown()
        }
        Thread({
            bound.await(BIND_TIMEOUT_S, TimeUnit.SECONDS)
            val target = service.get()?.let { ServiceTarget(it, to?.mac?.clientId) }
            val status = runCatching { ShareDispatch.send(share.item, share.files, target) }
                .onFailure { Log.i(TAG, "share failed: ${failureClasses(it)}") }  // log-ok: exception classes only
                .getOrDefault(ShareStatus.NO_SESSION)
            Log.i(TAG, "share ${share.item::class.simpleName}: status $status") // log-ok: a kind and a status code
            if (share.page) {
                SendPageTile.message(pageStatus(status), name)?.let { toast(app, it) }
                return@Thread
            }
            val message = ShareIntent.message(status, share.item, name)
            toast(app, message)
            // SHARE-15: the toast is gone in seconds; a failure also stays in
            // the shade until the next share reaches the Mac.
            if (ShareIntent.notifiesFailure(status)) ShareNotice.failed(app, message) else ShareNotice.succeeded(app)
        }, "contigua-share").start()
    }

    /** The Mac this share names is not connected; it goes to no other (SHARE-39). */
    fun gone(context: Context, share: PendingShare, name: String) {
        share.discard()
        val message = ShareIntent.notConnected(name)
        toast(context.applicationContext, message)
        ShareNotice.failed(context.applicationContext, message)
    }

    fun toast(context: Context, text: String) {
        Handler(Looper.getMainLooper()).post { Toast.makeText(context, text, Toast.LENGTH_SHORT).show() }
    }

    /** Files go through a pipe: the shell process reads it, needing no URI grant. */
    private class ServiceTarget(private val service: IDeckService, private val mac: String?) : ShareTarget {
        override fun text(text: String): Int = service.shareText(text, mac)

        override fun file(name: String, mime: String, input: InputStream): Int {
            val (read, write) = ParcelFileDescriptor.createPipe()
            val pump = Thread({
                runCatching {
                    ParcelFileDescriptor.AutoCloseOutputStream(write).use { out -> input.copyTo(out) }
                }
            }, "contigua-share-pump")
            pump.start()
            return try {
                service.shareFile(name, mime, read, mac)
            } finally {
                runCatching { read.close() }
                pump.join(PUMP_JOIN_MS)
            }
        }
    }
}
