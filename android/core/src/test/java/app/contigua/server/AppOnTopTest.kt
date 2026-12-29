package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** WIN-91 (#157): another app's screen inside the window's own task is named, never taken for the window's app. */
class AppOnTopTest : SessionFixture() {

    private val shop = "org.example.shop"
    @Volatile private var top: TopTask? = null

    private fun on(pkg: String?) {
        top = TopTask(shop, "Shop", taskId = 11, taskLabel = "Basket", topPkg = pkg)
    }

    private fun start() {
        on(shop)
        connect(titleObserver = { top })
        platform.apps = listOf(
            AppEntry(shop, "Shop", "$shop/.Main", multi = false),
            AppEntry("org.example.files", "Files", "org.example.files/.Main", multi = false),
        )
        open(1, shop)
        readUntil("window.opened")
        assertFalse("nothing is on top", readUntil("window.title").containsKey("over"))
    }

    @Test
    fun `WIN-91 a file picker on the app's task is named at once and leaves at once`() {
        start()
        on("org.example.files")
        val picking = readUntil("window.title")
        assertEquals("Files", picking["over"])
        assertEquals("the window's app stays", shop, picking["pkg"])
        assertEquals("Basket", picking["title"])

        on(shop)
        assertFalse(readUntil("window.title").containsKey("over"))
        assertTrue("an unchanged top sends nothing more", expectNoJsonWithin(1_300))
    }

    @Test
    fun `WIN-91 a system dialog is nobody's name`() {
        start()
        on("com.android.permissioncontroller")
        assertTrue("a permission dialog is no app on top", expectNoJsonWithin(1_300))
    }
}
