package app.contigua.app

import android.os.IBinder
import android.os.SystemClock
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * The app's half of the root-Shizuku handoff (issue #287): one pending nonce
 * per route, and the binder a UID-2000 child delivered under it.
 *
 * The app makes the nonce, passes it to the root shim in `routeShell`, and the
 * shim passes it to its child over a stdin pipe only. The child then calls
 * [ShellAdoptProvider] with the nonce and its binder; only the shell user
 * (UID 2000) holding the live nonce is accepted, so neither another app, nor
 * the root shim itself, nor a stale child can hand the app a service. Every
 * attempt that names the nonce consumes it: a guess cannot be repeated.
 *
 * Plain Kotlin apart from [IBinder] as a type, so every check is a JVM test.
 * The nonce is never logged.
 */
class ShellAdoption(
    private val random: SecureRandom = SecureRandom(),
    private val clock: () -> Long = { SystemClock.elapsedRealtime() },
) {

    /** The provider's closed answers; [token] is what the log and the reply carry. */
    enum class AcceptResult(val token: String) {
        ACCEPTED("accepted"),
        BAD_METHOD("bad_method"),
        WRONG_UID("wrong_uid"),
        NO_PENDING("no_pending"),
        BAD_NONCE("bad_nonce"),
        NO_BINDER("no_binder"),
    }

    private class Pending(val nonce: String, val expiresAtMs: Long)

    private class Adopted(val nonce: String, val binder: IBinder)

    private var pending: Pending? = null
    private var adopted: Adopted? = null

    /** A fresh 128-bit nonce for one route; any earlier one is dropped. */
    @Synchronized
    fun begin(ttlMs: Long = TTL_MS, nowMs: Long = clock()): String {
        val bytes = ByteArray(NONCE_BYTES)
        random.nextBytes(bytes)
        val nonce = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        pending = Pending(nonce, nowMs + ttlMs)
        adopted = null
        return nonce
    }

    /** The provider's check, in this order: method, caller, a live nonce, the nonce, the binder. */
    @Synchronized
    fun accept(
        callingUid: Int,
        method: String?,
        nonce: String?,
        binder: IBinder?,
        nowMs: Long = clock(),
    ): AcceptResult {
        if (method != METHOD) return AcceptResult.BAD_METHOD
        // Only the shell user: root (the shim) and every app UID are refused.
        if (callingUid != SHELL_UID) return AcceptResult.WRONG_UID
        val waiting = pending ?: return AcceptResult.NO_PENDING
        if (nowMs >= waiting.expiresAtMs) {
            pending = null
            return AcceptResult.NO_PENDING
        }
        // Single use from here on: a wrong guess ends this route's nonce.
        pending = null
        if (nonce == null || !same(nonce, waiting.nonce)) return AcceptResult.BAD_NONCE
        if (binder == null) return AcceptResult.NO_BINDER
        adopted = Adopted(waiting.nonce, binder)
        return AcceptResult.ACCEPTED
    }

    /** The binder accepted under [nonce], once; null for any other nonce. */
    @Synchronized
    fun takeAdopted(nonce: String): IBinder? {
        val entry = adopted ?: return null
        if (!same(entry.nonce, nonce)) return null
        adopted = null
        return entry.binder
    }

    /** The route that made [nonce] is over: drop what it left. */
    @Synchronized
    fun cancel(nonce: String) {
        pending?.let { if (same(it.nonce, nonce)) pending = null }
        adopted?.let { if (same(it.nonce, nonce)) adopted = null }
    }

    private fun same(a: String, b: String): Boolean =
        MessageDigest.isEqual(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8))

    companion object {
        const val METHOD = "adopt"
        const val SHELL_UID = 2000
        const val NONCE_BYTES = 16

        /** Longer than the binding's route timeout (20 s), so a slow child is still accepted. */
        const val TTL_MS = 25_000L

        /** The one instance [ShellAdoptProvider] and [ShizukuClient] share. */
        val Default = ShellAdoption()
    }
}
