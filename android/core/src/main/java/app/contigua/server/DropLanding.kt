package app.contigua.server

import java.io.File

/**
 * What a finished drop does on the phone; [displayId] is the window it was dropped on (SHARE-17),
 * [shortcut] the chat it is for (SHARE-28).
 */
fun interface DropLanding {
    fun land(file: File, mime: String, target: String?, way: String?, shortcut: String?, index: Int, count: Int, displayId: Int?)

    /**
     * Shares [file], which is the phone's own and stays as it is, with [target]
     * in its window on [displayId] (SHARE-37); false when the share did not start.
     */
    fun offer(file: File, mime: String, target: String, way: String, shortcut: String?, displayId: Int): Boolean = false
}

/** One of an app's own screens that take a shared file: [id] is `package/class` (SHARE-27). */
data class ShareWay(val id: String, val label: String) {
    val pkg: String get() = id.substringBefore('/')
}

/** What an app, or every app without a [pkg] (SHARE-28), offers for a file of [mime], or for several at once. */
fun interface ShareWays {
    fun of(pkg: String?, mime: String, many: Boolean): List<ShareWay>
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

/**
 * The `am start` that shares a batch from the app process, or null when the
 * files are only saved: a share needs an app, and its window to open in. On the
 * phone's own screen it would wait unseen behind the lock.
 *
 * MULTIPLE_TASK, because a share left open keeps its task, and Android hands
 * the next start of the same activity to that one: it would never run.
 */
fun shareCommand(component: String, names: List<String>, mimes: List<String>, target: String?, way: String?, displayId: Int?, shortcut: String? = null): List<String>? {
    if (target == null || displayId == null) return null
    return listOf(
        "am", "start", "-n", component, "-f", NEW_AND_MULTIPLE_TASK, "--display", displayId.toString(),
        "--esa", "names", names.joinToString(","),
        "--esa", "mimes", mimes.joinToString(","),
        "--es", "target", target,
    ) + (way?.let { listOf("--es", "way", it) } ?: emptyList()) +
        (shortcut?.let { listOf("--es", "shortcut", it) } ?: emptyList())
}

/** FLAG_ACTIVITY_NEW_TASK or FLAG_ACTIVITY_MULTIPLE_TASK. */
private const val NEW_AND_MULTIPLE_TASK = "0x18000000"
