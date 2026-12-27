package app.contigua.server

import app.contigua.e2ee.IdentityPin
import app.contigua.e2ee.KeyPin
import app.contigua.e2ee.PairingCodeV2
import app.contigua.proto.Crypto
import app.contigua.proto.Json

/**
 * One code pairing on one connection (docs/design/e2ee.md §4, PROTOCOL
 * "Pairing"): the commitment, the code, the person's answer and what each side
 * pins. The session that holds the connection hands it the frames and does the
 * writing; every session that can pair uses this one, so there is one exchange
 * to review.
 *
 * Threads: the reader calls [request], [nonce] and [settle]. The answer and
 * the expiry come from other threads, which only record it through [post],
 * under [lock]: before `welcome` the reader is the one thread that may write
 * on the TLS socket (PATH-2).
 */
internal class PairingRoom(
    /** The owner's lock; [post] is called holding it, and it is notified after. */
    private val lock: Object,
    private val peerFingerprint: () -> ByteArray,
    private val selfFingerprint: () -> ByteArray,
    /** The TLS exporter; null fails the pairing closed (PMX-8). */
    private val exporter: () -> ByteArray?,
    private val store: PairingStore,
    private val callback: DeckCallback,
    private val cooldown: PairCooldown,
    /** How long a person has to tap Allow or Deny before the request expires. */
    private val decisionTimeoutMs: Long,
    private val autoApprove: Boolean,
    private val log: (String) -> Unit,
    private val send: (Map<String, Any?>) -> Unit,
    /** Ends the session with this error. */
    private val refuse: (code: String, message: String) -> Unit,
    /** Records an answer for the reader, which hands it to [settle]. */
    private val post: (Answer) -> Unit,
    /** The Mac is pinned and `pair.ok` is sent. */
    private val paired: (PairedClient) -> Unit,
) {
    enum class Answer { ALLOWED, DENIED, EXPIRED }

    // Guarded by [lock].
    private var pendingId: String? = null
    private var settled = false

    // The reader's own.
    private var phoneNonce: ByteArray? = null
    private var macFp = ByteArray(32)
    private var phoneFp = ByteArray(32)
    private var macId = ""
    private var macName = ""

    /**
     * `pair.request`: the phone STARTS the code pairing (§4 step 1): it commits
     * to a fresh nonce before the Mac releases its own, so a MITM can grind the
     * code only with a prompt per attempt. [opened] runs before the first frame.
     */
    fun request(clientId: String, clientName: String, opened: () -> Unit) {
        // M-1: the last prompt was denied or timed out. Refuse this attempt
        // with the protocol's existing denial code instead of prompting again.
        if (cooldown.active()) {
            // A distinct code: the Mac's sheet tells the person to wait for the
            // window to pass, not that this Mac was refused again (PAIR-5).
            log("pair.request refused: cooling down after a denied prompt")
            refuse("pair_cooldown", "pairing is cooling down after a denied prompt")
            return
        }
        val id = Crypto.toHex(Crypto.randomBytes(8))
        synchronized(lock) {
            if (pendingId != null) {
                log("pair.request ignored: one is already open")
                return
            }
            pendingId = id
            settled = false
        }
        macId = clientId
        macName = clientName
        val nonce = Crypto.randomBytes(16)
        phoneNonce = nonce
        phoneFp = selfFingerprint()
        macFp = peerFingerprint()
        opened()
        val commit = PairingCodeV2.commit(nonce, phoneFp, macFp)
        send(mapOf("t" to "pair.commit", "c" to PairingCodeV2.hex(commit)))
        Thread({ expire(id) }, "contigua-pair-timeout").also {
            it.isDaemon = true
            it.start()
        }
    }

    /** `pair.nonce`: §4 steps 3-4: reveal what we committed to; both sides derive the code. */
    fun nonce(obj: Map<String, Any?>) {
        val id = synchronized(lock) { pendingId } ?: return refuseNoPairing()
        val macNonce = Json.str(obj["n"])?.let { runCatching { hexToBytes(it) }.getOrNull() }
        val nonce = phoneNonce
        if (nonce == null || macNonce == null || macNonce.size != 16) return refuseNoPairing()
        val exported = exporter()
        if (exported == null) {
            // PMX-8: a missing exporter must fail closed. A zero-filled
            // substitute would make the pairing code predictable.
            log("pair code refused: no exporter under TLS")
            return refuse("pair_exporter", "no TLS exporter on this phone")
        }
        send(mapOf("t" to "pair.reveal", "n" to PairingCodeV2.hex(nonce)))
        val code = PairingCodeV2.codeHex(PairingCodeV2.code(exported, macFp, phoneFp, macNonce, nonce))
        // The code itself never reaches a log (rule: hashes/lengths only).
        log("pair code shown on the phone: ${code.length} digits")
        if (autoApprove) {
            synchronized(lock) { settled = true }
            complete()
            return
        }
        runCatching { callback.onPairingRequest(id, macName, code) }
    }

    /**
     * The person answered the prompt, on any thread. Only the decision is
     * recorded here. False when [requestId] is not open or was answered.
     */
    fun answer(requestId: String, allow: Boolean): Boolean {
        synchronized(lock) {
            if (requestId != pendingId || settled) return false
            settled = true
            post(if (allow) Answer.ALLOWED else Answer.DENIED)
            lock.notifyAll()
        }
        log("pairing: ${if (allow) "allow" else "deny"} recorded")
        return true
    }

    /** The reader carries out what [post] recorded. */
    fun settle(answer: Answer) = when (answer) {
        Answer.ALLOWED -> {
            log("pairing: allow")
            complete()
        }
        Answer.DENIED -> {
            log("pairing: deny")
            cooldown.start()
            refuse("pair_denied", "pairing denied")
        }
        Answer.EXPIRED -> {
            log("pairing: no decision")
            cooldown.start()
            synchronized(lock) { pendingId }?.let { runCatching { callback.onPairingEnded(it) } }
            refuse("pair_timeout", "no decision on the phone")
        }
    }

    /**
     * The connection is gone. Returns the request nobody answered, whose prompt
     * must not linger. The caller holds [lock] and notifies it.
     */
    fun abandon(): String? {
        val open = if (settled) null else pendingId
        settled = true
        return open
    }

    private fun refuseNoPairing() = refuse("pair_commit", "no pending pairing")

    private fun expire(id: String) {
        val deadline = System.currentTimeMillis() + decisionTimeoutMs
        synchronized(lock) {
            while (!settled && pendingId == id) {
                val left = deadline - System.currentTimeMillis()
                if (left <= 0) {
                    // M-1: nobody answered. Keep the phone quiet for a moment so
                    // a peer cannot retry the prompt in a tight loop.
                    settled = true
                    post(Answer.EXPIRED)
                    lock.notifyAll()
                    return
                }
                lock.wait(left)
            }
        }
    }

    /** §4: `pair.ok` carries what each side pins; the phone keeps the Mac's. */
    private fun complete() {
        val client = PairedClient(macId, macName, KeyPin.toHex(macFp))
        store.add(client)
        send(mapOf("t" to "pair.ok", "phoneFP" to KeyPin.toHex(phoneFp), "macFP" to client.macFpHex))
        runCatching { callback.onPaired(macId, macName, client.macFpHex) }
        paired(client)
    }
}

/** The phone's own point fingerprint from its certificate; zeros without a usable one. */
internal fun selfFingerprint(certPem: String): ByteArray =
    IdentityPin.of(certPem)?.let(::hexToBytes) ?: ByteArray(32)

/** The Mac's id hash, never the id itself (logs carry no identifiers). */
internal fun macIdHash(id: String): String = runCatching {
    val digest = java.security.MessageDigest.getInstance("SHA-256")
    Crypto.toHex(digest.digest(id.toByteArray(Charsets.UTF_8))).take(16)
}.getOrDefault("-")

internal fun hexToBytes(hex: String): ByteArray {
    val clean = hex.trim().lowercase()
    if (clean.length % 2 != 0) return ByteArray(0)
    return ByteArray(clean.length / 2) { clean.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}
