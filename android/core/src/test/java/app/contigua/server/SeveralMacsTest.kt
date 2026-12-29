package app.contigua.server

import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import app.contigua.proto.PathCodec
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Two and three Macs' real sessions on one phone (#558): what each hears about
 * the others, the window limit they share, an app that moves between them, and
 * the parts that must not cross over.
 */
class SeveralMacsTest {

    private val platform = FakePlatform()
    private val macs = MacsTogether({ platform.clients }, background = { it.run() })
    private val clipboard = SharedClipboard(platform)
    private val rings = CopyOnWriteArrayList<String>()
    private val rigs = CopyOnWriteArrayList<Rig>()

    /** Android's own rule: an app without a second instance is on the display it was started on last. */
    private val tasks = object : TaskPresence {
        override fun hasTask(displayId: Int): Boolean = platform.launches.any { it.displayId == displayId && isThere(it) }

        override fun taskId(displayId: Int): Int = 100 + displayId

        private fun isThere(launch: FakePlatform.LaunchCall): Boolean =
            launch.newInstance || launch === platform.launches.last { it.pkg == launch.pkg && !it.newInstance }
    }

    /** One Mac: its connection, and everything the phone has told it. */
    private inner class Rig(val id: String, name: String, seed: Int) {
        private val fingerprint = ByteArray(32) { seed.toByte() }
        private val listener = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        private val socket = Socket(InetAddress.getLoopbackAddress(), listener.localPort)
        private var seq = 1L
        val tasks = FakeTaskEvents()
        val heard = CopyOnWriteArrayList<Map<String, Any?>>()
        val session: Session

        init {
            platform.clients.add(PairedClient(id, name, fingerprint.joinToString("") { "%02x".format(it) }))
            session = Session(
                socket = listener.accept(), display = platform, catalog = platform, launcher = platform,
                injector = platform, power = platform, device = platform, store = platform, callback = platform,
                taskPresence = this@SeveralMacsTest.tasks, taskEvents = tasks, clipboard = clipboard,
                now = { System.nanoTime() / 1_000_000 }, log = {}, handshakeTimeoutMs = 3_000,
                exitPollIntervalMs = 60_000,
                tlsView = Session.TlsView({ fingerprint }, { TlsV2Fixture.phoneFpBytes }, { TlsV2Fixture.exporterBytes }),
                gateProvider = { GateSettings(true, true) },
                notifyAccess = { true },
                ringer = object : Ringer {
                    override fun start(seconds: Int, mac: String) { rings.add(mac) }
                    override fun stop() = Unit
                },
                macs = macs,
            )
            rigs.add(this)
            Thread { session.run() }.apply { isDaemon = true }.start()
            Thread { listen() }.apply { isDaemon = true }.start()
            write(Frames.encodeJson(0, Json.encode(
                mapOf("t" to "hello", "v" to 4, "path" to "a1b2c3d4", "clientId" to id, "name" to name))))
            await("welcome") { got("state").isNotEmpty() }
        }

        private fun listen() = runCatching {
            val reader = FrameReader(socket.getInputStream())
            while (true) {
                val frame = reader.readFrame() ?: break
                when (frame.type) {
                    PathCodec.TYPE_ACK -> Unit
                    PathCodec.TYPE_RELIABLE -> {
                        val inner = PathCodec.decodeReliable(frame)
                        write(PathCodec.encodeAck(inner.seq + 1))
                        if (inner.inner.type == Frames.TYPE_JSON) heard.add(Json.parseObject(String(inner.inner.payload)))
                    }
                    Frames.TYPE_JSON -> heard.add(Json.parseObject(String(frame.payload)))
                }
            }
        }

        @Synchronized
        private fun write(bytes: ByteArray) {
            socket.getOutputStream().write(bytes)
            socket.getOutputStream().flush()
        }

        @Synchronized
        fun send(vararg fields: Pair<String, Any?>) {
            val bytes = Frames.encodeJson(0, Json.encode(mapOf(*fields)))
            val frame = app.contigua.proto.Frame(bytes[4].toInt() and 0xFF, PathCodec.readInt(bytes, 5), bytes.copyOfRange(9, bytes.size))
            write(PathCodec.encodeReliable(seq++, frame))
        }

        fun got(type: String) = heard.filter { it["t"] == type }

        fun open(stream: Int, pkg: String, take: Boolean? = null) {
            val fields = mutableListOf<Pair<String, Any?>>("t" to "window.open", "stream" to stream, "pkg" to pkg,
                "w" to 640, "h" to 480, "dpi" to 160)
            if (take != null) fields.add("take" to take)
            send(*fields.toTypedArray())
        }

        fun opens(stream: Int, pkg: String) {
            open(stream, pkg)
            await("$id opened $stream") { got("window.opened").any { it["stream"] == stream.toLong() } }
        }

        fun error(code: String): Map<String, Any?> {
            await("$id heard $code") { got("error").any { it["code"] == code } }
            return got("error").last { it["code"] == code }
        }

        /** `state.others` as this Mac heard it last; null when the field is absent. */
        fun others(): List<Pair<String, Long>>? = (got("state").last()["others"] as? List<*>)?.map {
            val other = it as Map<*, *>
            other["name"] as String to other["windows"] as Long
        }

        /** For good: a lost socket alone keeps the session for its 30 s grace. */
        fun leaves() {
            session.close()
            socket.close()
        }
    }

