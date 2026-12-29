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
     * shows nothing (the shell refused before reading anything), and for a page
     * the person still has to pick a Mac for. [mac] is that Mac's name (SHARE-39).
     */
    fun message(status: Int, mac: String? = null): String? = when (status) {
        PageShareStatus.OK -> if (mac == null) SENT else "Sent to $mac"
        PageShareStatus.NO_PAGE -> NO_PAGE
        PageShareStatus.NO_SESSION -> if (mac == null) NO_MAC else ShareIntent.notConnected(mac)
        // SHARE-15: no shell bound is this phone's own missing Shizuku.
        PageShareStatus.NO_SHELL -> NO_SHELL
        PageShareStatus.LOCKED, PageShareStatus.CHOOSE -> null
        else -> if (mac == null) FAILED else "Couldn't send to $mac"
    }
}
