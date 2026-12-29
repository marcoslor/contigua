package app.contigua.app

import java.util.concurrent.CopyOnWriteArrayList

/**
 * Process-wide observable state shared by the foreground service and the UI.
 * Kept deliberately simple: both live in the app process, so a singleton beats
 * a second binder.
 */
object DeckState {

    data class PendingPairing(
        val requestId: String,
        val macName: String,
        val code: String,
        /** When the prompt arrived; it answers `pair_timeout` 120 s later (PHONE-8). */
        val receivedAtMs: Long = System.currentTimeMillis(),
    )

    /** A pairing that just finished, for the home's "Paired with <Mac>." (PAIR-38). */
    data class PairedEvent(val clientId: String, val macName: String, val atMs: Long)

    @Volatile var enabled: Boolean = false
    @Volatile var shizukuRunning: Boolean = false
    @Volatile var shizukuGranted: Boolean = false
    /** The foreground service exists in this process (not "the switch is on"). */
    @Volatile var serviceRunning: Boolean = false
    @Volatile var port: Int = -1

    /** A Mac is pairing on the app's own listener (PAIR-39). */
    @Volatile var pairingOnApp: Boolean = false

    /** The app's screen is in front of the person. */
    @Volatile var onScreen: Boolean = false

    /** The connected Macs, in the order they connected (PAIR-43). */
    @Volatile var connected: List<ConnectedMac> = emptyList()
    @Volatile var paired: List<Prefs.PairedMac> = emptyList()

    /** The connected ones a share can go to: browsers take none yet. */
    val shareTargets: List<ConnectedMac>
        get() = paired.filter { it.isBrowser }.map { it.clientId }.toSet().let { web -> connected.filterNot { it.clientId in web } }

    /** What there is to say about a browser's QR (WEB-2). */
    @Volatile var web: app.contigua.web.WebNotice? = null
    @Volatile var pending: PendingPairing? = null

    /** The last finished pairing; the UI shows it once (PAIR-38). */
    @Volatile var lastPaired: PairedEvent? = null

    /** PHONE-26: the mDNS advertisement's state; [NsdState.GaveUp] is "Not visible to Macs". */
    @Volatile var advertising: NsdState = NsdState.Idle

    /** R-8/D-4: the sentence for a refused Mac version; null until a refusal. */
    @Volatile var versionSentence: String? = null

    /** ISS-100: the shell binding's last failure, or null when it is not failed. */
    @Volatile var shellFailure: ShellFailure? = null

    /**
     * The notification gate is open: the Mac asked (`notify.enable`) and the
     * phone's listener grant is live. Relayed from the shell service; the
     * listener's bridge reads it.
     */
    @Volatile var notifyForward: Boolean = false

    /**
     * The Mac asked for notifications but the listener grant is missing: the
     * home shows the notification-access attention item.
     */
    @Volatile var notifyNoAccess: Boolean = false

    private val listeners = CopyOnWriteArrayList<() -> Unit>()

    fun addListener(listener: () -> Unit) {
        listeners.add(listener)
        listener()
    }

    fun removeListener(listener: () -> Unit) {
        listeners.remove(listener)
    }

    fun notifyChanged() {
        for (l in listeners) l()
    }
}
