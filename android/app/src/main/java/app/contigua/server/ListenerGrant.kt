package app.contigua.server

/**
 * `cmd notification allow_listener` at shell UID (docs/design/notify.md): the
 * phone's one attempt to honour the Mac's opt-in by itself (NOTIFY-2). [run]
 * runs one argv (no shell) and returns its output, "" on any failure.
 */
internal object ListenerGrant {

    fun attempt(
        component: String,
        run: (Array<String>) -> String,
        log: (String) -> Unit,
        pause: (Long) -> Unit = { Thread.sleep(it) },
    ): Boolean {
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
        log("notify: listener grant=$granted component=$component")
        return granted
    }

    private const val POLLS = 15
    private const val POLL_MS = 200L
}
