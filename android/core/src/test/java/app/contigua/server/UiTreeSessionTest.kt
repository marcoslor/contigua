package app.contigua.server

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WIN-79 F2/F8: the session side of `ui.tree` over a loopback connection. The
 * tap point is normalized by the display's input space, not the stream's video
 * size; and every failure answers a sentence instead of a silence.
 */
class UiTreeSessionTest : SessionFixture() {

    /**
     * The Phone Mirror of an unlocked phone: a locked phone's mirror is refused
     * `locked` (MCP-119), so these cases read the mirror the way a person who
     * unlocked their phone lets it be read.
     */
    private fun openPhoneMirror(w: Int, h: Int) {
        platform.deviceState = platform.deviceState.copy(locked = false)
        send(mapOf("t" to "window.open", "stream" to 1, "w" to w, "h" to h, "dpi" to 160, "mode" to "phone"))
        readUntil("window.opened")
    }

    /** A source that records every read, press, type and scroll it is asked for, and answers each. */
    private class Recording : UiTreeSource, UiPressSource, UiTypeSource, UiScrollSource {
        val calls = java.util.Collections.synchronizedList(ArrayList<String>())
        override fun dump(displayId: Int, size: IntSize): UiTree.Answer {
            calls += "dump $displayId"
            return UiTree.Answer.Tree(listOf(UiTree.Layer("App", "app", true, listOf(
                UiTree.Node(role = "android.widget.Button", text = "Pay",
                    box = UiTree.Box(0, 0, 100, 100), clickable = true),
            ))))
        }
        override fun press(displayId: Int, size: IntSize, k: Int, expect: String?): UiPress.Decision {
            calls += "press $displayId"
            return UiPress.Decision.Refuse(UiCodes.FAILED, UiTree.failure(UiCodes.FAILED, "not in this test"))
        }
        override fun type(displayId: Int, window: Int, text: String, clear: Boolean, submit: Boolean,
                          keys: TextEntry.Keys): TextEntry.Outcome {
            calls += "type $displayId"
            return TextEntry.Outcome.Refused(UiCodes.FAILED, "not in this test")
        }
        override fun scroll(displayId: Int, k: Int, action: String?): UiScroll.Outcome {
            calls += "scroll $displayId"
            return UiScroll.Outcome.Done(moved = true, performed = true)
        }
    }

    /** `ui.scroll` on [stream], answered; its reply. */
    private fun scroll(stream: Int, seq: Int): Map<String, Any?> {
        send(mapOf("t" to "ui.scroll", "stream" to stream, "seq" to seq, "k" to 1, "action" to "forward"))
        return readUntil("ui.scroll")
    }

    /** `ui.tree`, `ui.press` and `ui.type` on [stream], each answered; their codes in order. */
    private fun treePressType(stream: Int): List<Any?> {
        send(mapOf("t" to "ui.tree", "stream" to stream, "seq" to 1))
        val tree = readUntil("ui.tree")
        send(mapOf("t" to "ui.press", "stream" to stream, "seq" to 2, "k" to 1))
        val press = readUntil("ui.press")
        send(mapOf("t" to "ui.type", "stream" to stream, "seq" to 3, "text" to "1234"))
        val type = readUntil("ui.type")
        for (reply in listOf(tree, press, type)) {
            assertEquals(false, reply["ok"])
            assertTrue("a refusal carries a sentence", (reply["message"] as? String).orEmpty().isNotBlank())
        }
        return listOf(tree["code"], press["code"], type["code"])
    }

