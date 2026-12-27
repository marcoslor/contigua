package app.contigua.server

import app.contigua.proto.Crypto
import java.security.MessageDigest

/**
 * One chat an app offers for shares (SHARE-28). [shortcut] is the app's own id
 * for it, and an app may put a phone number there: it never leaves the phone.
 * The Mac names a chat by [id].
 */
data class PhoneChat(val pkg: String, val shortcut: String, val label: String, val way: String) {
    val id: String get() = ChatId.of(pkg, shortcut)
}

/** The phone's chats, in its own order. */
interface ShareChats {
    /** The chats of [pkg], or of every app, that take a file of [mime] (any type at all lists every chat). */
    fun of(pkg: String?, mime: String): List<PhoneChat>

    /**
     * The square PNG, in base64, of the chat [id] names; null when it has none
     * or is gone. A list's pictures come from that list, not from a read each.
     */
    fun picture(pkg: String, id: String, px: Int?): String?
}

/** The id a chat has on the wire: one way, the same in every process, so a notification's shortcut can be matched to it. */
object ChatId {
    private val SHAPE = Regex("[0-9a-f]{32}")

    fun of(pkg: String, shortcut: String): String = Crypto.toHex(
        MessageDigest.getInstance("SHA-256").digest("$pkg\u0000$shortcut".toByteArray(Charsets.UTF_8)),
    ).take(32)

    fun parse(raw: Any?): String? = (raw as? String)?.takeIf { SHAPE.matches(it) }
}
