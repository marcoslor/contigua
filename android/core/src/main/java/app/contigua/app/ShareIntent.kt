package app.contigua.app

import app.contigua.server.LinkPolicy
import app.contigua.server.ShareSender
import app.contigua.server.ShareStatus
import java.io.InputStream

/**
 * What another app shared with "Send to Mac" (docs/design/sharein.md). Parsing is
 * kept free of Android types so it is unit-tested on the JVM; [S] is the stream
 * handle (a `Uri` in the app).
 */
sealed class ShareItem<out S> {
    /** Text for the Mac; [isLink] only picks the toast, the Mac classifies it again. */
    data class Text(val text: String, val isLink: Boolean) : ShareItem<Nothing>()

    /**
     * 1..[ShareIntent.MAX_FILES] streams of any type (SHARE-22). [mime] is the
     * intent's own type (it may be a wildcard: any type, or any image); each
     * opened file resolves its own MIME through [ShareIntent.fileMime].
     */
    data class Files<S>(val streams: List<S>, val mime: String) : ShareItem<S>() {
        /** Every item is an image as far as the intent says: the toast keeps "images". */
        val allImages: Boolean get() = mime.startsWith("image/")
    }
    data class Unsupported(val why: String) : ShareItem<Nothing>()
}

object ShareIntent {
    const val ACTION_SEND = "android.intent.action.SEND"
    const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"
    const val MAX_FILES = 10
    const val TOO_LARGE = "too large"
    const val UNSUPPORTED = "Can't send this to a Mac"
    const val OCTET_STREAM = "application/octet-stream"

    private val webUrl = Regex("""(?i)\bhttps?://[^\s<>"]+""")

    /**
     * SHARE-22's precedence: a text-typed share that carries text is text (a
     * browser's page link next to a thumbnail stays a link); a stream wins
     * otherwise (any non-text type, or text with no words); text with no
     * stream is text whatever the type says.
     */
    fun <S> parse(action: String?, type: String?, text: CharSequence?, streams: List<S>): ShareItem<S> {
        val mime = type?.trim()?.lowercase().orEmpty()
        val body = text?.toString()?.trim().orEmpty()
        val textType = mime.startsWith("text/")
        when (action) {
            ACTION_SEND -> {
                if (streams.isNotEmpty() && (!textType || body.isEmpty())) {
                    return ShareItem.Files(streams.take(1), mime.ifEmpty { OCTET_STREAM })
                }
                if (body.isNotEmpty()) {
                    if (body.toByteArray(Charsets.UTF_8).size > ShareSender.MAX_TEXT_BYTES) {
                        return ShareItem.Unsupported(TOO_LARGE)
                    }
                    return ShareItem.Text(body, isLink(body))
                }
                return ShareItem.Unsupported("nothing to send")
            }
            ACTION_SEND_MULTIPLE -> {
                if (streams.isNotEmpty()) return ShareItem.Files(streams.take(MAX_FILES), mime.ifEmpty { OCTET_STREAM })
                return ShareItem.Unsupported("no files")
            }
        }
        return ShareItem.Unsupported("unsupported action $action")
    }

    /**
     * One opened stream's MIME (SHARE-22): the provider's answer, else the
     * intent's type, else `application/octet-stream`. A wildcard (a star in
     * either half) or a value that is not `type/subtype` is never sent as a type.
     */
    fun fileMime(resolved: String?, intentMime: String?): String =
        listOf(resolved, intentMime).firstNotNullOfOrNull { concrete(it) } ?: OCTET_STREAM

    private fun concrete(mime: String?): String? {
        val m = mime?.trim()?.lowercase() ?: return null
        val slash = m.indexOf('/')
        if (slash <= 0 || slash == m.length - 1 || '*' in m || m.any { it.isWhitespace() }) return null
        return m
    }

    /** The name sent when the provider has none: "image-2", "file-3". */
    fun fallbackName(mime: String, index: Int): String =
        (if (mime.startsWith("image/")) "image-" else "file-") + (index + 1)

    /** Exactly one web URL in the text (alone or among other words). */
    fun isLink(text: String): Boolean = webUrl.findAll(text).take(2).count() == 1

