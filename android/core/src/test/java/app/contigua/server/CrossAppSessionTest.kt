package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * [WIN-89] on a real session: another app's task on an app window's display
 * goes out as one `window.task` naming that app, or back to the window that
 * already shows it (`targetStream`), and never renames the window it landed in.
 */
class CrossAppSessionTest : SessionFixture() {

    private val chrome = "com.android.chrome"
    private val youtube = "com.google.android.youtube"
    private var logs = CopyOnWriteArrayList<String>()

    /** A display's top task by display id: Chrome's window is 100, the next one 101. */
    private class DisplayPresence(val tops: MutableMap<Int, Int>) : TaskPresence {
        override fun hasTask(displayId: Int): Boolean? = tops.containsKey(displayId)
        override fun taskId(displayId: Int): Int? = tops[displayId]
    }

    private fun systemTask(taskId: Int, pkg: String, displayId: Int, home: Boolean = false) =
        SystemTask(taskId, pkg, null, displayId, isHome = home, isSystemUi = false, basePkg = pkg)

    private fun start(
        mover: FakeTaskMove,
        events: FakeTaskEvents,
        presence: TaskPresence = DisplayPresence(mutableMapOf(100 to 7, 101 to 9)),
        titles: WindowObserver? = null,
        openInitialChrome: Boolean = true,
    ) {
        logs = CopyOnWriteArrayList()
        connect(taskPresence = presence, taskMove = mover, taskEvents = events, titleObserver = titles,
            log = { logs.add(it) }, exitPollIntervalMs = 60_000)
        platform.apps = listOf(
            AppEntry(chrome, "Chrome", "$chrome/.Main", multi = true, browser = true),
            AppEntry(youtube, "YouTube", "$youtube/.Main", multi = false),
        )
        if (openInitialChrome) {
            open(1, chrome)
            assertEquals(1, readUntil("window.opened").intValue("stream"))
        }
    }

