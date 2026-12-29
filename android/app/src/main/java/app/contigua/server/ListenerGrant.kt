package app.contigua.server

/**
 * `cmd notification allow_listener` at shell UID (docs/design/notify.md): the
 * phone's one attempt to honour the Mac's opt-in by itself (NOTIFY-2). [run]
 * runs one argv (no shell) and returns its output, "" on any failure.
 * Access that was [held] and is gone was taken by the person: it is asked for on
 * the phone's screen, never taken back.
 */
internal object ListenerGrant {

    fun attempt(
        component: String,
        held: Boolean,
        run: (Array<String>) -> String,
        log: (String) -> Unit,
        pause: (Long) -> Unit = { Thread.sleep(it) },
    ): Boolean {
        if (held) {
            log("notify: listener grant=asks")
            return false
        }
        run(arrayOf("cmd", "notification", "allow_listener", component))
        // The grant command is silent and the settings write can lag a moment
        // behind it (seen on API 36); poll briefly -- the listener list is the
        // truth, but the first read right after the command may be stale.
        var granted = false
        for (attempt in 1..POLLS) {
            granted = run(arrayOf("settings", "get", "secure", "enabled_notification_listeners"))
                .contains(component)
            if (granted) break
            pause(POLL_MS)
        }
        log("notify: listener grant=$granted")
        return granted
    }

    private const val POLLS = 15
    private const val POLL_MS = 200L
}
