package app.contigua.server

/**
 * `IDeckService.routeShell`'s closed answers (issue #287, PHONE-20). Shizuku
 * started as root runs the user service at UID 0, which owns no package: the
 * service then hands the person's session to a UID-2000 child of its own and
 * only routes the app to it.
 *
 * [SELF] is 0 on purpose: a service built before `routeShell` existed answers
 * an unknown transaction with an empty reply, which reads as 0, and such a
 * service serves by itself exactly as before.
 */
object RouteResult {
    /** The service already runs as shell (UID 2000) and serves itself. */
    const val SELF = 0

    /** A UID-2000 child serves; its binder reached the app through `ShellAdoptProvider`. */
    const val ADOPTED = 1

    /** No `su` binary could be started. */
    const val NO_SU = 2

    /** Every `su` form died before its child reported ready. */
    const val SU_REFUSED = 3

    /** The service, or the child `su` started, is neither shell nor root. */
    const val WRONG_UID = 4

    /** The child ran as shell, but the app did not accept its binder. */
    const val NOT_ADOPTED = 5

    /** The child did not report ready, or the adoption did not answer, in time. */
    const val TIMEOUT = 6

    /** The APK the child must start from could not be found. */
    const val NO_APK = 7

    /** A closed token for the log; never a value from the caller. */
    fun describe(code: Int): String = when (code) {
        SELF -> "self"
        ADOPTED -> "adopted"
        NO_SU -> "no_su"
        SU_REFUSED -> "su_refused"
        WRONG_UID -> "wrong_uid"
        NOT_ADOPTED -> "not_adopted"
        TIMEOUT -> "timeout"
        NO_APK -> "no_apk"
        else -> "unknown"
    }
}
