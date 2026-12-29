package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** One phone clipboard heard by several Macs' sessions (#558). */
class SharedClipboardTest {

    private val platform = FakePlatform()
    private val shared = SharedClipboard(platform)
    private val heard = ArrayList<String>()

    @Test
    fun everySessionHearsOneCopy() {
        shared.listen { heard.add("a") }
        shared.listen { heard.add("b") }
        platform.changeClip("copied")
        assertEquals(listOf("a", "b"), heard)
        assertEquals("the phone has more than one listener", 1, platform.clipListenCalls.get())
    }

    @Test
    fun oneSessionsStopLeavesTheOtherListening() {
        val a = shared.listen { heard.add("a") }
        val b = shared.listen { heard.add("b") }
        shared.stop(a)
        platform.changeClip("copied")
        assertEquals(listOf("b"), heard)

        shared.stop(b)
        assertFalse("the last stop left the phone's listener", platform.clipListening)
    }

    @Test
    fun aLateOrRepeatedStopSilencesNobody() {
        val a = shared.listen { heard.add("a") }
        shared.stop(a)
        shared.listen { heard.add("b") }
        shared.stop(a)
        shared.stop(null)
        platform.changeClip("copied")
        assertEquals(listOf("b"), heard)
        assertTrue(platform.clipListening)
    }

    @Test
    fun aSessionThatFailsDoesNotKeepTheCopyFromTheNext() {
        shared.listen { error("gone") }
        shared.listen { heard.add("b") }
        platform.changeClip("copied")
        assertEquals(listOf("b"), heard)
    }
}
