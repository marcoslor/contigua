package app.contigua.server

/**
 * The notification gate (docs/design/notify.md, NOTIFY-1). The phone's own
 * sharing switch ([SharedSwitch]) opens it; the phone's notification-listener
 * grant decides whether it can be honoured. A missing grant while sharing is on
 * is `NO_ACCESS`, which the Mac shows as "Allow notification access on the
 * phone" and the phone shows as an attention item.
 */
enum class NotifyGate { OFF, FORWARDING, NO_ACCESS }

fun notifyGate(sharingOn: Boolean, listenerGranted: Boolean): NotifyGate = when {
    !sharingOn -> NotifyGate.OFF
    listenerGranted -> NotifyGate.FORWARDING
    else -> NotifyGate.NO_ACCESS
}

/**
 * `notify.state`: `on` says forwarding is live. `reason` `no_access` says the
 * switch is on and the listener grant is missing. `unset` says nobody has
 * chosen on this phone yet, so a Mac may hand over the choice it stored before
 * the phone owned the switch (NOTIFY-27).
 */
fun notifyStateMessage(gate: NotifyGate, choice: SharedChoice = SharedChoice.UNKNOWN): Map<String, Any?> {
    val message = linkedMapOf<String, Any?>(
        "t" to "notify.state",
        "on" to (gate == NotifyGate.FORWARDING),
    )
    if (gate == NotifyGate.NO_ACCESS) message["reason"] = "no_access"
    if (choice == SharedChoice.UNSET) message["unset"] = true
    return message
}

/** The phone's home needs a way to fix the grant only in this case. */
fun needsNotificationAccessAttention(gate: NotifyGate): Boolean = gate == NotifyGate.NO_ACCESS
