package app.contigua.server

/** `page.front`'s failure codes (docs/PROTOCOL.md "Current webpage"). */
object PageCodes {
    const val NO_WINDOW = "no_window"
    const val NO_PAGE = "no_page"
    const val BUSY = "busy"
    const val DISABLED = "disabled"
    const val LOCKED = "locked"
    const val SCREEN_OFF = "screen_off"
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
 * Whether a `page.front` may read anything (SHARE-23, SHARE-25). Pure: the
 * session hands in what it knows and acts on the answer. The order is the order
 * of the checks a person would want explained: a window that is not there, then
 * the phone's own screen while its switch is off, then (display 0 only) a locked
 * phone or a dark screen, then a phone that cannot read at all, then a read
 * already running.
 */
object PageFrontGuard {

    /**
     * @param stream the request's `stream`; null when it named none.
     * @param displayId the stream's display on this session; null when there is no such stream.
     * @param isMirrorDisplay the stream is the Phone Mirror (display 0).
     * @param probeAvailable this phone can read assist content.
     * @param busy a `page.front` read is still running on this session.
     * @param display0Allowed the opt-in switch for the phone's own screen
     *   ([PageGate], SHARE-25).
     * @param locked the phone's last known lock state, from memory; null (never
     *   read) counts as locked. Checked only for display 0.
     * @param screenOn display 0 is on, from memory; null counts as off. Checked
     *   only for display 0.
     */
    fun decide(
        stream: Int?,
        displayId: Int?,
        isMirrorDisplay: Boolean,
        probeAvailable: Boolean,
        busy: Boolean,
        display0Allowed: Boolean = false,
        locked: Boolean? = null,
        screenOn: Boolean? = null,
    ): PageDecision {
        val target = when {
            stream == null -> if (display0Allowed) PHONE_DISPLAY else return PageDecision.Refuse(PageCodes.DISABLED)
            displayId == null -> return PageDecision.Refuse(PageCodes.NO_WINDOW)
            (isMirrorDisplay || displayId == PHONE_DISPLAY) && !display0Allowed ->
                return PageDecision.Refuse(PageCodes.DISABLED)
            else -> displayId
        }
        if (target == PHONE_DISPLAY) {
            // Fail closed: the phone stays locked and nothing dark is read.
            if (locked != false) return PageDecision.Refuse(PageCodes.LOCKED)
            if (screenOn != true) return PageDecision.Refuse(PageCodes.SCREEN_OFF)
        }
        if (!probeAvailable) return PageDecision.Refuse(PageCodes.NOT_AVAILABLE)
        if (busy) return PageDecision.Refuse(PageCodes.BUSY)
        return PageDecision.Proceed(target)
    }

    private const val PHONE_DISPLAY = 0
}

/**
 * The optional `title` a Display-0 `page.front` success carries (SHARE-25):
 * the browser task's own description, made safe to show in one line.
 */
object PageTitle {
    /** The longest title sent, in UTF-16 units. */
    const val MAX = 120

    /**
     * [raw] trimmed, every control character (newlines included) turned into a
     * space and runs of spaces collapsed, cut to [MAX]; null when nothing is
     * left or it is only the app's own name ([appLabel], case-insensitive).
     */
    fun normalize(raw: String?, appLabel: String?): String? {
        if (raw == null) return null
        val spaced = buildString(raw.length) {
            for (c in raw) append(if (c.isISOControl() || c == '\u2028' || c == '\u2029') ' ' else c)
        }
        val clean = spaced.trim().replace(Regex(" {2,}"), " ")
        if (clean.isEmpty()) return null
        if (appLabel != null && clean.equals(appLabel.trim(), ignoreCase = true)) return null
        if (clean.length <= MAX) return clean
        var cut = clean.substring(0, MAX)
        // Never end on half a surrogate pair.
        if (cut.last().isHighSurrogate()) cut = cut.dropLast(1)
        return cut.trimEnd()
    }
}
