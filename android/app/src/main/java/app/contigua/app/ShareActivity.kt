package app.contigua.app

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import app.contigua.server.failureClasses

/**
 * Share → "Send to Mac" (docs/design/sharein.md). No UI: it reads the intent,
 * opens the shared files (any type, SHARE-22) while it still holds their URI
 * grant, and finishes; [ShareSending] sends from a background thread through the
 * shell service's session, after [SendToActivity] asked which Mac when several
 * are connected (SHARE-39).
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
        val share = PendingShare(item, files)
        // SHARE-39: the shell's sessions end with this process, so what it knows now is who is connected.
        val named = ShareShortcutPolicy.macOf(intent.getStringExtra(Intent.EXTRA_SHORTCUT_ID))
        val target = if (item is ShareItem.Unsupported) {
            SendTarget.Nobody
        } else {
            SendTarget.decide(DeckState.shareTargets, named) { id ->
                distinctNames(Prefs.paired(this).map { it.clientId to it.name })[id]
            }
        }
        when (target) {
            SendTarget.Nobody -> ShareSending.send(this, share, null)
            is SendTarget.To -> ShareSending.send(this, share, target)
            is SendTarget.Gone -> ShareSending.gone(this, share, target.name)
            is SendTarget.Ask -> startActivity(SendToActivity.intent(this, share))
        }
        finish()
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

    private companion object {
        const val TAG = "ContiguaApp"
        const val PROCESS_TEXT_ALIAS = "app.contigua.app.OpenOnMacText"
        const val VIEW_ALIAS = "app.contigua.app.OpenOnMacLink"
    }
}
