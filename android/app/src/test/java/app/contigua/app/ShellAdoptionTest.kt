package app.contigua.app

import android.os.IBinder
import app.contigua.app.ShellAdoption.AcceptResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.reflect.Proxy

/**
 * The app's root-Shizuku handoff check (issue #287, PHONE-20): only the shell
 * user with the live nonce hands the app a binder, once.
 */
class ShellAdoptionTest {

    private var now = 1_000L
    private val adoption = ShellAdoption(clock = { now })

    /** A binder stand-in; the check never calls it. */
    private fun binder(): IBinder =
        Proxy.newProxyInstance(IBinder::class.java.classLoader, arrayOf(IBinder::class.java)) { proxy, method, args ->
            when (method.name) {
                "equals" -> proxy === args?.get(0)
                "hashCode" -> System.identityHashCode(proxy)
                "toString" -> "FakeBinder"
                else -> null
            }
        } as IBinder

    private fun accept(uid: Int = 2000, method: String? = "adopt", nonce: String?, binder: IBinder? = binder()) =
        adoption.accept(uid, method, nonce, binder)

    @Test
    fun `the shell user with the live nonce is accepted and the binder is taken once`() {
        val nonce = adoption.begin()
        val delivered = binder()
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce, binder = delivered))
        assertSame(delivered, adoption.takeAdopted(nonce))
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `the nonce is 128 random bits in hex and fresh every time`() {
        val first = adoption.begin()
        val second = adoption.begin()
        assertEquals(32, first.length)
        assertTrue(first.all { it in '0'..'9' || it in 'a'..'f' })
        assertNotEquals(first, second)
        // A new route drops the old nonce.
        assertEquals(AcceptResult.BAD_NONCE, accept(nonce = first))
    }

    @Test
    fun `root is refused, even with the right nonce`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.WRONG_UID, accept(uid = 0, nonce = nonce))
        // The refusal did not spend the nonce: the real child still can.
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
    }

    @Test
    fun `an app uid is refused`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.WRONG_UID, accept(uid = 10123, nonce = nonce))
        assertEquals(AcceptResult.WRONG_UID, accept(uid = 1_002_000, nonce = nonce))
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `any other method is refused first`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.BAD_METHOD, accept(method = "sendBinder", nonce = nonce))
        assertEquals(AcceptResult.BAD_METHOD, accept(method = null, nonce = nonce))
        assertEquals(AcceptResult.BAD_METHOD, accept(uid = 0, method = "x", nonce = nonce))
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
    }

    @Test
    fun `a wrong nonce is refused and ends the pending one`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.BAD_NONCE, accept(nonce = "0".repeat(32)))
        // Single use: a guess cannot be followed by another, nor by the right one.
        assertEquals(AcceptResult.NO_PENDING, accept(nonce = nonce))
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `a missing nonce is a wrong nonce`() {
        adoption.begin()
        assertEquals(AcceptResult.BAD_NONCE, accept(nonce = null))
    }

    @Test
    fun `an expired nonce is no pending`() {
        val nonce = adoption.begin(ttlMs = 100)
        now += 100
        assertEquals(AcceptResult.NO_PENDING, accept(nonce = nonce))
        val fresh = adoption.begin(ttlMs = 100)
        now += 99
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = fresh))
    }

    @Test
    fun `a replay is no pending`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
        assertEquals(AcceptResult.NO_PENDING, accept(nonce = nonce))
    }

    @Test
    fun `nothing begun is no pending`() {
        assertEquals(AcceptResult.NO_PENDING, accept(nonce = "a".repeat(32)))
    }

    @Test
    fun `a null binder is refused`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.NO_BINDER, accept(nonce = nonce, binder = null))
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `cancel clears the pending nonce and an adopted binder`() {
        val pending = adoption.begin()
        adoption.cancel(pending)
        assertEquals(AcceptResult.NO_PENDING, accept(nonce = pending))

        val nonce = adoption.begin()
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
        adoption.cancel("f".repeat(32))
        adoption.cancel(nonce)
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `a binder is only taken under its own nonce`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
        assertNull(adoption.takeAdopted("0".repeat(32)))
        assertTrue(adoption.takeAdopted(nonce) != null)
    }

    @Test
    fun `a new route drops a binder nobody took`() {
        val nonce = adoption.begin()
        assertEquals(AcceptResult.ACCEPTED, accept(nonce = nonce))
        adoption.begin()
        assertNull(adoption.takeAdopted(nonce))
    }

    @Test
    fun `the reply tokens are closed`() {
        assertEquals(
            listOf("accepted", "bad_method", "wrong_uid", "no_pending", "bad_nonce", "no_binder"),
            AcceptResult.entries.map { it.token },
        )
        // Every refusal token the provider sends is one the shim may log.
        AcceptResult.entries.filter { it != AcceptResult.ACCEPTED }.forEach {
            assertEquals(it.token, app.contigua.server.closedAdoptReason(it.token))
        }
    }
}
