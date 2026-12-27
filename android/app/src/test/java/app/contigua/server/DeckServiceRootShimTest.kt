package app.contigua.server

import android.os.IBinder
import android.os.Parcel
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowBinder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Root Shizuku (issue #287, PHONE-20): at UID 0 the service is a shim that
 * serves nothing and routes the app to its UID-2000 child; at UID 2000 it
 * serves itself; any other UID refuses. The child's service answers its app
 * only.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class DeckServiceRootShimTest {

    private class FakeChild(private val answer: Int = RouteResult.ADOPTED) : ShellChildPort {
        val nonces = CopyOnWriteArrayList<String>()
        val stops = AtomicInteger(0)
        override fun route(nonce: String, timeoutMs: Long): Int {
            nonces.add(nonce)
            return answer
        }

        override fun stopSync(timeoutMs: Long) {
            stops.incrementAndGet()
        }

        override fun stateLabel(): String = "ready(1, form 2)"
    }

    private val made = AtomicInteger(0)
    private val exits = CopyOnWriteArrayList<Int>()

    private fun service(uid: Int, child: FakeChild = FakeChild(), allowedCallerUid: Int? = null) = DeckService(
        appContext = null,
        processUid = { uid },
        allowedCallerUid = allowedCallerUid,
        shellChildFactory = { _, _ ->
            made.incrementAndGet()
            child
        },
        exit = { exits.add(it) },
    )

    @After
    fun resetBinder() {
        ShadowBinder.reset()
    }

    @Test
    fun `the root shim refuses to serve`() {
        assertEquals(-1, service(0).startServer())
    }

    @Test
    fun `the root shim routes through its shell child`() {
        val child = FakeChild(RouteResult.ADOPTED)
        val shim = service(0, child)
        assertEquals(RouteResult.ADOPTED, shim.routeShell("0123456789abcdef0123456789abcdef"))
        assertEquals(listOf("0123456789abcdef0123456789abcdef"), child.nonces)
        // The child's own refusals reach the app unchanged.
        assertEquals(RouteResult.SU_REFUSED, service(0, FakeChild(RouteResult.SU_REFUSED)).routeShell(NONCE))
    }

    @Test
    fun `a blank nonce is not adopted and starts no child`() {
        val shim = service(0)
        assertEquals(RouteResult.NOT_ADOPTED, shim.routeShell(""))
        assertEquals(RouteResult.NOT_ADOPTED, shim.routeShell("  "))
        assertEquals(RouteResult.NOT_ADOPTED, shim.routeShell(null))
        assertEquals(0, made.get())
    }

    @Test
    fun `PHONE-20 only a 32-hex nonce reaches the child`() {
        val child = FakeChild()
        val shim = service(0, child)
        for (bad in listOf(
            "ab",
            "0123456789abcdef0123456789abcde",
            "0123456789abcdef0123456789abcdef0",
            "0123456789abcdef0123456789abcdeg",
            "0123456789abcdef 123456789abcdef",
            "f".repeat(4 * 1024 + 1),
        )) {
            assertEquals(bad.take(40), RouteResult.NOT_ADOPTED, shim.routeShell(bad))
        }
        assertEquals(0, made.get())
        assertTrue(child.nonces.isEmpty())
        // Either case of hex is the app's own nonce.
        assertEquals(RouteResult.ADOPTED, shim.routeShell("0123456789ABCDEF0123456789abcdef"))
        assertEquals(1, child.nonces.size)
    }

    @Test
    fun `concurrent routes share one child`() {
        val child = FakeChild()
        val shim = service(0, child)
        val pool = Executors.newFixedThreadPool(4)
        val go = CountDownLatch(1)
        val done = CountDownLatch(8)
        repeat(8) { n ->
            pool.execute {
                go.await()
                shim.routeShell("%032x".format(n))
                done.countDown()
            }
        }
        go.countDown()
        assertTrue(done.await(10, TimeUnit.SECONDS))
        pool.shutdownNow()
        assertEquals(1, made.get())
        assertEquals(8, child.nonces.size)
    }

    @Test
    fun `destroy stops the child before the shim exits`() {
        val child = FakeChild()
        val shim = service(0, child)
        shim.routeShell(NONCE)
        shim.destroy()
        assertEquals(1, child.stops.get())
        assertEquals(listOf(0), exits)
    }

    @Test
    fun `destroy with no child just exits`() {
        service(0).destroy()
        assertEquals(0, made.get())
        assertEquals(listOf(0), exits)
    }

    @Test
    fun `the shim status names its mode and its child`() {
        val shim = service(0)
        assertTrue(shim.status(), shim.status().contains("mode=shim child=none"))
        shim.routeShell(NONCE)
        assertTrue(shim.status(), shim.status().contains("mode=shim child=ready(1, form 2)"))
        assertTrue(shim.status().startsWith("uid=0 "))
    }

    @Test
    fun `the shell user serves itself and starts no child`() {
        val shell = service(SHELL_UID)
        assertEquals(RouteResult.SELF, shell.routeShell("abc"))
        assertEquals(RouteResult.SELF, shell.routeShell(null))
        assertEquals(0, made.get())
    }

    @Test
    fun `an unexpected uid refuses to route or serve`() {
        val other = service(10123)
        assertEquals(RouteResult.WRONG_UID, other.routeShell("abc"))
        assertEquals(-1, other.startServer())
        assertEquals(0, made.get())
        assertTrue(other.status().contains("mode=wrong_uid"))
    }

    @Test
    fun `the shim ignores what only a serving service may hold`() {
        val shim = service(0)
        shim.setPairedClients("""{"deviceId":"d","clients":[{"clientId":"c","name":"Mac","macFp":"${"a".repeat(64)}"}]}""")
        shim.setGates(true, true)
        shim.setCallback(null)
        assertTrue(shim.snapshot().isEmpty())
        assertEquals(-1, shim.startServer())
    }

    /** One ordinary method call through the binder: `setBatteryState(50, true)`. */
    private fun transactCall(target: DeckService): Boolean =
        transact(target, BATTERY_CODE) {
            writeInt(50)
            writeInt(1)
        }

    /** One call through the binder with [code] and the arguments [args] writes. */
    private fun transact(target: DeckService, code: Int, args: Parcel.() -> Unit = {}): Boolean {
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        return try {
            data.writeInterfaceToken(DESCRIPTOR)
            data.args()
            data.setDataPosition(0)
            target.onTransact(code, data, reply, 0)
        } finally {
            data.recycle()
            reply.recycle()
        }
    }

    private fun assertShimRefuses(target: DeckService, code: Int, args: Parcel.() -> Unit = {}) {
        try {
            transact(target, code, args)
            fail("the shim answered code $code")
        } catch (expected: SecurityException) {
            assertEquals("service in shim mode", expected.message)
        }
    }

    @Test
    fun `PHONE-20 the root shim answers only routeShell, status and destroy through the binder`() {
        for (uid in listOf(0, 10123)) {
            val shim = service(uid)
            // The calls that need a serving service, with their real arguments.
            assertShimRefuses(shim, BATTERY_CODE) {
                writeInt(50)
                writeInt(1)
            }
            assertShimRefuses(shim, OPEN_NOTIFICATION_CODE) {
                writeString("id")
                writeInt(0)
                writeInt(0)
            }
            assertShimRefuses(shim, SHARE_FILE_CODE) {
                writeString("a.txt")
                writeString("text/plain")
                writeInt(0)
            }
            assertShimRefuses(shim, OPEN_STAGED_CODE) { writeString("a.txt") }
            assertShimRefuses(shim, START_SERVER_CODE)
            assertShimRefuses(shim, SET_PAIRED_CLIENTS_CODE) { writeString("{}") }
            assertShimRefuses(shim, SET_CALLBACK_CODE) { writeStrongBinder(null) }
            // The three it must answer.
            assertTrue(transact(shim, STATUS_CODE))
            assertTrue(transact(shim, ROUTE_SHELL_CODE) { writeString(NONCE) })
            assertTrue(transact(shim, DESTROY_CODE))
        }
        // Binder housekeeping still answers a shim.
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            assertTrue(service(0).onTransact(IBinder.INTERFACE_TRANSACTION, data, reply, 0))
        } finally {
            data.recycle()
            reply.recycle()
        }
    }

    @Test
    fun `PHONE-30 the root shim refuses shareFrontPage and a service with no server answers no session`() {
        for (uid in listOf(0, 10123)) assertShimRefuses(service(uid), SHARE_FRONT_PAGE_CODE)
        // [PHONE-30] the app reads the shim's refusal as "no shell" (SHARE-15);
        // a serving service with no server reads nothing and says no session.
        assertEquals(PageShareStatus.NO_SESSION, service(SHELL_UID).shareFrontPage())
    }

    @Test
    fun `SHARE-25 the root shim refuses setPageReading and a serving service with no server takes it`() {
        // [SHARE-25] the shim holds no switch: the call is refused like every serving call.
        for (uid in listOf(0, 10123)) assertShimRefuses(service(uid), SET_PAGE_READING_CODE) { writeInt(1) }
        // A serving service with no server stores the value and sends nothing.
        val shell = service(SHELL_UID)
        assertTrue(transact(shell, SET_PAGE_READING_CODE) { writeInt(1) })
        shell.setPageReading(false)
    }

    @Test
    fun `NOTIFY-1 the root shim refuses setNotifySharing and a serving service with no server takes it`() {
        // [NOTIFY-1] the shim holds no switch: the call is refused like every serving call.
        for (uid in listOf(0, 10123)) {
            assertShimRefuses(service(uid), SET_NOTIFY_SHARING_CODE) {
                writeInt(1)
                writeInt(1)
            }
        }
        val shell = service(SHELL_UID)
        assertTrue(
            transact(shell, SET_NOTIFY_SHARING_CODE) {
                writeInt(1)
                writeInt(1)
            },
        )
        shell.setNotifySharing(false, false)
    }

    @Test
    fun `PHONE-20 a serving service answers every call`() {
        val shell = service(SHELL_UID)
        assertTrue(transactCall(shell))
        assertTrue(transact(shell, STATUS_CODE))
        assertTrue(transact(shell, ROUTE_SHELL_CODE) { writeString(NONCE) })
    }

    @Test
    fun `the shell child answers its app only`() {
        val child = service(SHELL_UID, allowedCallerUid = 10123)
        ShadowBinder.setCallingUid(10999)
        try {
            transactCall(child)
            fail("another app called the shell child")
        } catch (expected: SecurityException) {
            assertEquals("unauthorized caller", expected.message)
        }
        ShadowBinder.setCallingUid(0)
        try {
            transactCall(child)
            fail("root called the shell child")
        } catch (_: SecurityException) {
        }
        ShadowBinder.setCallingUid(10123)
        assertTrue(transactCall(child))
    }

    @Test
    fun `binder housekeeping still answers anyone`() {
        val child = service(SHELL_UID, allowedCallerUid = 10123)
        ShadowBinder.setCallingUid(10999)
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            assertTrue(child.onTransact(IBinder.INTERFACE_TRANSACTION, data, reply, 0))
        } finally {
            data.recycle()
            reply.recycle()
        }
    }

    @Test
    fun `a service shizuku bound answers any caller as before`() {
        val shizukuBound = service(SHELL_UID)
        ShadowBinder.setCallingUid(10999)
        assertTrue(transactCall(shizukuBound))
    }

    private companion object {
        const val DESCRIPTOR = "app.contigua.IDeckService"

        const val NONCE = "fedcba9876543210fedcba9876543210"

        /**
         * The generated stub's codes: `FIRST_CALL_TRANSACTION` + the id in
         * IDeckService.aidl (`TRANSACTION_setBatteryState` and the rest).
         */
        const val BATTERY_CODE = IBinder.FIRST_CALL_TRANSACTION + 7
        const val START_SERVER_CODE = IBinder.FIRST_CALL_TRANSACTION + 1
        const val SET_CALLBACK_CODE = IBinder.FIRST_CALL_TRANSACTION + 3
        const val SET_PAIRED_CLIENTS_CODE = IBinder.FIRST_CALL_TRANSACTION + 4
        const val STATUS_CODE = IBinder.FIRST_CALL_TRANSACTION + 6
        const val SHARE_FILE_CODE = IBinder.FIRST_CALL_TRANSACTION + 10
        const val OPEN_NOTIFICATION_CODE = IBinder.FIRST_CALL_TRANSACTION + 15
        const val OPEN_STAGED_CODE = IBinder.FIRST_CALL_TRANSACTION + 17
        const val ROUTE_SHELL_CODE = IBinder.FIRST_CALL_TRANSACTION + 19
        const val SHARE_FRONT_PAGE_CODE = IBinder.FIRST_CALL_TRANSACTION + 20
        const val SET_PAGE_READING_CODE = IBinder.FIRST_CALL_TRANSACTION + 21
        const val SET_NOTIFY_SHARING_CODE = IBinder.FIRST_CALL_TRANSACTION + 22
        const val DESTROY_CODE = IBinder.FIRST_CALL_TRANSACTION + 16_777_114
    }
}
