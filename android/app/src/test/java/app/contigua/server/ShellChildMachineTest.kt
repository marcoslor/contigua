package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The root shim's UID-2000 child machine (issue #287, docs/specs/phone-app.md
 * PHONE-20): every (state, event) pair, the form discovery, the restart budget,
 * the backoff and the healthy window.
 */
class ShellChildMachineTest {

    private val off = ShellChildState.Off
    private val spawning = ShellChildState.Spawning(1, 1)
    private val restarting = ShellChildState.Restarting(2, 2)
    private val ready = ShellChildState.Ready(1, 2, 4242)
    private val failed = ShellChildState.Failed(ShellChildReason.SU_REFUSED)

    private fun died(attempt: Int, form: Int, reason: String = ShellChildReason.EXIT, readyMs: Long = 0) =
        ShellChildEvent.ChildDied(attempt, form, reason, readyMs)

    private fun assertStep(
        label: String,
        state: ShellChildState,
        event: ShellChildEvent,
        expected: ShellChildState,
        vararg actions: ShellChildAction,
    ) {
        val step = shellChildStep(state, event)
        assertEquals("$label state", expected, step.state)
        assertEquals("$label actions", actions.toList(), step.actions)
    }

    @Test
    fun `off - every event`() {
        assertStep("ensure", off, ShellChildEvent.Ensure, spawning, ShellChildAction.Spawn(1, 1))
        assertStep("stop", off, ShellChildEvent.Stop, off)
        assertStep("ready", off, ShellChildEvent.ChildReady(1, 1, 7), off)
        assertStep("died", off, died(1, 1), off)
    }

    @Test
    fun `spawning - every event`() {
        assertStep("ready", spawning, ShellChildEvent.ChildReady(1, 1, 7), ShellChildState.Ready(1, 1, 7))
        assertStep("stale ready form", spawning, ShellChildEvent.ChildReady(1, 2, 7), spawning)
        assertStep("stale ready attempt", spawning, ShellChildEvent.ChildReady(2, 1, 7), spawning)
        assertStep(
            "died",
            spawning,
            died(1, 1),
            ShellChildState.Spawning(1, 2),
            ShellChildAction.Spawn(1, 2),
        )
        assertStep("stale died", spawning, died(1, 3), spawning)
        assertStep("ensure", spawning, ShellChildEvent.Ensure, spawning)
        assertStep("stop", spawning, ShellChildEvent.Stop, off, ShellChildAction.Kill)
    }

    @Test
    fun `restarting - every event`() {
        assertStep("ready", restarting, ShellChildEvent.ChildReady(2, 2, 9), ShellChildState.Ready(2, 2, 9))
        assertStep("stale ready", restarting, ShellChildEvent.ChildReady(1, 2, 9), restarting)
        assertStep(
            "died",
            restarting,
            died(2, 2),
            ShellChildState.Restarting(3, 2),
            ShellChildAction.SpawnAfter(3, 2, 1_000),
        )
        assertStep("stale died", restarting, died(1, 2), restarting)
        assertStep("ensure", restarting, ShellChildEvent.Ensure, restarting)
        assertStep("stop", restarting, ShellChildEvent.Stop, off, ShellChildAction.Kill)
    }

    @Test
    fun `ready - every event`() {
        assertStep(
            "died",
            ready,
            died(1, 2, readyMs = 10),
            ShellChildState.Restarting(2, 2),
            ShellChildAction.SpawnAfter(2, 2, 500),
        )
        assertStep("stale died", ready, died(1, 1), ready)
        assertStep("duplicate ready", ready, ShellChildEvent.ChildReady(1, 2, 4242), ready)
        assertStep("ensure", ready, ShellChildEvent.Ensure, ready)
        assertStep("stop", ready, ShellChildEvent.Stop, off, ShellChildAction.Kill)
    }

