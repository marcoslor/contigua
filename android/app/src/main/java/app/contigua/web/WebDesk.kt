package app.contigua.web

import android.content.Context
import android.net.ConnectivityManager
import android.os.ParcelFileDescriptor
import app.contigua.app.Prefs
import app.contigua.e2ee.KeyPin
import app.contigua.e2ee.PhoneIdentity
import app.contigua.proto.Crypto
import app.contigua.server.PathIo
import app.contigua.server.failureClasses
import java.io.IOException
import java.net.DatagramSocket
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit

/** What the phone says about a browser's QR, until the pairing card takes over (WEB-2, WEB-7). */
enum class WebNotice { CONNECTING, CONNECTIONS_OFF, PAIRINGS_OFF, NOT_LOCAL, NO_SERVER, FAILED }

/**
 * The deck's side of browsers: the port they call, the cards that say where it is, and the gates. Without a paired browser or a
 * scan it holds no thread, no port and no library (WEB-10).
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
    private val boxes = BoxClient(origin)
    private val turn = ScheduledThreadPoolExecutor(1, daemon("contigua-web-desk")).apply {
        setKeepAliveTime(10, TimeUnit.SECONDS)
        allowCoreThreadTimeOut(true)
        removeOnCancelPolicy = true
    }
    private val calls = Executors.newCachedThreadPool(daemon("contigua-web-call"))
    private val local: LocalNetworks = LocalNetworks(ctx.getSystemService(ConnectivityManager::class.java)) { settle() }

    private val host: WebHost = object : WebHost {
        override val library: RtcLibrary get() = NativeRtc
        override fun identity(): WebIdentity? =
            runCatching { PhoneIdentity.load(ctx)?.let { WebIdentity.of(it.certPem, it.keyP8) } }.getOrNull()
        override fun certificate(): WebCertificate = PhoneIdentity.forBrowsers(ctx).let {
            WebCertificate(it.certPem, it.keyP8, KeyPin.digest(PhoneIdentity.der(it.certPem)))
        }
        override fun browsers(): List<PairedBrowser> = paired().map { PairedBrowser(unhex(it.macFp), WebKey(unhex(it.webKey!!))) }
        override fun port(other: Boolean): Int = Prefs.webPort(ctx).takeIf { it != 0 && !other }
            ?: DatagramSocket().use { it.localPort }.also { Prefs.setWebPort(ctx, it) }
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
        override fun busy(on: Boolean) {
            busy = on
            settle()
        }
        override fun door(card: WebCard?) {
            this@WebDesk.card = card
            on(if (card == null) CardEvent.Shut else CardEvent.Changed)
        }
        override fun log(line: String) = this@WebDesk.log(line)
    }
    private val gates: WebGates = WebGates(host)

    private fun paired(): List<Prefs.PairedMac> = Prefs.paired(ctx).filter { it.isBrowser }

    // ---- what the deck tells it --------------------------------------------------

    /** The scan being answered, so what an older or a cancelled one still brings is ignored. */
    @Volatile private var asked: WebKey? = null
    /** The card a scan was answered with: its browser knows it already. */
    @Volatile private var left: WebCard? = null
    /** A connection is up, perhaps of a browser that is not paired yet. */
    @Volatile private var busy = false
    @Volatile private var stopped = false
    /** What browsers can call now. */
    @Volatile private var card: WebCard? = null

    /** The paired computers or the gates moved. */
    fun changed() {
        stopped = false
        if (!Prefs.isAllowConnections(ctx)) {
            gates.stop()
            if (asked != null) notice(null)
            asked = null
        }
        settle()
        turn.execute { sweep() }
        if (card != null) on(CardEvent.Changed)
    }

    /** The key of a browser that has just paired; null for a Mac. */
    fun paired(fingerprint: String): String? = gates.takeKey(fingerprint)?.let { key ->
        left?.let { told(fingerprint, Prefs.ToldCard(Crypto.toHex(key), digest(it), 0)) }
        Crypto.toHex(key)
    }

    fun forgotten(fingerprint: String) = gates.stop(unhex(fingerprint))

    fun stop() {
        asked = null
        stopped = true
        gates.stop()
        settle()
    }

    /** The person changed their mind. */
    fun cancelled() {
        asked = null
        gates.cancelInvitation()
        settle()
    }

    /** The person opened a browser's QR here. The gates are on: the caller has asked. */
    fun invited(key: WebKey) {
        if (asked?.box == key.box) return // the camera opened the same link twice
        cancelled()
        stopped = false
        asked = key
        settle()
        notice(WebNotice.CONNECTING)
        calls.execute {
            // The scan may be what started the app, so it waits for the phone server, and for the port.
            for (i in 0 until READY_MS / STEP_MS) if (!serving() || card == null) Thread.sleep(STEP_MS.toLong())
            val mine = card
            if (asked !== key) return@execute
            if (mine == null) return@execute failed(key, if (local.place() == null) WebNotice.NOT_LOCAL else WebNotice.FAILED)
            left = mine
            // Before the card is there to read: the browser calls at once.
            gates.invited(key)
            try {
                boxes.leave(key, mine)
            } catch (e: IOException) {
                log("web: card not left: ${why(e)}")
                failed(key, if (e is BoxClient.Refused) WebNotice.FAILED else WebNotice.NO_SERVER)
            }
        }
    }

    private fun failed(key: WebKey, why: WebNotice) {
        if (asked !== key) return
        log("web: scan: ${why.name.lowercase()}")
        cancelled()
        notice(why)
    }

    /** The door is where browsers can call, for as long as one may. */
    private fun settle(): Unit = turn.execute {
        val wanted = !stopped && Prefs.isAllowConnections(ctx) && (asked != null || busy || paired().isNotEmpty())
        local.follow(wanted)
        gates.door(if (wanted) local.place() else null)
    }

    // ---- the cards at the server -------------------------------------------------

    private var state: CardState = CardState.Still
    private var due: ScheduledFuture<*>? = null
    /** Which writing is the current one: what an older one still says is ignored. */
    private var current = 0

    private fun on(event: CardEvent): Unit = turn.execute { step(event) }

    private fun step(event: CardEvent) {
        val (next, actions) = CardMachine.step(state, event)
        state = next
        for (action in actions) when (action) {
            CardAction.Write -> write(++current)
            is CardAction.Wait -> due = turn.schedule({ step(CardEvent.Due) }, action.ms, TimeUnit.MILLISECONDS)
            CardAction.CancelWait -> due?.cancel(false)
        }
    }

    /** To each browser that was last told something else. One that is to be forgotten will not need it. */
    private fun write(mine: Int) = calls.execute {
        val result = try {
            for (browser in paired()) {
                val card = card ?: break
                val known = Prefs.toldCards(ctx)[browser.macFp]
                val now = System.currentTimeMillis()
                val old = known?.let { it.at != 0L && now - it.at > KEEP_FRESH_MS } == true
                if (browser.temporary || (known?.digest == digest(card) && !old)) continue
                boxes.replace(WebKey(unhex(browser.webKey!!)), card)
                told(browser.macFp, Prefs.ToldCard(browser.webKey, digest(card), now))
                log("web: card written")
            }
            CardEvent.Written
        } catch (e: IOException) {
            log("web: card not written: ${why(e)}")
            CardEvent.Failed
        }
        turn.execute { if (mine == current) step(result) }
    }

    private fun told(browser: String, card: Prefs.ToldCard) = Prefs.setToldCards(ctx) { it + (browser to card) }

    /** Browsers that are gone take their cards with them; one the server does not hear about ends there by itself. */
    private fun sweep() {
        val here = paired().associate { it.macFp to it.webKey }
        val gone = Prefs.toldCards(ctx).filter { (browser, card) -> here[browser] != card.key }
        if (gone.isEmpty()) return
        Prefs.setToldCards(ctx) { it - gone.keys }
        for (card in gone.values) if (card.at != 0L) calls.execute {
            runCatching { boxes.remove(WebKey(unhex(card.key))) }.onFailure { log("web: card not removed: ${why(it)}") }
        }
    }

    private fun digest(card: WebCard): String = Crypto.toHex(KeyPin.digest(card.encode()).copyOf(8))

    private fun why(e: Throwable): String = if (e is BoxClient.Refused) "status ${e.status}" else failureClasses(e)

    private companion object {
        const val READY_MS = 10_000
        const val STEP_MS = 100
        /** A third of what the server keeps it for. */
        const val KEEP_FRESH_MS = 30L * 24 * 60 * 60 * 1000
        fun daemon(name: String) = ThreadFactory { Thread(it, name).apply { isDaemon = true } }
    }
}
