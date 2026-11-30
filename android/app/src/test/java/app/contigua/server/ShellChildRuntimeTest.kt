package app.contigua.server

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The root shim's [ShellChild] runtime (issue #287, PHONE-20) against
 * in-memory child processes: the spawn, the READY check, the adoption, the
 * deaths, the `su` binaries and the stop. No real `su`, no sleeps: every wait
 * is a latch, a queue or the child's own bounded timeout.
 */
class ShellChildRuntimeTest {

    /** A blocking in-memory pipe; closing the write end is EOF for the reader. */
    private class Pipe {
        private val chunks = LinkedBlockingQueue<ByteArray>()
        @Volatile private var closed = false

        val output: OutputStream = object : OutputStream() {
            override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)

            override fun write(b: ByteArray, off: Int, len: Int) {
                if (closed) throw IOException("closed")
                if (len > 0) chunks.put(b.copyOfRange(off, off + len))
            }

            override fun close() {
                synchronized(this@Pipe) {
                    if (closed) return
                    closed = true
                }
                chunks.put(EOF)
            }
        }

        val input: InputStream = object : InputStream() {
            private var current = ByteArray(0)
            private var pos = 0
            private var ended = false

            override fun read(): Int {
                val one = ByteArray(1)
                return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
            }

            override fun read(b: ByteArray, off: Int, len: Int): Int {
                if (len == 0) return 0
                while (pos >= current.size) {
                    if (ended) return -1
                    val next = try {
                        chunks.take()
                    } catch (_: InterruptedException) {
                        throw IOException("interrupted")
                    }
                    if (next === EOF) {
                        ended = true
                        return -1
                    }
                    current = next
                    pos = 0
                }
                val n = minOf(len, current.size - pos)
                System.arraycopy(current, pos, b, off, n)
                pos += n
                return n
            }
        }