    @Test
    fun testALockedPhoneRefusesTheMirrorsTreePressAndType_MCP119() {
        val source = Recording()
        connect(uiTree = source, displaySecure = DisplaySecureProbe { false })
        platform.deviceState = platform.deviceState.copy(locked = true)
        send(mapOf("t" to "window.open", "stream" to 1, "w" to 640, "h" to 480, "dpi" to 160, "mode" to "phone"))
        assertEquals(0, (readUntil("window.opened")["displayId"] as Number).toInt())
        platform.touches.clear()
        platform.keys.clear()
        assertEquals(listOf("locked", "locked", "locked"), treePressType(1))
        // Nothing was read, pressed or typed.
        assertEquals(emptyList<String>(), source.calls.toList())
        assertTrue(platform.touches.isEmpty())
        assertTrue(platform.keys.isEmpty())
        // Unlocked, the same mirror is read again.
        platform.deviceState = platform.deviceState.copy(locked = false)
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 4))
        assertEquals(true, readUntil("ui.tree")["ok"])
    }

    @Test
    fun testAnAppWindowIsReadWhileThePhoneIsLocked_MCP119() {
        val source = Recording()
        connect(uiTree = source, displaySecure = DisplaySecureProbe { false })
        platform.deviceState = platform.deviceState.copy(locked = true)
        send(mapOf("t" to "window.open", "stream" to 7, "w" to 1000, "h" to 700, "dpi" to 160,
            "pkg" to "com.android.settings"))
        val displayId = (readUntil("window.opened")["displayId"] as Number).toInt()
        send(mapOf("t" to "ui.tree", "stream" to 7, "seq" to 1))
        val reply = readUntil("ui.tree")
        assertEquals(true, reply["ok"])
        assertEquals(listOf("dump $displayId"), source.calls.toList())
    }

    @Test
    fun testASecureDisplayRefusesTreePressAndType_MCP120() {
        val source = Recording()
        val asked = java.util.Collections.synchronizedList(ArrayList<Int>())
        val secure = java.util.concurrent.atomic.AtomicBoolean(true)
        connect(uiTree = source, displaySecure = DisplaySecureProbe { id -> asked += id; secure.get() })
        send(mapOf("t" to "window.open", "stream" to 7, "w" to 1000, "h" to 700, "dpi" to 160,
            "pkg" to "com.android.settings"))
        val displayId = (readUntil("window.opened")["displayId"] as Number).toInt()
        platform.touches.clear()
        platform.keys.clear()
        assertEquals(listOf("secure", "secure", "secure"), treePressType(7))
        // The window's own display was checked, once per request; nothing was
        // read, pressed or typed.
        assertEquals(listOf(displayId, displayId, displayId), asked.toList())
        assertEquals(emptyList<String>(), source.calls.toList())
        assertTrue(platform.touches.isEmpty())
        assertTrue(platform.keys.isEmpty())
        // The app cleared its flag: the same window reads.
        secure.set(false)
        send(mapOf("t" to "ui.tree", "stream" to 7, "seq" to 4))
        assertEquals(true, readUntil("ui.tree")["ok"])
    }

    @Test
    fun testALockedPhoneRefusesTheMirrorsScroll_MCP119() {
        val source = Recording()
        connect(uiTree = source, displaySecure = DisplaySecureProbe { false })
        platform.deviceState = platform.deviceState.copy(locked = true)
        send(mapOf("t" to "window.open", "stream" to 1, "w" to 640, "h" to 480, "dpi" to 160, "mode" to "phone"))
        readUntil("window.opened")
        val refused = scroll(1, 1)
        assertEquals(false, refused["ok"])
        assertEquals("locked", refused["code"])
        assertTrue("a refusal carries a sentence", (refused["message"] as? String).orEmpty().isNotBlank())
        // Nothing was scrolled.
        assertEquals(emptyList<String>(), source.calls.toList())
        // Unlocked, the same mirror scrolls.
        platform.deviceState = platform.deviceState.copy(locked = false)
        assertEquals(true, scroll(1, 2)["ok"])
        assertEquals(listOf("scroll 0"), source.calls.toList())
    }

    @Test
    fun testASecureDisplayRefusesScroll_MCP120() {
        val source = Recording()
        val secure = java.util.concurrent.atomic.AtomicBoolean(true)
        connect(uiTree = source, displaySecure = DisplaySecureProbe { secure.get() })
        send(mapOf("t" to "window.open", "stream" to 7, "w" to 1000, "h" to 700, "dpi" to 160,
            "pkg" to "com.android.settings"))
        val displayId = (readUntil("window.opened")["displayId"] as Number).toInt()
        val refused = scroll(7, 1)
        assertEquals(false, refused["ok"])
        assertEquals("secure", refused["code"])
        assertEquals(emptyList<String>(), source.calls.toList())
        // The app cleared its flag: the same window scrolls.
        secure.set(false)
        assertEquals(true, scroll(7, 2)["ok"])
        assertEquals(listOf("scroll $displayId"), source.calls.toList())
    }

    /**
     * Issue #438: the phone is free again before it answers, so a request sent
     * on reading the reply is not refused `busy`. The first reply is held just
     * as it is being written out, and the second request arrives meanwhile.
     */
    @Test
    fun testThePhoneIsFreeBeforeItAnswers_WIN79() {
        val writing = CountDownLatch(1)
        val letGo = CountDownLatch(1)
        val body = UiTree.failure(UiCodes.FAILED, "not in this test")
        val held = object : LinkedHashMap<String, Any?>(body) {
            override val entries: MutableSet<MutableMap.MutableEntry<String, Any?>>
                get() {
                    writing.countDown()
                    letGo.await(10, TimeUnit.SECONDS)
                    return super.entries
                }
        }
        val presses = java.util.concurrent.atomic.AtomicInteger()
        val source = object : UiTreeSource, UiPressSource {
            override fun dump(displayId: Int, size: IntSize) = UiTree.Answer.Tree(emptyList())
            override fun press(displayId: Int, size: IntSize, k: Int, expect: String?): UiPress.Decision =
                UiPress.Decision.Refuse(UiCodes.FAILED, if (presses.getAndIncrement() == 0) held else body)
        }
        connect(uiTree = source, displaySecure = DisplaySecureProbe { false })
        send(mapOf("t" to "window.open", "stream" to 7, "w" to 1000, "h" to 700, "dpi" to 160,
            "pkg" to "com.android.settings"))
        readUntil("window.opened")
        send(mapOf("t" to "ui.press", "stream" to 7, "seq" to 1, "k" to 1))
        assertTrue(writing.await(10, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.press", "stream" to 7, "seq" to 2, "k" to 1))
        val second = readUntil("ui.press")
        letGo.countDown()
        assertEquals(2, (second["seq"] as Number).toInt())
        assertEquals("not busy: the press reached the source", UiCodes.FAILED, second["code"])
        assertEquals(2, presses.get())
    }

    @Test
    fun testAnUnreadableWindowListAnswersFailed_MCP120() {
        val source = Recording()
        connect(uiTree = source, displaySecure = DisplaySecureProbe { null })
        send(mapOf("t" to "window.open", "stream" to 7, "w" to 1000, "h" to 700, "dpi" to 160,
            "pkg" to "com.android.settings"))
        readUntil("window.opened")
        assertEquals(listOf("failed", "failed", "failed"), treePressType(7))
        assertEquals(emptyList<String>(), source.calls.toList())
    }

    @Test
    fun WIN79_mirrorTapPointUsesInputSpace() {
        // The mirror stream is 590×1280 but the input space (display 0's real
        // pixels) is 1440×3120: `box` lives there, so `at` must too (F2).
        val source = UiTreeSource { _, _ ->
            UiTree.Answer.Tree(listOf(UiTree.Layer("Mirror", "app", true, listOf(
                UiTree.Node(role = "android.widget.Button", text = "Buy",
                    box = UiTree.Box(620, 1_460, 820, 1_660), clickable = true),
            ))))
        }
        connect(uiTree = source)
        platform.screenSize = IntSize(1_440, 3_120) // the platform is made by connect()
        openPhoneMirror(590, 1_280)
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 1))
        val reply = readUntil("ui.tree")
        val nodes = (reply["nodes"] as? List<*>)?.filterIsInstance<Map<String, Any?>>().orEmpty()
        assertEquals(listOf(0.5, 0.5), nodes[0]["at"])
        // The JSON reader decodes numbers as Long or Double: compare the values.
        assertEquals(listOf(1_440, 3_120), (reply["size"] as List<*>).map { (it as Number).toInt() })
    }

    @Test
    fun testTheRequestsOffscreenKeepsOffRows() { // [MCP-106]
        val source = UiTreeSource { _, _ ->
            UiTree.Answer.Tree(listOf(UiTree.Layer("App", "app", true, listOf(
                UiTree.Node(role = "android.widget.Button", text = "Buy",
                    box = UiTree.Box(0, 0, 100, 100), clickable = true),
                UiTree.Node(role = "android.widget.Button", text = "Below",
                    box = UiTree.Box(0, 5_000, 100, 5_100), clickable = true),
            ))))
        }
        connect(uiTree = source)
        platform.screenSize = IntSize(1_440, 3_120)
        openPhoneMirror(590, 1_280)
        fun rows(reply: Map<String, Any?>) = (reply["nodes"] as? List<*>)?.filterIsInstance<Map<String, Any?>>().orEmpty()
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 1))
        val plain = readUntil("ui.tree")
        assertEquals(listOf("Buy"), rows(plain).map { it["text"] })
        assertEquals(1, (plain["omitted"] as Number).toInt())
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 2, "offscreen" to true))
        val all = readUntil("ui.tree")
        assertEquals(listOf("Buy", "Below"), rows(all).map { it["text"] })
        assertEquals(true, rows(all)[1]["off"])
        assertEquals(0, (all["omitted"] as Number).toInt())
    }

    @Test
    fun WIN79_onUiTreeAnswersNoWindow() {
        connect(uiTree = UiTreeSource { _, _ -> UiTree.Answer.Tree(emptyList()) })
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.tree", "stream" to 99, "seq" to 1))
        val reply = readUntil("ui.tree")
        assertEquals(false, reply["ok"])
        assertEquals("no_window", reply["code"])
    }

    @Test
    fun WIN79_onUiTreeAnswersNotAvailable() {
        // No source: the phone says so rather than dropping the read.
        connect()
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 1))
        val reply = readUntil("ui.tree")
        assertEquals(false, reply["ok"])
        assertEquals("not_available", reply["code"])
    }

    @Test
    fun WIN79_onUiTreeAnswersBusy() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val source = UiTreeSource { _, _ ->
            started.countDown()
            release.await(5, TimeUnit.SECONDS)
            UiTree.Answer.Tree(emptyList())
        }
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 1))
        assertTrue("the first read is running", started.await(2, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 2))
        val reply = readUntil("ui.tree")
        assertEquals(false, reply["ok"])
        assertEquals("busy", reply["code"])
        release.countDown()
    }

    @Test
    fun WIN79_onUiTreeAnswersFailed() {
        val source = UiTreeSource { _, _ -> throw IllegalStateException("boom") }
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 1))
        val reply = readUntil("ui.tree")
        assertEquals(false, reply["ok"])
        assertEquals("failed", reply["code"])
    }

    @Test
    fun WIN79_uiTreeWithoutStreamAnswersNoWindow() {
        // A `ui.tree` without a stream must answer, never hang the Mac's
        // deadline (F8).
        connect(uiTree = UiTreeSource { _, _ -> UiTree.Answer.Tree(emptyList()) })
        send(mapOf("t" to "ui.tree", "seq" to 1))
        val reply = readUntil("ui.tree")
        assertEquals(false, reply["ok"])
        assertEquals("no_window", reply["code"])
    }

    /** A source whose settle records its arguments and answers [answer]. */
    private class SettleSource(
        val answer: SettleAnswer = SettleAnswer.Settled(0, 0),
        val started: CountDownLatch = CountDownLatch(1),
        val release: CountDownLatch? = null,
    ) : UiTreeSource {
        @Volatile var args: Triple<Int, Long, Long>? = null
        override fun dump(displayId: Int, size: IntSize): UiTree.Answer = UiTree.Answer.Tree(emptyList())
        override fun settle(displayId: Int, quietMs: Long, timeoutMs: Long, arrivedAt: Long, owner: Any): SettleAnswer {
            args = Triple(displayId, quietMs, timeoutMs)
            started.countDown()
            release?.await(5, TimeUnit.SECONDS)
            return answer
        }
    }

    @Test
    fun testUiSettleClampsItsArguments() { // [MCP-81]
        // PROTOCOL.md "UI tree" item 7: quietMs 100–2000, timeoutMs 200–10000.
        val source = SettleSource()
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 5, "timeoutMs" to 99_999))
        val reply = readUntil("ui.settle")
        assertEquals(true, reply["ok"])
        assertEquals(100L to 10_000L, source.args!!.let { it.second to it.third })
    }

    @Test
    fun testUiSettleAnswersSettled() { // [MCP-81]
        connect(uiTree = SettleSource(SettleAnswer.Settled(420, 3)))
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 7, "quietMs" to 300, "timeoutMs" to 2_000))
        val reply = readUntil("ui.settle")
        assertEquals(1L, (reply["stream"] as Number).toLong())
        assertEquals(7L, (reply["seq"] as Number).toLong())
        assertEquals(true, reply["ok"])
        assertEquals(true, reply["settled"])
        assertEquals(420L, (reply["waitedMs"] as Number).toLong())
        assertEquals(3L, (reply["events"] as Number).toLong())
        assertFalse(reply.containsKey("reason"))
    }

    @Test
    fun testUiSettleAnswersItsReason() { // [MCP-107]
        connect(uiTree = SettleSource(SettleAnswer.StillChanging(2_000, 0, "loading")))
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 2_000))
        val reply = readUntil("ui.settle")
        assertEquals(true, reply["ok"])
        assertEquals(false, reply["settled"])
        assertEquals("loading", reply["reason"])
        assertEquals(2_000L, (reply["waitedMs"] as Number).toLong())
    }

    @Test
    fun testUiSettleAnswersNoWindow() { // [MCP-81]
        connect(uiTree = SettleSource())
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 99, "seq" to 1))
        assertEquals("no_window", readUntil("ui.settle")["code"])
        send(mapOf("t" to "ui.settle", "seq" to 2))
        assertEquals("no_window", readUntil("ui.settle")["code"])
    }

    @Test
    fun testUiSettleAnswersNotAvailable() { // [MCP-81]
        connect()
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1))
        assertEquals("not_available", readUntil("ui.settle")["code"])
    }

    @Test
    fun testOneUiRequestAtATime() { // [MCP-9] [MCP-81] [MCP-115]
        // A second settle on the display a settle watches is refused busy
        // (PROTOCOL.md "UI tree" item 6), but a ui.tree is not: the settle's
        // wait is idle and holds no read (MCP-115). Two reads at once are
        // still busy (WIN79_onUiTreeAnswersBusy).
        val release = CountDownLatch(1)
        val source = SettleSource(release = release)
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 2_000))
        assertTrue("the settle is running", source.started.await(2, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 2))
        val tree = readUntil("ui.tree")
        assertEquals(true, tree["ok"])
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 3))
        val second = readUntil("ui.settle")
        assertEquals(3L, (second["seq"] as Number).toLong())
        assertEquals("busy", second["code"])
        release.countDown()
        assertEquals(1L, (readUntil("ui.settle")["seq"] as Number).toLong())
        // The display is free again: a new settle on it runs.
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 4))
        val third = readUntil("ui.settle")
        assertEquals(4L, (third["seq"] as Number).toLong())
        assertEquals(true, third["ok"])
    }

    /**
     * A source whose settle blocks per display until the test releases that
     * display, and whose [cancel] releases every display (the session's end).
     */
    private class PerDisplaySource : UiTreeSource {
        val started = java.util.concurrent.ConcurrentHashMap<Int, CountDownLatch>()
        val releases = java.util.concurrent.ConcurrentHashMap<Int, CountDownLatch>()
        val returned = java.util.concurrent.ConcurrentHashMap<Int, CountDownLatch>()
        val reads = java.util.concurrent.atomic.AtomicInteger()
        @Volatile var cancelled = false

        fun started(display: Int) = started.getOrPut(display) { CountDownLatch(1) }
        fun release(display: Int) = releases.getOrPut(display) { CountDownLatch(1) }
        fun returned(display: Int) = returned.getOrPut(display) { CountDownLatch(1) }

        override fun dump(displayId: Int, size: IntSize): UiTree.Answer {
            reads.incrementAndGet()
            return UiTree.Answer.Tree(emptyList())
        }

        override fun settle(displayId: Int, quietMs: Long, timeoutMs: Long, arrivedAt: Long, owner: Any): SettleAnswer {
            started(displayId).countDown()
            release(displayId).await(5, TimeUnit.SECONDS)
            returned(displayId).countDown()
            return if (cancelled) SettleAnswer.Cancelled else SettleAnswer.Settled(displayId.toLong(), 0)
        }

        override fun cancel(owner: Any) {
            cancelled = true
            releases.keys.toList().forEach { release(it).countDown() }
        }
    }

    /** Opens stream 1 (the mirror, display 0) and stream 2 (an app, its own display); returns stream 2's display. */
    private fun openTwoDisplays(): Int {
        openPhoneMirror(640, 480)
        send(mapOf("t" to "window.open", "stream" to 2, "w" to 400, "h" to 800, "dpi" to 160, "pkg" to "com.android.settings"))
        readUntil("window.opened")
        val display = platform.opens.last { it.stream == 2 }.displayId
        assertTrue("the app window has its own display", display != 0)
        return display
    }

    @Test
    fun testTwoDisplaysSettleAtOnce() { // [MCP-115]
        // Settles on two displays run at once; each answers its own seq when
        // its own display settles. A second settle on a busy display is busy.
        val source = PerDisplaySource()
        connect(uiTree = source)
        val appDisplay = openTwoDisplays()
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 2_000))
        send(mapOf("t" to "ui.settle", "stream" to 2, "seq" to 2, "quietMs" to 300, "timeoutMs" to 2_000))
        assertTrue("display 0 settles", source.started(0).await(2, TimeUnit.SECONDS))
        assertTrue("the app's display settles beside it", source.started(appDisplay).await(2, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.settle", "stream" to 2, "seq" to 3))
        val busy = readUntil("ui.settle")
        assertEquals(3L, (busy["seq"] as Number).toLong())
        assertEquals("busy", busy["code"])
        // The app's display settles first: its answer is stream 2's seq 2.
        source.release(appDisplay).countDown()
        val second = readUntil("ui.settle")
        assertEquals(2L, (second["stream"] as Number).toLong())
        assertEquals(2L, (second["seq"] as Number).toLong())
        assertEquals(true, second["settled"])
        source.release(0).countDown()
        val first = readUntil("ui.settle")
        assertEquals(1L, (first["stream"] as Number).toLong())
        assertEquals(1L, (first["seq"] as Number).toLong())
    }

    @Test
    fun testATreeOnDisplayBRunsWhileDisplayASettles() { // [MCP-115]
        // An idle settle on the mirror's display never blocks a ui.tree of
        // the app's display (MCP-115): the read answers ok, not busy.
        val source = PerDisplaySource()
        connect(uiTree = source)
        openTwoDisplays()
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 2_000))
        assertTrue("display 0 settles", source.started(0).await(2, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.tree", "stream" to 2, "seq" to 2))
        val tree = readUntil("ui.tree")
        assertEquals(2L, (tree["seq"] as Number).toLong())
        assertEquals(true, tree["ok"])
        assertEquals(1, source.reads.get())
        source.release(0).countDown()
        assertEquals(1L, (readUntil("ui.settle")["seq"] as Number).toLong())
    }

    @Test
    fun testSessionEndStopsEveryWatch() { // [MCP-81] [MCP-115]
        // The session's end cancels both displays' watches at once, well
        // before their timeouts.
        val source = PerDisplaySource()
        connect(uiTree = source)
        val appDisplay = openTwoDisplays()
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 10_000))
        send(mapOf("t" to "ui.settle", "stream" to 2, "seq" to 2, "quietMs" to 300, "timeoutMs" to 10_000))
        assertTrue(source.started(0).await(2, TimeUnit.SECONDS))
        assertTrue(source.started(appDisplay).await(2, TimeUnit.SECONDS))
        session!!.close()
        assertTrue("display 0's watch ends", source.returned(0).await(3, TimeUnit.SECONDS))
        assertTrue("the app display's watch ends", source.returned(appDisplay).await(3, TimeUnit.SECONDS))
        assertTrue(source.cancelled)
    }

    @Test
    fun testUiSettleClampsQuietMsToTimeoutMs() { // [MCP-81]
        val source = SettleSource()
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 2_000, "timeoutMs" to 300))
        assertEquals(true, readUntil("ui.settle")["ok"])
        assertEquals(300L to 300L, source.args!!.let { it.second to it.third })
    }

    @Test
    fun testUiSettleWaitedMsCountsFromArrival() { // [MCP-81]
        // A source that starts 500 ms after the request arrived (a slow
        // connect): its waitedMs counts from the arrival the session hands it.
        val source = object : UiTreeSource {
            override fun dump(displayId: Int, size: IntSize): UiTree.Answer = UiTree.Answer.Tree(emptyList())
            override fun settle(displayId: Int, quietMs: Long, timeoutMs: Long, arrivedAt: Long, owner: Any): SettleAnswer {
                clock += 500
                return SettleAnswer.Settled(clock - arrivedAt, 0)
            }
        }
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 2_000))
        val reply = readUntil("ui.settle")
        assertTrue((reply["waitedMs"] as Number).toLong() >= 500)
    }

    @Test
    fun testSessionEndStopsTheWatch() { // [MCP-81]
        val started = CountDownLatch(1)
        val cancelled = CountDownLatch(1)
        val ended = CountDownLatch(1)
        var cancelledOwner: Any? = null
        var settleOwner: Any? = null
        val source = object : UiTreeSource {
            override fun dump(displayId: Int, size: IntSize): UiTree.Answer = UiTree.Answer.Tree(emptyList())
            override fun settle(displayId: Int, quietMs: Long, timeoutMs: Long, arrivedAt: Long, owner: Any): SettleAnswer {
                settleOwner = owner
                started.countDown()
                cancelled.await(5, TimeUnit.SECONDS)
                ended.countDown()
                return SettleAnswer.Cancelled
            }
            override fun cancel(owner: Any) {
                cancelledOwner = owner
                cancelled.countDown()
            }
        }
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.settle", "stream" to 1, "seq" to 1, "quietMs" to 300, "timeoutMs" to 10_000))
        assertTrue("the watch is running", started.await(2, TimeUnit.SECONDS))
        session!!.close()
        // The session's end cancels its own watch, well before the 10 s timeout.
        assertTrue("the session end cancels the watch", cancelled.await(3, TimeUnit.SECONDS))
        assertTrue(ended.await(2, TimeUnit.SECONDS))
        assertTrue(cancelledOwner != null && cancelledOwner === settleOwner)
    }

    /** A source that scrolls with [outcome], after [release] opens, recording what it was asked. */
    private class ScrollWith(
        private val outcome: UiScroll.Outcome,
        private val release: CountDownLatch? = null,
    ) : UiTreeSource, UiScrollSource {
        val started = CountDownLatch(1)
        @Volatile var asked: Triple<Int, Int, String?>? = null
        override fun dump(displayId: Int, size: IntSize): UiTree.Answer = UiTree.Answer.Tree(emptyList())
        override fun scroll(displayId: Int, k: Int, action: String?): UiScroll.Outcome {
            asked = Triple(displayId, k, action)
            started.countDown()
            release?.await(5, TimeUnit.SECONDS)
            return outcome
        }
    }

    @Test
    fun testUiScrollAnswersMoved() { // [MCP-118]
        val source = ScrollWith(UiScroll.Outcome.Done(moved = true, performed = true))
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 7, "k" to 12, "action" to "forward"))
        val reply = readUntil("ui.scroll")
        assertEquals(true, reply["ok"])
        assertEquals(true, reply["moved"])
        assertEquals(7L, (reply["seq"] as Number).toLong())
        assertEquals(Triple(0, 12, "forward"), source.asked)
        // An accessibility action: no touch is injected.
        assertTrue(platform.touches.isEmpty())
    }

    @Test
    fun testUiScrollAnswersNotMovedAtTheEnd() { // [MCP-118]
        connect(uiTree = ScrollWith(UiScroll.Outcome.Done(moved = false, performed = false)))
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 1, "k" to 3, "action" to "backward"))
        val reply = readUntil("ui.scroll")
        assertEquals(true, reply["ok"])
        assertEquals(false, reply["moved"])
    }

    @Test
    fun testUiScrollAnswersTheSourcesRefusal() { // [MCP-118]
        for (code in listOf(UiScroll.GONE, UiScroll.NOT_SUPPORTED)) {
            closeFixture()
            connect(uiTree = ScrollWith(UiScroll.Outcome.Refused(code, "no")))
            openPhoneMirror(640, 480)
            send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 1, "k" to 3, "action" to "show"))
            val reply = readUntil("ui.scroll")
            assertEquals(false, reply["ok"])
            assertEquals(code, reply["code"])
        }
    }

    @Test
    fun testUiScrollAnswersNoWindowAndFailed() { // [MCP-118]
        connect(uiTree = ScrollWith(UiScroll.Outcome.Done(moved = true, performed = true)))
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.scroll", "stream" to 99, "seq" to 1, "k" to 3, "action" to "forward"))
        assertEquals("no_window", readUntil("ui.scroll")["code"])
        send(mapOf("t" to "ui.scroll", "seq" to 2, "k" to 3, "action" to "forward"))
        assertEquals("no_window", readUntil("ui.scroll")["code"])
        // A phone whose tree cannot scroll by element answers failed.
        closeFixture()
        connect(uiTree = UiTreeSource { _, _ -> UiTree.Answer.Tree(emptyList()) })
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 3, "k" to 3, "action" to "forward"))
        assertEquals("failed", readUntil("ui.scroll")["code"])
    }

    @Test
    fun testUiScrollSharesTheOneUiRequestRule() { // [MCP-118] [MCP-9]
        val release = CountDownLatch(1)
        val source = ScrollWith(UiScroll.Outcome.Done(moved = true, performed = true), release)
        connect(uiTree = source)
        openPhoneMirror(640, 480)
        send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 1, "k" to 3, "action" to "forward"))
        assertTrue("the scroll is running", source.started.await(2, TimeUnit.SECONDS))
        send(mapOf("t" to "ui.tree", "stream" to 1, "seq" to 2))
        assertEquals("busy", readUntil("ui.tree")["code"])
        send(mapOf("t" to "ui.scroll", "stream" to 1, "seq" to 3, "k" to 3, "action" to "forward"))
        val second = readUntil("ui.scroll")
        assertEquals(3L, (second["seq"] as Number).toLong())
        assertEquals("busy", second["code"])
        release.countDown()
        assertEquals(1L, (readUntil("ui.scroll")["seq"] as Number).toLong())
    }
}