    @Test
    fun `failed - every event`() {
        // A route asks again: the whole discovery starts over.
        assertStep("ensure", failed, ShellChildEvent.Ensure, spawning, ShellChildAction.Spawn(1, 1))
        assertStep("stop", failed, ShellChildEvent.Stop, off)
        assertStep("ready", failed, ShellChildEvent.ChildReady(1, 1, 7), failed)
        assertStep("died", failed, died(1, 1), failed)
    }

    @Test
    fun `stop from every state ends off`() {
        for (state in listOf(off, spawning, restarting, ready, failed)) {
            assertEquals(state.label(), off, shellChildStep(state, ShellChildEvent.Stop).state)
        }
        // Only a state with a live (or starting) child kills.
        assertTrue(shellChildStep(off, ShellChildEvent.Stop).actions.isEmpty())
        assertTrue(shellChildStep(failed, ShellChildEvent.Stop).actions.isEmpty())
    }

    @Test
    fun `each form is tried once in order and a refusal on the last fails su_refused`() {
        var state: ShellChildState = ShellChildState.Off
        state = shellChildStep(state, ShellChildEvent.Ensure).state
        val forms = mutableListOf((state as ShellChildState.Spawning).form)
        while (state is ShellChildState.Spawning) {
            val step = shellChildStep(state, died(state.attempt, state.form))
            state = step.state
            (state as? ShellChildState.Spawning)?.let { forms.add(it.form) }
        }
        assertEquals(listOf(1, 2, 3, 4), forms)
        assertEquals(ShellChildState.Failed(ShellChildReason.SU_REFUSED), state)
    }

    @Test
    fun `a su that keeps the wrong user on the last form fails wrong_uid`() {
        val step = shellChildStep(ShellChildState.Spawning(1, 4), died(1, 4, ShellChildReason.WRONG_UID))
        assertEquals(ShellChildState.Failed(ShellChildReason.WRONG_UID), step.state)
        // An earlier form with the wrong user still moves on.
        val earlier = shellChildStep(ShellChildState.Spawning(1, 1), died(1, 1, ShellChildReason.WRONG_UID))
        assertEquals(ShellChildState.Spawning(1, 2), earlier.state)
    }

    @Test
    fun `no su binary and no apk fail at once on any form`() {
        for (form in 1..SHELL_CHILD_SPAWN_FORMS) {
            assertEquals(
                ShellChildState.Failed(ShellChildReason.NO_SU),
                shellChildStep(ShellChildState.Spawning(1, form), died(1, form, ShellChildReason.NO_SU)).state,
            )
            assertEquals(
                ShellChildState.Failed(ShellChildReason.NO_APK),
                shellChildStep(ShellChildState.Spawning(1, form), died(1, form, ShellChildReason.NO_APK)).state,
            )
        }
    }

    @Test
    fun `a ready timeout or a bad frame moves to the next form`() {
        for (reason in listOf(ShellChildReason.READY_TIMEOUT, ShellChildReason.BAD_FRAME, ShellChildReason.EXIT)) {
            assertEquals(
                reason,
                ShellChildState.Spawning(1, 3),
                shellChildStep(ShellChildState.Spawning(1, 2), died(1, 2, reason)).state,
            )
        }
    }

    @Test
    fun `the form that answered is kept and restarts are bounded to three`() {
        var state: ShellChildState = ShellChildState.Ready(1, 3, 100)
        val delays = mutableListOf<Long>()
        var attempt = 1
        while (true) {
            val step = shellChildStep(state, died(attempt, 3, readyMs = 5))
            state = step.state
            val action = step.actions.singleOrNull() as? ShellChildAction.SpawnAfter ?: break
            assertEquals(3, action.form)
            delays.add(action.delayMs)
            attempt = action.attempt
            state = shellChildStep(state, ShellChildEvent.ChildReady(attempt, 3, 100 + attempt)).state
        }
        assertEquals(listOf(500L, 1_000L, 2_000L), delays)
        assertEquals(SHELL_CHILD_MAX_ATTEMPTS, attempt)
        assertEquals(ShellChildState.Failed(ShellChildReason.CRASHED), state)
    }

