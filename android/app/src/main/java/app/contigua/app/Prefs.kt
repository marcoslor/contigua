package app.contigua.app

import android.content.Context
import app.contigua.proto.Crypto
import app.contigua.proto.Json

/** Small owned store for the app process: identity, paired clients, enable flag. */
object Prefs {

    private const val FILE = "contigua"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_ALLOW_CONNECTIONS = "allow_connections"
    /** PHONE-29: while connections are off, when they come back on by themselves (epoch ms; 0 = no pause). */
    private const val KEY_ALLOW_CONNECTIONS_OFF_UNTIL = "allow_connections_off_until"
    private const val KEY_ALLOW_PAIRINGS = "allow_pairings"
    /** SHARE-25, PHONE-31: "Share open webpage"; off until the person turns it on. */
    const val KEY_ALLOW_PAGE_READ = "allow_page_read"
    private const val KEY_DEVICE_ID = "device_id"
    private const val KEY_DEVICE_NAME = "device_name"
    private const val KEY_PAIRED = "paired"

    /**
     * Forget all owes the shell the removal of Contigua's companion
     * association (PHONE-24) until a push carried it to a bound shell service.
     */
    private const val KEY_FORGET_ASSOCIATION = "forget_association"
    /** The port browsers call (WEB-10); 0 before the first. */
    private const val KEY_WEB_PORT = "web_port"
    private const val KEY_WEB_CARDS = "web_cards"
    private const val KEY_ONBOARDING_DONE = "onboarding_done"
    private const val KEY_NOTIFY_HELD = "notify_held"
    private const val KEY_BATTERY_REQUESTED = "battery_requested"
    /** ISS-100: the process was restarted for a binder since the last Ready. */
    private const val KEY_SHELL_RESTARTED = "shell_restarted_for_binder"
    data class PairedMac(
        val clientId: String,
        val name: String,
        /** v2: the Mac cert's point fingerprint (64 lowercase hex), not a key. */
        val macFp: String,
        /** Local epoch millis of the last successful pairing, 0 if unknown. */
        val lastConnected: Long = 0,
        /** What a browser and this phone share, 64 hex (WEB-9); null for a Mac. */
        val webKey: String? = null,
        /** A browser to forget once its session is over (WEB-14). */
        val temporary: Boolean = false,
    ) {
        val isBrowser: Boolean get() = webKey != null
    }

    private fun sp(ctx: Context) = ctx.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun isEnabled(ctx: Context): Boolean = sp(ctx).getBoolean(KEY_ENABLED, false)

    fun setEnabled(ctx: Context, value: Boolean) = sp(ctx).edit().putBoolean(KEY_ENABLED, value).apply()

    /**
     * The master connection gate (docs/PROTOCOL.md "Error codes"). ON by
     * default; OFF refuses every Mac, paired or not, and drops live sessions.
     * The shell server defaults to refused until the app pushes this value, so
     * an unreadable setting fails closed.
     */
    fun isAllowConnections(ctx: Context): Boolean =
        sp(ctx).getBoolean(KEY_ALLOW_CONNECTIONS, true)

    /**
     * Sets the gate and clears any pause. The app's writers go through
     * `ConnectionsControl` (PHONE-29), which also moves the resume alarm and
     * publishes the change; this is the raw store tests set state with.
     */
    fun setAllowConnections(ctx: Context, value: Boolean) = setConnections(ctx, value, 0L)

    /** PHONE-29: the pause's end while connections are paused, else 0. */
    fun connectionsOffUntil(ctx: Context): Long =
        sp(ctx).getLong(KEY_ALLOW_CONNECTIONS_OFF_UNTIL, 0L)

    /**
     * PHONE-29: the master gate's two stored values in one edit, so no reader
     * sees a pause's end without its "off" or the other way round. Written
     * only by `ConnectionsControl`, the one performer of the gate's machine.
     */
    fun setConnections(ctx: Context, allow: Boolean, offUntilMs: Long) =
        sp(ctx).edit()
            .putBoolean(KEY_ALLOW_CONNECTIONS, allow)
            .putLong(KEY_ALLOW_CONNECTIONS_OFF_UNTIL, offUntilMs)
            .apply()

    /** Whether an unknown Mac may start a pairing. Paired Macs are unaffected. */
    fun isAllowPairings(ctx: Context): Boolean =
        sp(ctx).getBoolean(KEY_ALLOW_PAIRINGS, true)

    fun setAllowPairings(ctx: Context, value: Boolean) =
        sp(ctx).edit().putBoolean(KEY_ALLOW_PAIRINGS, value).apply()

    /** SHARE-25, PHONE-31: the phone owns this value; default off (personal data is opt-in). */
    fun isAllowPageRead(ctx: Context): Boolean =
        sp(ctx).getBoolean(KEY_ALLOW_PAGE_READ, false)

