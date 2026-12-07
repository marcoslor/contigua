package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [WIN-89] the task-arrival machine's cross-app transitions: another app's
 * task on a streamed app window's display is reported once for a window of
 * its own, or sent back to the window that already shows its app. Pure: every
 * case is one or a few transitions, and the actions are values.
 */
class CrossAppArrivalTest {

    private val chrome = "com.android.chrome"
    private val youtube = "com.google.android.youtube"
    private val maps = "com.google.android.apps.maps"
    private val none = emptyList<TaskArrivalAction>()

    /** Chrome streamed on display 100 with task 7. */
    private fun chromeWindow(): TaskArrival = TaskArrival().apply {
        on(TaskArrivalEvent.StreamOpened(1, 100, chrome, 7))
    }

    /** Chrome (stream 1, display 100, task 7) and YouTube (stream 2, display 101, task 9). */
    private fun chromeAndYoutube(): TaskArrival = chromeWindow().apply {
        on(TaskArrivalEvent.StreamOpened(2, 101, youtube, 9))
    }

    private fun foreign(taskId: Int, pkg: String = youtube, displayId: Int = 100, eligible: Boolean = true, nowMs: Long = 1_000) =
        TaskArrivalEvent.ForeignTask(displayId, taskId, pkg, eligible, nowMs)

