package app.contigua.server

/**
 * Paste from Phone (SHARE-21, docs/PROTOCOL.md "Paste from Phone"): one read of
 * the phone's clipboard on the person's own command, answered once.
 *
 * It is not the background sync: it never asks or changes [ClipGate], starts no
 * listener or poll, and never writes the clip. It reads through the same ports
 * the sync uses, so the reader rule (SHARE-19: no read where the owner check
 * would clear the clip) and the sensitive mark (SHARE-14) hold here too. Pure
 * over those ports, so `:core:test` proves every answer.
 */
object ClipPullKinds {
    const val TEXT = "text"
    const val IMAGE = "image"
    const val SENSITIVE = "sensitive"
    const val NONE = "none"
    const val TOO_LARGE = "too_large"
    const val UNAVAILABLE = "unavailable"
}

/**
 * One `clip.pull`: its `seq`, the kinds the Mac takes (absent means true) and,
 * for ⌘C in an app window (SHARE-27), [copyStream]: the window whose app the
 * phone presses Ctrl+C in before it reads, answering only a clip that changed.
 */
data class ClipPullRequest(
    val seq: Int,
    val text: Boolean,
    val image: Boolean,
    val copyStream: Int? = null,
) {
    companion object {
        /**
         * Null when `seq` is not a positive integer, or `copy` is true without
         * a positive `stream`: the request is refused.
         */
        fun parse(obj: Map<String, Any?>): ClipPullRequest? {
            val seq = positiveInt(obj["seq"]) ?: return null
            val copyStream = if (obj["copy"] == true) positiveInt(obj["stream"]) ?: return null else null
            return ClipPullRequest(seq, text = obj["text"] != false, image = obj["image"] != false, copyStream = copyStream)
        }

        private fun positiveInt(value: Any?): Int? {
            val raw = value as? Number ?: return null
            val n = raw.toLong()
            if (raw.toDouble() != n.toDouble() || n <= 0 || n > Int.MAX_VALUE) return null
            return n.toInt()
        }
    }
}

/**
 * SHARE-27: how long the phone waits, after it presses Ctrl+C in the window,
 * for the app to change the clip. No change in that time is `none`: nothing
 * was selected, or the app ignores the key, and the Mac's pasteboard stays.
 */
const val CLIP_COPY_WAIT_MS = 1_000L

/** The key ⌘C becomes in the app (WIN-15): C with the left Ctrl held. */
const val CLIP_COPY_KEYCODE = 31
const val CLIP_COPY_META = 0x3000

/** What the one read found. Only [Text] and [Image] carry anything of the clip. */
sealed interface ClipPullAnswer {
    val kind: String

    data class Text(val text: String) : ClipPullAnswer {
        override val kind: String get() = ClipPullKinds.TEXT
        /** Never the text: the log and the tests' messages see its size only. */
        override fun toString() = "Text(${text.toByteArray(Charsets.UTF_8).size} bytes)"
    }

    data class Image(val image: ClipImage) : ClipPullAnswer {
        override val kind: String get() = ClipPullKinds.IMAGE
        override fun toString() = "Image(${image.mime}, ${image.bytes.size} bytes)"
    }

    /** `sensitive`, `none`, `too_large` or `unavailable`: nothing leaves the phone. */
    data class Refused(override val kind: String) : ClipPullAnswer
}

/**
 * The one read. The order is the privacy order: a phone that cannot read
 * safely answers `unavailable` before any read; a clip whose description
 * carries the sensitive mark answers `sensitive` before its content is read;
 * text wins over an image, as in the sync; and the caps refuse instead of
 * truncating.
 */
fun clipPullRead(
    request: ClipPullRequest,
    clipboard: ClipboardPort?,
    images: ClipboardImagePort?,
): ClipPullAnswer {
    val port = clipboard ?: return ClipPullAnswer.Refused(ClipPullKinds.UNAVAILABLE)
    if (!port.readable) return ClipPullAnswer.Refused(ClipPullKinds.UNAVAILABLE)
    if (port.primaryIsSensitive()) return ClipPullAnswer.Refused(ClipPullKinds.SENSITIVE)
    if (request.text) {
        val clip = port.getText()
        if (clip != null) {
            if (clip.sensitive) return ClipPullAnswer.Refused(ClipPullKinds.SENSITIVE)
            val bytes = clip.text.toByteArray(Charsets.UTF_8).size
            if (bytes > ClipSync.MAX_BYTES) return ClipPullAnswer.Refused(ClipPullKinds.TOO_LARGE)
            if (bytes > 0) return ClipPullAnswer.Text(clip.text)
        }
    }
    if (request.image && images != null) {
        val image = images.readImage()
        if (image != null && image.bytes.isNotEmpty()) {
            if (image.bytes.size > ClipImagePolicy.MAX_BYTES) return ClipPullAnswer.Refused(ClipPullKinds.TOO_LARGE)
            if (ClipImagePolicy.valid(image.mime)) {
                return ClipPullAnswer.Image(image.copy(mime = image.mime.lowercase()))
            }
        }
    }
    return ClipPullAnswer.Refused(ClipPullKinds.NONE)
}
