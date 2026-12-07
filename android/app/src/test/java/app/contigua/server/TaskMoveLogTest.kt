package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * R-PRIV-1, WIN-83: the task list's log lines carry counts, task ids, display
 * ids and closed flags, never the packages of the home surface or of the
 * running tasks (#419).
 */
class TaskMoveLogTest {

    private val homePkg = "com.test.loghome"
    private val appPkg = "com.test.logapp"

    @Test
    fun theHomeLineCountsTheHomePackagesAndNeverNamesThem() {
        val line = TaskMoveLog.home(setOf(homePkg))

        assertFalse("log carried $homePkg", line.contains(homePkg))
        assertEquals("home packages: 1", line)
    }

    @Test
    fun thePoolLineCarriesTaskAndDisplayIdsAndNeverThePackages() {
        val tasks = listOf(
            SystemTask(taskId = 7, pkg = appPkg, activity = "$appPkg.Main", displayId = 3, isHome = false, isSystemUi = false, topPkg = appPkg),
            SystemTask(taskId = 2, pkg = homePkg, activity = null, displayId = 0, isHome = true, isSystemUi = false),
            SystemTask(taskId = 5, pkg = "com.android.systemui", activity = null, displayId = 0, isHome = false, isSystemUi = true),
        )

        val line = TaskMoveLog.pool(tasks)

        for (pkg in listOf(appPkg, homePkg, "com.android.systemui")) {
            assertFalse("log carried $pkg", line.contains(pkg))
        }
        assertEquals("picked pool: 3: #7@d3, #2@d0(home), #5@d0(sysui)", line)
    }
}