    /** The toast for a share result. [mac] is the Mac's name while several are connected (SHARE-39). */
    fun message(status: Int, item: ShareItem<*>, mac: String? = null): String = when (status) {
        ShareStatus.OK -> when (item) {
            is ShareItem.Text -> if (item.isLink) "Opening on ${whose(mac)}" else "Copied to ${whose(mac)}"
            is ShareItem.Files<*> -> when {
                item.streams.size <= 1 -> "Sent to ${whose(mac)}"
                item.allImages -> "Sent ${item.streams.size} images to ${whose(mac)}"
                else -> "Sent ${item.streams.size} files to ${whose(mac)}"
            }
            is ShareItem.Unsupported -> UNSUPPORTED
        }
        ShareStatus.NO_SESSION -> if (mac == null) NO_MAC else notConnected(mac)
        // No shell bound is this phone's own missing Shizuku, not a Mac that
        // went away: the toast names the one fix on this phone (misses.md M4).
        ShareStatus.NO_SHELL -> "Start Shizuku to send to your Mac."
        ShareStatus.TOO_LARGE -> "Too large to send (max 50 MB)"
        else -> "Couldn't send to ${whose(mac)}"
    }

    private fun whose(mac: String?): String = mac ?: "your Mac"

    /** A share for a Mac that has left (SHARE-39): it goes to no other. */
    fun notConnected(mac: String): String = "$mac isn't connected"

    /**
     * SHARE-15: the toast shown the moment a file share (an image or any other
     * file, SHARE-22) starts, or null. The activity finishes before the send
     * ends, so files the provider reports at [LARGE_FILE_BYTES] or more in all
     * (or with no size) say they are on their way at once; a share already over
     * the 50 MB limit says nothing here.
     */
    fun sendingToast(item: ShareItem<*>, sizes: List<Long?>, mac: String? = null): String? {
        if (item !is ShareItem.Files<*> || sizes.isEmpty()) return null
        if (sizes.any { (it ?: 0) > ShareSender.MAX_FILE_BYTES }) return null
        val unknown = sizes.any { it == null }
        val total = sizes.sumOf { it ?: 0L }
        return if (unknown || total >= LARGE_FILE_BYTES) "Sending to ${whose(mac)}…" else null
    }

    /**
     * SHARE-15: a share that did not reach the Mac also leaves a notification,
     * because the toast is gone before anyone reads it; the next success
     * cancels it.
     */
    fun notifiesFailure(status: Int): Boolean = status != ShareStatus.OK

    const val NO_MAC = "No Mac connected"
    const val FAILED_TITLE = "Couldn't send to your Mac"

    /** From this size up a file share says "Sending to your Mac…" at once. */
    const val LARGE_FILE_BYTES = 1L * 1024 * 1024

    /**
     * "Open on Mac" from the text-selection menu: EXTRA_PROCESS_TEXT, same rules
     * as shared text. Never return a result, so the source text is never changed.
     */
    fun parseProcessText(text: CharSequence?): ShareItem<Nothing> {
        val body = text?.toString()?.trim().orEmpty()
        if (body.isEmpty()) return ShareItem.Unsupported("empty")
        if (body.toByteArray(Charsets.UTF_8).size > ShareSender.MAX_TEXT_BYTES) return ShareItem.Unsupported(TOO_LARGE)
        return ShareItem.Text(body, isLink(body))
    }

    /** "Open on Mac" from Open with / the browser chooser: an http(s) data URI, else null (ignored). */
    fun parseView(uri: String?): ShareItem.Text? {
        val url = LinkPolicy.validate(uri) ?: return null
        val scheme = url.substringBefore(':').lowercase()
        if (scheme != "http" && scheme != "https") return null
        return ShareItem.Text(url, true)
    }

}

/** The shell service's share calls as the dispatcher sees them (null: not bound). */
interface ShareTarget {
    fun text(text: String): Int
    fun file(name: String, mime: String, input: InputStream): Int
}

/** One file opened by the activity before it finished (the URI grant ends with it). */
class OpenedFile(val name: String, val mime: String, val size: Long?, val input: InputStream)

object ShareDispatch {

    /** Sends [item] and returns a [ShareStatus]; every opened stream is closed. */
    fun send(item: ShareItem<*>, files: List<OpenedFile>, target: ShareTarget?): Int {
        try {
            if (item is ShareItem.Unsupported) {
                return if (item.why == ShareIntent.TOO_LARGE) ShareStatus.TOO_LARGE else ShareStatus.FAILED
            }
            if (target == null) return ShareStatus.NO_SHELL
            return when (item) {
                is ShareItem.Text -> target.text(item.text)
                else -> {
                    if (files.isEmpty()) return ShareStatus.FAILED
                    // A size the provider reports is checked before anything is sent.
                    if (files.any { (it.size ?: 0) > ShareSender.MAX_FILE_BYTES }) return ShareStatus.TOO_LARGE
                    files.firstNotNullOfOrNull { file ->
                        target.file(file.name, file.mime, file.input).takeIf { it != ShareStatus.OK }
                    } ?: ShareStatus.OK
                }
            }
        } finally {
            files.forEach { runCatching { it.input.close() } }
        }
    }
}