    @Test
    fun anotherAppsFreshTaskOnTheWindowIsReportedWithItsOwnLabel() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(42, youtube, 100), systemTask(7, chrome, 100)) }
        start(mover, events)

        events.emit(TaskStackEvent.Created(taskId = 42, pkg = youtube))
        val report = readUntil("window.task")

        assertEquals(1, report.intValue("stream"))
        assertEquals(42, report.intValue("taskId"))
        assertEquals(youtube, report["pkg"])
        // The arriving app's label, never the window's own.
        assertEquals("YouTube", report["label"])
        assertNull(report["targetStream"])
        assertTrue(logs.any { it == "window.task stream=1 task=42 len=7" })
        assertFalse(logs.any { it.contains(youtube) || it.contains("YouTube") })
        // The report never moves the task itself.
        assertTrue(mover.adoptCalls.isEmpty() && mover.moves.isEmpty())
    }

    @Test
    fun aTaskOnThePhonesOwnScreenIsNeverTaken() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(42, youtube, 0)) }
        start(mover, events)

        events.emit(TaskStackEvent.Created(taskId = 42, pkg = youtube))
        events.emit(TaskStackEvent.MovedToFront(taskId = 42, displayId = 0, pkg = youtube))
        sendPingAndAwaitPong()

        assertFalse(logs.any { it.startsWith("window.task") })
    }

    @Test
    fun aDialogOrTheHomeScreenStaysInTheWindow() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply {
            tasks = listOf(systemTask(42, "android", 100), systemTask(43, youtube, 100, home = true))
        }
        start(mover, events)

        events.emit(TaskStackEvent.Created(taskId = 42, pkg = "android"))
        events.emit(TaskStackEvent.MovedToFront(taskId = 43, displayId = 100, pkg = youtube))
        sendPingAndAwaitPong()

        assertFalse(logs.any { it.startsWith("window.task") })
    }

    @Test
    fun anAppWithAWindowGetsItsTaskBackAndTheMacRaisesIt() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(9, youtube, 100)) }
        start(mover, events)
        send(mapOf("t" to "window.open", "stream" to 2, "w" to 800, "h" to 600, "dpi" to 160, "pkg" to youtube))
        assertEquals(2, readUntil("window.opened").intValue("stream"))

        // YouTube's own task is brought onto Chrome's display by a link.
        events.emit(TaskStackEvent.DisplayChanged(taskId = 9, displayId = 100))
        val report = readUntil("window.task")

        assertEquals(listOf(9 to 101), mover.adoptCalls.toList())
        assertEquals(1, report.intValue("stream"))
        assertEquals(2, report.intValue("targetStream"))
        assertEquals(9, report.intValue("taskId"))
        assertEquals(youtube, report["pkg"])
        assertTrue(logs.any { it == "cross-app: redirect task=9 stream=1 -> 2 moved=true" })
    }

    @Test
    fun aRefusedRedirectFallsBackToTheRootMoveAndThenSaysNothing() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply {
            tasks = listOf(systemTask(9, youtube, 100))
            adoptResult = false
            moveResult = false
        }
        start(mover, events)
        send(mapOf("t" to "window.open", "stream" to 2, "w" to 800, "h" to 600, "dpi" to 160, "pkg" to youtube))
        readUntil("window.opened")

        events.emit(TaskStackEvent.DisplayChanged(taskId = 9, displayId = 100))
        sendPingAndAwaitPong()

        assertEquals(listOf(9 to 101), mover.adoptCalls.toList())
        assertEquals(listOf(9 to 101), mover.moves.toList())
        assertFalse(logs.any { it.startsWith("window.task") })
    }

    @Test
    fun anotherAppOnTopNeverRenamesTheWindow() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(42, youtube, 100)) }
        val top = java.util.concurrent.atomic.AtomicReference(TopTask(chrome, "Chrome", 7))
        start(mover, events, titles = { top.get() })
        readUntilTitle(stream = 1, pkg = chrome)

        top.set(TopTask(youtube, "YouTube", 42, taskLabel = "A video"))
        val seen = ArrayList<Map<String, Any?>>()
        var report: Map<String, Any?>? = null
        for (i in 0 until 40) {
            val m = readJson()
            if (m["t"] == "window.title") seen.add(m)
            if (m["t"] == "window.task") {
                report = m
                break
            }
        }
        val task = report ?: error("no window.task")
        assertEquals(youtube, task["pkg"])
        assertEquals(42, task.intValue("taskId"))
        assertFalse("the window kept its own app", seen.any { it["pkg"] == youtube })
    }

    @Test
    fun aTaskLeftInTheWindowPastTheAdoptGraceTakesOverTitleAndAudio() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(42, youtube, 100)) }
        val top = java.util.concurrent.atomic.AtomicReference(TopTask(chrome, "Chrome", 7))
        start(mover, events, titles = { top.get() })
        readUntilTitle(stream = 1, pkg = chrome)

        // First poll reports once and holds Chrome's title/audio during grace.
        top.set(TopTask(youtube, "YouTube", 42, taskLabel = "A video"))
        val report = readUntil("window.task")
        assertEquals(youtube, report["pkg"])
        assertEquals(listOf(CaptureWindow.App(chrome)), session!!.captureWindows())

        // Past the adopt grace (Mac at cap / refused): title and AudioFollow follow YouTube.
        clock += TaskArrivalMachine.ADOPT_GRACE_MS + 100L
        readUntilTitle(stream = 1, pkg = youtube)
        assertEquals(listOf(CaptureWindow.App(youtube)), session!!.captureWindows())
        assertEquals(1, logs.count { it.startsWith("window.task") })
    }

    @Test
    fun aSettledLinkWindowSplitsAnotherAppsTask() {
        val events = FakeTaskEvents()
        val mover = FakeTaskMove().apply { tasks = listOf(systemTask(42, youtube, 100)) }
        val top = java.util.concurrent.atomic.AtomicReference(TopTask(chrome, "Chrome", 7))
        start(mover, events, titles = { top.get() }, openInitialChrome = false)
        send(mapOf("t" to "link.open", "stream" to 1, "w" to 800, "h" to 600, "dpi" to 160, "url" to "https://example.com"))
        readUntil("window.opened")
        readUntilTitle(stream = 1, pkg = chrome)

        // Advance past link settle, let the title poll settle the link host, then open YouTube.
        clock += Session.LINK_SETTLE_MS + 100L
        top.set(TopTask(chrome, "Chrome", 7, taskLabel = "Example"))
        readUntilTitle(stream = 1, pkg = chrome)

        top.set(TopTask(youtube, "YouTube", 42, taskLabel = "A video"))
        val report = readUntil("window.task")
        assertEquals(1, report.intValue("stream"))
        assertEquals(42, report.intValue("taskId"))
        assertEquals(youtube, report["pkg"])
    }

    @Test
    fun aDialogOnTopStillFollowsTheWindowAsBefore() {
        val events = FakeTaskEvents()
        val top = java.util.concurrent.atomic.AtomicReference(TopTask(chrome, "Chrome", 7))
        start(FakeTaskMove(), events, titles = { top.get() })
        readUntilTitle(stream = 1, pkg = chrome)

        top.set(TopTask("android", "Open with", 42))
        readUntilTitle(stream = 1, pkg = "android")
        assertFalse(logs.any { it.startsWith("window.task") })
    }

    private fun readUntilTitle(stream: Int, pkg: String) {
        repeat(40) {
            val m = readJson()
            if (m["t"] == "window.title" && m.intValue("stream") == stream && m["pkg"] == pkg) return
        }
        error("never received a title for $pkg")
    }

    /** A round trip: every event emitted before it has been handled. */
    private fun sendPingAndAwaitPong() {
        send(mapOf("t" to "ping", "ts" to 77))
        readUntil("pong")
    }
}
