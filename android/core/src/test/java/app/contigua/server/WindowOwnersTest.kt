package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [WIN-32], [WIN-92], [WIN-94] which window an open becomes, over every Mac's windows. */
class WindowOwnersTest {

    private fun window(mac: String, stream: Int, pkg: String?) = MacWindow(mac, stream, 100 + stream, pkg, taskId = stream)

    private fun ask(
        pkg: String?, mac: String = "A", stream: Int = 9, multi: Boolean = false, newInstance: Boolean = false, take: Boolean = true,
    ) = OpenAsk(mac, stream, pkg, multi, newInstance, take)

    private val chatOnB = window("B", 1, "chat")

    @Test
    fun `WIN-92 an app that runs once comes from the Mac that has it`() {
        assertEquals(OpenPlan.Take(chatOnB), WindowOwners.plan(listOf(chatOnB), ask("chat")))
        assertEquals("asking for a second one changes nothing", OpenPlan.Take(chatOnB),
            WindowOwners.plan(listOf(chatOnB), ask("chat", newInstance = true)))
    }

    /** The task moves, so a phone at its limit has room for it. */
    @Test
    fun `WIN-92 taking an app at the limit is no fifth window`() {
        val full = listOf(chatOnB, window("B", 2, "mail"), window("A", 1, "maps"), window("A", 2, "notes"))
        assertEquals(OpenPlan.Take(chatOnB), WindowOwners.plan(full, ask("chat")))
        assertEquals(OpenPlan.TooMany, WindowOwners.plan(full, ask("clock")))
    }

    @Test
    fun `WIN-94 without a person's act the app stays where it is`() {
        assertEquals(OpenPlan.InUse(chatOnB), WindowOwners.plan(listOf(chatOnB), ask("chat", take = false)))
        assertEquals(OpenPlan.Open(false), WindowOwners.plan(listOf(chatOnB), ask("mail", take = false)))
    }

    @Test
    fun `WIN-92 an app that runs twice opens on both`() {
        assertEquals(OpenPlan.Open(newInstance = true), WindowOwners.plan(listOf(chatOnB), ask("chat", multi = true)))
        assertEquals(OpenPlan.Open(newInstance = true),
            WindowOwners.plan(listOf(chatOnB), ask("chat", multi = true, take = false)))
        assertEquals("its own second window is Android's business", OpenPlan.Open(newInstance = false),
            WindowOwners.plan(listOf(window("A", 1, "chat")), ask("chat", multi = true)))
    }

    @Test
    fun `WIN-32 the limit is the phone's, a window reopened under its number is itself`() {
        val full = listOf(window("A", 1, "a"), window("A", 2, "b"), window("B", 1, "c"), window("B", 2, "d"))
        assertEquals(OpenPlan.TooMany, WindowOwners.plan(full, ask("e")))
        assertEquals(OpenPlan.Open(false), WindowOwners.plan(full, ask("e", stream = 2)))
        assertEquals("B's window 1 is not A's", OpenPlan.TooMany, WindowOwners.plan(full, ask("e", mac = "C", stream = 1)))
        assertEquals(OpenPlan.Open(false), WindowOwners.plan(full.drop(1), ask("e")))
    }

    @Test
    fun `WIN-92 a task is another Mac's by its id, by its display, or while that Mac opens its app`() {
        val open = listOf(MacWindow("A", 1, displayId = 5, pkg = "chat", taskId = 50),
            MacWindow("B", 1, displayId = 6, pkg = "notes", taskId = 60))
        fun anothers(windows: List<MacWindow<String>>, taskId: Int, displayId: Int?, pkg: String) =
            WindowOwners.isAnothers(windows, "A", taskId, displayId, pkg)
        assertTrue(anothers(open, 60, null, "notes"))
        assertTrue(anothers(open, 61, 6, "notes"))
        assertFalse("a new one on the phone's own screen", anothers(open, 61, 0, "notes"))
        assertFalse("A's own", anothers(open, 50, 5, "chat"))
        val opening = open + MacWindow("B", 2, displayId = -1, pkg = "chat", taskId = 0)
        assertTrue("B opens this app right now", anothers(opening, 70, null, "chat"))
        assertFalse(anothers(opening, 70, null, "music"))
        assertTrue("B opens a link: it may be any app", anothers(open + MacWindow("B", 2, 7, null, 0), 70, null, "music"))
    }

    @Test
    fun `WIN-92 a link whose app is not known takes nothing`() {
        assertEquals(OpenPlan.Open(false), WindowOwners.plan(listOf(chatOnB, window("B", 2, null)), ask(null)))
    }
}