    fun setAllowPageRead(ctx: Context, value: Boolean) =
        sp(ctx).edit().putBoolean(KEY_ALLOW_PAGE_READ, value).apply()

    fun isOnboardingDone(ctx: Context): Boolean = sp(ctx).getBoolean(KEY_ONBOARDING_DONE, false)

    fun setOnboardingDone(ctx: Context, value: Boolean) =
        sp(ctx).edit().putBoolean(KEY_ONBOARDING_DONE, value).apply()

    /**
     * Whether Contigua has ever had notification access here (NOTIFY-2). Without
     * it now, the person took it away, and it is theirs to give again.
     */
    fun isNotifyHeld(ctx: Context): Boolean = sp(ctx).getBoolean(KEY_NOTIFY_HELD, false)

    fun setNotifyHeld(ctx: Context) = sp(ctx).edit().putBoolean(KEY_NOTIFY_HELD, true).apply()

    fun isBatteryRequested(ctx: Context): Boolean = sp(ctx).getBoolean(KEY_BATTERY_REQUESTED, false)

    fun setBatteryRequested(ctx: Context, value: Boolean) =
        sp(ctx).edit().putBoolean(KEY_BATTERY_REQUESTED, value).apply()

    /**
     * ISS-100: an automatic process restart for a lost binder happens once per
     * episode. The flag is written before the process dies and cleared on Ready,
     * so the new process never starts a restart loop.
     */
    fun isShellRestartedForBinder(ctx: Context): Boolean =
        sp(ctx).getBoolean(KEY_SHELL_RESTARTED, false)

    fun setShellRestartedForBinder(ctx: Context, value: Boolean) =
        sp(ctx).edit().putBoolean(KEY_SHELL_RESTARTED, value).apply()

    /** Stable random 16-hex id advertised over mDNS. */
    fun deviceId(ctx: Context): String {
        val sp = sp(ctx)
        sp.getString(KEY_DEVICE_ID, null)?.let { if (it.length == 16) return it }
        val id = Crypto.toHex(Crypto.randomBytes(8))
        sp.edit().putString(KEY_DEVICE_ID, id).apply()
        return id
    }

    /** Also the mDNS instance name and the `name` in `welcome`. */
    fun deviceName(ctx: Context): String =
        DeviceName.resolve(sp(ctx).getString(KEY_DEVICE_NAME, null), DeviceName.model()) { DeviceName.system(ctx) }

    fun paired(ctx: Context): List<PairedMac> {
        val raw = sp(ctx).getString(KEY_PAIRED, null) ?: return emptyList()
        val list = runCatching { Json.asList(Json.parse(raw)) }.getOrNull() ?: return emptyList()
        return list.mapNotNull { entry ->
            val m = Json.asObject(entry) ?: return@mapNotNull null
            val id = Json.str(m["clientId"]) ?: return@mapNotNull null
            // The current record carries the Mac cert's point fingerprint; an
            // entry without a well-formed one is not a record and is ignored.
            val pin = Json.str(m["macFp"]) ?: return@mapNotNull null
            if (pin.length != 64) return@mapNotNull null
            PairedMac(id, Json.str(m["name"]) ?: "Mac", pin.lowercase(), Json.long(m["lastConnected"]) ?: 0,
                Json.str(m["webKey"])?.takeIf { it.length == 64 }, Json.bool(m["temporary"]) == true)
        }
    }

    /**
     * [macs] with [clientId]'s `lastConnected` moved to [at]; the other rows keep
     * theirs. Pure so the session-start/end bookkeeping is JVM-testable.
     */
    fun stamped(macs: List<PairedMac>, clientId: String, at: Long): List<PairedMac> =
        macs.map { if (it.clientId == clientId) it.copy(lastConnected = at) else it }

    /** A session started or ended: remember when this Mac was last live. */
    fun touchLastConnected(ctx: Context, clientId: String, at: Long) {
        val macs = paired(ctx)
        if (macs.none { it.clientId == clientId }) return
        save(ctx, stamped(macs, clientId, at))
    }

    fun addPaired(ctx: Context, mac: PairedMac) {
        val next = paired(ctx).filterNot { it.clientId == mac.clientId } + mac
        save(ctx, next)
    }

    /** WEB-14: [macFp] goes when its session does. */
    fun setTemporary(ctx: Context, macFp: String) =
        save(ctx, paired(ctx).map { if (it.macFp == macFp) it.copy(temporary = true) else it })

    fun webPort(ctx: Context): Int = sp(ctx).getInt(KEY_WEB_PORT, 0)

