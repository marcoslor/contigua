package app.contigua.server

/** `shareFrontPage()`'s closed result codes (IDeckService, SHARE-24). */
object PageShareStatus {
    const val OK = 0
    const val NO_SESSION = 1
    const val NO_PAGE = 2
    const val LOCKED = 3
    const val FAILED = 4

    /** The app side only: no shell service bound, or the root shim refused the call (SHARE-15). */
    const val NO_SHELL = 5

    /** Several Macs are connected: the page is read, and the person picks one (SHARE-39). */
    const val CHOOSE = 6
}

/**
 * The Quick Settings tile's send (SHARE-24): the webpage in front on the
 * phone's own screen goes to the Mac as `share.text`, as if the person had
 * shared it. Pure over its seams, so every outcome is a JVM test.
 *
 * The phone stays locked: a locked phone or a dark screen is refused before
 * anything is read. Nothing is read either while no Mac could receive it.
 */
class PageShare(
    /** True while the keyguard is up or display 0 is off. */
    private val locked: () -> Boolean,
    /** A session is authenticated and open. */
    private val ready: () -> Boolean,
    /** The system's tasks, most recent first; null when the phone cannot list them. */
    private val tasks: () -> List<SystemTask>?,
    private val probe: PageProbe?,
    /** `share.text` on the live session, answering a [ShareStatus]. */
    private val sendText: (String) -> Int,
    /** Hands the page over for the person to pick a Mac; false while one is connected (SHARE-39). */
    private val choose: (String) -> Boolean = { false },
    private val ownPkg: String = Session.OWN_PACKAGE,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    private val log: (String) -> Unit = {},
) {
    /** Reads and sends once; answers a [PageShareStatus]. */
    fun share(): Int {
        val started = now()
        val status = attempt()
        // Status and time only: never the URL, its host or the app (R-PRIV-1).
        log("page.share status=$status ms=${now() - started}")
        return status
    }

    private fun attempt(): Int {
        if (runCatching(locked).getOrDefault(true)) return PageShareStatus.LOCKED
        if (!runCatching(ready).getOrDefault(false)) return PageShareStatus.NO_SESSION
        val reader = probe ?: return PageShareStatus.FAILED
        val list = runCatching(tasks).getOrNull() ?: return PageShareStatus.FAILED
        val task = ForegroundTaskPicker.pick(list, ownPkg) ?: return PageShareStatus.NO_PAGE
        val found = runCatching { reader.readPage(task.displayId, task.taskId) }.getOrNull()
            ?: return PageShareStatus.FAILED
        val url = when (found) {
            is PageProbeResult.Found -> PageUrl.accept(found.url, found.exact)
            is PageProbeResult.Missing -> null
        } ?: return PageShareStatus.NO_PAGE
        if (runCatching { choose(url) }.getOrDefault(false)) return PageShareStatus.CHOOSE
        return when (runCatching { sendText(url) }.getOrDefault(ShareStatus.FAILED)) {
            ShareStatus.OK -> PageShareStatus.OK
            ShareStatus.NO_SESSION -> PageShareStatus.NO_SESSION
            else -> PageShareStatus.FAILED
        }
    }
}