    private fun await(what: String, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return
            Thread.sleep(5) // real-time: the sessions have their own threads
        }
        assertTrue("never: $what; heard ${rigs.map { rig -> rig.id to rig.heard.map { it["t"] } }}", condition())
    }

    /** Long enough for a frame that must not come to have come. */
    private fun settled() = Thread.sleep(150) // real-time: an absence cannot be waited for

    @After
    fun hangUp() = rigs.forEach { runCatching { it.leaves() } }

    /** [PAIR-46] each Mac hears the others' names and counts, and nothing once it is alone. */
    @Test
    fun `PAIR-46 the others are named and counted while they are there`() {
        val a = Rig("a", "Studio", 1)
        assertNull("alone, the field is absent", a.others())

        val b = Rig("b", "MacBook", 2)
        await("a hears of b") { a.others() == listOf("MacBook" to 0L) }
        await("b hears of a") { b.others() == listOf("Studio" to 0L) }

        b.opens(1, "com.a")
        await("a hears of b's window") { a.others() == listOf("MacBook" to 1L) }

        b.leaves()
        await("a is alone again") { a.others() == null }
    }

    /** [PAIR-46] of two Macs with one name, the one paired later is numbered. */
    @Test
    fun `PAIR-46 two Macs with one name are told apart`() {
        val a = Rig("a", "MacBook", 1)
        val b = Rig("b", "MacBook", 2)
        await("a hears of b") { a.others() == listOf("MacBook 2" to 0L) }
        await("b hears of a") { b.others() == listOf("MacBook" to 0L) }
        b.send("t" to "phone.ring", "on" to true, "seconds" to 5)
        await("[PHONE-14] the ring names who asked") { rings.toList() == listOf("MacBook 2") }
    }

    /** [WIN-32] four windows for the phone: the fifth is refused whichever Mac asks. */
    @Test
    fun `WIN-32 the window limit is one for all the Macs`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        for (stream in 1..3) a.opens(stream, "com.a$stream")
        b.opens(1, "com.b1")

        b.open(2, "com.b2")
        assertEquals(2L, b.error("too_many_windows")["stream"])
        assertEquals("a refused window creates no display", 4, platform.opens.size)
        assertTrue("nothing was closed for it", a.got("window.closed").isEmpty())

        a.send("t" to "window.close", "stream" to 1)
        await("a closed one") { a.got("window.closed").isNotEmpty() }
        b.opens(3, "com.b2")
    }

    /** [WIN-92] the app comes to the Mac that opens it; the other's window says where it went. */
    @Test
    fun `WIN-92 an app that runs once moves to the Mac that opens it`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.chat")
        b.opens(7, "com.chat")

        await("a's window closed") { a.got("window.closed").isNotEmpty() }
        val closed = a.got("window.closed").single()
        assertEquals("moved_to_computer", closed["reason"])
        assertEquals("MacBook", closed["name"])
        assertTrue(b.got("window.closed").isEmpty())
        await("the counts follow") { a.others() == listOf("MacBook" to 1L) && b.others() == listOf("Studio" to 0L) }

        // And back again.
        a.opens(2, "com.chat")
        await("b's window closed") { b.got("window.closed").singleOrNull()?.get("name") == "Studio" }
    }

    /** [WIN-94] nobody asked just now: the app stays, and the refusal says where. */
    @Test
    fun `WIN-94 an open that may not take leaves the app where it is`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.chat")
        b.open(7, "com.chat", take = false)
        val refused = b.error("in_use")
        assertEquals(7L, refused["stream"])
        assertEquals("Studio", refused["name"])
        assertEquals(1, platform.opens.size)
        assertTrue(a.got("window.closed").isEmpty())
    }

    /** [WIN-92] an app that can run twice opens as a second one, and both Macs keep theirs. */
    @Test
    fun `WIN-92 an app that runs twice opens on both Macs`() {
        platform.apps = listOf(AppEntry("com.notes", "Notes", ".Main", multi = true))
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.notes")
        b.opens(1, "com.notes")
        assertEquals(listOf(false, true), platform.launches.map { it.newInstance })
        settled()
        assertTrue(a.got("window.closed").isEmpty())
    }

    /** [WIN-44], [WIN-92] a task the phone made for one Mac's window is no news to another Mac, which would adopt it. */
    @Test
    fun `WIN-92 the task of one Mac's window is not reported to another`() {
        platform.apps = listOf(AppEntry("com.notes", "Notes", ".Main", multi = true))
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.notes")
        a.opens(2, "com.other")
        b.opens(1, "com.notes")
        val bTask = (b.got("window.opened").single()["taskId"] as Long).toInt()

        a.tasks.emit(TaskStackEvent.Created(bTask, "com.notes"))
        a.tasks.emit(TaskStackEvent.Created(999, "com.other"))
        await("a hears of its own app's new task") { a.got("window.task").any { it["taskId"] == 999L } }
        assertEquals("and of nothing else", listOf(999L), a.got("window.task").map { it["taskId"] })
    }

    /** [PAIR-44], [WIN-95] a Mac that leaves takes its own windows and nobody else's. */
    @Test
    fun `PAIR-44 a Mac that leaves closes only its own windows`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.a")
        b.opens(2, "com.b")
        a.leaves()
        await("a's window went") { 1 in platform.closes }
        await("b is alone") { b.others() == null }
        assertFalse("b's window was closed too", 2 in platform.closes)
        assertTrue(b.got("window.closed").isEmpty())
        assertTrue(b.session.isReady)
    }

    /** [SHARE-38] a copy on one Mac is a new copy for the others, never for itself, and a switch off means none. */
    @Test
    fun `SHARE-38 a copy goes to every other Mac with sharing on`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        val c = Rig("c", "Mini", 3)
        a.send("t" to "clip.enable", "on" to true)
        b.send("t" to "clip.enable", "on" to true)
        c.send("t" to "clip.enable", "on" to false)
        await("both switches are on") { a.session.clipboardGateOn && b.session.clipboardGateOn }

        a.send("t" to "clip.set", "text" to "from a")
        await("b has it") { b.got("clip.set").any { it["text"] == "from a" } }
        settled()
        assertTrue("it came back to the Mac it came from", a.got("clip.set").none { it["text"] == "from a" })
        assertTrue("a Mac with sharing off got it", c.got("clip.set").isEmpty())

        platform.changeClip("from the phone")
        await("every Mac with sharing on has it") { listOf(a, b).all { mac -> mac.got("clip.set").any { it["text"] == "from the phone" } } }

        a.leaves()
        await("a left") { b.others()?.size == 1 }
        platform.changeClip("after a left")
        await("b still syncs") { b.got("clip.set").any { it["text"] == "after a left" } }
    }

    /** [WIN-95] both Macs number their windows from 1: a close acts on the sender's own. */
    @Test
    fun `WIN-95 stream 1 of one Mac is not stream 1 of the other`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        a.opens(1, "com.a")
        b.opens(1, "com.b")
        b.send("t" to "window.close", "stream" to 1)
        await("b's window closed") { b.got("window.closed").isNotEmpty() }
        await("a hears that b has none") { a.others() == listOf("MacBook" to 0L) }
        assertTrue("a's window closed too", a.got("window.closed").isEmpty())
        await("b still counts a's window") { b.others() == listOf("Studio" to 1L) }
    }

    /** [MEDIA-23] what plays goes to each Mac with its switch on, and to no other. */
    @Test
    fun `MEDIA-23 what plays reaches the Macs whose switch is on`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        val c = Rig("c", "Mini", 3)
        for (mac in listOf(a, b)) mac.send("t" to "notify.enable", "on" to true)
        await("both forward") { listOf(a, b).all { it.got("notify.state").isNotEmpty() } }

        val playing = mapOf("t" to "media.state", "playing" to true, "pkg" to "com.music", "title" to "Song", "rate" to 1.0)
        for (mac in listOf(a, b, c)) mac.session.onDeviceEvent("media.state", playing)
        await("a and b heard") { listOf(a, b).all { it.got("media.state").isNotEmpty() } }
        settled()
        assertTrue(c.got("media.state").isEmpty())
    }

    /** [NOTIFY-32] each Mac with its switch on, and only those. */
    @Test
    fun `NOTIFY-32 a notification reaches the Macs whose switch is on`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        val c = Rig("c", "Mini", 3)
        for (mac in listOf(a, b)) mac.send("t" to "notify.enable", "on" to true)
        await("both forward") { listOf(a, b).all { it.got("notify.state").isNotEmpty() } }

        val gone = mapOf("t" to "notify.remove", "id" to "n1")
        for (mac in listOf(a, b, c)) mac.session.onDeviceEvent("notify.remove", gone)
        await("a and b heard") { listOf(a, b).all { it.got("notify.remove").isNotEmpty() } }
        settled()
        assertTrue(c.got("notify.remove").isEmpty())
    }

    /** [SHARE-39] the one used last is first; before any use, the one that connected last. */
    @Test
    fun `SHARE-39 the Macs by last use`() {
        val a = Rig("a", "Studio", 1)
        val b = Rig("b", "MacBook", 2)
        await("both are in") { macs.byLastUse().size == 2 }
        assertEquals(listOf("b", "a"), macs.byLastUse().map { it.macClientId })
        a.opens(1, "com.a")
        await("a is the one used last") { macs.byLastUse().map { it.macClientId } == listOf("a", "b") }
        a.leaves()
        await("a left") { macs.byLastUse().map { it.macClientId } == listOf("b") }
        assertTrue(b.session.isReady)
    }
}
