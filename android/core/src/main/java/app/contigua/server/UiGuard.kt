package app.contigua.server

/**
 * The refusals `ui.tree`, `ui.press`, `ui.type` and `ui.scroll` check when the
 * phone takes one up, before it reads, presses, types or scrolls anything
 * (docs/PROTOCOL.md "UI tree" item 12). They carry or act on the screen's
 * content, so the phone withholds them where the Mac's picture shows none of it:
 * - `locked` (MCP-119, #411): the Phone Mirror of a locked phone shows only the
 *   lock screen. App windows run whether the phone is locked or not, so the
 *   lock is not even read for them. A lock that cannot be read counts as locked.
 * - `secure` (MCP-120, #410): a visible `FLAG_SECURE` window on the display
 *   reaches the Mac black. A window list that cannot be read answers `failed`:
 *   the phone never reads a display it could not check.
 *
 * Pure: the lock and the window list are read through the two functions, in
 * that order, and only as far as a decision needs.
 */
object UiGuard {

    data class Refusal(val code: String, val sentence: String)

    const val LOCKED_SENTENCE = "The phone is locked: the Phone Mirror shows only its lock screen."
    const val SECURE_SENTENCE = "A secure window is on this display: its content is not read."
    const val UNREADABLE_SENTENCE = "The phone could not check this display for a secure window."

    /**
     * Null when the request may go on. [phoneMirror] is the stream's content
     * (display 0); [secure] is null on a phone with no window probe.
     */
    fun check(phoneMirror: Boolean, locked: () -> Boolean, secure: (() -> Boolean?)?): Refusal? {
        if (phoneMirror && runCatching(locked).getOrDefault(true)) {
            return Refusal(UiCodes.LOCKED, LOCKED_SENTENCE)
        }
        val probe = secure ?: return null
        return when (runCatching(probe).getOrNull()) {
            false -> null
            true -> Refusal(UiCodes.SECURE, SECURE_SENTENCE)
            null -> Refusal(UiCodes.FAILED, UNREADABLE_SENTENCE)
        }
    }
}
