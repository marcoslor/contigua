package app.contigua.server

import java.io.File

/** What a finished drop does on the phone; [displayId] is the window it was dropped on (SHARE-17). */
fun interface DropLanding {
    fun land(file: File, mime: String, target: String?, index: Int, count: Int, displayId: Int?)
}

/** One open app window, as a drop aims at it. */
data class DropWindow(val stream: Int, val pkg: String, val displayId: Int, val lastInputMs: Long)

/**
 * The display a drop's share opens on: the window of [target] the person used
 * last, the newest one when none was touched. Null, the phone's own screen,
 * without a target or its window.
 */
fun dropDisplay(windows: List<DropWindow>, target: String?): Int? = windows
    .filter { it.pkg == target && it.displayId > ShareArrivalPolicy.PHONE_DISPLAY }
    .maxWithOrNull(compareBy({ it.lastInputMs }, { it.stream }))
    ?.displayId
