package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * WIN-83 on a real session: `task.release` moves the stream's task to the
 * phone's display 0 and closes the stream as `moved_to_phone`; a refusal
 * answers `cannot_return` and the window stays open. The phone stays locked:
 * no key, no wake and no panel request ever goes out for a release.
 */
class TaskReleaseSessionTest : SessionFixture() {

    private val reader = "com.example.reader"
    private val lines = CopyOnWriteArrayList<String>()

    /** Opens app stream 1; FixedPresence names its task 7. */
    private fun openApp(mover: TaskMove?) {
        connect(taskMove = mover, taskPresence = FixedPresence(hasTask = true, taskId = 7),
                log = { lines.add(it) })
        open(1, reader)
        val opened = readUntil("window.opened")
        assertEquals(7, opened.intValue("taskId"))
    }

    private fun release(stream: Int = 1) {
        send(mapOf("t" to "task.release", "stream" to stream))
    }

    /** What would wake, unlock or press anything on the phone, as one count. */
    private fun lockTouches(): Int =
        platform.keys.size + platform.wakeCalls.size + platform.panelRequests.size +
            platform.mirrorPanelOffs.size + platform.launches.size

    @Test
    fun `WIN-83 a release moves the task to display 0 and closes as moved_to_phone`() {
        val mover = FakeTaskMove().apply { moveResult = true }
        openApp(mover)

        release()
        val closed = readUntil("window.closed")

        assertEquals(1, closed.intValue("stream"))
        assertEquals("moved_to_phone", closed["reason"])
        assertEquals(listOf(7 to 0), mover.moves.toList())
        assertTrue("the stream's display is released", platform.closes.contains(1))
        assertTrue("the person's task is never removed", mover.removes.isEmpty())
    }

    @Test
    fun `WIN-83 a refused move answers cannot_return and keeps the stream`() {
        val mover = FakeTaskMove().apply { moveResult = false }
        openApp(mover)

        release()
        val error = readUntil("error")

        assertEquals("cannot_return", error["code"])
        assertEquals(1, error.intValue("stream"))
        assertEquals(listOf(7 to 0), mover.moves.toList())
        assertFalse("the window stays open", platform.closes.contains(1))
        // Still a live stream: the Mac's own close is answered as requested.
        send(mapOf("t" to "window.close", "stream" to 1))
        assertEquals("requested", readUntil("window.closed")["reason"])
    }

    @Test
    fun `WIN-83 a phone without a task mover answers cannot_return`() {
        openApp(null)

        release()
        val error = readUntil("error")

        assertEquals("cannot_return", error["code"])
        assertFalse(platform.closes.contains(1))
    }

    @Test
    fun `WIN-83 the Phone Mirror answers cannot_return and nothing moves`() {
        val mover = FakeTaskMove().apply { moveResult = true }
        connect(taskMove = mover, taskPresence = FixedPresence(hasTask = true, taskId = 7))
        open(2, "", phone = true)
        readUntil("window.opened")

        release(stream = 2)
        val error = readUntil("error")

        assertEquals("cannot_return", error["code"])
        assertEquals(2, error.intValue("stream"))
        assertTrue(mover.moves.isEmpty())
        assertFalse(platform.closes.contains(2))
    }

    @Test
    fun `WIN-83 an unknown stream answers no_stream and nothing moves`() {
        val mover = FakeTaskMove().apply { moveResult = true }
        openApp(mover)

        release(stream = 9)
        val error = readUntil("error")

        assertEquals("no_stream", error["code"])
        assertEquals(9, error.intValue("stream"))
        assertTrue(mover.moves.isEmpty())
        assertFalse(platform.closes.contains(1))
    }

    @Test
    fun `WIN-83 a release on a locked phone never wakes unlocks or presses a key`() {
        val mover = FakeTaskMove().apply { moveResult = true }
        openApp(mover)
        platform.deviceState = platform.deviceState.copy(locked = true)
        val before = lockTouches()

        release()
        readUntil("window.closed")

        assertEquals("no key, wake, panel or launch for a release", before, lockTouches())
    }

    @Test
    fun `WIN-83 a refused release never wakes unlocks or presses a key either`() {
        openApp(FakeTaskMove().apply { moveResult = false })
        platform.deviceState = platform.deviceState.copy(locked = true)
        val before = lockTouches()

        release()
        readUntil("error")

        assertEquals(before, lockTouches())
    }

    @Test
    fun `WIN-83 the release log names ids and closed tokens only`() {
        openApp(FakeTaskMove().apply { moveResult = true })

        release()
        readUntil("window.closed")

        val released = lines.filter { it.startsWith("release:") }
        assertEquals(listOf("release: stream=1 task=7 outcome=moved_to_phone"), released)
        assertTrue(lines.none { it.contains(reader) && it.startsWith("release") })
    }
}
