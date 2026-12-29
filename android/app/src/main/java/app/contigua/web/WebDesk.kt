package app.contigua.web

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.ParcelFileDescriptor
import app.contigua.app.Prefs
import app.contigua.e2ee.PhoneIdentity
import app.contigua.server.PathIo
import app.contigua.server.failureClasses
import java.io.IOException
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** What the phone says about a browser's QR, until the pairing card takes over (WEB-2, WEB-7). */
enum class WebNotice { CONNECTING, CONNECTIONS_OFF, PAIRINGS_OFF, NOT_LOCAL, NO_SERVER, FAILED }

/**
 * The deck's side of browsers: the one idle connection to the meeting server, the answers it carries, and the gates. Without a
 * paired browser or a scan it holds no thread, no connection and no library (WEB-10).
 */
internal class WebDesk(
    private val ctx: Context,
    origin: String,
    /** This end goes to whoever serves; false when nobody does. */
    private val serve: (ParcelFileDescriptor, ByteArray, ByteArray?) -> Boolean,
    /** Somebody serves: right after a start nobody does yet. */
    private val serving: () -> Boolean,
    private val notice: (WebNotice?) -> Unit,
    private val log: (String) -> Unit,
) {
    private val meet = MeetClient(origin)
    private val turn = java.util.concurrent.ScheduledThreadPoolExecutor(1, daemon("contigua-meet")).apply {
        setKeepAliveTime(10, TimeUnit.SECONDS)
        allowCoreThreadTimeOut(true)
        removeOnCancelPolicy = true
    }
    private val calls = Executors.newCachedThreadPool(daemon("contigua-meet-call"))
    private val networks = ctx.getSystemService(ConnectivityManager::class.java)
    private val local = LocalNetworks(networks)

    private val host = object : WebHost {
        override val library: RtcLibrary get() = NativeRtc
        override fun identity(): WebIdentity? =
            runCatching { PhoneIdentity.load(ctx)?.let { WebIdentity.of(it.certPem, it.keyP8) } }.getOrNull()
        override fun phoneId(): String = MeetClient.phoneId(Prefs.meetSecret(ctx))
        override fun browsers(): List<PairedBrowser> = Prefs.paired(ctx).mapNotNull { mac ->
            mac.noteKey?.let { PairedBrowser(hex(mac.macFp), hex(it)) }
        }
        override fun isOwn(address: String): Boolean =
            local.addresses().any { (own, _) -> own.contentEquals(runCatching { InetAddress.getByName(address).address }.getOrNull()) }
        override fun isLocal(address: ByteArray): Boolean = onLink(address, local.addresses())
        override fun handOver(fingerprint: ByteArray, exporter: ByteArray?): PathIo? {
            val (mine, theirs) = runCatching { FdIo.pair() }.getOrNull() ?: return null
            val served = runCatching { serve(theirs, fingerprint, exporter) }
                .onFailure { log("web: hand over failed: ${failureClasses(it)}") }.getOrDefault(false)
            if (served) return FdIo(mine)
            runCatching { theirs.close() }
            runCatching { mine.close() }
            return null
        }
        override fun invitation(end: InviteEnd) {
            val said = when (end) {
                InviteEnd.CONNECTED -> null
                InviteEnd.STOPPED -> return // whoever stopped it has seen to the card
                InviteEnd.NOT_LOCAL -> WebNotice.NOT_LOCAL
                InviteEnd.FAILED -> WebNotice.FAILED
            }
            asked = null
            notice(said)
            settle()
        }
        override fun log(line: String) = this@WebDesk.log(line)
    }
    private val gates = WebGates(host)

    // ---- what the deck tells it --------------------------------------------------

    /** The paired computers or the gates moved. */
    fun changed() {
        val allowed = Prefs.isAllowConnections(ctx)
        if (!allowed) {
            gates.stop()
            if (asked != null) notice(null)
            asked = null
        }
        on(ListenEvent.Wanted(allowed && host.browsers().isNotEmpty()))
    }

    /** The note key of a browser that has just paired; null for a Mac. */
    fun paired(fingerprint: String): String? = gates.takeNoteKey(fingerprint)?.let(app.contigua.proto.Crypto::toHex)

    fun forgotten(fingerprint: String) = gates.stop(hex(fingerprint))

    fun stop() {
        asked = null
        on(ListenEvent.Wanted(false))
        gates.stop()
    }

    /** The scan being answered, so what an older or a cancelled one still brings is ignored. */
    @Volatile private var asked: WebInvite? = null

    /** The person changed their mind. */
    fun cancelled() {
        asked = null
        gates.cancelInvitation()
        settle()
    }

    /** The person opened a browser's QR here. The gates are on: the caller has asked. */
    fun invited(invite: WebInvite) {
        cancelled()
        asked = invite
        settle()
        notice(WebNotice.CONNECTING)
        calls.execute {
            // The scan may be what started the app; an offer can be read once only, so it waits for the phone server.
            for (i in 0 until READY_MS / STEP_MS) if (!serving()) Thread.sleep(STEP_MS.toLong())
            try {
                val offer = meet.offer(invite.id)
                if (asked !== invite) return@execute
                gates.invited(invite, offer) { sealed ->
                    calls.execute {
                        runCatching { meet.answer(invite.id, sealed) }.onFailure { log("web: answer failed: ${why(it)}") }
                    }
                }
            } catch (e: IOException) {
                log("web: invitation failed: ${why(e)}")
                if (asked !== invite) return@execute
                asked = null
                settle()
                notice(if (e is MeetClient.Refused) WebNotice.FAILED else WebNotice.NO_SERVER)
            }
        }
    }

    // ---- the idle connection -----------------------------------------------------

    private var state: ListenState = ListenState.Off
    private var stream: MeetClient.Stream? = null
    /** Which try is the current one: what an older one still says is ignored. */
    private var current = 0
    private var due: ScheduledFuture<*>? = null
    private var watching: ConnectivityManager.NetworkCallback? = null

    private fun on(event: ListenEvent) = turn.execute {
        val (next, actions) = ListenMachine.step(state, event)
        if (next != state) log("meet: ${token(state)} -> ${token(next)}")
        state = next
        actions.forEach(::perform)
        watch(next != ListenState.Off)
        settle()
    }

    /** What is followed only while there is a browser to follow it for. */
    private fun settle() = turn.execute { local.follow(state != ListenState.Off || asked != null) }

    private fun perform(action: ListenAction) {
        when (action) {
            ListenAction.Connect -> connect(++current)
            ListenAction.Disconnect -> {
                current++
                val old = stream
                stream = null
                if (old != null) calls.execute { runCatching { old.close() } }
            }
            is ListenAction.Wait -> due = turn.schedule({ on(ListenEvent.Due) }, action.ms, TimeUnit.MILLISECONDS)
            ListenAction.CancelWait -> due?.cancel(false)
        }
    }

    private fun connect(mine: Int) = calls.execute {
        fun ifCurrent(event: ListenEvent) = turn.execute { if (mine == current) on(event) }
        try {
            meet.listen(Prefs.meetSecret(ctx)).use { open ->
                turn.execute { if (mine == current) stream = open else calls.execute { runCatching { open.close() } } }
                ifCurrent(ListenEvent.Opened)
                while (true) {
                    val note = open.next() ?: break
                    gates.arrived(note.sealed) { sealed ->
                        calls.execute { runCatching { meet.reply(note.reply, sealed) }.onFailure { log("web: reply failed: ${why(it)}") } }
                    }
                }
            }
        } catch (e: IOException) {
            log("meet: ${why(e)}")
        }
        ifCurrent(ListenEvent.Lost)
    }

    /** Only while it is wanted: a new network makes the old connection useless, and one that is back ends the wait. */
    private fun watch(on: Boolean) {
        if (on == (watching != null)) return
        val manager = networks ?: return
        if (on) {
            val callback = object : ConnectivityManager.NetworkCallback() {
                private var last: Network? = null
                private var first = true
                override fun onAvailable(network: Network) {
                    if (!first && network != last) on(ListenEvent.NetworkChanged)
                    first = false
                    last = network
                }
                override fun onLost(network: Network) { last = null }
            }
            watching = callback
            runCatching { manager.registerDefaultNetworkCallback(callback) }
        } else {
            watching?.let { runCatching { manager.unregisterNetworkCallback(it) } }
            watching = null
        }
    }

    private fun why(e: Throwable): String = if (e is MeetClient.Refused) "status ${e.status}" else failureClasses(e)

    private fun token(state: ListenState): String = when (state) {
        ListenState.Off -> "off"
        is ListenState.Connecting -> "connecting"
        ListenState.Listening -> "listening"
        is ListenState.Waiting -> "waiting"
    }

    private companion object {
        const val READY_MS = 10_000
        const val STEP_MS = 100
        fun daemon(name: String) = java.util.concurrent.ThreadFactory { Thread(it, name).apply { isDaemon = true } }
        fun hex(text: String): ByteArray = ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    }
}