    @Test
    fun `a restart that dies before ready spends the budget too`() {
        val step = shellChildStep(ShellChildState.Restarting(4, 1), died(4, 1))
        assertEquals(ShellChildState.Failed(ShellChildReason.CRASHED), step.state)
        assertTrue(step.actions.isEmpty())
    }

    @Test
    fun `a healthy run refills the restart budget`() {
        val late = ShellChildState.Ready(4, 2, 1)
        val healthy = shellChildStep(late, died(4, 2, readyMs = SHELL_CHILD_HEALTHY_MS))
        assertEquals(ShellChildState.Restarting(2, 2), healthy.state)
        assertEquals(listOf(ShellChildAction.SpawnAfter(2, 2, 500)), healthy.actions)
        val short = shellChildStep(late, died(4, 2, readyMs = SHELL_CHILD_HEALTHY_MS - 1))
        assertEquals(ShellChildState.Failed(ShellChildReason.CRASHED), short.state)
        // A shortened window (debug builds) refills sooner.
        val debug = shellChildStep(late, died(4, 2, readyMs = 2_000), healthyMs = 2_000)
        assertEquals(ShellChildState.Restarting(2, 2), debug.state)
    }

    @Test
    fun `the backoff is half a second, one, then two`() {
        assertEquals(500L, shellChildBackoffMs(2))
        assertEquals(1_000L, shellChildBackoffMs(3))
        assertEquals(2_000L, shellChildBackoffMs(4))
        assertEquals(2_000L, shellChildBackoffMs(9))
    }

