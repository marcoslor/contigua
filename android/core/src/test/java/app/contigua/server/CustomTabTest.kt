package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #443: a browser's Custom Tab sits on top of a non-browser app's task — the
 * task's root (its app, WIN-28) stays the host, its top activity is the
 * browser's. `task.front` and `window.title` carry `browser` from either
 * package, while `pkg` stays the task's own app.
 */
class CustomTabTest : SessionFixture() {

    private val browser = "org.example.browser"
    private val isBrowser: (String) -> Boolean = { it == browser }

    private class Tasks(@Volatile var list: List<SystemTask>?) : TaskMove {
        override fun tasks(): List<SystemTask>? = list
        override fun move(taskId: Int, displayId: Int): Boolean = false
    }

    private fun front(seq: Int): Map<String, Any?> {
        send(mapOf("t" to "task.front", "seq" to seq))
        return readUntil("task.front")
    }

    /** [PANEL-30] a Custom Tab in front of a non-browser host app says `browser: true`; the host's own top does not. */
    @Test
    fun taskFrontCarriesBrowserForACustomTab() {
        val tasks = Tasks(listOf(SystemTask(7, "org.example.social", null, 0, false, false, topPkg = browser)))
        connect(taskMove = tasks, isBrowserPackage = isBrowser)
        val tab = front(1)
        assertEquals("org.example.social", tab["pkg"])
        assertEquals(true, tab["browser"])

        // Back in the host app: no `browser` at all.
        tasks.list = listOf(SystemTask(7, "org.example.social", null, 0, false, false, topPkg = "org.example.social"))
        val host = front(2)
        assertEquals("org.example.social", host["pkg"])
        assertFalse(host.containsKey("browser"))
    }

    /** [PANEL-30] a browser's own task says `browser: true` whatever its top activity. */
    @Test
    fun taskFrontCarriesBrowserForABrowserApp() {
        val tasks = Tasks(listOf(SystemTask(7, browser, null, 0, false, false)))
        connect(taskMove = tasks, isBrowserPackage = isBrowser)
        assertEquals(true, front(1)["browser"])
    }

    @Volatile private var top: TopTask? = null

    /** [WIN-84] a stream's `window.title` follows a Custom Tab opening and closing at once, `pkg` unchanged. */
    @Test
    fun windowTitleFollowsACustomTab() {
        top = TopTask("org.example.social", "Social", taskId = 11, taskLabel = "Feed")
        connect(titleObserver = { top }, isBrowserPackage = isBrowser)
        open(1, "org.example.social")
        readUntil("window.opened")
        val first = readUntil("window.title")
        assertEquals("org.example.social", first["pkg"])
        assertEquals(false, first["browser"])

        // The tab opens inside the second the throttle holds a title-only
        // change: the capsule must not wait for it.
        top = TopTask("org.example.social", "Social", taskId = 11, taskLabel = "Feed", topPkg = browser)
        val tab = readUntil("window.title")
        assertEquals("org.example.social", tab["pkg"])
        assertEquals("Social", tab["label"])
        assertEquals(true, tab["browser"])

        top = TopTask("org.example.social", "Social", taskId = 11, taskLabel = "Feed", topPkg = "org.example.social")
        val back = readUntil("window.title")
        assertEquals("org.example.social", back["pkg"])
        assertEquals(false, back["browser"])
        assertTrue("an unchanged top sends nothing more", expectNoJsonWithin(1_300))
    }
}
