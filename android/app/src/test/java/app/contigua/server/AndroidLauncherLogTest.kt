package app.contigua.server

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/**
 * R-PRIV-1: the launcher's log lines carry counts, never installed package
 * names or labels. `list()` writes `apps: N, multi=M` and `apps: browsers=B`; the
 * multi-instance apps are counted, not named.
 *
 * SDK 35 so the real `PROPERTY_SUPPORTS_MULTI_INSTANCE_SYSTEM_UI` path runs
 * (the property exists from API 35).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [35])
class AndroidLauncherLogTest {

    private val ctx: Context = ApplicationProvider.getApplicationContext()
    private val logs = ArrayList<String>()
    private val multiPkg = "com.test.logmulti"
    private val singlePkg = "com.test.logsingle"
    private val otherPkg = "com.test.logother"
    private val launcher = AndroidLauncher(
        ctx,
        log = { logs.add(it) },
        // Only the multi app claims the property; Robolectric cannot answer it.
        multiProperty = { ai -> ai.packageName == multiPkg },
    )

    @Test
    fun listLogsCountsOfMultiInstanceAppsAndNeverTheirPackageNames() {
        installLauncher(multiPkg, "Multi Label", ActivityInfo.LAUNCH_MULTIPLE)
        installLauncher(singlePkg, "Single Label", ActivityInfo.LAUNCH_SINGLE_TASK)
        installLauncher(otherPkg, "Other Label", ActivityInfo.LAUNCH_SINGLE_TASK)

        val apps = launcher.list()

        assertEquals(3, apps.size)
        assertEquals(1, apps.count { it.multi })
        val written = logs.joinToString("\n")
        for (text in listOf(multiPkg, singlePkg, otherPkg, "Multi Label", "Single Label", "Other Label")) {
            assertFalse("log carried $text", written.contains(text))
        }
        assertEquals(listOf("apps: 3, multi=1", "apps: browsers=0"), logs)
    }

    private fun installLauncher(pkg: String, label: String, launchMode: Int) {
        val activity = ActivityInfo().apply {
            packageName = pkg
            name = "$pkg.Main"
            applicationInfo = ApplicationInfo().apply { packageName = pkg }
            nonLocalizedLabel = label
            this.launchMode = launchMode
            exported = true
        }
        val shadow = Shadows.shadowOf(ctx.packageManager)
        shadow.addOrUpdateActivity(activity)
        shadow.addIntentFilterForActivity(
            ComponentName(pkg, activity.name),
            IntentFilter(Intent.ACTION_MAIN).apply { addCategory(Intent.CATEGORY_LAUNCHER) },
        )
    }
}