    @Test
    fun `WIN-89 a cold start of another app is probed and then reported against the host window`() {
        val machine = chromeWindow()
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.Created(42, youtube, 1_000)))
        assertEquals(listOf(TaskArrivalAction.Report(1, 42, youtube)), machine.on(foreign(42)))
    }

    @Test
    fun `WIN-89 a report goes out once while the task stays on the display`() {
        val machine = chromeWindow()
        machine.on(foreign(42))
        // The Mac at its cap leaves the task where it is: no second report.
        assertEquals(none, machine.on(foreign(42, nowMs = 5_000)))
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(42, 100, youtube, 6_000)))
    }

    @Test
    fun `WIN-89 the per-package second holds across tasks`() {
        val machine = chromeWindow()
        assertEquals(listOf(TaskArrivalAction.Report(1, 42, youtube)), machine.on(foreign(42, nowMs = 1_000)))
        assertEquals(none, machine.on(foreign(43, nowMs = 1_500)))
        assertEquals(listOf(TaskArrivalAction.Report(1, 44, youtube)), machine.on(foreign(44, nowMs = 2_100)))
    }

    @Test
    fun `WIN-89 an ineligible task stays and is not asked about again`() {
        val machine = chromeWindow()
        assertEquals(none, machine.on(foreign(42, pkg = "android", eligible = false)))
        assertTrue(DisplayTask(100, 42) in machine.snapshot.foreign)
        // It coming to the front again is not a new probe.
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(42, 100, "android", 1_100)))
    }

    @Test
    fun `WIN-89 the window's own app and own task are never foreign`() {
        val machine = chromeWindow()
        assertEquals(none, machine.on(foreign(42, pkg = chrome)))
        assertEquals(none, machine.on(foreign(7, pkg = youtube)))
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(42, 100, chrome, 1_000)))
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(7, 100, null, 1_000)))
    }

    @Test
    fun `WIN-89 the phone's own display and a link window are never a host`() {
        val machine = TaskArrival().apply {
            on(TaskArrivalEvent.StreamOpened(1, 100, "", 7))
            on(TaskArrivalEvent.StreamOpened(3, 0, chrome, 5))
        }
        assertEquals(none, machine.on(foreign(42, displayId = 100)))
        assertEquals(none, machine.on(foreign(42, displayId = 0)))
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(42, 0, youtube, 1_000)))
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 1_000)))
        // With no app window to host it, a fresh task is not probed either.
        assertEquals(none, machine.on(TaskArrivalEvent.Created(43, youtube, 1_000)))
    }

    @Test
    fun `WIN-89 a warm start onto the display is probed`() {
        val machine = chromeWindow()
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 1_000)))
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.MovedToFront(42, 100, youtube, 1_000)))
        assertEquals(listOf(TaskArrivalAction.ProbeTask(43)), machine.on(TaskArrivalEvent.MovedToFront(43, 100, null, 1_000)))
    }

    @Test
    fun `WIN-89 another window's own task arriving goes straight back to it`() {
        val machine = chromeAndYoutube()
        val actions = machine.on(TaskArrivalEvent.DisplayChanged(9, 100, 1_000))
        assertEquals(listOf(TaskArrivalAction.RedirectTask(1, 2, 101, 9, youtube)), actions)
        // The same arrival seen again is not a second redirect.
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(9, 100, youtube, 1_010)))
    }

    @Test
    fun `WIN-89 a fresh task of an app with a window is redirected to that window`() {
        val machine = chromeAndYoutube()
        assertEquals(listOf(TaskArrivalAction.RedirectTask(1, 2, 101, 42, youtube)), machine.on(foreign(42)))
    }

    @Test
    fun `WIN-89 a redirect guards the target window against a passing empty display`() {
        val machine = chromeAndYoutube()
        machine.on(TaskArrivalEvent.DisplayChanged(9, 100, 1_000))
        // In flight: the YouTube display is empty for a moment.
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayEmpty(2, 1_050)))
        // The phone's own move back is not an arrival on the YouTube display.
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayChanged(9, 101, 1_100)))
        machine.on(TaskArrivalEvent.RedirectDone(2, 9, moved = true, nowMs = 1_200))
        // A read taken mid-move and reported just after is still guarded...
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayEmpty(2, 1_500)))
        // ...but past the guard an empty display is the app's exit again.
        val after = 1_200 + TaskArrivalMachine.REDIRECT_GUARD_MS
        assertEquals(listOf(TaskArrivalAction.CloseAppExited(2)), machine.on(TaskArrivalEvent.DisplayEmpty(2, after)))
    }

    @Test
    fun `WIN-89 a redirected task arriving a second time is redirected again`() {
        val machine = chromeAndYoutube()
        machine.on(foreign(42, nowMs = 1_000))
        machine.on(TaskArrivalEvent.DisplayChanged(42, 101, 1_100))
        machine.on(TaskArrivalEvent.RedirectDone(2, 42, moved = true, nowMs = 1_150))
        assertEquals(42, machine.streamTask(2))
        // The person taps a second link: the same task comes back to Chrome's display.
        assertEquals(
            listOf(TaskArrivalAction.RedirectTask(1, 2, 101, 42, youtube)),
            machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 9_000)),
        )
    }

    @Test
    fun `WIN-89 a refused redirect leaves the task and does not retry it`() {
        val machine = chromeAndYoutube()
        machine.on(foreign(42))
        machine.on(TaskArrivalEvent.RedirectDone(2, 42, moved = false, nowMs = 1_100))
        assertEquals(9, machine.streamTask(2))
        assertEquals(none, machine.on(foreign(42, nowMs = 5_000)))
        assertFalse(machine.snapshot.ownMoveDisplays.contains(DisplayTask(101, 42)))
    }

    @Test
    fun `WIN-89 a redirect to a window that closed meanwhile only drops its guard`() {
        val machine = chromeAndYoutube()
        machine.on(foreign(42))
        machine.on(TaskArrivalEvent.StreamClosed(2))
        assertEquals(none, machine.on(TaskArrivalEvent.RedirectDone(2, 42, moved = false, nowMs = 1_100)))
        assertFalse(2 in machine.snapshot.redirectGuards)
    }

    @Test
    fun `WIN-89 a task that left the display counts again when it returns`() {
        val machine = chromeWindow()
        machine.on(foreign(42, nowMs = 1_000))
        // The Mac adopted it onto a new display: the phone's own move.
        machine.on(TaskArrivalEvent.OwnMove(42, 102))
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayChanged(42, 102, 1_100)))
        machine.on(TaskArrivalEvent.StreamOpened(3, 102, youtube, 42))
        // A later link brings it back to Chrome's display: back to its window.
        assertEquals(
            listOf(TaskArrivalAction.RedirectTask(1, 3, 102, 42, youtube)),
            machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 9_000)),
        )
    }

    @Test
    fun `WIN-89 the window's own task back on top forgets a settled arrival`() {
        val machine = chromeWindow()
        machine.on(foreign(42, nowMs = 1_000))
        // A title read taken just before the arrival does not forget it.
        machine.on(TaskArrivalEvent.StreamOnTop(100, 1_500))
        assertEquals(none, machine.on(foreign(42, nowMs = 1_600)))
        machine.on(TaskArrivalEvent.StreamOnTop(100, 1_000 + TaskArrivalMachine.FOREIGN_SETTLE_MS))
        assertEquals(listOf(TaskArrivalAction.Report(1, 42, youtube)), machine.on(foreign(42, nowMs = 4_000)))
    }

    @Test
    fun `WIN-89 a removed task and a closed window forget their arrivals`() {
        val machine = chromeWindow().apply { on(TaskArrivalEvent.StreamOpened(2, 101, maps, 11)) }
        machine.on(foreign(42, nowMs = 1_000))
        machine.on(foreign(43, pkg = chrome, displayId = 101, nowMs = 1_000))
        machine.on(TaskArrivalEvent.Removed(42))
        assertFalse(machine.snapshot.foreign.keys.any { it.taskId == 42 })
        machine.on(TaskArrivalEvent.StreamClosed(2))
        assertFalse(machine.snapshot.foreign.keys.any { it.displayId == 101 })
    }

    @Test
    fun `WIN-89 the phone's own move onto a window display is not an arrival`() {
        val machine = chromeWindow()
        machine.on(TaskArrivalEvent.OwnMove(42, 100))
        assertEquals(none, machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 1_000)))
        // Consumed once: a later arrival of that task there counts.
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.DisplayChanged(42, 100, 2_000)))
    }

    @Test
    fun `WIN-89 an app the phone is launching itself is not reported`() {
        val machine = chromeWindow().apply { on(TaskArrivalEvent.OwnLaunchStarted(youtube)) }
        assertEquals(none, machine.on(foreign(42)))
    }

    @Test
    fun `WIN-89 a same-app task keeps WIN-44's report and the moved-to-phone close keeps WIN-49`() {
        val machine = chromeAndYoutube()
        // With another app's window open, a fresh Chrome task probes first so
        // a cross-app arrival on YouTube's display never races WIN-44.
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.Created(42, chrome, 1_000)))
        assertEquals(
            listOf(TaskArrivalAction.Report(1, 42, chrome)),
            machine.on(TaskArrivalEvent.TaskLocation(42, 0, chrome, 1_050)),
        )
        assertEquals(
            listOf(TaskArrivalAction.ProbeDisplay(1, 100)),
            machine.on(TaskArrivalEvent.DisplayChanged(7, 0, 1_000)),
        )
    }

    @Test
    fun `WIN-89 a fresh task of an open multi-instance app on another window redirects without a WIN-44 race`() {
        val machine = chromeAndYoutube()
        // YouTube (stream 2, display 101) opens a fresh Chrome task 42 while
        // Chrome (stream 1, display 100) is already open.
        assertEquals(listOf(TaskArrivalAction.ProbeTask(42)), machine.on(TaskArrivalEvent.Created(42, chrome, 1_000)))
        assertEquals(
            listOf(TaskArrivalAction.RedirectTask(2, 1, 100, 42, chrome)),
            machine.on(foreign(42, pkg = chrome, displayId = 101, nowMs = 1_050)),
        )
        // A late location check after the redirect does not also emit WIN-44.
        assertEquals(none, machine.on(TaskArrivalEvent.TaskLocation(42, 0, chrome, 1_060)))
    }

    @Test
    fun `WIN-89 a foreign task holds the host window only for the adoption grace`() {
        val machine = chromeWindow()
        machine.on(foreign(42, nowMs = 1_000))
        assertTrue(machine.holdsForeignTop(100, 42, 1_000))
        assertTrue(machine.holdsForeignTop(100, 42, 1_000 + TaskArrivalMachine.ADOPT_GRACE_MS - 1))
        assertFalse(machine.holdsForeignTop(100, 42, 1_000 + TaskArrivalMachine.ADOPT_GRACE_MS))
    }

    @Test
    fun `WIN-89 a link window hosts cross-app splits once its resolved app settles`() {
        val machine = TaskArrival().apply { on(TaskArrivalEvent.StreamOpened(1, 100, "", 0)) }
        assertEquals(none, machine.on(foreign(42, displayId = 100, nowMs = 1_000)))
        machine.on(TaskArrivalEvent.StreamResolved(1, chrome, 7))
        assertEquals(listOf(TaskArrivalAction.Report(1, 42, youtube)), machine.on(foreign(42, displayId = 100, nowMs = 3_000)))
    }

    @Test
    fun `WIN-89 while idle the cross-app events do nothing`() {
        val machine = TaskArrival()
        assertEquals(none, machine.on(foreign(42)))
        assertEquals(none, machine.on(TaskArrivalEvent.MovedToFront(42, 100, youtube, 1_000)))
        assertEquals(none, machine.on(TaskArrivalEvent.StreamOnTop(100, 1_000)))
        assertEquals(none, machine.on(TaskArrivalEvent.RedirectDone(2, 42, true, 1_000)))
        assertEquals(TaskArrivalPhase.IDLE, machine.phase)
    }

    @Test
    fun `WIN-89 the log names ids and states only`() {
        val lines = ArrayList<String>()
        val machine = TaskArrival { lines.add(it) }
        machine.on(TaskArrivalEvent.StreamOpened(1, 100, chrome, 7))
        machine.on(TaskArrivalEvent.StreamOpened(2, 101, youtube, 9))
        machine.on(TaskArrivalEvent.OwnLaunchStarted(maps))
        machine.on(TaskArrivalEvent.Created(42, maps, 1_000))
        machine.on(TaskArrivalEvent.DisplayChanged(9, 100, 1_000))
        machine.on(foreign(43, pkg = maps))
        assertTrue(lines.isNotEmpty())
        assertFalse(lines.any { it.contains(chrome) || it.contains(youtube) || it.contains(maps) })
    }
}
