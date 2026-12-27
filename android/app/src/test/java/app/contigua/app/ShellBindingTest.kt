package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every (state, event) pair of the shell binding, with the actions each one
 * returns (docs/specs/phone-app.md PHONE-20/PHONE-23). The pairs the machine
 * must ignore are in the same table: an ignored event changes nothing and does
 * nothing. Issue #287 put Routing between a bind and Ready.
 */
class ShellBindingTest {

    private fun machine(maxTries: Int = ShellBinding.MAX_TRIES) = ShellBinding(maxTries = maxTries)

    /** Feed the machine a path; the last state is the one under test. */
    private fun ShellBinding.drive(vararg events: ShellEvent): List<ShellAction> =
        events.toList().flatMap { transition(it) }

    private fun List<ShellAction>.sig(): String = joinToString(",") { action ->
        when (action) {
            ShellAction.CheckPermission -> "check"
            ShellAction.BindService -> "bind"
            ShellAction.RouteShell -> "route"
            is ShellAction.ArmTimeout -> "timeout(${action.ms})"
            ShellAction.CancelTimers -> "cancel"
            ShellAction.ProbeBinder -> "probe"
            is ShellAction.WaitThenRetry -> "wait(${action.ms})"
            ShellAction.ReportReady -> "ready"
            is ShellAction.ReportFailure -> "fail(${action.failure.describe()})"
            is ShellAction.RestartSelf ->
                "restart(${action.reason.describe()},${if (action.bounded) "auto" else "tap"})"
        }
    }

    private val bound = ShellEvent.BindFailed(ShellFailure(ShellFailure.BIND_FAILED, "SecurityException"))