        private companion object {
            val EOF = ByteArray(0)
        }
    }

    /** One child as the shim sees it: stdin, stdout, stderr and an exit code. */
    private class FakeProcess(val argv: List<String>) : Process() {
        private val stdin = Pipe()
        private val stdout = Pipe()
        private val stderr = Pipe()
        private val exited = CountDownLatch(1)

        @Volatile var code: Int? = null
            private set

        @Volatile var destroyed = false
            private set

        fun exit(value: Int) {
            synchronized(this) {
                if (code != null) return
                code = value
            }
            stdout.output.close()
            stderr.output.close()
            exited.countDown()
        }

        fun ready(uid: Int = SHELL_UID, gid: Int = SHELL_UID, groups: List<Int> = listOf(SHELL_UID, 3003, 1015)) =
            ShellChildFrames.write(
                stdout.output,
                ShellChildFrames.READY,
                0,
                ShellChildFrames.readyPayload(ShellChildReady(4242, uid, gid, groups)),
            )

        fun reply(type: Int, id: Int) = ShellChildFrames.write(stdout.output, type, id)

        /** A length no frame may have: the shim must treat the stream as broken. */
        fun corrupt() = stdout.output.write(byteArrayOf(0x7f, -1, -1, -1, 1, 0, 0, 0, 1))

        fun nextFrame(): ShellChildFrame? = ShellChildFrames.read(stdin.input)

        fun exitedWithin(ms: Long): Boolean = exited.await(ms, TimeUnit.MILLISECONDS)

        override fun getOutputStream(): OutputStream = stdin.output
        override fun getInputStream(): InputStream = stdout.input
        override fun getErrorStream(): InputStream = stderr.input

        override fun waitFor(): Int {
            exited.await()
            return code ?: -1
        }

        override fun waitFor(timeout: Long, unit: TimeUnit): Boolean = exited.await(timeout, unit)

        override fun exitValue(): Int = code ?: throw IllegalThreadStateException("running")

        override fun destroy() {
            destroyed = true
            exit(137)
        }

        override fun destroyForcibly(): Process {
            destroy()
            return this
        }

        override fun isAlive(): Boolean = code == null
    }

    private val spawns = LinkedBlockingQueue<FakeProcess>()
    private val spawned = CopyOnWriteArrayList<FakeProcess>()
    private val logs = CopyOnWriteArrayList<String>()
    private val made = CopyOnWriteArrayList<ShellChild>()

    /** A shim whose `su` runs [script] (spawn index, process) on a thread of its own per child. */
    private fun shim(
        candidates: List<String> = listOf("su"),
        script: (Int, FakeProcess) -> Unit,
    ): ShellChild = ShellChild(
        ctx = null,
        log = { logs.add(it) },
        appPkg = APP,
        nowMs = { System.nanoTime() / 1_000_000 },
        healthyMs = SHELL_CHILD_HEALTHY_MS,
        readyTimeoutMs = 60_000,
        apkPath = { APK },
        suCandidates = { candidates },
        spawnProcess = { argv ->
            val process = FakeProcess(argv)
            val index = spawned.size
            spawned.add(process)
            thread(isDaemon = true, name = "fake-child-$index") { script(index, process) }
            spawns.put(process)
            process
        },
    ).also { made.add(it) }

    /** The child's happy life: READY, answer every ADOPT, exit at stdin's EOF. */
    private fun serve(process: FakeProcess) {
        process.ready()
        while (true) {
            val frame = process.nextFrame() ?: break
            if (frame.type == ShellChildFrames.ADOPT) process.reply(ShellChildFrames.ADOPT_OK, frame.id)
        }
        process.exit(0)
    }

    /** A child that never answers and exits only at stdin's EOF. */
    private fun idle(process: FakeProcess) {
        while (process.nextFrame() != null) Unit
        process.exit(0)
    }

    /** The next child the shim started, in order. */
    private fun nextSpawn(): FakeProcess = spawns.poll(10, TimeUnit.SECONDS) ?: throw AssertionError("no child started")

    @After
    fun stopAll() {
        for (child in made) child.stopSync(200)
    }

    @Test
    fun `PHONE-20 a route spawns the child, hears READY and is adopted`() {
        val nonces = CopyOnWriteArrayList<String>()
        val child = shim { _, process ->
            process.ready()
            val frame = process.nextFrame() ?: return@shim
            nonces.add(ShellChildFrames.parseAdopt(frame.payload) ?: "")
            process.reply(ShellChildFrames.ADOPT_OK, frame.id)
            idle(process)
        }
        assertEquals(RouteResult.ADOPTED, child.route(NONCE, 10_000))
        assertEquals(listOf(NONCE), nonces)
        assertEquals("ready(1, form 1)", child.stateLabel())
        assertEquals(shellChildSpawnForms("su", shellChildCommand(APK, APP))[0], spawned.single().argv)
        assertEquals("su", child.verifiedSu())
        // The nonce went over stdin only: never on the command line or in a log.
        assertFalse(spawned.single().argv.any { NONCE in it })
        assertFalse(logs.any { NONCE in it })
        assertTrue(logs.toString(), logs.any { it.contains("groups_missing=0") })
    }

    @Test
    fun `PHONE-20 a child that dies mid-adoption answers not adopted at once`() {
        val child = shim { index, process ->
            if (index == 0) {
                process.ready()
                process.nextFrame()
                process.exit(1)
            } else {
                idle(process)
            }
        }
        val started = System.nanoTime()
        assertEquals(RouteResult.NOT_ADOPTED, child.route(NONCE, 30_000))
        val tookMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("took $tookMs ms", tookMs < 10_000)
        // The death spends a restart of the form that worked.
        assertEquals(1, spawned[0].code)
        assertFalse(spawned[0].destroyed)
    }

    @Test
    fun `PHONE-20 a READY that is not the shell group is refused as wrong_uid on every form`() {
        val child = shim { _, process ->
            process.ready(gid = 0)
            idle(process)
        }
        assertEquals(RouteResult.WRONG_UID, child.route(NONCE, 30_000))
        assertEquals("failed(wrong_uid)", child.stateLabel())
        assertEquals(SHELL_CHILD_SPAWN_FORMS, spawned.size)
        assertEquals(shellChildSpawnForms("su", shellChildCommand(APK, APP)), spawned.map { it.argv })
        assertTrue(spawned.all { it.destroyed })
        assertNull(child.verifiedSu())
    }

    @Test
    fun `PHONE-20 a READY that keeps root's group is refused as wrong_uid`() {
        val child = shim { _, process ->
            process.ready(groups = listOf(0, SHELL_UID, 3003))
            idle(process)
        }
        assertEquals(RouteResult.WRONG_UID, child.route(NONCE, 30_000))
        assertEquals(SHELL_CHILD_SPAWN_FORMS, spawned.size)
        assertTrue(logs.toString(), logs.any { it.contains("ready refused reason=wrong_uid") })
    }

    @Test
    fun `PHONE-20 a child that could not build its service fails start_failed without other forms`() {
        val child = shim { _, process -> process.exit(SHELL_CHILD_START_FAILED_EXIT) }
        assertEquals(RouteResult.NOT_ADOPTED, child.route(NONCE, 30_000))
        assertEquals("failed(start_failed)", child.stateLabel())
        assertEquals(1, spawned.size)
    }

    @Test
    fun `PHONE-20 a broken first su moves to the second, trusted only once it answers READY`() {
        val beforeReady = CopyOnWriteArrayList<String?>()
        lateinit var child: ShellChild
        child = shim(listOf("su-a", "su-b")) { _, process ->
            if (process.argv[0] == "su-a") {
                process.exit(1)
            } else {
                beforeReady.add(child.verifiedSu())
                serve(process)
            }
        }
        assertEquals(RouteResult.ADOPTED, child.route(NONCE, 30_000))
        val cmd = shellChildCommand(APK, APP)
        assertEquals(
            shellChildSpawnForms("su-a", cmd) + listOf(shellChildSpawnForms("su-b", cmd)[0]),
            spawned.map { it.argv },
        )
        assertEquals("ready(1, form 5)", child.stateLabel())
        assertEquals(listOf<String?>(null), beforeReady)
        assertEquals("su-b", child.verifiedSu())

        // A restart runs the binary and the form that answered.
        repeat(5) { nextSpawn() }
        spawned[4].exit(1)
        val restarted = nextSpawn()
        assertEquals(shellChildSpawnForms("su-b", cmd)[0], restarted.argv)
        assertEquals(RouteResult.ADOPTED, child.route(NONCE, 30_000))
        assertEquals("ready(2, form 5)", child.stateLabel())
    }

    @Test
    fun `PHONE-20 a corrupt frame from a live child kills it and leaves Ready`() {
        val child = shim { index, process ->
            if (index == 0) {
                process.ready()
                process.nextFrame()
                // Garbage instead of a reply, then nothing: it never reads stdin again.
                process.corrupt()
            } else {
                idle(process)
            }
        }
        assertEquals(RouteResult.NOT_ADOPTED, child.route(NONCE, 30_000))
        val first = spawned[0]
        assertTrue(first.exitedWithin(5_000))
        assertTrue(first.destroyed)
        assertTrue(logs.toString(), logs.any { it.contains("frame stream broken") })
        // The death was heard: the machine is restarting, not Ready on a dead child.
        assertEquals(first, nextSpawn())
        assertNotNull(nextSpawn())
        assertTrue(child.stateLabel(), child.stateLabel().startsWith("restarting(2"))
    }

    @Test
    fun `PHONE-20 stop closes the child's stdin and it exits by itself`() {
        val child = shim { _, process -> serve(process) }
        assertEquals(RouteResult.ADOPTED, child.route(NONCE, 10_000))
        child.stopSync(2_000)
        val process = spawned.single()
        assertTrue(process.exitedWithin(5_000))
        assertEquals(0, process.code)
        assertFalse(process.destroyed)
        assertEquals("off", child.stateLabel())
    }

    @Test
    fun `PHONE-20 stop kills a child that ignores its stdin`() {
        val child = shim { _, process ->
            process.ready()
            val frame = process.nextFrame() ?: return@shim
            process.reply(ShellChildFrames.ADOPT_OK, frame.id)
            // Then it stops reading stdin, so its EOF never reaches it.
        }
        assertEquals(RouteResult.ADOPTED, child.route(NONCE, 10_000))
        child.stopSync(200)
        val process = spawned.single()
        assertTrue(process.exitedWithin(5_000))
        assertTrue(process.destroyed)
        assertEquals("off", child.stateLabel())
    }

    private companion object {
        const val APP = "app.contigua"
        const val APK = "/data/app/base.apk"
        const val NONCE = "0123456789abcdef0123456789abcdef"
    }
}
