package app.contigua.server

import android.content.ClipData
import android.content.ClipDescription
import android.os.PersistableBundle
import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * ISS-27: reading the clipboard must never wipe it. AOSP's `getPrimaryClip`
 * clears the clip when the caller's UID does not own the package it names, so a
 * process with root privileges (UID 0) must not read directly. These cases drive
 * the real [ShellClipboard] and [AndroidInjector] over a fake IClipboard that
 * models that rule, not a copy of them.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ClipRootTest : SessionFixture() {

    private fun service(): FakeClipboardService = FakeClipboardService()

    private fun shell(
        callerUid: Int,
        service: FakeClipboardService,
        helper: ClipboardHelperPort? = null,
        log: (String) -> Unit = {},
        readDevice: ClipReadDevice = ClipReadDevice { DEVICE_ID_DEFAULT },
    ) = ShellClipboard(
        ctx = null,
        log = log,
        callerUid = callerUid,
        service = service,
        helper = helper,
        readDevice = readDevice,
    )

    /**
     * UID 0 without a helper: no read reaches `getPrimaryClip`, so the copy is
     * still there after the image poll and a listener dispatch. One log line
     * names the reason and never the clip.
     */
    @Test
    fun uid0WithoutHelperNeverReadsAndTheClipSurvives() {
        val service = service()
        val text = "synthetic-copy-" + "a".repeat(6)
        service.copy(text)
        val logs = CopyOnWriteArrayList<String>()
        val port = shell(0, service, log = { logs += it })

        val registration = port.listen { }
        service.copy(text)
        repeat(3) { port.getText() }
        repeat(3) { port.readImage() }

        assertTrue("the phone's copy was wiped", service.present())
        assertEquals("getPrimaryClip ran at uid 0", 0, service.gets.get())
        assertEquals("a read wiped the clip", 0, service.wipes.get())
        val off = logs.filter { it.contains("reads off") }
        assertEquals("one line for a session, got $off", 1, off.size)
        assertTrue("the reason lacks the uid: $off", off.single().contains("uid 0"))
        assertTrue("the reason lacks the missing helper: $off", off.single().contains("no helper"))
        port.stop(registration)
    }

    /**
     * The image poll on a text copy, as the shell user (the direct path, and the
     * helper's own process): the description has no image type, so
     * `filterMimeTypes` answers null. That is "no image", never a throw. On a
     * phone the throw killed the helper on every poll (ISS-27, 2026-11-04).
     */
    @Test
    fun uid2000ImagePollOnATextCopyIsNoImage() {
        val service = service()
        val port = shell(2000, service)
        service.copy("synthetic-text-" + "c".repeat(7))

        repeat(3) { assertEquals("a text copy read as an image", null, port.readImage()) }

        assertEquals("the probe let a text copy reach getPrimaryClip", 0, service.gets.get())
        assertTrue("the phone's copy was wiped", service.present())
    }

    /** UID 0 with a helper: the shell user reads, and the copy goes out once. */
    @Test
    fun uid0WithHelperSendsTheCopyOnce() {
        val service = service()
        val helper = FakeClipHelper(service)
        val port = shell(0, service, helper)
        connect(clipboard = port, clipImages = port)
        send(mapOf("t" to "clip.enable", "on" to true))
        await { session?.clipboardGateOn == true }

        val text = "synthetic-helper-" + "b".repeat(5)
        service.copy(text)

        assertEquals(text, readUntil("clip.set")["text"])
        assertEquals("a second copy went out", 0, clipsUntilPong(31))
        assertTrue("the phone's copy was wiped", service.present())
        assertTrue("a read ran in this process", service.readUids.all { it == 2000 })
    }

    /** UID 2000 is the real shell user: direct reads still work, unchanged. */
    @Test
    fun uid2000ReadsDirectlyAndSendsTheCopyOnce() {
        val service = service()
        val port = shell(2000, service)
        connect(clipboard = port, clipImages = port)
        send(mapOf("t" to "clip.enable", "on" to true))
        await { session?.clipboardGateOn == true }

        val text = "synthetic-shell-" + "c".repeat(5)
        service.copy(text)

        assertEquals(text, readUntil("clip.set")["text"])
        assertEquals("a second copy went out", 0, clipsUntilPong(32))
        assertTrue("the phone's copy was wiped", service.present())
        assertTrue("the direct read did not run at uid 2000", service.readUids.contains(2000))
    }

    /**
     * #472: on a locked phone the system hides the clip from a read naming the
     * phone's own device, never from one naming the window device that shares
     * its clipboard. A copy made in a window app while the phone is locked goes
     * out once, read as the window device, and the phone stays locked.
     */
    @Test
    fun `SHARE-19 a locked phone's copy is read through the window device`() {
        val service = service()
        service.locked = true
        val port = shell(2000, service, readDevice = ClipReadDevice { WINDOW_DEVICE })
        connect(clipboard = port, clipImages = port)
        send(mapOf("t" to "clip.enable", "on" to true))
        await { session?.clipboardGateOn == true }

        val text = "synthetic-locked-" + "e".repeat(5)
        service.copy(text)

        assertEquals(text, readUntil("clip.set")["text"])
        assertEquals("a second copy went out", 0, clipsUntilPong(33))
        assertTrue("a read named the locked phone's own device: ${service.readDevices}",
            service.readDevices.isNotEmpty() && service.readDevices.all { it == WINDOW_DEVICE })
        assertTrue("the phone's copy was wiped", service.present())
        assertTrue("the phone was unlocked", service.locked)
    }

    /** With no window device the read names the phone's own device, as before. */
    @Test
    fun `SHARE-19 with no window device the read stays on the phone's own device`() {
        val service = service()
        val port = shell(2000, service)
        connect(clipboard = port, clipImages = port)
        send(mapOf("t" to "clip.enable", "on" to true))
        await { session?.clipboardGateOn == true }

        val text = "synthetic-plain-" + "f".repeat(5)
        service.copy(text)

        assertEquals(text, readUntil("clip.set")["text"])
        assertTrue("a read named another device: ${service.readDevices}",
            service.readDevices.isNotEmpty() && service.readDevices.all { it == DEVICE_ID_DEFAULT })
    }

    /**
     * The gate is checked before any read: with it off, a copy produces no
     * `getPrimaryClip` and no description probe, text or image.
     */
    @Test
    fun gateOffReadsNothing() {
        val service = service()
        val port = shell(2000, service)
        connect(clipboard = port, clipImages = port)
        // The session registers its clipboard listener after `welcome` is out
        // (Session.welcome → startClipboardSync), and connect() returns on the
        // welcome: wait for the registration instead of racing it.
        await { service.listening }

        service.copy("synthetic-gate-" + "d".repeat(5))
        Thread.sleep(1_300) // real-time: at least one 1 s image-poll tick

        assertEquals("a read happened while the gate was off", 0, service.gets.get())
        assertEquals("an image probe happened while the gate was off", 0, service.descriptions.get())
    }

    /**
     * The injector's save/restore around a paste reads and writes through the
     * same clipboard port: at uid 0 it never reads, so it cannot save the clip
     * whole and never writes or pastes (WIN-80); at uid 2000 it reads once and
     * puts the previous text back.
     */
    @Test
    fun theInjectorPastePathUsesTheClipboardPort() { // [WIN-80]
        val atRoot = service()
        atRoot.copy("synthetic-previous-" + "e".repeat(4))
        val rootPort = shell(0, atRoot)
        val rootKeys = CopyOnWriteArrayList<KeyEvent>()
        val rootInjector = AndroidInjector(
            log = {},
            sink = { event, _ -> if (event is KeyEvent) rootKeys += event },
            clipboard = rootPort,
        )

        rootInjector.text(7, "synth\u00e9tic-root")
        assertEquals("the injector read at uid 0", 0, atRoot.gets.get())
        assertTrue("the injector wrote over a clip it could not save", atRoot.writes.isEmpty())
        assertTrue("a paste key over an unsaved clip", rootKeys.none { it.keyCode == KeyEvent.KEYCODE_PASTE })
        assertTrue("the person's clip is gone at uid 0", atRoot.present())

        val atShell = service()
        atShell.copy("synthetic-previous-" + "f".repeat(4))
        val shellPort = shell(2000, atShell)
        val shellKeys = CopyOnWriteArrayList<KeyEvent>()
        val shellInjector = AndroidInjector(
            log = {},
            sink = { event, _ -> if (event is KeyEvent) shellKeys += event },
            clipboard = shellPort,
        )

        shellInjector.text(7, "synth\u00e9tic-shell")
        assertEquals("the injector did not use the port's read", 1, atShell.gets.get())
        assertTrue("the injector did not write through the port", atShell.writes.isNotEmpty())
        assertTrue("no paste key", shellKeys.any { it.keyCode == KeyEvent.KEYCODE_PASTE })
    }

    /**
     * [SHARE-21] [SHARE-19] Paste from Phone at UID 0 without a helper: the
     * pull answers `unavailable` and makes no read the owner check could
     * answer by clearing the clip; the person's copy is still there.
     */
    @Test
    fun `SHARE-21 uid 0 without a helper answers unavailable and the clip survives`() {
        val service = service()
        service.copy("synthetic-root-pull-" + "g".repeat(4))
        val port = shell(0, service)
        connect(clipboard = port, clipImages = port)

        send(mapOf("t" to "clip.pull", "seq" to 1))
        assertEquals("unavailable", readUntil("clip.pull.result")["kind"])

        assertEquals("getPrimaryClip ran at uid 0", 0, service.gets.get())
        assertEquals("a read wiped the clip", 0, service.wipes.get())
        assertTrue("the phone's copy was wiped", service.present())
        assertTrue("the pull wrote the clipboard", service.writes.isEmpty())
    }

    /**
     * [SHARE-21] [SHARE-14] A copy the system marks sensitive is refused from
     * its description alone: `getPrimaryClip` never runs for it.
     */
    @Test
    fun `SHARE-21 a sensitive copy is refused from its description alone`() {
        val service = service()
        service.copy("synthetic-secret-" + "h".repeat(4), sensitive = true)
        val port = shell(2000, service)
        connect(clipboard = port, clipImages = port)

        send(mapOf("t" to "clip.pull", "seq" to 2))
        assertEquals("sensitive", readUntil("clip.pull.result")["kind"])

        assertEquals("the sensitive clip itself was read", 0, service.gets.get())
        assertTrue("the phone's copy was wiped", service.present())
    }

    /**
     * [SHARE-21] The shell user reads the copy once for a pull with the gate
     * off; nothing is written and the gate stays off.
     */
    @Test
    fun `SHARE-21 uid 2000 pulls the copy with the gate off and leaves it`() {
        val service = service()
        val text = "synthetic-shell-pull-" + "i".repeat(4)
        service.copy(text)
        val port = shell(2000, service)
        connect(clipboard = port, clipImages = port)

        send(mapOf("t" to "clip.pull", "seq" to 3))
        val result = readUntil("clip.pull.result")

        assertEquals("text", result["kind"])
        assertEquals(text, result["text"])
        assertTrue("the phone's copy was wiped", service.present())
        assertTrue("the pull wrote the clipboard", service.writes.isEmpty())
        assertTrue("the pull turned the gate on", session?.clipboardGateOn == false)
    }

    /** Reads every frame up to a pong and counts any clip.set in between. */
    private fun clipsUntilPong(ts: Int): Int {
        send(mapOf("t" to "ping", "ts" to ts))
        var clips = 0
        repeat(40) {
            val message = readJson()
            if (message["t"] == "clip.set") clips += 1
            if (message["t"] == "pong") return clips
        }
        error("never received pong")
    }

    /**
     * The IClipboard rules: a caller that does not own the package it names
     * clears the primary clip and gets null (ISS-27), the description call never
     * checks or clears, and while [locked] a read naming the phone's own device
     * gets null and a read naming a virtual device does not (#472: AOSP's
     * `isDeviceLocked` is false for every virtual device).
     */
    private class FakeClipboardService : ClipboardService {
        private val lock = Any()
        private var text: String? = null
        private var sensitive = false
        @Volatile private var listener: ClipChangeListener? = null

        val gets = AtomicInteger()
        val descriptions = AtomicInteger()
        val wipes = AtomicInteger()
        val writes = CopyOnWriteArrayList<String>()
        val readUids = CopyOnWriteArrayList<Int>()
        val readDevices = CopyOnWriteArrayList<Int>()

        @Volatile var listening = false
        @Volatile var locked = false

        private fun hidden(deviceId: Int): Boolean = locked && deviceId == DEVICE_ID_DEFAULT

        fun copy(value: String, sensitive: Boolean = false) {
            synchronized(lock) {
                text = value
                this.sensitive = sensitive
            }
            listener?.onPrimaryClipChanged()
        }

        fun present(): Boolean = synchronized(lock) { text != null }

        override fun getPrimaryClip(packageName: String, uid: Int, deviceId: Int): ClipData? {
            gets.incrementAndGet()
            readUids += uid
            readDevices += deviceId
            if (hidden(deviceId)) return null
            synchronized(lock) {
                if (!owns(packageName, uid)) {
                    text = null
                    wipes.incrementAndGet()
                    return null
                }
                val value = text ?: return null
                return ClipData(description(), ClipData.Item(value))
            }
        }

        override fun getPrimaryClipDescription(packageName: String, uid: Int, deviceId: Int): ClipDescription? {
            descriptions.incrementAndGet()
            if (hidden(deviceId)) return null
            synchronized(lock) {
                text ?: return null
                return description()
            }
        }

        /** The description a real clip carries, with the system's sensitive mark when set. */
        private fun description(): ClipDescription {
            val description = ClipDescription("test", arrayOf("text/plain"))
            if (sensitive) {
                description.extras = PersistableBundle().apply {
                    putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                }
            }
            return description
        }

        override fun setPrimaryClip(clip: ClipData, packageName: String, uid: Int) {
            val value = clip.getItemAt(0).text?.toString() ?: ""
            writes += value
            synchronized(lock) { text = value }
            listener?.onPrimaryClipChanged()
        }

        override fun addClipListener(listener: ClipChangeListener): Boolean {
            this.listener = listener
            listening = true
            return true
        }

        override fun removeClipListener(listener: ClipChangeListener) {
            if (this.listener === listener) this.listener = null
            listening = false
        }

        private fun owns(packageName: String, uid: Int): Boolean =
            packageName == SHELL_PACKAGE && uid == 2000
    }

    /** The helper as a process running as the real shell user. */
    private class FakeClipHelper(private val service: FakeClipboardService) : ClipboardHelperPort {
        override val available: Boolean = true

        override fun start() = Unit
        override fun stop() = Unit

        override fun listen(onChange: () -> Unit) {
            service.addClipListener { onChange() }
        }

        override fun getText(): ClipText? {
            val clip = service.getPrimaryClip(SHELL_PACKAGE, 2000, DEVICE_ID_DEFAULT) ?: return null
            val text = clip.getItemAt(0).text?.toString() ?: return null
            return ClipText(text, sensitive = false)
        }

        override fun readImage(): ClipImage? = null
    }
}

/** The window device's id in these tests (WIN-75); any id other than 0. */
private const val WINDOW_DEVICE = 8
