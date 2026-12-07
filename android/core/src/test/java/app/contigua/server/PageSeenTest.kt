package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SHARE-26] the passive page watch through a live `Session`: the task
 * listener's callbacks become `page.seen` (docs/PROTOCOL.md "Current webpage"
 * item 7) for the phone's own screen behind the SHARE-25 switch, and for a
 * streamed browser window without it.
 */
class PageSeenTest : SessionFixture() {

    private val logs = CopyOnWriteArrayList<String>()
    private val events = FakeTaskEvents()
    private val unlockedLit = DeviceState(false, 55, false, screen = ScreenState.ON)
    private val browserTask = SystemTask(7, "org.example.browser", null, 0, isHome = false, isSystemUi = false)

    private class Tasks(@Volatile var list: List<SystemTask>?) : TaskMove {
        override fun tasks(): List<SystemTask>? = list
        override fun move(taskId: Int, displayId: Int): Boolean = false
    }

    /** A live session with the switch as given, a browser in front on display 0, task 7 described as [label]. */
    private fun connectPhone(
        switchOn: Boolean = true,
        tasks: Tasks = Tasks(listOf(browserTask)),
        taskEvents: TaskStackEvents? = events,
        label: String? = "Morning news",
    ) {
        val presence = object : TaskPresence {
            override fun hasTask(displayId: Int): Boolean? = true
            override fun taskId(displayId: Int): Int? = if (displayId == 0) 7 else 42
            override fun taskLabel(taskId: Int): String? = when (taskId) {
                7 -> label
                42 -> "Docs page"
                else -> null
            }
        }
        connect(
            taskPresence = presence,
            taskMove = tasks,
            titleObserver = { display ->
                if (display == 0) TopTask("org.example.browser", "Browser", 7)
                else TopTask("org.example.browser", "Browser", 42, "Docs page")
            },
            taskEvents = taskEvents,
            log = { logs.add(it) },
            pageReading = PageReadingSwitch(PageGate.of(switchOn)),
            isBrowserPackage = { it == "org.example.browser" },
            pageWatchDebounceMs = 20,
        )
        assertEquals(switchOn, readUntil("page.state")["on"])
    }

    /** Every message up to the answer to a ping sent after [settleMs]: what the session sent meanwhile. */
    private fun drain(settleMs: Long = 200): List<Map<String, Any?>> {
        Thread.sleep(settleMs) // real-time: a push that must not come has no event to wait for; the 20 ms debounce has long passed
        send(mapOf("t" to "ping", "ts" to 99))
        val seen = ArrayList<Map<String, Any?>>()
        repeat(60) {
            val message = readJson()
            if (message["t"] == "pong") return seen
            seen += message
        }
        error("no pong")
    }

    private fun List<Map<String, Any?>>.pageSeen() = filter { it["t"] == "page.seen" }

