package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** `ui.scroll`'s rule (docs/PROTOCOL.md "UI tree" item 11, MCP-118), every branch. */
class UiScrollTest {

    private class FakeTarget(
        val exists: Boolean = true,
        val scrollable: Boolean = true,
        val offered: Set<String> = setOf(UiScroll.FORWARD, UiScroll.BACKWARD, UiScroll.SHOW),
        val result: Boolean = true,
    ) : UiScroll.Target {
        val performed = mutableListOf<String>()
        override fun refresh() = exists
        override fun scrollable() = scrollable
        override fun offers(action: String) = action in offered
        override fun perform(action: String): Boolean {
            performed += action
            return result
        }
    }

    @Test
    fun testForwardAndBackwardPerformTheirAction() { // [MCP-118]
        for (action in listOf(UiScroll.FORWARD, UiScroll.BACKWARD)) {
            val target = FakeTarget()
            assertEquals(UiScroll.Outcome.Done(moved = true, performed = true), UiScroll.scroll(target, action))
            assertEquals(listOf(action), target.performed)
        }
    }

    @Test
    fun testAListedActionThePlatformRefusesDidNotMove() { // [MCP-118]
        val target = FakeTarget(result = false)
        assertEquals(UiScroll.Outcome.Done(moved = false, performed = true), UiScroll.scroll(target, UiScroll.FORWARD))
    }

    @Test
    fun testAScrollableAtItsEndDidNotMoveAndPerformsNothing() { // [MCP-118]
        // A list at its end lists no ACTION_SCROLL_FORWARD: that is the end, not "unsupported".
        val target = FakeTarget(offered = setOf(UiScroll.BACKWARD))
        assertEquals(UiScroll.Outcome.Done(moved = false, performed = false), UiScroll.scroll(target, UiScroll.FORWARD))
        assertTrue(target.performed.isEmpty())
    }

    @Test
    fun testANodeThatDoesNotScrollIsNotSupported() { // [MCP-118]
        val target = FakeTarget(scrollable = false, offered = emptySet())
        val outcome = UiScroll.scroll(target, UiScroll.BACKWARD)
        assertEquals(UiScroll.NOT_SUPPORTED, (outcome as UiScroll.Outcome.Refused).code)
        assertTrue(target.performed.isEmpty())
    }

    @Test
    fun testShowPerformsShowOnScreen() { // [MCP-118]
        val target = FakeTarget(scrollable = false, offered = setOf(UiScroll.SHOW))
        assertEquals(UiScroll.Outcome.Done(moved = true, performed = true), UiScroll.scroll(target, UiScroll.SHOW))
        assertEquals(listOf(UiScroll.SHOW), target.performed)
        val still = FakeTarget(scrollable = false, offered = setOf(UiScroll.SHOW), result = false)
        assertEquals(UiScroll.Outcome.Done(moved = false, performed = true), UiScroll.scroll(still, UiScroll.SHOW))
    }

    @Test
    fun testShowOnANodeWithoutTheActionIsNotSupportedEvenWhenScrollable() { // [MCP-118]
        val target = FakeTarget(scrollable = true, offered = setOf(UiScroll.FORWARD))
        val outcome = UiScroll.scroll(target, UiScroll.SHOW)
        assertEquals(UiScroll.NOT_SUPPORTED, (outcome as UiScroll.Outcome.Refused).code)
        assertTrue(target.performed.isEmpty())
    }

    @Test
    fun testAMissingOrRefreshFailedNodeIsGone() { // [MCP-118]
        assertEquals(UiScroll.GONE, (UiScroll.scroll(null, UiScroll.FORWARD) as UiScroll.Outcome.Refused).code)
        val target = FakeTarget(exists = false)
        assertEquals(UiScroll.GONE, (UiScroll.scroll(target, UiScroll.FORWARD) as UiScroll.Outcome.Refused).code)
        assertTrue(target.performed.isEmpty())
    }

    @Test
    fun testAnUnknownActionIsNotSupported() { // [MCP-118]
        for (action in listOf("sideways", null)) {
            val target = FakeTarget()
            assertEquals(UiScroll.NOT_SUPPORTED, (UiScroll.scroll(target, action) as UiScroll.Outcome.Refused).code)
            assertTrue(target.performed.isEmpty())
        }
    }

    @Test
    fun testTheReplyBodies() { // [MCP-118]
        assertEquals(linkedMapOf<String, Any?>("ok" to true, "moved" to false),
            UiScroll.reply(UiScroll.Outcome.Done(moved = false, performed = false)))
        val refused = UiScroll.reply(UiScroll.Outcome.Refused(UiScroll.GONE, "gone"))
        assertEquals(false, refused["ok"])
        assertEquals("gone", refused["code"])
        assertEquals("gone", refused["message"])
    }
}
