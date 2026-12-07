package app.contigua.server

/**
 * WIN-89: which task another app put on a streamed app window's display may
 * leave it for a window of its own, and how long the phone looks for a fresh
 * task in its task list.
 *
 * Pure: the caller hands in what it read (the task's root package and flags,
 * the phone's launchable apps); nothing here reads a device or a clock.
 */
object CrossAppSplit {

    /** The gap between two reads of a task the list does not show yet. */
    const val RETRY_MS = 50L

    /** The reads of one probe, the first included: about a quarter second in all. */
    const val MAX_READS = 6

    /**
     * Whether task app [pkg] (the task's root package, never its top activity)
     * may leave the window of [hostPkg] for its own: a launchable user app
     * ([launchable], the phone's `apps` list), not the window's own app, not
     * Contigua ([ownPkg]), not the home screen and not SystemUI. Everything
     * else — the system's chooser and resolver, a permission or sign-in
     * dialog, a share sheet — stays in the window that opened it.
     */
    fun eligible(
        pkg: String?,
        hostPkg: String,
        launchable: Set<String>,
        ownPkg: String,
        home: Boolean = false,
        systemUi: Boolean = false,
    ): Boolean {
        if (pkg.isNullOrEmpty() || hostPkg.isEmpty()) return false
        if (pkg == hostPkg || pkg == ownPkg || home || systemUi) return false
        return pkg in launchable
    }

    /** What a probe does after its [reads]-th read of the task list. */
    sealed class Step {
        /** The task is listed: judge it. */
        object Judge : Step()

        /** Not listed yet: read again after [ms]. */
        data class Retry(val ms: Long) : Step()

        /** Never listed within the probe: give up with one numbers-only line. */
        object GiveUp : Step()
    }

    fun afterRead(reads: Int, listed: Boolean): Step = when {
        listed -> Step.Judge
        reads >= MAX_READS -> Step.GiveUp
        else -> Step.Retry(RETRY_MS)
    }
}
