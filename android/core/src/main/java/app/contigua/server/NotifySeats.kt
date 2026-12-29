package app.contigua.server

/** What the app's listener is told, from every Mac's gate (NOTIFY-32). */
internal data class NotifyAnswer(val forward: Boolean, val reason: String?)

internal fun combineNotify(gates: Collection<NotifyGate>): NotifyAnswer = NotifyAnswer(
    forward = NotifyGate.FORWARDING in gates,
    reason = if (NotifyGate.NO_ACCESS in gates) "no_access" else null,
)

/**
 * The app's one notification listener, shared by the sessions of several Macs:
 * it reads while one of them forwards, and its attention item stays while one
 * that asked still needs the grant.
 */
class NotifySeats(
    /** Tells the app; `asker` is the Mac that wants the active set now, or null. */
    private val tell: (forward: Boolean, reason: String?, asker: String?) -> Unit,
) {
    private val gates = LinkedHashMap<Any, NotifyGate>()
    private var told = NotifyAnswer(forward = false, reason = null)

    /** [asker] is set when this Mac asks for what is showing on the phone (NOTIFY-1). */
    @Synchronized
    fun set(session: Any, gate: NotifyGate, asker: String?) {
        if (gate == NotifyGate.OFF) gates.remove(session) else gates[session] = gate
        val now = combineNotify(gates.values)
        val wants = asker.takeIf { gate == NotifyGate.FORWARDING }
        // A missing grant is repeated: an app that came late still learns it.
        if (now == told && wants == null && gate != NotifyGate.NO_ACCESS) return
        told = now
        tell(now.forward, now.reason, wants)
    }
}
