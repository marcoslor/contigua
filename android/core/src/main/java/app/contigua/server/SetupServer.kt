package app.contigua.server

import java.net.Socket
import javax.net.ssl.SSLSocket

/**
 * The app's own listener while the shell service is not there (PAIR-39): the
 * same [Server], so the same TLS, handshake pool, gate and slots, with
 * [SetupSession] in place of [Session]. What the app vouches for goes through
 * the same [AppLink] machine as in the shell service, so forgetting a Mac or
 * every Mac ends a setup session the same way (PAIR-20, PAIR-30).
 */
class SetupServer(
    private val device: () -> SetupDevice,
    private val gates: () -> GateSettings?,
    private val needs: () -> SetupNeeds,
    private val callback: DeckCallback,
    /** A pairing began or is over; only the running listener's own is reported. */
    private val pairingChanged: (Boolean) -> Unit,
    private val exporter: (SSLSocket) -> ByteArray?,
    private val log: (String) -> Unit = {},
    private val autoApprove: () -> Boolean = { false },
    private val applyKeepalive: (Socket) -> Int = { Server.NO_DESCRIPTOR },
) : PairingStore {

    @Volatile private var link: AppLink.State = AppLink.State.Unlinked
    @Volatile private var server: Server? = null

    /** Outlives a listener: closing and opening it again must not end a cooldown early (M-1). */
    private val cooldown = PairCooldown()

    private val linked: AppLink.State.Linked? get() = link as? AppLink.State.Linked

    /** Listens on a new port and returns it; the running one's while it runs. */
    @Synchronized
    fun start(): Int {
        server?.let { return it.port }
        lateinit var mine: Server
        mine = Server(
            factory = { socket, plain, hello -> session(socket, plain, hello.orEmpty()) { mine } },
            log = log,
            selfCertProvider = { linked?.certPem.orEmpty() },
            selfKeyProvider = { linked?.keyP8.orEmpty() },
            gateProvider = gates,
            pinnedPeerFpsProvider = { snapshot().map { it.macFpHex } },
            onVersionRefused = { callback.onVersionRefused(it) },
            applyKeepalive = applyKeepalive,
        )
        val port = mine.start()
        server = mine
        return port
    }

    @Synchronized
    fun stop() {
        val old = server ?: return
        server = null
        old.stop()
    }

    val running: Boolean get() = server != null

    /** PATH-56, while this listener serves; false when it does not. */
    fun handOver(socket: PathSocket): Boolean {
        val now = server ?: return false
        now.handOver(socket)
        return true
    }

    private fun session(
        socket: Socket,
        plain: Socket,
        hello: Map<String, Any?>,
        owner: () -> Server,
    ): SetupSession {
        val tls = Session.TlsView.from(socket, exporter)
        return SetupSession(
            socket = socket,
            plainSocket = plain,
            hello = hello,
            device = device,
            needs = needs,
            store = this,
            callback = callback,
            gates = gates,
            tls = tls,
            selfCert = { linked?.certPem.orEmpty() },
            cooldown = cooldown,
            autoApprove = autoApprove(),
            pairingChanged = { open -> if (server === owner()) pairingChanged(open) },
            log = log,
            claimSlot = { session -> owner().claimSlot(session, tls.peerFingerprint()) },
        )
    }

    /** The app's identity and paired Macs, on every change ([AppPush]). */
    fun push(event: AppLink.Event.AppPushed) = apply(event)

    fun applyGates() {
        server?.applyGates()
    }

    fun needsChanged() {
        for (session in server?.liveSessions().orEmpty()) (session as? SetupSession)?.needsChanged()
    }

    fun respondPairing(requestId: String, allow: Boolean) {
        server?.respondPairing(requestId, allow)
    }

    override fun snapshot(): List<PairedClient> = linked?.pairs.orEmpty()

    override fun add(client: PairedClient) = apply(AppLink.Event.PhonePaired(client))

    @Synchronized
    private fun apply(event: AppLink.Event) {
        val transition = AppLink.transition(link, event)
        link = transition.state
        for (action in transition.actions) {
            when (action) {
                is AppLink.Action.NOTIFY_FORGOTTEN -> server?.notifyForgotten(action.macClientIds)
                is AppLink.Action.DROP_MACS -> server?.dropMacs(action.macFps)
                AppLink.Action.DROP_SESSIONS -> server?.dropSessions()
                AppLink.Action.FORGET_CACHE -> server?.forgetCachedIdentity()
            }
        }
    }
}
