package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [PHONE-6]: the ongoing notification tells the truth about the service. Plain
 * JVM: the helper is the whole mapping, so every state is a case here and the
 * service only renders the answer.
 */
class OngoingNotificationTest {

    private val ready = OngoingInput(
        allowConnections = true,
        serviceReady = true,
        port = 4711,
        shizukuInstalled = true,
        shizukuRunning = true,
        permissionGranted = true,
    )

    @Test
    fun `a listening service with nothing connected is ready`() {
        assertEquals(OngoingUi(OngoingKind.READY), ongoingUi(ready))
    }

    @Test
    fun `a connected Mac wins over everything and carries its windows`() {
        // The person's one question while it works is which Mac and how many
        // windows; a gate or a bind failure must not hide a live session.
        val ui = ongoingUi(
            ready.copy(
                connected = listOf(ConnectedMac("c1", "Studio Mac", 2)),
                shellFailure = ShellFailure(ShellFailure.BIND_TIMEOUT),
            ),
        )
        assertEquals(OngoingKind.CONNECTED, ui.kind)
        assertEquals("Studio Mac", ui.macName)
        assertEquals(2, ui.windows)
        assertFalse(ui.showTurnOn)
    }

    /** [PHONE-6] several Macs are counted, their windows together, and none is named. */
    @Test
    fun `PHONE-6 several Macs are counted with all their windows`() {
        val ui = ongoingUi(
            ready.copy(connected = listOf(ConnectedMac("c1", "Studio Mac", 2), ConnectedMac("c2", "MacBook", 1))),
        )
        assertEquals(OngoingUi(OngoingKind.CONNECTED, macName = null, windows = 3, macs = 2), ui)
    }

    /**
     * The reported bug: connections off still said "Ready for your Mac". The
     * master gate is the person's own answer, so it is named, with the one
     * action that undoes it.
     */
    @Test
    fun `connections off says so and offers the one action`() {
        val ui = ongoingUi(ready.copy(allowConnections = false))
        assertEquals(OngoingUi(OngoingKind.CONNECTIONS_OFF), ui)
        assertTrue("the off state is the only one with an action", ui.showTurnOn)
    }

    @Test
    fun `connections off outranks a ready port`() {
        assertEquals(
            OngoingKind.CONNECTIONS_OFF,
            ongoingUi(ready.copy(allowConnections = false, serviceReady = true, port = 4711)).kind,
        )
    }

    @Test
    fun `no other state offers the turn-on action`() {
        // An action that cannot fix the state it sits on is worse than none.
        for (input in listOf(
            ready,
            ready.copy(connected = listOf(ConnectedMac("c1", "Studio Mac"))),
            ready.copy(serviceReady = false, port = -1),
            ready.copy(shizukuRunning = false),
            ready.copy(permissionGranted = false),
            ready.copy(shizukuInstalled = false),
            ready.copy(shellFailure = ShellFailure(ShellFailure.BIND_TIMEOUT)),
        )) {
            assertFalse(ongoingUi(input).showTurnOn)
        }
    }

    /**
     * Issue #287: a root Shizuku that could not reach the shell user is named,
     * not "Starting…" forever.
     */
    @Test
    fun `a root drop names the root state`() {
        for (token in listOf(ShellFailure.SHELL_NO_SU, ShellFailure.SHELL_SU_REFUSED, ShellFailure.SHELL_WRONG_UID)) {
            assertEquals(
                OngoingKind.ROOT,
                ongoingUi(ready.copy(serviceReady = false, port = -1, shellFailure = ShellFailure(token))).kind,
            )
        }
    }

    @Test
    fun `a bind failure or a timeout says shizuku is not answering`() {
        for (terminal in listOf(
            ShellFailure(ShellFailure.BIND_TIMEOUT),
            ShellFailure(ShellFailure.BIND_FAILED, "SecurityException"),
            ShellFailure(ShellFailure.SERVICE_DIED),
        )) {
            assertEquals(
                OngoingKind.NOT_ANSWERING,
                ongoingUi(ready.copy(serviceReady = false, port = -1, shellFailure = terminal)).kind,
            )
        }
    }

    @Test
    fun `a phone without shizuku says it is not installed`() {
        val ui = ongoingUi(ready.copy(serviceReady = false, port = -1, shizukuInstalled = false))
        assertEquals(OngoingKind.NOT_INSTALLED, ui.kind)
    }

    /**
     * A Shizuku that is not running and a grant that is missing are two
     * different fixes, and each is named.
     */
    @Test
    fun `a shizuku that is not running is not the same as a missing grant`() {
        assertEquals(
            OngoingKind.NOT_RUNNING,
            ongoingUi(ready.copy(serviceReady = false, port = -1, shizukuRunning = false)).kind,
        )
        assertEquals(
            OngoingKind.PERMISSION,
            ongoingUi(ready.copy(serviceReady = false, port = -1, permissionGranted = false)).kind,
        )
    }

    /**
     * A broken Shizuku outranks the port question: a stale port from a service
     * that has since died must not read "Ready for your Mac".
     */
    @Test
    fun `a broken shizuku outranks a stale port`() {
        assertEquals(
            OngoingKind.NOT_RUNNING,
            ongoingUi(ready.copy(port = 4711, serviceReady = true, shizukuRunning = false)).kind,
        )
    }

    @Test
    fun `the first moment with nothing answered yet is starting`() {
        assertEquals(
            OngoingUi(OngoingKind.STARTING),
            ongoingUi(OngoingInput(allowConnections = true, serviceReady = false, port = -1)),
        )
    }

    /** PHONE-2/PHONE-6: the notification never carries a port number. */
    @Test
    fun `no state exposes a port`() {
        val withPort = ongoingUi(ready.copy(port = 5555))
        assertEquals(OngoingKind.READY, withPort.kind)
        assertNull(withPort.macName)
    }
}