    /** [SHARE-26] unlocking with the switch on pushes the browser's page, with its title and no stream. */
    @Test
    fun theFrontBrowsersPageIsPushedWithItsTitle() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://example.org/story", true, "assist")
        platform.pushState(unlockedLit)
        val seen = readUntil("page.seen")
        assertEquals("https://example.org/story", seen["url"])
        assertEquals("Morning news", seen["title"])
        assertFalse(seen.containsKey("stream"))
        assertEquals(FakePlatform.PageRead(0, 7), platform.pageReads.first())
    }

    /** [SHARE-26] a burst of callbacks for the same page reads once more and pushes nothing new; a new page pushes. */
    @Test
    fun theSamePageIsNotPushedAgain() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        platform.pushState(unlockedLit)
        assertEquals("https://example.org/a", readUntil("page.seen")["url"])
        val reads = platform.pageReads.size
        repeat(5) { events.emit(TaskStackEvent.DescriptionChanged(7, 0)) }
        await { platform.pageReads.size > reads }
        assertTrue(drain().pageSeen().isEmpty())
        assertEquals("[SHARE-26] the burst costs one read", reads + 1, platform.pageReads.size)

        platform.pageResult = PageProbeResult.Found("https://example.org/b", true, "assist")
        events.emit(TaskStackEvent.MovedToFront(7, 0))
        assertEquals("https://example.org/b", readUntil("page.seen")["url"])
    }

    /** [SHARE-26] the switch off: no read, no push, whatever the callbacks say. */
    @Test
    fun theSwitchOffPushesAndReadsNothing() {
        connectPhone(switchOn = false)
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        platform.pushState(unlockedLit)
        events.emit(TaskStackEvent.DescriptionChanged(7, 0))
        events.emit(TaskStackEvent.StackChanged)
        assertTrue(drain().pageSeen().isEmpty())
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-26] a locked or dark phone: no read, no push. */
    @Test
    fun aLockedPhonePushesAndReadsNothing() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        platform.pushState(DeviceState(true, 55, false, screen = ScreenState.ON))
        events.emit(TaskStackEvent.DescriptionChanged(7, 0))
        platform.pushState(DeviceState(false, 55, false, screen = ScreenState.OFF))
        events.emit(TaskStackEvent.MovedToFront(7, 0))
        assertTrue(drain().pageSeen().isEmpty())
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-26] a non-browser in front pushes nothing and asks for no assist content. */
    @Test
    fun aNonBrowserPushesNothing() {
        connectPhone(tasks = Tasks(listOf(SystemTask(9, "org.example.notes", null, 0, isHome = false, isSystemUi = false))))
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        platform.pushState(unlockedLit)
        events.emit(TaskStackEvent.MovedToFront(9, 0))
        assertTrue(drain().pageSeen().isEmpty())
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-26] a private tab (the probe's miss) or a refused URL pushes nothing. */
    @Test
    fun aPrivateTabPushesNothing() {
        connectPhone()
        platform.pageResult = PageProbeResult.Missing(PageCodes.NO_PAGE)
        platform.pushState(unlockedLit)
        await { platform.pageReads.isNotEmpty() }
        platform.pageResult = PageProbeResult.Found("http://localhost:8080/x", true, "assist")
        events.emit(TaskStackEvent.DescriptionChanged(7, 0))
        await { platform.pageReads.size >= 2 }
        assertTrue(drain().pageSeen().isEmpty())
    }

    /** [SHARE-26] turning the switch on from the Mac pushes the open page at once. */
    @Test
    fun switchingOnPushesAtOnce() {
        connectPhone(switchOn = false)
        platform.pageResult = PageProbeResult.Found("https://example.org/open", true, "assist")
        platform.pushState(unlockedLit)
        assertTrue(drain().pageSeen().isEmpty())
        send(mapOf("t" to "page.enable", "on" to true))
        assertEquals(true, readUntil("page.state")["on"])
        assertEquals("https://example.org/open", readUntil("page.seen")["url"])
    }

    /** [SHARE-26] a streamed browser window pushes with its `stream`, the Display-0 switch off. */
    @Test
    fun aStreamedBrowserWindowPushesWithItsStream() {
        connectPhone(switchOn = false)
        platform.pageResult = PageProbeResult.Found("https://example.org/docs", true, "assist")
        open(1, "org.example.browser")
        readUntil("window.opened")
        val display = platform.opens.single().displayId
        events.emit(TaskStackEvent.DescriptionChanged(42, display))
        val seen = readUntil("page.seen")
        assertEquals("https://example.org/docs", seen["url"])
        assertEquals(1, (seen["stream"] as Number).toInt())
        assertEquals("Docs page", seen["title"])
        assertTrue(platform.pageReads.all { it == FakePlatform.PageRead(display, 42) })

        platform.pageResult = PageProbeResult.Found("https://example.org/docs/2", true, "assist")
        events.emit(TaskStackEvent.DescriptionChanged(42, -1))
        val next = readUntil("page.seen")
        assertEquals("https://example.org/docs/2", next["url"])
        assertEquals(1, (next["stream"] as Number).toInt())
    }

    /** [SHARE-26] a phone whose task listener is refused, or that has none, pushes nothing. */
    @Test
    fun noTaskListenerPushesNothing() {
        connectPhone(taskEvents = null)
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        platform.pushState(unlockedLit)
        assertTrue(drain().pageSeen().isEmpty())
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-26] turning the switch off during a passive read drops its push. */
    @Test
    fun switchingOffMidReadDropsThePush() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://example.org/mid", true, "assist")
        val slow = java.util.concurrent.CountDownLatch(1)
        platform.onReadPage = { slow.await(2, java.util.concurrent.TimeUnit.SECONDS) }
        platform.pushState(unlockedLit)
        await { platform.pageReads.isNotEmpty() }
        send(mapOf("t" to "page.enable", "on" to false))
        assertEquals(false, readUntil("page.state")["on"])
        slow.countDown()
        assertTrue(drain().pageSeen().isEmpty())
    }

    /** [SHARE-26] a passive read never makes the person's own `page.front` busy. */
    @Test
    fun aPassiveReadNeverMakesPageFrontBusy() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        val slow = java.util.concurrent.CountDownLatch(1)
        platform.onReadPage = { slow.await(2, java.util.concurrent.TimeUnit.SECONDS) }
        platform.pushState(unlockedLit)
        await { platform.pageReads.isNotEmpty() }
        send(mapOf("t" to "page.front", "seq" to 3))
        slow.countDown()
        val reply = readUntil("page.front")
        assertEquals(true, reply["ok"])
    }

    /** [SHARE-26] the log carries the stream, the time and a length; never the URL, its host or the title. */
    @Test
    fun theLogCarriesNoUrlOrTitle() {
        connectPhone()
        platform.pageResult = PageProbeResult.Found("https://secret-host.example/private/path", true, "assist")
        platform.pushState(unlockedLit)
        readUntil("page.seen")
        await { logs.any { it.startsWith("page.watch") } }
        val line = logs.first { it.startsWith("page.watch") }
        assertTrue(line, line.contains("len=40"))
        for (entry in logs) {
            assertFalse(entry, entry.contains("secret-host"))
            assertFalse(entry, entry.contains("private/path"))
            assertFalse(entry, entry.contains("Morning news"))
        }
    }
}
