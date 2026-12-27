package app.contigua.server

/**
 * What the phone still needs before it can serve apps (PROTOCOL "Setup",
 * PAIR-40). [token] is the whole of what a Mac is told.
 */
enum class SetupNeeds(val token: String) {
    SHIZUKU_MISSING("shizuku_missing"),
    SHIZUKU_STOPPED("shizuku_stopped"),
    SHIZUKU_PERMISSION("shizuku_permission"),

    /** Shizuku let Contigua in and the shell service is on its way. */
    STARTING("starting"),

    /** It did not start; the phone's own screen says why and what to do. */
    SHELL_FAILED("shell_failed"),
    ;

    companion object {
        fun of(installed: Boolean, running: Boolean, granted: Boolean, failed: Boolean): SetupNeeds = when {
            // A live Shizuku is there, whatever the package query says.
            !running && !installed -> SHIZUKU_MISSING
            !running -> SHIZUKU_STOPPED
            !granted -> SHIZUKU_PERMISSION
            failed -> SHELL_FAILED
            else -> STARTING
        }
    }
}