    fun setWebPort(ctx: Context, port: Int) = sp(ctx).edit().putInt(KEY_WEB_PORT, port).apply()

    /**
     * The card a browser was last told, as a digest, with the key of its box, so that it can be taken away once the browser is
     * forgotten. [at]: when it was written to the server; 0 for one the browser got by its scan (docs/MEET.md).
     */
    data class ToldCard(val key: String, val digest: String, val at: Long)

    /** By the browser's fingerprint. */
    fun toldCards(ctx: Context): Map<String, ToldCard> {
        val all = runCatching { Json.parseObject(sp(ctx).getString(KEY_WEB_CARDS, null) ?: "{}") }.getOrNull().orEmpty()
        return all.mapNotNull { (browser, entry) ->
            val c = Json.asObject(entry) ?: return@mapNotNull null
            val key = Json.str(c["key"])?.takeIf { it.length == 64 } ?: return@mapNotNull null
            browser to ToldCard(key, Json.str(c["digest"]).orEmpty(), Json.long(c["at"]) ?: 0)
        }.toMap()
    }

    @Synchronized
    fun setToldCards(ctx: Context, change: (Map<String, ToldCard>) -> Map<String, ToldCard>) {
        val next = change(toldCards(ctx)).mapValues { (_, c) -> mapOf("key" to c.key, "digest" to c.digest, "at" to c.at) }
        sp(ctx).edit().putString(KEY_WEB_CARDS, Json.encode(next)).apply()
    }

    fun forget(ctx: Context, clientId: String) {
        save(ctx, paired(ctx).filterNot { it.clientId == clientId })
    }

    private fun save(ctx: Context, macs: List<PairedMac>) {
        val json = Json.encode(
            macs.map {
                mapOf(
                    "clientId" to it.clientId,
                    "name" to it.name,
                    "macFp" to it.macFp,
                    "lastConnected" to it.lastConnected,
                    "webKey" to it.webKey,
                    "temporary" to it.temporary,
                )
            },
        )
        sp(ctx).edit().putString(KEY_PAIRED, json).apply()
    }

    /** The payload pushed to the shell service via setPairedClients. */
    fun serviceStateJson(ctx: Context): String {
        val self = runCatching {
            val id = app.contigua.e2ee.PhoneIdentity.ensure(ctx)
            mapOf("certPem" to id.certPem, "keyP8" to id.keyP8)
        }.getOrNull()
        val identityFp = self
            ?.let { app.contigua.e2ee.IdentityPin.of(it["certPem"] as String) }
            .orEmpty()
        return Json.encode(
            mapOf(
                "deviceId" to deviceId(ctx),
                "deviceName" to deviceName(ctx),
                // The shell compares this with what it holds on every push: a
                // different identity means the app's data was cleared or the
                // person forgot all Macs (docs/design/e2ee.md §10).
                "identityFp" to identityFp,
                "clients" to paired(ctx).map { mapOf("clientId" to it.clientId, "name" to it.name, "macFp" to it.macFp) },
                "self" to self,
                // PHONE-24: rides every push until one is delivered (pushState).
                "forgetAssociation" to sp(ctx).getBoolean(KEY_FORGET_ASSOCIATION, false),
                "notifyHeld" to isNotifyHeld(ctx),
            ),
        )
    }

    /**
     * The one push of [serviceStateJson] to the shell service: [send] is the
     * binder call and throws when no service is bound. Once a push that
     * carried the association's removal went through, the removal is no
     * longer owed (PHONE-24).
     */
    fun pushState(ctx: Context, send: (String) -> Unit) {
        val owed = sp(ctx).getBoolean(KEY_FORGET_ASSOCIATION, false)
        val json = serviceStateJson(ctx)
        // The app's own listener vouches for the same Macs (PAIR-39), and it is
        // the one that listens when [send] has no service to reach.
        SetupListener.vouch(json)
        send(json)
        if (owed) sp(ctx).edit().remove(KEY_FORGET_ASSOCIATION).apply()
    }

    /** True while Forget all still owes the shell the association's removal. */
    fun associationRemovalOwed(ctx: Context): Boolean = sp(ctx).getBoolean(KEY_FORGET_ASSOCIATION, false)

    /**
     * Your Computers ▸ Forget all: a fresh identity and no pairings, so no
     * Mac's pin matches this phone again and every live session is dropped
     * (docs/specs/pairing.md PAIR-20). Contigua's companion association goes
     * too, on the next push that reaches the shell (PHONE-24).
     */
    fun forgetAll(ctx: Context) {
        app.contigua.e2ee.PhoneIdentity.rotate(ctx)
        sp(ctx).edit().remove(KEY_PAIRED)
            .putBoolean(KEY_FORGET_ASSOCIATION, true).apply()
    }
}