    @Test
    fun `the debug knob only shortens the window in a debug build`() {
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(false, "1500"))
        assertEquals(1_500L, shellChildHealthyMs(true, " 1500 "))
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(true, null))
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(true, "0"))
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(true, "-5"))
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(true, "999999"))
        assertEquals(SHELL_CHILD_HEALTHY_MS, shellChildHealthyMs(true, "soon"))
        assertEquals("debug.contigua.shell_healthy_ms", SHELL_CHILD_HEALTHY_PROP)
    }

    @Test
    fun `PHONE-20 a child that could not build its service fails start_failed at once on any form`() {
        for (form in 1..8) {
            val step = shellChildStep(
                ShellChildState.Spawning(1, form),
                died(1, form, ShellChildReason.START_FAILED),
                totalForms = 8,
            )
            assertEquals(ShellChildState.Failed(ShellChildReason.START_FAILED), step.state)
            assertTrue(step.actions.isEmpty())
        }
        // Transient: the app tries again, it is not a root-drop refusal.
        assertEquals(RouteResult.NOT_ADOPTED, shellChildRouteResult(ShellChildReason.START_FAILED))
        assertEquals("start_failed", ShellChildReason.START_FAILED)
    }

    @Test
    fun `PHONE-20 the child's exit code names its reason`() {
        assertEquals(2, SHELL_CHILD_WRONG_UID_EXIT)
        assertEquals(3, SHELL_CHILD_START_FAILED_EXIT)
        assertEquals(ShellChildReason.WRONG_UID, shellChildExitReason(SHELL_CHILD_WRONG_UID_EXIT))
        assertEquals(ShellChildReason.START_FAILED, shellChildExitReason(SHELL_CHILD_START_FAILED_EXIT))
        for (code in listOf(0, 1, 137, 255, -1)) {
            assertEquals(ShellChildReason.EXIT, shellChildExitReason(code))
        }
    }

    @Test
    fun `PHONE-20 forms run through every su binary in order before su_refused`() {
        var state: ShellChildState = shellChildStep(ShellChildState.Off, ShellChildEvent.Ensure, totalForms = 8).state
        val forms = mutableListOf((state as ShellChildState.Spawning).form)
        while (state is ShellChildState.Spawning) {
            state = shellChildStep(state, died(state.attempt, state.form), totalForms = 8).state
            (state as? ShellChildState.Spawning)?.let { forms.add(it.form) }
        }
        assertEquals((1..8).toList(), forms)
        assertEquals(ShellChildState.Failed(ShellChildReason.SU_REFUSED), state)
        // Forms 1..4 are the first binary's four ways, 5..8 the second's.
        assertEquals(listOf(0, 0, 0, 0, 1, 1, 1, 1), forms.map { shellChildSuIndex(it) })
        assertEquals(listOf(1, 2, 3, 4, 1, 2, 3, 4), forms.map { shellChildSuForm(it) })
        // The second binary answering is Ready on its own form; restarts keep it.
        val ready = shellChildStep(ShellChildState.Spawning(1, 6), ShellChildEvent.ChildReady(1, 6, 9), totalForms = 8)
        assertEquals(ShellChildState.Ready(1, 6, 9), ready.state)
        val restart = shellChildStep(ready.state, died(1, 6, readyMs = 5), totalForms = 8)
        assertEquals(ShellChildState.Restarting(2, 6), restart.state)
        // wrong_uid on the last form of the last binary only.
        assertEquals(
            ShellChildState.Spawning(1, 5),
            shellChildStep(ShellChildState.Spawning(1, 4), died(1, 4, ShellChildReason.WRONG_UID), totalForms = 8).state,
        )
        assertEquals(
            ShellChildState.Failed(ShellChildReason.WRONG_UID),
            shellChildStep(ShellChildState.Spawning(1, 8), died(1, 8, ShellChildReason.WRONG_UID), totalForms = 8).state,
        )
    }

    @Test
    fun `PHONE-20 a su that cannot be started skips to the next binary`() {
        val skipped = shellChildStep(ShellChildState.Spawning(1, 2), died(1, 2, ShellChildReason.NO_SU), totalForms = 8)
        assertEquals(ShellChildState.Spawning(1, 5), skipped.state)
        assertEquals(listOf(ShellChildAction.Spawn(1, 5)), skipped.actions)
        assertEquals(
            ShellChildState.Failed(ShellChildReason.NO_SU),
            shellChildStep(ShellChildState.Spawning(1, 5), died(1, 5, ShellChildReason.NO_SU), totalForms = 8).state,
        )
        // No APK is the same for every binary.
        assertEquals(
            ShellChildState.Failed(ShellChildReason.NO_APK),
            shellChildStep(ShellChildState.Spawning(1, 1), died(1, 1, ShellChildReason.NO_APK), totalForms = 8).state,
        )
    }

    @Test
    fun `PHONE-20 a ready frame must be the shell user and group without root's group`() {
        val good = ShellChildReady(pid = 1, uid = SHELL_UID, gid = SHELL_UID, groups = listOf(1004, 3003, 1015))
        assertEquals(null, shellChildReadyRefusal(good))
        assertEquals(ShellChildReason.BAD_FRAME, shellChildReadyRefusal(null))
        assertEquals(ShellChildReason.WRONG_UID, shellChildReadyRefusal(good.copy(uid = 0)))
        assertEquals(ShellChildReason.WRONG_UID, shellChildReadyRefusal(good.copy(gid = 0)))
        assertEquals(ShellChildReason.WRONG_UID, shellChildReadyRefusal(good.copy(gid = 1000)))
        assertEquals(ShellChildReason.WRONG_UID, shellChildReadyRefusal(good.copy(groups = listOf(1004, 0))))
        // The log's groups_missing count: inet and sdcard_rw.
        assertEquals(0, shellChildMissingGroups(good.groups))
        assertEquals(1, shellChildMissingGroups(listOf(3003)))
        assertEquals(2, shellChildMissingGroups(emptyList()))
    }

    @Test
    fun `PHONE-20 su binaries resolve on the path once per file and keep their names`() {
        val executable = setOf("/a/su", "/b/su", "/c/su")
        // /c/su is a second name for /a/su, as root managers link them.
        val canonical = mapOf("/c/su" to "/a/su")
        val found = resolveSuCandidates(
            listOf("su", "/a/su", "/b/su", "/c/su", "/missing/su"),
            path = "/x::/a",
            executable = { it.path in executable },
            canonical = { canonical[it.path] ?: it.path },
        )
        assertEquals(listOf("su", "/b/su"), found)
        // Nothing resolves (a stat the policy refuses): every candidate is tried.
        assertEquals(
            listOf("su", "/a/su"),
            resolveSuCandidates(listOf("su", "/a/su"), path = null, executable = { false }, canonical = { it.path }),
        )
    }

    @Test
    fun `a failed machine maps to a closed route answer`() {
        assertEquals(RouteResult.NO_SU, shellChildRouteResult(ShellChildReason.NO_SU))
        assertEquals(RouteResult.SU_REFUSED, shellChildRouteResult(ShellChildReason.SU_REFUSED))
        assertEquals(RouteResult.WRONG_UID, shellChildRouteResult(ShellChildReason.WRONG_UID))
        assertEquals(RouteResult.NO_APK, shellChildRouteResult(ShellChildReason.NO_APK))
        assertEquals(RouteResult.NOT_ADOPTED, shellChildRouteResult(ShellChildReason.CRASHED))
    }

    @Test
    fun `the route codes are fixed and self is zero`() {
        assertEquals(0, RouteResult.SELF)
        assertEquals(1, RouteResult.ADOPTED)
        assertEquals(2, RouteResult.NO_SU)
        assertEquals(3, RouteResult.SU_REFUSED)
        assertEquals(4, RouteResult.WRONG_UID)
        assertEquals(5, RouteResult.NOT_ADOPTED)
        assertEquals(6, RouteResult.TIMEOUT)
        assertEquals(7, RouteResult.NO_APK)
        assertEquals("unknown", RouteResult.describe(99))
    }

    @Test
    fun `the four su forms ask for the shell user in order`() {
        val forms = shellChildSpawnForms("/sbin/su", "CMD")
        assertEquals(SHELL_CHILD_SPAWN_FORMS, forms.size)
        assertEquals(
            listOf(
                "/sbin/su", "-g", "2000",
                "-G", "1004", "-G", "1007", "-G", "1011", "-G", "1015", "-G", "1028", "-G", "1078",
                "-G", "1079", "-G", "3001", "-G", "3002", "-G", "3003", "-G", "3006", "-G", "3009",
                "-G", "3011", "-G", "3012", "2000", "-c", "CMD",
            ),
            forms[0],
        )
        assertEquals(listOf("/sbin/su", "2000", "-c", "CMD"), forms[1])
        assertEquals(
            listOf("/sbin/su", "2000,2000,1004,1007,1011,1015,1028,1078,1079,3003,3006,3009", "sh", "-c", "CMD"),
            forms[2],
        )
        // AOSP's su takes at most ten supplementary groups.
        assertEquals(12, forms[2][1].split(",").size)
        assertEquals(listOf("/sbin/su", "2000", "sh", "-c", "CMD"), forms[3])
        assertEquals("su", SHELL_CHILD_SU_CANDIDATES.first())
        assertTrue("/system/xbin/su" in SHELL_CHILD_SU_CANDIDATES)
    }

    @Test
    fun `the child command quotes the apk and names no nonce`() {
        val cmd = shellChildCommand("/data/app/x'y/base.apk", "app.contigua")
        assertEquals(
            "CLASSPATH='/data/app/x'\\''y/base.apk' exec app_process /system/bin " +
                "'--nice-name=app.contigua:shell' app.contigua.server.ShellServiceMain 'app.contigua'",
            cmd,
        )
    }

    @Test
    fun `labels carry closed tokens only`() {
        assertEquals("off", ShellChildState.Off.label())
        assertEquals("spawning(1, form 2)", ShellChildState.Spawning(1, 2).label())
        assertEquals("restarting(3, form 2)", ShellChildState.Restarting(3, 2).label())
        assertEquals("ready(1, form 2)", ShellChildState.Ready(1, 2, 77).label())
        assertEquals("failed(no_su)", ShellChildState.Failed(ShellChildReason.NO_SU).label())
        assertEquals("ensure", ShellChildEvent.Ensure.label())
        assertEquals("died(exit, form 1)", died(1, 1).label())
        assertEquals("stop", ShellChildEvent.Stop.label())
    }
}
