package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SHARE-23] `page.front` (docs/PROTOCOL.md "Current webpage"): the pure guard
 * on every input, then the session's answers over a loopback connection.
 * [SHARE-24] the tile's send (`PageShare`) through a live session.
 * [SHARE-25] the Display-0 switch (`PageGate`, `page.enable`/`page.state`),
 * the phone's own screen behind the lock and screen guards, and `PageTitle`.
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
        // An unlocked, lit phone unless a case says otherwise (SHARE-25).
        locked: Boolean? = false,
        screenOn: Boolean? = true,
    ) = PageFrontGuard.decide(stream, displayId, mirror, available, busy, display0, locked, screenOn)

    /** [SHARE-23] a streamed app window with a free reader proceeds on its display. */
    @Test
    fun guardProceedsOnTheStreamsDisplay() {
        assertEquals(PageDecision.Proceed(100), decide())
    }

    /** [SHARE-23] no stream is the phone's own screen: disabled in v1, read once allowed. */
    @Test
    fun guardNoStreamIsDisabledUntilDisplayZeroIsAllowed() {
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(stream = null, displayId = null))
        assertEquals(PageDecision.Proceed(0), decide(stream = null, displayId = null, display0 = true))
    }

    /** [SHARE-23] a stream this session does not have is `no_window`. */
    @Test
    fun guardUnknownStreamIsNoWindow() {
        assertEquals(PageDecision.Refuse(PageCodes.NO_WINDOW), decide(displayId = null))
        // A missing window is named before anything else is checked.
        assertEquals(
            PageDecision.Refuse(PageCodes.NO_WINDOW),
            decide(displayId = null, available = false, busy = true),
        )
    }

    /** [SHARE-23] the Phone Mirror (display 0) is disabled in v1, by flag or by display id. */
    @Test
    fun guardThePhoneMirrorIsDisabled() {
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = true))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = false))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 100, mirror = true))
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(displayId = 0, mirror = true, available = false, busy = true))
        assertEquals(PageDecision.Proceed(0), decide(displayId = 0, mirror = true, display0 = true))
    }

    /** [SHARE-23] a phone that cannot read assist content is `not_available`, before `busy`. */
    @Test
    fun guardNoReaderIsNotAvailable() {
        assertEquals(PageDecision.Refuse(PageCodes.NOT_AVAILABLE), decide(available = false))
        assertEquals(PageDecision.Refuse(PageCodes.NOT_AVAILABLE), decide(available = false, busy = true))
    }

    /** [SHARE-23] one read at a time. */
    @Test
    fun guardARunningReadIsBusy() {
        assertEquals(PageDecision.Refuse(PageCodes.BUSY), decide(busy = true))
    }

    /** [SHARE-23] a probe's source reaches the log only as a short closed token. */
    @Test
    fun theLogSourceIsAClosedToken() {
        assertEquals("assist", PageCodes.source("assist"))
        assertEquals("other", PageCodes.source("org.example.browser"))
        assertEquals("other", PageCodes.source("https://example.org/"))
        assertEquals("other", PageCodes.source(""))
    }

    /** [SHARE-25] the phone's own screen is read only when known unlocked and lit; unknown fails closed. */
    @Test
    fun guardDisplayZeroNeedsAnUnlockedLitPhone() {
        for ((stream, displayId, mirror) in listOf(Triple<Int?, Int?, Boolean>(null, null, false), Triple(2, 0, true))) {
            assertEquals(PageDecision.Proceed(0), decide(stream, displayId, mirror, display0 = true))
            assertEquals(PageDecision.Refuse(PageCodes.LOCKED), decide(stream, displayId, mirror, display0 = true, locked = true))
            assertEquals(PageDecision.Refuse(PageCodes.LOCKED), decide(stream, displayId, mirror, display0 = true, locked = null))
            assertEquals(PageDecision.Refuse(PageCodes.SCREEN_OFF), decide(stream, displayId, mirror, display0 = true, screenOn = false))
            assertEquals(PageDecision.Refuse(PageCodes.SCREEN_OFF), decide(stream, displayId, mirror, display0 = true, screenOn = null))
            // Locked is named before a dark screen.
            assertEquals(
                PageDecision.Refuse(PageCodes.LOCKED),
                decide(stream, displayId, mirror, display0 = true, locked = null, screenOn = null),
            )
        }
        // The public default (no lock or screen said) fails closed.
        assertEquals(
            PageDecision.Refuse(PageCodes.LOCKED),
            PageFrontGuard.decide(null, null, false, probeAvailable = true, busy = false, display0Allowed = true),
        )
    }

    /** [SHARE-25] the order: switch, lock, screen, then reader and busy; a streamed window ignores lock and screen. */
    @Test
    fun guardDisplayZeroOrder() {
        // The switch is first: off is `disabled` whatever else is true.
        assertEquals(PageDecision.Refuse(PageCodes.DISABLED), decide(stream = null, displayId = null, locked = true, screenOn = false, available = false, busy = true))
        // Lock and screen come before the reader and a running read.
        assertEquals(PageDecision.Refuse(PageCodes.LOCKED), decide(stream = null, displayId = null, display0 = true, locked = true, available = false, busy = true))
        assertEquals(PageDecision.Refuse(PageCodes.SCREEN_OFF), decide(stream = null, displayId = null, display0 = true, screenOn = false, available = false, busy = true))
        assertEquals(PageDecision.Refuse(PageCodes.NOT_AVAILABLE), decide(stream = null, displayId = null, display0 = true, available = false, busy = true))
        assertEquals(PageDecision.Refuse(PageCodes.BUSY), decide(stream = null, displayId = null, display0 = true, busy = true))
        // An app window on its own display does not depend on the phone's lock or screen (SHARE-23).
        assertEquals(PageDecision.Proceed(100), decide(locked = true, screenOn = false))
        assertEquals(PageDecision.Proceed(100), decide(locked = null, screenOn = null))
    }

    // ---- PageGate ---------------------------------------------------------

    /** [SHARE-25] every state × event of the Display-0 switch. */
    @Test
    fun pageGateEveryTransition() {
        val send = { on: Boolean -> PageGateAction.SendState(on) }
        val tell = { on: Boolean -> PageGateAction.NotifyApp(on) }
        for (state in PageGate.values()) {
            // Welcome: the phone's value goes to the Mac; nothing changes.
            assertEquals(PageGateStep(state, listOf(send(state.isOn))), PageGates.transition(state, PageGateEvent.Welcome))
        }
        // The phone's own flip: a change tells the Mac; a repeat says nothing.
        assertEquals(PageGateStep(PageGate.ON, listOf(send(true))), PageGates.transition(PageGate.OFF, PageGateEvent.PhoneSaid(true)))
        assertEquals(PageGateStep(PageGate.OFF, listOf(send(false))), PageGates.transition(PageGate.ON, PageGateEvent.PhoneSaid(false)))
        assertEquals(PageGateStep(PageGate.ON, emptyList()), PageGates.transition(PageGate.ON, PageGateEvent.PhoneSaid(true)))
        assertEquals(PageGateStep(PageGate.OFF, emptyList()), PageGates.transition(PageGate.OFF, PageGateEvent.PhoneSaid(false)))
        // The Mac's flip: a change tells the app; the Mac is always answered.
        assertEquals(PageGateStep(PageGate.ON, listOf(tell(true), send(true))), PageGates.transition(PageGate.OFF, PageGateEvent.MacSaid(true)))
        assertEquals(PageGateStep(PageGate.OFF, listOf(tell(false), send(false))), PageGates.transition(PageGate.ON, PageGateEvent.MacSaid(false)))
        assertEquals(PageGateStep(PageGate.ON, listOf(send(true))), PageGates.transition(PageGate.ON, PageGateEvent.MacSaid(true)))
        assertEquals(PageGateStep(PageGate.OFF, listOf(send(false))), PageGates.transition(PageGate.OFF, PageGateEvent.MacSaid(false)))
    }

    /** [SHARE-25] the shell's switch starts off and keeps what it was told. */
    @Test
    fun pageReadingSwitchStartsOff() {
        val switch = PageReadingSwitch()
        assertFalse(switch.isOn)
        assertEquals(listOf(PageGateAction.SendState(true)), switch.apply(PageGateEvent.PhoneSaid(true)))
        assertTrue(switch.isOn)
        assertEquals(listOf(PageGateAction.NotifyApp(false), PageGateAction.SendState(false)), switch.apply(PageGateEvent.MacSaid(false)))
        assertFalse(switch.isOn)
    }

    // ---- PageTitle --------------------------------------------------------

    /** [SHARE-25] the title is one trimmed line, at most 120 characters, absent when blank or the app's name. */
    @Test
    fun pageTitleNormalizes() {
        assertEquals(null, PageTitle.normalize(null, "Browser"))
        assertEquals(null, PageTitle.normalize("", "Browser"))
        assertEquals(null, PageTitle.normalize(" \n\t\u0000 ", "Browser"))
        assertEquals("A story", PageTitle.normalize("  A story  ", null))
        assertEquals("Line one line two", PageTitle.normalize("Line one\nline\r\ntwo", null))
        assertEquals("Tab separated", PageTitle.normalize("Tab\tseparated\u0007", null))
        assertEquals("Para two", PageTitle.normalize("Para\u2029two", null))
        // The app's own name is not a page title, in any case.
        assertEquals(null, PageTitle.normalize("Browser", "Browser"))
        assertEquals(null, PageTitle.normalize(" browser ", "Browser"))
        assertEquals("Browser news", PageTitle.normalize("Browser news", "Browser"))
        // The cap.
        val long = "x".repeat(200)
        assertEquals("x".repeat(PageTitle.MAX), PageTitle.normalize(long, null))
        assertEquals(120, PageTitle.MAX)
        assertEquals("y".repeat(120), PageTitle.normalize("y".repeat(120), null))
        // Never half a surrogate pair at the cut.
        val emoji = "a".repeat(119) + "\uD83D\uDE00" + "b"
        val cut = PageTitle.normalize(emoji, null)!!
        assertEquals("a".repeat(119), cut)
        assertTrue(cut.length <= PageTitle.MAX)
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

    /** [SHARE-23] a streamed window's page goes out with `exact`, read on its display and task. */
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

    /** [SHARE-23] the one log line carries codes, a length and a time; never the URL or its host. */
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

    /** [SHARE-23] a stream this session does not have reads nothing. */
    @Test
    fun anUnknownStreamIsNoWindow() {
        connectWithWindow()
        val reply = answer(2, 9)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.NO_WINDOW, reply["code"])
        assertFalse(reply.containsKey("url"))
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-23] the probe's own miss (a private tab, a start page) is the generic `no_page`. */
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

    /** [SHARE-23] a URL `PageUrl` refuses is `no_page`, never sent. */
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

    /** [SHARE-23] a reader that throws answers `not_available` and frees the next read. */
    @Test
    fun aFailingReaderIsNotAvailable() {
        connectWithWindow()
        platform.onReadPage = { error("binder died") }
        assertEquals(PageCodes.NOT_AVAILABLE, answer(1, 1)["code"])
        platform.onReadPage = null
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        assertEquals(true, answer(2, 1)["ok"])
    }

    /** [SHARE-23] a second request while a read runs is `busy`; the first still answers. */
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

    /** [SHARE-23] the Phone Mirror and a request with no stream are `disabled` in v1. */
    @Test
    fun theMirrorAndNoStreamAreDisabled() {
        connectWithWindow()
        open(2, "", phone = true)
        readUntil("window.opened")
        assertEquals(PageCodes.DISABLED, answer(1, 2)["code"])
        assertEquals(PageCodes.DISABLED, answer(2, null)["code"])
        assertTrue(platform.pageReads.isEmpty())
    }

    /** [SHARE-23] a session with no reader answers `not_available`. */
    @Test
    fun noReaderIsNotAvailable() {
        connectWithWindow(pageProbe = false)
        val reply = answer(1, 1)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.NOT_AVAILABLE, reply["code"])
    }

    /** [SHARE-23] `apps` carries `browser:true` only for a browser; every other app omits it. */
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

    // ---- Session: Display 0 and the switch (SHARE-25) --------------------

    private val unlockedLit = DeviceState(false, 55, false, screen = ScreenState.ON)

    private class Tasks(@Volatile var list: List<SystemTask>?) : TaskMove {
        val calls = java.util.concurrent.atomic.AtomicInteger()
        override fun tasks(): List<SystemTask>? {
            calls.incrementAndGet()
            return list
        }
        override fun move(taskId: Int, displayId: Int): Boolean = false
    }

    private val browserTask = SystemTask(7, "org.example.browser", null, 0, isHome = false, isSystemUi = false)

    /** A live session with the switch as given, the phone unlocked and lit, a browser in front. */
    private fun connectDisplay0(
        switchOn: Boolean = true,
        tasks: Tasks = Tasks(listOf(browserTask)),
        state: DeviceState? = unlockedLit,
        label: String? = "Morning news",
        appLabel: String = "Browser",
        fromMac: MutableList<Boolean> = mutableListOf(),
    ): PageReadingSwitch {
        val switch = PageReadingSwitch(PageGate.of(switchOn))
        val labels = object : TaskPresence {
            override fun hasTask(displayId: Int): Boolean? = true
            override fun taskLabel(taskId: Int): String? = if (taskId == 7) label else null
        }
        connect(
            taskPresence = labels,
            taskMove = tasks,
            titleObserver = { display -> if (display == 0) TopTask("org.example.browser", appLabel, 7) else null },
            log = { logs.add(it) },
            pageReading = switch,
            onPageEnableFromMac = { fromMac += it },
            isBrowserPackage = { it == "org.example.browser" },
        )
        assertEquals(switchOn, readUntil("page.state")["on"])
        if (state != null) platform.pushState(state)
        return switch
    }

    /** [SHARE-25] `page.state` follows `welcome` with the phone's stored value, before the first `state`. */
    @Test
    fun welcomeAnnouncesTheSwitch() {
        connect(pageReading = PageReadingSwitch(PageGate.ON))
        val seen = mutableListOf<String>()
        while ("state" !in seen && seen.size < 20) {
            val message = readJson()
            val t = message["t"] as String
            if (t == "page.state") assertEquals(true, message["on"])
            seen += t
        }
        assertTrue("$seen", "page.state" in seen)
        assertTrue("$seen", seen.indexOf("page.state") < seen.indexOf("state"))
    }

    /** [SHARE-25] a fresh shell switch is off: the Mac hears off. */
    @Test
    fun welcomeAnnouncesOffByDefault() {
        connect()
        assertEquals(false, readUntil("page.state")["on"])
    }

    /** [SHARE-25] `page.enable` sets the switch, tells the app once and is answered with `page.state`. */
    @Test
    fun pageEnableFlipsTheSwitchAndAnswers() {
        val fromMac = mutableListOf<Boolean>()
        val switch = connectDisplay0(switchOn = false, fromMac = fromMac)
        send(mapOf("t" to "page.enable", "on" to true))
        assertEquals(true, readUntil("page.state")["on"])
        assertTrue(switch.isOn)
        assertEquals(listOf(true), fromMac)
        // A repeat is answered but the app is not told again.
        send(mapOf("t" to "page.enable", "on" to true))
        assertEquals(true, readUntil("page.state")["on"])
        assertEquals(listOf(true), fromMac)
        send(mapOf("t" to "page.enable", "on" to false))
        assertEquals(false, readUntil("page.state")["on"])
        assertFalse(switch.isOn)
        assertEquals(listOf(true, false), fromMac)
    }

    /** [SHARE-25] a `page.enable` without a boolean `on` is `bad_request` and changes nothing. */
    @Test
    fun pageEnableWithoutABooleanIsBadRequest() {
        val fromMac = mutableListOf<Boolean>()
        val switch = connectDisplay0(switchOn = false, fromMac = fromMac)
        send(mapOf("t" to "page.enable"))
        assertEquals("bad_request", readUntil("error")["code"])
        send(mapOf("t" to "page.enable", "on" to "yes"))
        assertEquals("bad_request", readUntil("error")["code"])
        assertFalse(switch.isOn)
        assertTrue(fromMac.isEmpty())
    }

    /** [SHARE-25] the phone's own flip reaches the live Mac as `page.state`; a repeat sends nothing. */
    @Test
    fun thePhonesFlipSendsPageState() {
        val switch = connectDisplay0(switchOn = false)
        val live = session!!
        for (action in switch.apply(PageGateEvent.PhoneSaid(true))) {
            if (action is PageGateAction.SendState) live.pageReadingChanged(action.on)
        }
        assertEquals(true, readUntil("page.state")["on"])
        assertTrue(switch.apply(PageGateEvent.PhoneSaid(true)).isEmpty())
        // And the Mac's next read of the phone's screen now goes through.
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        assertEquals(true, answer(1, null)["ok"])
    }

    /** [SHARE-25] the switch off is `disabled` for no stream and for the mirror, with no system call. */
    @Test
    fun switchOffIsDisabledAndReadsNothing() {
        val tasks = Tasks(listOf(browserTask))
        connectDisplay0(switchOn = false, tasks = tasks)
        open(2, "", phone = true)
        readUntil("window.opened")
        val before = tasks.calls.get()
        assertEquals(PageCodes.DISABLED, answer(1, null)["code"])
        assertEquals(PageCodes.DISABLED, answer(2, 2)["code"])
        assertTrue(platform.pageReads.isEmpty())
        assertEquals(before, tasks.calls.get())
    }

    /** [SHARE-25] a locked phone is `locked` before anything is asked of the system. */
    @Test
    fun aLockedPhoneIsLockedWithNoCall() {
        val tasks = Tasks(listOf(browserTask))
        connectDisplay0(tasks = tasks, state = DeviceState(true, 55, false, screen = ScreenState.ON))
        val reply = answer(1, null)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.LOCKED, reply["code"])
        assertTrue(platform.pageReads.isEmpty())
        assertEquals(0, tasks.calls.get())
    }

    /** [SHARE-25] a dark screen is `screen_off`; an unread screen state counts as dark. */
    @Test
    fun aDarkScreenIsScreenOffWithNoCall() {
        val tasks = Tasks(listOf(browserTask))
        connectDisplay0(tasks = tasks, state = DeviceState(false, 55, false, screen = ScreenState.OFF))
        assertEquals(PageCodes.SCREEN_OFF, answer(1, null)["code"])
        platform.pushState(DeviceState(false, 55, false, screen = null))
        assertEquals(PageCodes.SCREEN_OFF, answer(2, null)["code"])
        assertTrue(platform.pageReads.isEmpty())
        assertEquals(0, tasks.calls.get())
    }

    /** [SHARE-25] a non-browser in front, or nothing continuable, is `no_page` with no assist read. */
    @Test
    fun aNonBrowserInFrontIsNoPageWithNoRead() {
        val tasks = Tasks(listOf(SystemTask(9, "org.example.notes", null, 0, isHome = false, isSystemUi = false)))
        connectDisplay0(tasks = tasks)
        platform.pageResult = PageProbeResult.Found("https://example.org/a", true, "assist")
        assertEquals(PageCodes.NO_PAGE, answer(1, null)["code"])
        tasks.list = listOf(SystemTask(3, "org.example.home", null, 0, isHome = true, isSystemUi = false))
        assertEquals(PageCodes.NO_PAGE, answer(2, null)["code"])
        tasks.list = null
        assertEquals(PageCodes.NOT_AVAILABLE, answer(3, null)["code"])
        assertTrue(platform.pageReads.isEmpty())
    }

    /**
     * [SHARE-25] a browser's Custom Tab on top of a non-browser app's task (#443)
     * is read; once the person is back in the host app it is `no_page` again.
     */
    @Test
    fun aCustomTabOverANonBrowserTaskIsRead() {
        val tab = SystemTask(7, "org.example.social", null, 0, isHome = false, isSystemUi = false, topPkg = "org.example.browser")
        val tasks = Tasks(listOf(tab))
        connectDisplay0(tasks = tasks)
        platform.pageResult = PageProbeResult.Found("https://example.org/post", true, "assist")
        val reply = answer(1, null)
        assertEquals(true, reply["ok"])
        assertEquals("https://example.org/post", reply["url"])
        assertEquals(listOf(FakePlatform.PageRead(0, 7)), platform.pageReads.toList())

        tasks.list = listOf(tab.copy(topPkg = "org.example.social"))
        assertEquals(PageCodes.NO_PAGE, answer(2, null)["code"])
        assertEquals(1, platform.pageReads.size)
    }

    /** [SHARE-25] a browser's page on the phone's own screen goes out with its normalized title. */
    @Test
    fun theFrontBrowsersPageIsSentWithItsTitle() {
        connectDisplay0(label = "  Morning\nnews  ")
        platform.pageResult = PageProbeResult.Found("https://example.org/story", true, "assist")
        val reply = answer(4, null)
        assertEquals(4, reply.seq())
        assertEquals(true, reply["ok"])
        assertEquals("https://example.org/story", reply["url"])
        assertEquals(true, reply["exact"])
        assertEquals("Morning news", reply["title"])
        assertEquals(listOf(FakePlatform.PageRead(0, 7)), platform.pageReads.toList())
    }

    /** [SHARE-25] the Phone Mirror's stream reads the phone's own screen by the same rules. */
    @Test
    fun theMirrorStreamReadsTheFrontBrowser() {
        connectDisplay0()
        open(2, "", phone = true)
        readUntil("window.opened")
        platform.pageResult = PageProbeResult.Found("https://example.org/story", true, "assist")
        val reply = answer(1, 2)
        assertEquals(true, reply["ok"])
        assertEquals(listOf(FakePlatform.PageRead(0, 7)), platform.pageReads.toList())
    }

    /** [SHARE-25] a title that is only the app's name, or blank, is left out. */
    @Test
    fun anAppNameTitleIsLeftOut() {
        connectDisplay0(label = "browser", appLabel = "Browser")
        platform.pageResult = PageProbeResult.Found("https://example.org/story", true, "assist")
        val reply = answer(1, null)
        assertEquals(true, reply["ok"])
        assertFalse(reply.containsKey("title"))
    }

    /** [SHARE-25] a phone that locks during the read sends nothing it read and answers `locked`. */
    @Test
    fun aLockDuringTheReadDropsTheUrl() {
        connectDisplay0()
        platform.pageResult = PageProbeResult.Found("https://example.org/secret", true, "assist")
        platform.onReadPage = { platform.pushState(DeviceState(true, 55, false, screen = ScreenState.ON)) }
        val reply = answer(1, null)
        assertEquals(false, reply["ok"])
        assertEquals(PageCodes.LOCKED, reply["code"])
        assertFalse(reply.containsKey("url"))
        assertFalse(reply.containsKey("title"))
        assertEquals(1, platform.pageReads.size)
    }

    /** [SHARE-25] a screen that goes dark during the read answers `screen_off`. */
    @Test
    fun aScreenOffDuringTheReadDropsTheUrl() {
        connectDisplay0()
        platform.pageResult = PageProbeResult.Found("https://example.org/secret", true, "assist")
        platform.onReadPage = { platform.pushState(DeviceState(false, 55, false, screen = ScreenState.OFF)) }
        val reply = answer(1, null)
        assertEquals(PageCodes.SCREEN_OFF, reply["code"])
        assertFalse(reply.containsKey("url"))
    }

    /** [SHARE-25] the log carries no URL, host, title or app. */
    @Test
    fun theDisplayZeroLogCarriesNoUrlOrTitle() {
        connectDisplay0(label = "Secret title words")
        platform.pageResult = PageProbeResult.Found("https://secret-host.example.org/private/path", true, "assist")
        answer(5, null)
        await { logs.any { it.startsWith("page.front ") } }
        val line = logs.single { it.startsWith("page.front ") }
        assertTrue(line, line.startsWith("page.front seq=5 stream=-1 ok=true code=none source=assist ms="))
        assertFalse(logs.any { "secret-host" in it || "/private/path" in it || "Secret title" in it || "org.example.browser" in it })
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

    /** [SHARE-24] the front page goes out as `share.text` on the live session. */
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

    /** [SHARE-24] a locked phone reads nothing and sends nothing. */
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

    /** [SHARE-24] with no Mac connected nothing is read. */
    @Test
    fun noSessionReadsNothing() {
        var reads = 0
        val status = sharer(ready = false, probe = PageProbe { _, _ -> reads++; PageProbeResult.Missing(PageCodes.NO_PAGE) }).share()
        assertEquals(PageShareStatus.NO_SESSION, status)
        assertEquals(0, reads)
    }

    /** [SHARE-24] no continuable task, no page, or a refused URL is `no page`. */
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

    /** [SHARE-24] the send's own answer maps to the tile's closed codes. */
    @Test
    fun theSendsAnswerMapsToTheTilesCodes() {
        assertEquals(PageShareStatus.OK, sharer().share())
        assertEquals(PageShareStatus.NO_SESSION, sharer(send = { ShareStatus.NO_SESSION }).share())
        assertEquals(PageShareStatus.FAILED, sharer(send = { ShareStatus.TOO_LARGE }).share())
        assertEquals(PageShareStatus.FAILED, sharer(send = { error("closed") }).share())
    }

    /** [SHARE-24] a phone that cannot list tasks or read pages fails without sending. */
    @Test
    fun noTaskListOrReaderFails() {
        assertEquals(PageShareStatus.FAILED, sharer(tasks = null).share())
        assertEquals(PageShareStatus.FAILED, sharer(probe = null).share())
        assertEquals(PageShareStatus.FAILED, sharer(probe = PageProbe { _, _ -> error("binder died") }).share())
    }

    /** [SHARE-24] the log carries the status and the time only. */
    @Test
    fun theShareLogCarriesNoUrl() {
        sharer(probe = PageProbe { _, _ -> PageProbeResult.Found("https://secret-host.example.org/a", true, "assist") }).share()
        val line = shareLogs.single()
        assertTrue(line, Regex("""page\.share status=0 ms=-?\d+""").matches(line))
    }
}
