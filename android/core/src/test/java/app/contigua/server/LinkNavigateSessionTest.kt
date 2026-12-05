package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * MCP-114: `link.navigate` (docs/PROTOCOL.md "Links") starts a link on the
 * display an open stream already has. It creates no display, touches no
 * encoder, answers in its own reply, and never logs the URL.
 */
class LinkNavigateSessionTest : SessionFixture() {

    private val logs = CopyOnWriteArrayList<String>()

    private fun openWindow(stream: Int): Int {
        connect(log = { logs.add(it) })
        open(stream, "com.example.reader")
        readUntil("window.opened")
        return platform.opens.single { it.stream == stream }.displayId
    }

    private fun navigate(stream: Int, seq: Int, url: Any?): Map<String, Any?> {
        send(mapOf("t" to "link.navigate", "stream" to stream, "seq" to seq, "url" to url))
        return readUntil("link.navigate")
    }

    @Test
    fun testNavigateViewsTheLinkOnTheStreamsDisplay() { // [MCP-114]
        val displayId = openWindow(4)
        val opens = platform.opens.size
        val reply = navigate(4, 7, " https://example.com/item?id=42 ")
        assertEquals(4L, reply["stream"])
        assertEquals(7L, reply["seq"])
        assertEquals(true, reply["ok"])
        assertFalse(reply.containsKey("code"))
        assertEquals(listOf(FakePlatform.ViewCall(displayId, "https://example.com/item?id=42")), platform.views.toList())
        assertEquals("no new display", opens, platform.opens.size)
        assertTrue("no window closed", platform.closes.isEmpty())
        assertEquals("no relaunch", 1, platform.launches.size)
    }

    @Test
    fun testNavigateRefusesADisallowedUrl() { // [MCP-114]
        openWindow(4)
        for ((i, url) in listOf("intent://x#Intent;end", "file:///sdcard/x", "javascript:alert(1)", "https://a b", "", 7).withIndex()) {
            val reply = navigate(4, i + 1, url)
            assertEquals(false, reply["ok"])
            assertEquals("bad_url", reply["code"])
            assertEquals((i + 1).toLong(), reply["seq"])
        }
        assertTrue(platform.views.isEmpty())
    }

    @Test
    fun testNavigateOnAnUnknownStreamIsNoWindow() { // [MCP-114]
        openWindow(4)
        val reply = navigate(9, 3, "https://example.com")
        assertEquals(9L, reply["stream"])
        assertEquals(false, reply["ok"])
        assertEquals("no_window", reply["code"])
        assertTrue(platform.views.isEmpty())
        // A closed window is gone too.
        send(mapOf("t" to "window.close", "stream" to 4))
        await { platform.closes.contains(4) }
        assertEquals("no_window", navigate(4, 4, "https://example.com")["code"])
        assertTrue(platform.views.isEmpty())
    }

    @Test
    fun testNavigateWithNoHandlerIsLaunchFailed() { // [MCP-114]
        openWindow(4)
        platform.launchResult = false
        val reply = navigate(4, 5, "geo:0,0?q=Lisbon")
        assertEquals(false, reply["ok"])
        assertEquals("launch_failed", reply["code"])
        assertEquals(1, platform.views.size)
        // The window stays open: the next message is still answered for it.
        platform.launchResult = true
        assertEquals(true, navigate(4, 6, "geo:0,0?q=Porto")["ok"])
    }

    @Test
    fun testAViewThatThrowsIsFailed() { // [MCP-114]
        openWindow(4)
        platform.viewThrows = true
        val reply = navigate(4, 8, "tel:+15550100")
        assertEquals(false, reply["ok"])
        assertEquals("failed", reply["code"])
        send(mapOf("t" to "ping", "ts" to 3))
        assertEquals(3L, readUntil("pong")["ts"])
    }

    @Test
    fun testTheLogNeverCarriesTheUrl() { // [MCP-114]
        openWindow(4)
        navigate(4, 1, "https://secret.example.com/private-path?token=abc123")
        navigate(4, 2, "javascript:secret-token-xyz")
        navigate(5, 3, "mailto:someone@secret.example.com")
        val lines = logs.filter { it.contains("link.navigate") }
        assertEquals(lines.toString(), 3, lines.size)
        for (line in logs) {
            assertFalse(line, line.contains("secret"))
            assertFalse(line, line.contains("abc123"))
            assertFalse(line, line.contains("someone"))
        }
    }
}