    /** A route refusal another try may cure (the table's RouteFailed). */
    private val notAdopted = ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_NOT_ADOPTED))

    /**
     * A machine parked in each state. Built by transitions only: a state that
     * no path reaches would be a state the app can never be in.
     */
    private fun parked(state: String): ShellBinding {
        val m = machine()
        when (state) {
            "NoBinder" -> Unit
            "NeedsPermission" -> m.transition(ShellEvent.BinderReceived)
            "Binding" -> m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted)
            "WaitingRetry" -> m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted, bound)
            "Routing" -> m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted, ShellEvent.BindSucceeded)
            "Ready" -> m.drive(
                ShellEvent.BinderReceived,
                ShellEvent.PermissionGranted,
                ShellEvent.BindSucceeded,
                ShellEvent.RouteSucceeded,
            )
            "Failed" -> m.drive(
                ShellEvent.BinderReceived,
                ShellEvent.PermissionGranted,
                ShellEvent.BindTimedOut,
                ShellEvent.RetryTick,
                ShellEvent.BindTimedOut,
                ShellEvent.RetryTick,
                ShellEvent.BindTimedOut,
            )
            else -> error("unknown state $state")
        }
        return m
    }

    private val states = listOf("NoBinder", "NeedsPermission", "Binding", "Routing", "WaitingRetry", "Ready", "Failed")

    private val events = listOf(
        ShellEvent.Started,
        ShellEvent.BinderReceived,
        ShellEvent.BinderDead,
        ShellEvent.PermissionGranted,
        ShellEvent.PermissionDenied,
        ShellEvent.BindSucceeded,
        bound,
        ShellEvent.BindTimedOut,
        ShellEvent.BinderAbsent,
        ShellEvent.ServiceDied,
        ShellEvent.RetryRequested,
        ShellEvent.RestartRequested,
        ShellEvent.RetryTick,
        ShellEvent.RouteSucceeded,
        notAdopted,
    )

    /** The whole table: state --event--> state + actions. */
    private val table: Map<String, Map<String, Pair<String, String>>> = mapOf(
        "NoBinder" to mapOf(
            "Started" to ("NoBinder" to "probe"),
            "BinderReceived" to ("NeedsPermission" to "check"),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("NoBinder" to ""),
            "PermissionDenied" to ("NoBinder" to ""),
            "BindSucceeded" to ("NoBinder" to ""),
            "BindFailed" to ("NoBinder" to ""),
            "BindTimedOut" to ("NoBinder" to ""),
            "BinderAbsent" to ("NoBinder" to "wait(10000)"),
            "ServiceDied" to ("NoBinder" to ""),
            "RetryRequested" to ("Failed(binder_dead)" to "cancel,fail(binder_dead),wait(10000)"),
            "RestartRequested" to ("NoBinder" to ""),
            "RetryTick" to ("NoBinder" to "probe"),
            "RouteSucceeded" to ("NoBinder" to ""),
            "RouteFailed" to ("NoBinder" to ""),
        ),
        "NeedsPermission" to mapOf(
            "Started" to ("NeedsPermission" to ""),
            "BinderReceived" to ("NeedsPermission" to ""),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("Binding(1)" to "bind,timeout(5000)"),
            "PermissionDenied" to ("NeedsPermission" to ""),
            "BindSucceeded" to ("NeedsPermission" to ""),
            "BindFailed" to ("NeedsPermission" to ""),
            "BindTimedOut" to ("NeedsPermission" to ""),
            "BinderAbsent" to ("NeedsPermission" to ""),
            "ServiceDied" to ("NeedsPermission" to ""),
            "RetryRequested" to ("NeedsPermission" to "check"),
            "RestartRequested" to ("NeedsPermission" to ""),
            "RetryTick" to ("NeedsPermission" to ""),
            "RouteSucceeded" to ("NeedsPermission" to ""),
            "RouteFailed" to ("NeedsPermission" to ""),
        ),
        "Binding" to mapOf(
            "Started" to ("Binding(1)" to ""),
            "BinderReceived" to ("Binding(1)" to ""),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("Binding(1)" to ""),
            "PermissionDenied" to ("NeedsPermission" to "cancel"),
            "BindSucceeded" to ("Routing(1)" to "cancel,route,timeout(20000)"),
            "BindFailed" to ("WaitingRetry(1, bind_failed/SecurityException)" to "cancel,wait(1000)"),
            "BindTimedOut" to ("WaitingRetry(1, bind_timeout)" to "cancel,wait(1000)"),
            "BinderAbsent" to ("Binding(1)" to ""),
            "ServiceDied" to ("WaitingRetry(1, service_died)" to "cancel,wait(1000)"),
            "RetryRequested" to ("Binding(1)" to ""),
            "RestartRequested" to ("Binding(1)" to ""),
            "RetryTick" to ("Binding(1)" to ""),
            "RouteSucceeded" to ("Binding(1)" to ""),
            "RouteFailed" to ("Binding(1)" to ""),
        ),
        "Routing" to mapOf(
            "Started" to ("Routing(1)" to ""),
            "BinderReceived" to ("Routing(1)" to ""),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("Routing(1)" to ""),
            "PermissionDenied" to ("NeedsPermission" to "cancel"),
            "BindSucceeded" to ("Routing(1)" to ""),
            "BindFailed" to ("Routing(1)" to ""),
            "BindTimedOut" to ("WaitingRetry(1, shell_route_timeout)" to "cancel,wait(1000)"),
            "BinderAbsent" to ("Routing(1)" to ""),
            "ServiceDied" to ("WaitingRetry(1, service_died)" to "cancel,wait(1000)"),
            "RetryRequested" to ("Routing(1)" to "cancel,route,timeout(20000)"),
            "RestartRequested" to ("Routing(1)" to ""),
            "RetryTick" to ("Routing(1)" to ""),
            "RouteSucceeded" to ("Ready" to "cancel,ready"),
            "RouteFailed" to ("WaitingRetry(1, shell_not_adopted)" to "cancel,wait(1000)"),
        ),
        "WaitingRetry" to mapOf(
            "Started" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "BinderReceived" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "PermissionDenied" to ("NeedsPermission" to "cancel"),
            "BindSucceeded" to ("Routing(1)" to "cancel,route,timeout(20000)"),
            "BindFailed" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "BindTimedOut" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "BinderAbsent" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "ServiceDied" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "RetryRequested" to ("Binding(1)" to "cancel,bind,timeout(5000)"),
            "RestartRequested" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "RetryTick" to ("Binding(2)" to "bind,timeout(5000)"),
            "RouteSucceeded" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
            "RouteFailed" to ("WaitingRetry(1, bind_failed/SecurityException)" to ""),
        ),
        "Ready" to mapOf(
            "Started" to ("Ready" to ""),
            "BinderReceived" to ("Ready" to ""),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("Ready" to ""),
            "PermissionDenied" to ("Ready" to ""),
            "BindSucceeded" to ("Ready" to ""),
            "BindFailed" to ("Ready" to ""),
            "BindTimedOut" to ("Ready" to ""),
            "BinderAbsent" to ("Ready" to ""),
            "ServiceDied" to ("WaitingRetry(0, service_died)" to "wait(1000)"),
            "RetryRequested" to ("Ready" to ""),
            "RestartRequested" to ("Ready" to ""),
            "RetryTick" to ("Ready" to ""),
            "RouteSucceeded" to ("Ready" to ""),
            "RouteFailed" to ("Ready" to ""),
        ),
        "Failed" to mapOf(
            "Started" to ("Failed(bind_timeout)" to ""),
            "BinderReceived" to ("NeedsPermission" to "check"),
            "BinderDead" to ("NoBinder" to "cancel,probe"),
            "PermissionGranted" to ("Failed(bind_timeout)" to ""),
            "PermissionDenied" to ("Failed(bind_timeout)" to ""),
            "BindSucceeded" to ("Routing(1)" to "cancel,route,timeout(20000)"),
            "BindFailed" to ("Failed(bind_timeout)" to ""),
            "BindTimedOut" to ("Failed(bind_timeout)" to ""),
            "BinderAbsent" to ("Failed(bind_timeout)" to "wait(30000)"),
            "ServiceDied" to ("Failed(bind_timeout)" to ""),
            "RetryRequested" to ("Binding(1)" to "cancel,bind,timeout(5000)"),
            "RestartRequested" to ("Failed(bind_timeout)" to "restart(bind_timeout,tap),wait(60000)"),
            "RetryTick" to ("Failed(bind_timeout)" to "probe"),
            "RouteSucceeded" to ("Failed(bind_timeout)" to ""),
            "RouteFailed" to ("Failed(bind_timeout)" to ""),
        ),
    )

    @Test
    fun `every state and event pair follows the table`() {
        for (state in states) {
            for (event in events) {
                val row = table.getValue(state)[event.name]
                    ?: error("the table has no row for $state --${event.name}-->")
                val m = parked(state)
                val actions = m.transition(event)
                assertEquals("$state --${event.name}-->", row.first, m.state.describe())
                assertEquals("$state --${event.name}--> actions", row.second, actions.sig())
            }
        }
    }

    @Test
    fun `a round stops after the bound even if failures keep coming`() {
        val m = machine()
        m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted)
        assertEquals("Binding(1)", m.state.describe())
        repeat(20) {
            m.transition(ShellEvent.BindTimedOut)
            if (m.state is ShellState.WaitingRetry) m.transition(ShellEvent.RetryTick)
        }
        assertEquals("Failed(bind_timeout)", m.state.describe())
        assertTrue(m.transition(ShellEvent.BindTimedOut).isEmpty())
        assertEquals("Failed(bind_timeout)", m.state.describe())
    }

    @Test
    fun `the backs off between tries grows and the third try ends the round`() {
        val m = machine()
        m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted)
        assertEquals("cancel,wait(1000)", m.transition(bound).sig())
        m.transition(ShellEvent.RetryTick)
        assertEquals("Binding(2)", m.state.describe())
        assertEquals("cancel,wait(2000)", m.transition(bound).sig())
        m.transition(ShellEvent.RetryTick)
        assertEquals("Binding(3)", m.state.describe())
        assertEquals(
            "cancel,fail(bind_failed/SecurityException),wait(10000)",
            m.transition(bound).sig(),
        )
        assertEquals("Failed(bind_failed/SecurityException)", m.state.describe())
    }

    @Test
    fun `a dead binder ends the round and the next binder recovers without a tap`() {
        val m = parked("Failed")
        m.transition(ShellEvent.BinderDead)
        assertEquals("NoBinder", m.state.describe())
        assertEquals("probe", m.transition(ShellEvent.Started).sig())
        assertEquals("check", m.transition(ShellEvent.BinderReceived).sig())
        assertEquals(
            "bind,timeout(5000)",
            m.transition(ShellEvent.PermissionGranted).sig(),
        )
        assertEquals(
            "cancel,route,timeout(20000)",
            m.transition(ShellEvent.BindSucceeded).sig(),
        )
        assertEquals("cancel,ready", m.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", m.state.describe())
    }

    @Test
    fun `a served service that dies rebinds after one backoff`() {
        val m = parked("Ready")
        assertEquals("wait(1000)", m.transition(ShellEvent.ServiceDied).sig())
        assertEquals("WaitingRetry(0, service_died)", m.state.describe())
        assertEquals("bind,timeout(5000)", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("Binding(1)", m.state.describe())
        assertEquals("cancel,route,timeout(20000)", m.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("cancel,ready", m.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", m.state.describe())
    }

    @Test
    fun `the permission is only asked for while the binder is here`() {
        val m = machine()
        assertEquals("check", m.transition(ShellEvent.BinderReceived).sig())
        assertEquals("NeedsPermission", m.state.describe())
        // Denied stays on the Allow card: a tap re-checks, never binds.
        assertTrue(m.transition(ShellEvent.PermissionDenied).isEmpty())
        assertEquals("NeedsPermission", m.state.describe())
        assertEquals("check", m.transition(ShellEvent.RetryRequested).sig())
    }

    @Test
    fun `failure reasons are closed tokens and exceptions keep only their class`() {
        assertEquals("bind_timeout", ShellFailure(ShellFailure.BIND_TIMEOUT).describe())
        assertEquals("binder_dead", ShellFailure(ShellFailure.BINDER_DEAD).describe())
        assertEquals("permission_denied", ShellFailure(ShellFailure.PERMISSION_DENIED).describe())
        assertEquals("service_died", ShellFailure(ShellFailure.SERVICE_DIED).describe())
        assertEquals(
            "bind_failed/IllegalStateException",
            ShellFailure(ShellFailure.BIND_FAILED, "IllegalStateException").describe(),
        )
        // The transition log tells the path with the same tokens.
        assertEquals("BinderReceived", ShellEvent.BinderReceived.describe())
        assertEquals("BinderDead(binder_dead)", ShellEvent.BinderDead.describe())
        assertEquals("PermissionDenied(permission_denied)", ShellEvent.PermissionDenied.describe())
        assertEquals("ServiceDied(service_died)", ShellEvent.ServiceDied.describe())
        assertEquals("BindTimedOut(bind_timeout)", ShellEvent.BindTimedOut.describe())
        assertEquals("BinderAbsent(binder_dead)", ShellEvent.BinderAbsent.describe())
        assertEquals(
            "BindFailed(bind_failed/IllegalStateException)",
            ShellEvent.BindFailed(ShellFailure(ShellFailure.BIND_FAILED, "IllegalStateException")).describe(),
        )
        assertEquals("RetryTick", ShellEvent.RetryTick.describe())
        assertEquals("Started", ShellEvent.Started.describe())
        assertEquals("RestartRequested", ShellEvent.RestartRequested.describe())
    }

    @Test
    fun `the backoff is one second then two`() {
        assertEquals(1_000L, ShellBinding.defaultBackoff(1))
        assertEquals(2_000L, ShellBinding.defaultBackoff(2))
        assertEquals(8_000L, ShellBinding.defaultBackoff(4))
    }

    @Test
    fun `a bind that connects after its timeout is accepted as ready`() {
        // ISS-100: the service cold-starts past the 5 s timeout, so the connect
        // lands while the machine waits to retry ...
        // Issue #287: the connect is routed first, then Ready.
        val waiting = parked("WaitingRetry")
        assertEquals("cancel,route,timeout(20000)", waiting.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("Routing(1)", waiting.state.describe())
        assertEquals("cancel,ready", waiting.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", waiting.state.describe())

        // ... or after the whole round already gave up.
        val failed = parked("Failed")
        assertEquals("cancel,route,timeout(20000)", failed.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("Routing(1)", failed.state.describe())
        assertEquals("cancel,ready", failed.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", failed.state.describe())
    }

    @Test
    fun `a failed round keeps trying on a slow schedule with no tap`() {
        val m = parked("Failed")
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("Failed(bind_timeout)", m.state.describe())
        // The probe found nothing: wait 30 s, then probe again, then every 60 s.
        assertEquals("wait(30000)", m.transition(ShellEvent.BinderAbsent).sig())
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("wait(60000)", m.transition(ShellEvent.BinderAbsent).sig())
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("wait(60000)", m.transition(ShellEvent.BinderAbsent).sig())
        // A binder that answers the probe starts a full round on the same step.
        m.transition(ShellEvent.RetryTick)
        assertEquals("check", m.transition(ShellEvent.BinderReceived).sig())
        assertEquals("bind,timeout(5000)", m.transition(ShellEvent.PermissionGranted).sig())
        assertEquals("Binding(1)", m.state.describe())
    }

    @Test
    fun `the slow ladder is one place and stops at a minute`() {
        assertEquals(10_000L, ShellBinding.slowDelay(1))
        assertEquals(30_000L, ShellBinding.slowDelay(2))
        assertEquals(60_000L, ShellBinding.slowDelay(3))
        assertEquals(60_000L, ShellBinding.slowDelay(9))
        assertEquals(3, ShellBinding.RESTART_STEP)
    }

    @Test
    fun `a lost binder probes on the slow schedule and restarts the process once`() {
        val m = machine()
        assertEquals("probe", m.transition(ShellEvent.Started).sig())
        assertEquals("wait(10000)", m.transition(ShellEvent.BinderAbsent).sig())
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("wait(30000)", m.transition(ShellEvent.BinderAbsent).sig())
        // The 60 s step: one automatic restart of our own process, then never
        // again in this episode (the pref stops it across the restart).
        assertEquals(
            "restart(binder_dead,auto),wait(60000)",
            m.transition(ShellEvent.RetryTick).sig(),
        )
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("wait(60000)", m.transition(ShellEvent.BinderAbsent).sig())
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
    }

    @Test
    fun `a binder that arrives while the restart waits still binds`() {
        val m = machine()
        m.drive(ShellEvent.Started, ShellEvent.BinderAbsent, ShellEvent.RetryTick, ShellEvent.BinderAbsent)
        assertEquals("restart(binder_dead,auto),wait(60000)", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("check", m.transition(ShellEvent.BinderReceived).sig())
        assertEquals("NeedsPermission", m.state.describe())
    }

    @Test
    fun `the tap restarts the connection when the binder answers`() {
        val m = parked("Failed")
        assertEquals(
            "restart(bind_timeout,tap),wait(60000)",
            m.transition(ShellEvent.RestartRequested).sig(),
        )
        // A tap is consent: the restart itself is not bounded by the episode
        // flag, but it must not loop by itself afterwards.
        assertEquals("probe", m.transition(ShellEvent.RetryTick).sig())
    }

    // ---- issue #287: Routing ------------------------------------------

    @Test
    fun `a bound service is routed before it is ready`() {
        val m = machine()
        m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted)
        assertEquals("cancel,route,timeout(20000)", m.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("Routing(1)", m.state.describe())
        assertEquals("cancel,ready", m.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", m.state.describe())
    }

    @Test
    fun `a root shizuku that cannot switch users fails at once and keeps the slow ladder`() {
        for (token in listOf(
            ShellFailure.SHELL_NO_SU,
            ShellFailure.SHELL_SU_REFUSED,
            ShellFailure.SHELL_WRONG_UID,
        )) {
            val m = parked("Routing")
            assertEquals(
                token,
                "cancel,fail($token),wait(10000)",
                m.transition(ShellEvent.RouteFailed(ShellFailure(token))).sig(),
            )
            assertEquals(token, "Failed($token)", m.state.describe())
            assertTrue(token, (m.state as ShellState.Failed).reason.isRootDropFailure())
            // The ladder keeps probing with no tap, and the next binder routes again.
            assertEquals(token, "probe", m.transition(ShellEvent.RetryTick).sig())
            assertEquals(token, "wait(30000)", m.transition(ShellEvent.BinderAbsent).sig())
            m.transition(ShellEvent.RetryTick)
            assertEquals(token, "check", m.transition(ShellEvent.BinderReceived).sig())
            m.transition(ShellEvent.PermissionGranted)
            assertEquals(token, "cancel,route,timeout(20000)", m.transition(ShellEvent.BindSucceeded).sig())
        }
    }

    @Test
    fun `a permanent root drop on a later ladder step resumes that step`() {
        val m = parked("Failed")
        // Failed at step 1; a probe finds the binder and binds the live shim.
        m.drive(ShellEvent.RetryTick, ShellEvent.BinderReceived, ShellEvent.PermissionGranted, ShellEvent.BindSucceeded)
        assertEquals("Routing(1)", m.state.describe())
        assertEquals(
            "cancel,fail(shell_su_refused),wait(30000)",
            m.transition(ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_SU_REFUSED))).sig(),
        )
    }

    @Test
    fun `a route that is not adopted retries within the round`() {
        val m = parked("Routing")
        assertEquals("cancel,wait(1000)", m.transition(notAdopted).sig())
        assertEquals("WaitingRetry(1, shell_not_adopted)", m.state.describe())
        assertEquals("bind,timeout(5000)", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("cancel,route,timeout(20000)", m.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("Routing(2)", m.state.describe())
        assertEquals("cancel,wait(2000)", m.transition(notAdopted).sig())
        m.drive(ShellEvent.RetryTick, ShellEvent.BindSucceeded)
        assertEquals("Routing(3)", m.state.describe())
        assertEquals("cancel,fail(shell_not_adopted),wait(10000)", m.transition(notAdopted).sig())
        assertEquals("Failed(shell_not_adopted)", m.state.describe())
        assertTrue((m.state as ShellState.Failed).reason.isRootDropFailure())
    }

    @Test
    fun `a route that times out is a failed try with its own token`() {
        val m = parked("Routing")
        assertEquals("cancel,wait(1000)", m.transition(ShellEvent.BindTimedOut).sig())
        assertEquals("WaitingRetry(1, shell_route_timeout)", m.state.describe())
        val timedOut = parked("Routing")
        assertEquals(
            "cancel,wait(1000)",
            timedOut.transition(ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_ROUTE_TIMEOUT))).sig(),
        )
        assertEquals("WaitingRetry(1, shell_route_timeout)", timedOut.state.describe())
    }

    @Test
    fun `a route and a bind share the round's three tries`() {
        val m = machine()
        m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted, bound, ShellEvent.RetryTick, bound)
        m.transition(ShellEvent.RetryTick)
        assertEquals("Binding(3)", m.state.describe())
        m.transition(ShellEvent.BindSucceeded)
        assertEquals("Routing(3)", m.state.describe())
        assertEquals("cancel,fail(shell_not_adopted),wait(10000)", m.transition(notAdopted).sig())
    }

    @Test
    fun `a shell child that dies while serving is routed again`() {
        val m = parked("Ready")
        // The child's binder died: one backoff, a bind that reuses the live
        // shim, and a fresh route to a restarted child.
        assertEquals("wait(1000)", m.transition(ShellEvent.ServiceDied).sig())
        assertEquals("bind,timeout(5000)", m.transition(ShellEvent.RetryTick).sig())
        assertEquals("cancel,route,timeout(20000)", m.transition(ShellEvent.BindSucceeded).sig())
        assertEquals("cancel,ready", m.transition(ShellEvent.RouteSucceeded).sig())
        assertEquals("Ready", m.state.describe())
    }

    @Test
    fun `a retry while routing starts the route again with the full budget`() {
        val m = machine()
        m.drive(ShellEvent.BinderReceived, ShellEvent.PermissionGranted, bound, ShellEvent.RetryTick, ShellEvent.BindSucceeded)
        assertEquals("Routing(2)", m.state.describe())
        assertEquals("cancel,route,timeout(20000)", m.transition(ShellEvent.RetryRequested).sig())
        assertEquals("Routing(1)", m.state.describe())
    }

    @Test
    fun `a root drop card retried by a tap binds a fresh round`() {
        val m = parked("Routing")
        m.transition(ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_NO_SU)))
        assertEquals("cancel,bind,timeout(5000)", m.transition(ShellEvent.RetryRequested).sig())
        assertEquals("Binding(1)", m.state.describe())
    }

    @Test
    fun `the route timeout is longer than the shim's own bound`() {
        assertEquals(20_000L, ShellBinding.ROUTE_TIMEOUT_MS)
        assertEquals(16_000L, app.contigua.server.SHELL_ROUTE_TIMEOUT_MS)
        assertTrue(ShellBinding.ROUTE_TIMEOUT_MS > app.contigua.server.SHELL_ROUTE_TIMEOUT_MS)
        // The nonce outlives the app's own wait, so a slow child is still accepted.
        assertEquals(25_000L, ShellAdoption.TTL_MS)
        assertTrue(ShellAdoption.TTL_MS > ShellBinding.ROUTE_TIMEOUT_MS)
    }

    @Test
    fun `PHONE-20 a route answer is used only while its route is current and Routing`() {
        val routing = ShellState.Routing(1)
        assertEquals(RouteLanding.ACCEPT, routeLanding(current = true, state = routing, binderAlive = true))
        // A newer route or a loss bumped the generation.
        assertEquals(RouteLanding.DROP, routeLanding(current = false, state = routing, binderAlive = true))
        // The route timed out (BindTimedOut) or failed before the answer landed:
        // the late answer must not make the binding Ready.
        val later = listOf(
            ShellState.WaitingRetry(1, ShellFailure(ShellFailure.SHELL_ROUTE_TIMEOUT)),
            ShellState.Failed(ShellFailure(ShellFailure.SHELL_ROUTE_TIMEOUT)),
            ShellState.NoBinder(),
            ShellState.NeedsPermission(),
            ShellState.Binding(2),
            ShellState.Ready,
        )
        for (state in later) {
            assertEquals(state.describe(), RouteLanding.DROP, routeLanding(current = true, state = state, binderAlive = true))
            assertEquals(state.describe(), RouteLanding.DROP, routeLanding(current = true, state = state, binderAlive = false))
        }
    }

    @Test
    fun `PHONE-20 an adopted binder that died on its way is a service death`() {
        assertEquals(RouteLanding.DIED, routeLanding(current = true, state = ShellState.Routing(2), binderAlive = false))
        // The death in Routing is a try of the round, never Ready.
        val m = parked("Routing")
        assertEquals("Routing(1)", m.state.describe())
        m.transition(ShellEvent.ServiceDied)
        assertTrue(m.state.describe(), m.state is ShellState.WaitingRetry)
        // A stale route is dropped before the binder is even looked at.
        assertEquals(RouteLanding.DROP, routeLanding(current = false, state = ShellState.Routing(2), binderAlive = false))
    }

    @Test
    fun `PHONE-20 every exit from Routing retires its route and nothing else does`() {
        val routing = ShellState.Routing(1)
        for (event in listOf(
            ShellEvent.BindTimedOut,
            ShellEvent.ServiceDied,
            ShellEvent.BinderDead,
            ShellEvent.PermissionDenied,
            ShellEvent.RouteSucceeded,
            ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_NOT_ADOPTED)),
            ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_NO_SU)),
        )) {
            val m = parked("Routing")
            m.transition(event)
            assertTrue(event.describe(), leavesRouting(routing, m.state))
        }
        // A re-route stays in Routing: its own RouteShell bumps the generation.
        val m = parked("Routing")
        m.transition(ShellEvent.RetryRequested)
        assertTrue(!leavesRouting(routing, m.state))
        assertTrue(!leavesRouting(ShellState.Binding(1), routing))
        assertTrue(!leavesRouting(ShellState.Ready, ShellState.WaitingRetry(0, ShellFailure(ShellFailure.SERVICE_DIED))))
    }

    @Test
    fun `root drop tokens are closed and only they are root drop failures`() {
        assertEquals("shell_no_su", ShellFailure.SHELL_NO_SU)
        assertEquals("shell_su_refused", ShellFailure.SHELL_SU_REFUSED)
        assertEquals("shell_wrong_uid", ShellFailure.SHELL_WRONG_UID)
        assertEquals("shell_not_adopted", ShellFailure.SHELL_NOT_ADOPTED)
        assertEquals("shell_route_timeout", ShellFailure.SHELL_ROUTE_TIMEOUT)
        for (token in listOf("shell_no_su", "shell_su_refused", "shell_wrong_uid", "shell_not_adopted", "shell_route_timeout")) {
            assertTrue(token, ShellFailure(token).isRootDropFailure())
        }
        for (token in listOf("bind_timeout", "binder_dead", "permission_denied", "service_died", "bind_failed")) {
            assertTrue(token, !ShellFailure(token).isRootDropFailure())
        }
        assertTrue(ShellFailure(ShellFailure.SHELL_SU_REFUSED).isPermanentRootDrop())
        assertTrue(!ShellFailure(ShellFailure.SHELL_NOT_ADOPTED).isPermanentRootDrop())
        assertTrue(!ShellFailure(ShellFailure.SHELL_ROUTE_TIMEOUT).isPermanentRootDrop())
        assertEquals("RouteSucceeded", ShellEvent.RouteSucceeded.describe())
        assertEquals(
            "RouteFailed(shell_su_refused)",
            ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_SU_REFUSED)).describe(),
        )
        assertEquals("Routing(2)", ShellState.Routing(2).describe())
    }

    // ---- issue #288: no tap after Shizuku restarts ---------------------

    /** From Failed: the ladder's tick finds the binder and a whole round fails with [failure]. */
    private fun ShellBinding.failRoundFromFailed(failure: ShellEvent): List<ShellAction> {
        drive(ShellEvent.RetryTick, ShellEvent.BinderReceived, ShellEvent.PermissionGranted)
        return drive(
            failure,
            ShellEvent.RetryTick,
            failure,
            ShellEvent.RetryTick,
        ) + transition(failure)
    }

    /** [PHONE-23] issue #288. */
    @Test
    fun `PHONE-23 a round that fails on the 60 s step restarts our process once with no tap`() {
        // The binder answers but every bind times out (a server that came back
        // stale): the first round failed on step 1, the ladder starts the next
        // rounds by itself.
        val m = parked("Failed")
        assertEquals(
            "cancel,fail(bind_timeout),wait(30000)",
            m.failRoundFromFailed(ShellEvent.BindTimedOut).takeLast(3).sig(),
        )
        assertEquals("Failed(bind_timeout)", m.state.describe())
        // The round that reaches the 60 s step restarts Contigua's own process,
        // bounded by the same once-per-episode flag as the lost binder.
        assertEquals(
            "cancel,fail(bind_timeout),restart(bind_timeout,auto),wait(60000)",
            m.failRoundFromFailed(ShellEvent.BindTimedOut).takeLast(4).sig(),
        )
        assertEquals("Failed(bind_timeout)", m.state.describe())
        // A declined restart (or a new process that fails too) keeps the
        // minute ladder and never asks again by itself: no loop.
        assertEquals(
            "cancel,fail(bind_timeout),wait(60000)",
            m.failRoundFromFailed(ShellEvent.BindTimedOut).takeLast(3).sig(),
        )
        assertEquals(
            "cancel,fail(service_died),wait(60000)",
            m.failRoundFromFailed(ShellEvent.ServiceDied).takeLast(3).sig(),
        )
    }

    /** [PHONE-23] issue #288. */
    @Test
    fun `PHONE-23 a service that dies on every bind restarts our process on the 60 s step`() {
        val m = parked("Failed")
        m.failRoundFromFailed(ShellEvent.ServiceDied)
        assertEquals(
            "cancel,fail(service_died),restart(service_died,auto),wait(60000)",
            m.failRoundFromFailed(ShellEvent.ServiceDied).takeLast(4).sig(),
        )
    }

    /** From Failed: the binder answers, every bind connects, and every route of the round fails. */
    private fun ShellBinding.failRoutesFromFailed(failure: ShellEvent): List<ShellAction> {
        drive(ShellEvent.RetryTick, ShellEvent.BinderReceived, ShellEvent.PermissionGranted, ShellEvent.BindSucceeded)
        return drive(
            failure,
            ShellEvent.RetryTick,
            ShellEvent.BindSucceeded,
            failure,
            ShellEvent.RetryTick,
            ShellEvent.BindSucceeded,
        ) + transition(failure)
    }

    /** [PHONE-23] issue #288. */
    @Test
    fun `PHONE-23 a root shizuku round on the 60 s step never restarts our process`() {
        // A new pid cannot make root Shizuku reach the shell user (issue #287).
        // BindTimedOut while Routing is the route's own timeout.
        for ((failure, token) in listOf(
            notAdopted to ShellFailure.SHELL_NOT_ADOPTED,
            ShellEvent.BindTimedOut to ShellFailure.SHELL_ROUTE_TIMEOUT,
        )) {
            val m = parked("Failed")
            assertEquals(token, "cancel,fail($token),wait(30000)", m.failRoutesFromFailed(failure).takeLast(3).sig())
            assertEquals(token, "cancel,fail($token),wait(60000)", m.failRoutesFromFailed(failure).takeLast(3).sig())
            assertEquals(token, "Failed($token)", m.state.describe())
        }
        // A permanent refusal on that step resumes the ladder, no restart.
        val m = parked("Failed")
        m.failRoundFromFailed(ShellEvent.BindTimedOut)
        m.drive(ShellEvent.RetryTick, ShellEvent.BinderReceived, ShellEvent.PermissionGranted, ShellEvent.BindSucceeded)
        assertEquals(
            "cancel,fail(shell_no_su),wait(60000)",
            m.transition(ShellEvent.RouteFailed(ShellFailure(ShellFailure.SHELL_NO_SU))).sig(),
        )
    }

    /** [PHONE-23] issue #288. */
    @Test
    fun `PHONE-23 the first round that fails never restarts our process`() {
        // A Shizuku that is still starting gets the whole ladder before a restart.
        val m = parked("Binding")
        val actions = m.drive(
            ShellEvent.BindTimedOut,
            ShellEvent.RetryTick,
            ShellEvent.BindTimedOut,
            ShellEvent.RetryTick,
            ShellEvent.BindTimedOut,
        )
        assertTrue(actions.none { it is ShellAction.RestartSelf })
        assertEquals("Failed(bind_timeout)", m.state.describe())
    }

    @Test
    fun `PHONE-23 an automatic restart never takes a pairing or the open app from a person`() {
        assertEquals("pairing", restartWaitsFor(bounded = true, pairing = true, onScreen = true))
        assertEquals("on_screen", restartWaitsFor(bounded = true, pairing = false, onScreen = true))
        assertEquals(null, restartWaitsFor(bounded = true, pairing = false, onScreen = false))
        // Try again is the person's own word.
        assertEquals(null, restartWaitsFor(bounded = false, pairing = true, onScreen = true))
    }
}
