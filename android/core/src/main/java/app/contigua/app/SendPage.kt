package app.contigua.app

import app.contigua.server.PageShareStatus

/**
 * The **Send to Mac** Direct Share target (SHARE-24, PHONE-30): one long-lived
 * dynamic sharing shortcut that routes through `ShareActivity` and
 * `share.text`. Pure, so its rules are JVM tests; the app pushes it.
 */
object SendToMacShortcut {
    const val ID = "send_to_mac"
    const val LABEL = "Send to Mac"

    /** Must match `<share-target>`'s category in `res/xml/shortcuts.xml`. */
    const val CATEGORY = "app.contigua.share.TEXT_TARGET"
    const val MIME = "text/plain"
    const val LONG_LIVED = true

    /** Published only while a Mac is paired: with none, the target could only fail. */
    fun shouldPublish(pairedMacs: Int): Boolean = pairedMacs > 0
}

/**
 * The **Send Page to Mac** Quick Settings tile (SHARE-24, PHONE-30). Pure: the
 * tile service asks it how to look, whether a tap may send, and what to say.
 * A locked phone refuses at once and stays locked — the tile never calls
 * `unlockAndRun()`.
 */
object SendPageTile {
    const val LABEL = "Send Page to Mac"

    enum class Look { INACTIVE, UNAVAILABLE }

    enum class Tap { SEND, REFUSE_LOCKED }

    fun look(locked: Boolean): Look = if (locked) Look.UNAVAILABLE else Look.INACTIVE

    fun onTap(locked: Boolean): Tap = if (locked) Tap.REFUSE_LOCKED else Tap.SEND

    const val SENT = "Sent to your Mac"
    const val NO_PAGE = "No webpage to send"
    const val NO_MAC = "No Mac connected"
    const val NO_SHELL = "Start Shizuku to send to your Mac."
    const val FAILED = "Couldn't send to your Mac"

    /**
     * The one toast for a [PageShareStatus]; null for a locked phone, which
     * shows nothing (the shell refused before reading anything).
     */
    fun message(status: Int): String? = when (status) {
        PageShareStatus.OK -> SENT
        PageShareStatus.NO_PAGE -> NO_PAGE
        PageShareStatus.NO_SESSION -> NO_MAC
        // SHARE-15: no shell bound is this phone's own missing Shizuku.
        PageShareStatus.NO_SHELL -> NO_SHELL
        PageShareStatus.LOCKED -> null
        else -> FAILED
    }
}
