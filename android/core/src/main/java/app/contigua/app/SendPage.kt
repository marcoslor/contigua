package app.contigua.app

import app.contigua.server.PageShareStatus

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
