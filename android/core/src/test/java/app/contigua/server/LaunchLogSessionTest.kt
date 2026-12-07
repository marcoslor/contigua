package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * R-PRIV-1 (#419): a launch the platform refuses is logged with its display
 * id, never with the package the Mac asked for.
 */
class LaunchLogSessionTest : SessionFixture() {

    private val logs = CopyOnWriteArrayList<String>()
    private val pkg = "com.test.loglaunch"

    @Test
    fun aRefusedLaunchIsLoggedWithoutThePackageName() {
        connect(log = { logs.add(it) })
        platform.launchResult = false

        open(stream = 6, pkg = pkg)
        assertEquals("launch_failed", readUntil("error")["code"])

        assertFalse("log carried $pkg", logs.joinToString("\n").contains(pkg))
        assertTrue(logs.toString(), logs.any { it.matches(Regex("launch failed on display \\d+")) })
    }
}
