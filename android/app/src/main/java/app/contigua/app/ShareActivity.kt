package app.contigua.app

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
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
 * Share → "Send to Mac" (docs/design/sharein.md). No UI: it reads the intent,
 * opens the shared files (any type, SHARE-22) while it still holds their URI
 * grant, finishes, and sends from a background thread through the shell
 * service's session.
 */
class ShareActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val intent = intent
        // The "Open on Mac" aliases read only their string extra / data URI, never streams.
        val item = when (intent.component?.className) {
            PROCESS_TEXT_ALIAS -> {
                if (intent.action != Intent.ACTION_PROCESS_TEXT) return finish()
                ShareIntent.parseProcessText(intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT))
            }
            VIEW_ALIAS -> {
                if (intent.action != Intent.ACTION_VIEW) return finish()
                ShareIntent.parseView(intent.dataString) ?: return finish()
            }
            else -> ShareIntent.parse(
                intent.action,
                intent.type,
                intent.getCharSequenceExtra(Intent.EXTRA_TEXT),
                streams(intent),
            )
        }
        val files = (item as? ShareItem.Files<Uri>)?.let { open(it) }.orEmpty()
        val app = applicationContext
        // SHARE-15: a large file takes a while; say so before the activity goes.
        ShareIntent.sendingToast(item, files.map { it.size })?.let { toast(app, it) }
        finish()
        val service = AtomicReference<IDeckService?>()
        val bound = CountDownLatch(1)
        ShizukuClient.ensureBound(app) {
            service.set(it)
            bound.countDown()
        }
        Thread({
            bound.await(BIND_TIMEOUT_S, TimeUnit.SECONDS)
            val status = runCatching { ShareDispatch.send(item, files, service.get()?.let(::ServiceTarget)) }
                .onFailure { Log.i(TAG, "share failed: ${failureClasses(it)}") }  // log-ok: exception classes only
                .getOrDefault(ShareStatus.NO_SESSION)
            Log.i(TAG, "share ${item::class.simpleName}: status $status")
            val message = ShareIntent.message(status, item)
            toast(app, message)
            // SHARE-15: the toast is gone in seconds; a failure also stays in
            // the shade until the next share reaches the Mac.
            if (ShareIntent.notifiesFailure(status)) ShareNotice.failed(app, message) else ShareNotice.succeeded(app)
        }, "contigua-share").start()
    }

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
        Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        else -> emptyList()
    }

    private fun open(item: ShareItem.Files<Uri>): List<OpenedFile> = item.streams.mapIndexedNotNull { i, uri ->
        // Any app can start this activity: a file: URI or one of our own providers would
        // make us read (and send) our private files on its behalf.
        if (!isForeignContent(uri)) {
            Log.i(TAG, "refusing stream: ${uri.scheme ?: "no scheme"}")  // log-ok: a URI scheme, not the URI
            return@mapIndexedNotNull null
        }
        runCatching {
            var name: String? = null
            var size: Long? = null
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
                ?.use { c ->
                    if (c.moveToFirst()) {
                        name = c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let(c::getString)
                        size = c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !c.isNull(it) }?.let(c::getLong)
                    }
                }
            // SHARE-22: each item keeps its own type; a wildcard is never sent.
            val mime = ShareIntent.fileMime(contentResolver.getType(uri), item.mime)
            val input = contentResolver.openInputStream(uri) ?: return@runCatching null
            OpenedFile(name ?: uri.lastPathSegment ?: ShareIntent.fallbackName(mime, i), mime, size, input)
        }.onFailure { Log.i(TAG, "cannot open ${uri.scheme ?: "no scheme"}: ${failureClasses(it)}") }.getOrNull()  // log-ok: a scheme and exception classes only
    }

    private fun isForeignContent(uri: Uri): Boolean {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
        val authority = uri.authority ?: return false
        return authority !in ownAuthorities
    }

    @Suppress("DEPRECATION")
    private val ownAuthorities: Set<String> by lazy {
        val providers = runCatching {
            packageManager.getPackageInfo(packageName, PackageManager.GET_PROVIDERS).providers
        }.getOrNull().orEmpty()
        providers.flatMap { it.authority?.split(';').orEmpty() }.toSet()
    }

    /** Files go through a pipe: the shell process reads it, needing no URI grant. */
    private class ServiceTarget(private val service: IDeckService) : ShareTarget {
        override fun text(text: String): Int = service.shareText(text)

        override fun file(name: String, mime: String, input: InputStream): Int {
            val (read, write) = ParcelFileDescriptor.createPipe()
            val pump = Thread({
                runCatching {
                    ParcelFileDescriptor.AutoCloseOutputStream(write).use { out -> input.copyTo(out) }
                }
            }, "contigua-share-pump")
            pump.start()
            return try {
                service.shareFile(name, mime, read)
            } finally {
                runCatching { read.close() }
                pump.join(PUMP_JOIN_MS)
            }
        }
    }

    private companion object {
        const val TAG = "ContiguaApp"
        const val BIND_TIMEOUT_S = 5L
        const val PROCESS_TEXT_ALIAS = "app.contigua.app.OpenOnMacText"
        const val VIEW_ALIAS = "app.contigua.app.OpenOnMacLink"
        const val PUMP_JOIN_MS = 2_000L

        fun toast(context: Context, text: String) {
            Handler(Looper.getMainLooper()).post { Toast.makeText(context, text, Toast.LENGTH_SHORT).show() }
        }
    }
}
