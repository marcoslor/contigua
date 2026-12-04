package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SHARE-20] `page.front` (docs/PROTOCOL.md "Current webpage"): the pure guard
 * on every input, then the session's answers over a loopback connection.
 * [SHARE-21] the tile's send (`PageShare`) through a live session.
 */
class PageFrontTest : SessionFixture() {

    // ---- PageFrontGuard -------------------------------------------------

    private fun decide(
        stream: Int? = 1,
        displayId: Int? = 100,
        mirror: Boolean = false,
        available: Boolean = true,
        busy: Boolean = false,
        display0: Boolean = false,
    ) = PageFrontGuard.decide(stream, displayId, mirror, available, busy, display0)

    /** [SHARE-20] a streamed app window with a free reader proceeds on its display. */
    @Test
    fun guardProceedsOnTheStreamsDisplay() {
        assertEquals(PageDecision.Proceed(100), decide())
    }

    /** [SHARE-20] no stream is the phone's own screen: disabled in v1, read once allowed. */
    @Test
    fun guardNoStreamIsDisabledUntilDisplayZeroIsAllowed() {
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(stream = null, displayId = null))
        assertEquals(PageDecision.Proceed(0), decide(stream = null, displayId = null, display0 = true))
    }

    /** [SHARE-20] a stream this session does not have is `no_window`. */
    @Test
    fun guardUnknownStreamIsNoWindow() {
        assertEquals(PageDecision.Refuse(PageCodes.NO_WINDOW), decide(displayId = null))
        // A missing window is named before anything else is checked.
        assertEquals(
            PageDecision.Refuse(PageCodes.NO_WINDOW),
            decide(displayId = null, available = false, busy = true),
        )
    }

    /** [SHARE-20] the Phone Mirror (display 0) is disabled in v1, by flag or by display id. */
    @Test
    fun guardThePhoneMirrorIsDisabled() {
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = true))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = false))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 100, mirror = true))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = true, available = false, busy = true))
        assertEquals(PageDecision.Proceed(0), decide(displayId = 0, mirror = true, display0 = true))
    }

    /** [SHARE-20] a phone that cannot read assist content is `not_available`, before `busy`. */
    @Test
    fun guardNoReaderIsNotAvailable() {
        assertEquals(PageDecision.Refuse(PageCodes.NOT_AVAILABLE), decide(available = false))
        assertEquals(PageDecision.Refuse(PageCodes.NOT_AVAILABLE), decide(available = false, busy = true))
    }

    /** [SHARE-20] one read at a time. */
    @Test
    fun guardARunningReadIsBusy() {
        assertEquals(PageDecision.Refuse(PageCodes.BUSY), decide(busy = true))
    }

    /** [SHARE-20] a probe's source reaches the log only as a short closed token. */
    @Test
    fun theLogSourceIsAClosedToken() {
        assertEquals("assist", PageCodes.source("assist"))
        assertEquals("other", PageCodes.source("org.example.browser"))
        assertEquals("other", PageCodes.source("https://example.org/"))
        assertEquals("other", PageCodes.source(""))
    }

    // ---- Session --------------------------------------------------------

    private val logs = CopyOnWriteArrayList<String>()

    /** Every display has task 42 and keeps it: the window never closes by itself. */
    private val presence = object : TaskPresence {
        override fun hasTask(displayId: Int): Boolean? = true
        override fun taskId(displayId: Int): Int? = 42
    }

    private fun connectWithWindow(pageProbe: Boolean = true) {
        connect(taskPresence = presence, log = { logs.add(it) }, pageProbe = pageProbe)
        open(1, "org.example.browser")
        readUntil("window.opened")
    }

    private fun ask(seq: Int, stream: Int?) {
        val request = linkedMapOf<String, Any?>("t" to "page.front", "seq" to seq)
        if (stream != null) request["stream"] = stream
        send(request)
    }

    private fun answer(seq: Int, stream: Int?): Map<String, Any?> {
        ask(seq, stream)
        return readUntil("page.front")
    }

    private fun Map<String, Any?>.seq(): Int? = (this["seq"] as? Number)?.toInt()

    /** [SHARE-20] a streamed window's page goes out with `exact`, read on its display and task. */
    @Test
    fun aStreamedWindowsPageIsSent() {
        connectWithWindow()
        platform.pageResult = PageProbeResult.Found("https://example.org/news?id=7", true, "assist")
        val reply = answer(1, 1)
        assertEquals(1, reply.seq())
        assertEquals(true, reply["ok"])
        assertEquals("https://example.org/news?id=7", reply["url"])
        assertEquals(true, reply["exact"])
        assertFalse(reply.containsKey("code"))
        val display = platform.opens.single().displayId
        assertEquals(listOf(FakePlatform.PageRead(display, 42)), platform.pageReads.toList())
    }

    /** [SHARE-20] the one log line carries codes, a length and a time; never the URL or its host. */
    @Test
    fun theLogLineCarriesNoUrl() {
        connectWithWindow()
        platform.pageResult = PageProbeResult.Found("https://secret-host.example.org/private/path", true, "assist")
        answer(3, 1)
        await { logs.any { it.startsWith("page.front ") } }
        val line = logs.single { it.startsWith("page.front ") }
        assertTrue(line, line.startsWith("page.front seq=3 stream=1 ok=true code=none source=assist ms="))
        assertTrue(line, line.endsWith(" len=44"))
        assertFalse(logs.any { "secret-host" in it || "/private/path" in it })
    }

    /** [SHARE-20] a stream this session does not have reads nothing. */
    @Test
    fun anUnknownStreamIsNoWindow() {
        connectWithWindow()
        val reply = answer(2, 9)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.NO_WINDOW, reply["code"])
        assertFalse(reply.containsKey("url"))
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-20] the probe's own miss (a private tab, a start page) is the generic `no_page`. */
    @Test
    fun theProbesMissIsNoPage() {
        connectWithWindow()
        platform.pageResult = PageProbeResult.Missing(PageCodes.NO_PAGE)
        assertEquals(PageCodes.NO_PAGE, answer(1, 1)["code"])
        // An unknown probe code is never passed on: it is `no_page` too.
        platform.pageResult = PageProbeResult.Missing("private")
        val reply = answer(2, 1)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.NO_PAGE, reply["code"])
    }

    /** [SHARE-20] a URL `PageUrl` refuses is `no_page`, never sent. */
    @Test
    fun aRefusedUrlIsNoPage() {
        connectWithWindow()
        for ((seq, url) in listOf("http://127.0.0.1/admin", "browser-native://newtab/", "about:blank").withIndex()) {
            platform.pageResult = PageProbeResult.Found(url, true, "assist")
            val reply = answer(seq + 1, 1)
            assertEquals(false, reply["ok"])
            assertEquals(PageCodes.NO_PAGE, reply["code"])
            assertFalse(reply.containsKey("url"))
        }
    }

    /** [SHARE-20] a reader that throws answers `not_available` and frees the next read. */
    @Test
    fun aFailingReaderIsNotAvailable() {
        connectWithWindow()
        platform.onReadPage = { error("binder died") }
        assertEquals(PageCodes.NOT_AVAILABLE, answer(1, 1)["code"])
        platform.onReadPage = null
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        assertEquals(true, answer(2, 1)["ok"])
    }

    /** [SHARE-20] a second request while a read runs is `busy`; the first still answers. */
    @Test
    fun aSecondRequestWhileReadingIsBusy() {
        connectWithWindow()
        val release = CountDownLatch(1)
        platform.onReadPage = { release.await(5, TimeUnit.SECONDS) }
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        ask(1, 1)
        await { platform.pageReads.size == 1 }
        ask(2, 1)
        val busy = readUntil("page.front")
        assertEquals(2, busy.seq())
        assertEquals(PageCodes.BUSY, busy["code"])
        release.countDown()
        val first = readUntil("page.front")
        assertEquals(1, first.seq())
        assertEquals(true, first["ok"])
        assertEquals(1, platform.pageReads.size)
    }

    /** [SHARE-20] the Phone Mirror and a request with no stream are `disabled` in v1. */
    @Test
    fun theMirrorAndNoStreamAreDisabled() {
        connectWithWindow()
        open(2, "", phone = true)
        readUntil("window.opened")
        assertEquals(PageCodes.DISABLED, answer(1, 2)["code"])
        assertEquals(PageCodes.DISABLED, answer(2, null)["code"])
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-20] a session with no reader answers `not_available`. */
    @Test
    fun noReaderIsNotAvailable() {
        connectWithWindow(pageProbe = false)
        val reply = answer(1, 1)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.NOT_AVAILABLE, reply["code"])
    }

    /** [SHARE-20] `apps` carries `browser:true` only for a browser; every other app omits it. */
    @Test
    fun appsMarkOnlyBrowsers() {
        connect()
        platform.apps = listOf(
            AppEntry("org.example.browser", "Browser", "org.example.browser/.Main", multi = true, browser = true),
            AppEntry("org.example.notes", "Notes", "org.example.notes/.Main", multi = false),
        )
        send(mapOf("t" to "apps.list"))
        val apps = (readUntil("apps")["apps"] as List<*>).map { it as Map<*, *> }
        assertEquals(true, apps[0]["browser"])
        assertFalse(apps[1].containsKey("browser"))
        assertEquals(true, apps[0]["multi"])
    }

    // ---- PageShare (the tile) -------------------------------------------

    private val shareLogs = CopyOnWriteArrayList<String>()

    private fun task(id: Int, pkg: String, display: Int = 0, home: Boolean = false) =
        SystemTask(id, pkg, null, display, isHome = home, isSystemUi = false)

    private fun sharer(
        locked: Boolean = false,
        ready: Boolean = true,
        tasks: List<SystemTask>? = listOf(task(7, "org.example.browser")),
        probe: PageProbe? = PageProbe { _, _ -> PageProbeResult.Found("https://example.org/a", true, "assist") },
        send: (String) -> Int = { ShareStatus.OK },
    ) = PageShare(
        locked = { locked },
        ready = { ready },
        tasks = { tasks },
        probe = probe,
        sendText = send,
        log = { shareLogs.add(it) },
    )

    /** [SHARE-21] the front page goes out as `share.text` on the live session. */
    @Test
    fun theTileSendsTheFrontPageAsShareText() {
        connect()
        platform.pageResult = PageProbeResult.Found("https://example.org/story", true, "assist")
        val share = PageShare(
            locked = { false },
            ready = { session?.isReady == true },
            tasks = { listOf(task(3, Session.OWN_PACKAGE), task(7, "org.example.browser")) },
            probe = platform,
            sendText = { session!!.shareText(it) },
        )
        assertEquals(PageShareStatus.OK, share.share())
        assertEquals("https://example.org/story", readUntil("share.text")["text"])
        // Our own task is skipped: the browser's task on display 0 is read.
        assertEquals(listOf(FakePlatform.PageRead(0, 7)), platform.pageReads.toList())
    }

    /** [SHARE-21] a locked phone reads nothing and sends nothing. */
    @Test
    fun aLockedPhoneReadsNothing() {
        var reads = 0
        var sends = 0
        val status = sharer(
            locked = true,
            probe = PageProbe { _, _ -> reads++; PageProbeResult.Found("https://example.org/a", true, "assist") },
            send = { sends++; ShareStatus.OK },
        ).share()
        assertEquals(PageShareStatus.LOCKED, status)
        assertEquals(0, reads)
        assertEquals(0, sends)
    }

    /** [SHARE-21] with no Mac connected nothing is read. */
    @Test
    fun noSessionReadsNothing() {
        var reads = 0
        val status = sharer(ready = false, probe = PageProbe { _, _ -> reads++; PageProbeResult.Missing(PageCodes.NO_PAGE) }).share()
        assertEquals(PageShareStatus.NO_SESSION, status)
        assertEquals(0, reads)
    }

    /** [SHARE-21] no continuable task, no page, or a refused URL is `no page`. */
    @Test
    fun nothingToSendIsNoPage() {
        assertEquals(PageShareStatus.NO_PAGE, sharer(tasks = listOf(task(1, "org.example.home", home = true))).share())
        assertEquals(PageShareStatus.NO_PAGE, sharer(tasks = listOf(task(1, "org.example.browser", display = 5))).share())
        assertEquals(PageShareStatus.NO_PAGE, sharer(probe = PageProbe { _, _ -> PageProbeResult.Missing(PageCodes.NO_PAGE) }).share())
        assertEquals(
            PageShareStatus.NO_PAGE,
            sharer(probe = PageProbe { _, _ -> PageProbeResult.Found("http://localhost/x", true, "assist") }).share(),
        )
    }

    /** [SHARE-21] the send's own answer maps to the tile's closed codes. */
    @Test
    fun theSendsAnswerMapsToTheTilesCodes() {
        assertEquals(PageShareStatus.OK, sharer().share())
        assertEquals(PageShareStatus.NO_SESSION, sharer(send = { ShareStatus.NO_SESSION }).share())
        assertEquals(PageShareStatus.FAILED, sharer(send = { ShareStatus.TOO_LARGE }).share())
        assertEquals(PageShareStatus.FAILED, sharer(send = { error("closed") }).share())
    }

    /** [SHARE-21] a phone that cannot list tasks or read pages fails without sending. */
    @Test
    fun noTaskListOrReaderFails() {
        assertEquals(PageShareStatus.FAILED, sharer(tasks = null).share())
        assertEquals(PageShareStatus.FAILED, sharer(probe = null).share())
        assertEquals(PageShareStatus.FAILED, sharer(probe = PageProbe { _, _ -> error("binder died") }).share())
    }

    /** [SHARE-21] the log carries the status and the time only. */
    @Test
    fun theShareLogCarriesNoUrl() {
        sharer(probe = PageProbe { _, _ -> PageProbeResult.Found("https://secret-host.example.org/a", true, "assist") }).share()
        val line = shareLogs.single()
        assertTrue(line, Regex("""page\.share status=0 ms=-?\d+""").matches(line))
    }
}
