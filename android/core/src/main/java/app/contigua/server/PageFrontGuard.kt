package app.contigua.server

/** `page.front`'s failure codes (docs/PROTOCOL.md "Current webpage"). */
object PageCodes {
    const val NO_WINDOW = "no_window"
    const val NO_PAGE = "no_page"
    const val BUSY = "busy"
    const val DISABLED = "disabled"
    const val NOT_AVAILABLE = "not_available"

    /** The codes a [PageProbe] may answer; anything else is read as [NO_PAGE]. */
    val PROBE = setOf(NO_PAGE, NOT_AVAILABLE)

    /** A probe's `source` as the log may carry it: a short closed token, else `other`. */
    fun source(raw: String): String =
        raw.takeIf { it.length in 1..16 && it.all { c -> c in 'a'..'z' || c == '_' } } ?: "other"
}

/** What [PageFrontGuard] decided for one `page.front`. */
sealed interface PageDecision {
    /** Read the page on [displayId]. */
    data class Proceed(val displayId: Int) : PageDecision

    /** Answer `ok:false` with [code] and read nothing. */
    data class Refuse(val code: String) : PageDecision
}

/**
 * Whether a `page.front` may read anything (SHARE-20). Pure: the session hands
 * in what it knows and acts on the answer. The order is the order of the
 * checks a person would want explained: a window that is not there, then a
 * window v1 does not read (the Phone Mirror), then a phone that cannot read at
 * all, then a read already running.
 */
object PageFrontGuard {

    /**
     * @param stream the request's `stream`; null when it named none.
     * @param displayId the stream's display on this session; null when there is no such stream.
     * @param isMirrorDisplay the stream is the Phone Mirror (display 0).
     * @param probeAvailable this phone can read assist content.
     * @param busy a `page.front` read is still running on this session.
     * @param display0Allowed the opt-in switch for the phone's own screen;
     *   always false in v1.
     */
    fun decide(
        stream: Int?,
        displayId: Int?,
        isMirrorDisplay: Boolean,
        probeAvailable: Boolean,
        busy: Boolean,
        display0Allowed: Boolean = false,
    ): PageDecision {
        val target = when {
            stream == null -> if (display0Allowed) PHONE_DISPLAY else return PageDecision.Refuse(PageCodes.DISABLED)
            displayId == null -> return PageDecision.Refuse(PageCodes.NO_WINDOW)
            (isMirrorDisplay || displayId == PHONE_DISPLAY) && !display0Allowed ->
                return PageDecision.Refuse(PageCodes.DISABLED)
            else -> displayId
        }
        if (!probeAvailable) return PageDecision.Refuse(PageCodes.NOT_AVAILABLE)
        if (busy) return PageDecision.Refuse(PageCodes.BUSY)
        return PageDecision.Proceed(target)
    }

    private const val PHONE_DISPLAY = 0
}
