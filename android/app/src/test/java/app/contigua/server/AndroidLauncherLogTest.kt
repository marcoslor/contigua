package app.contigua.server

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import android.graphics.Canvas
import android.graphics.drawable.AdaptiveIconDrawable
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/**
 * R-PRIV-1: the launcher's log lines carry counts, never installed package
 * names or labels. `list()` writes `apps: N, multi=M` and `apps: browsers=B`; the
 * multi-instance apps are counted, not named. A launch with no launcher
 * activity and a failed icon or layer render say so without the package, and
 * with the exception's class rather than its message, which names it (#419).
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
    private val absentPkg = "com.test.logabsent"
    private val launcher = AndroidLauncher(
        ctx,
        log = { logs.add(it) },
        // Only the multi app claims the property; Robolectric cannot answer it.
        multiProperty = { ai -> ai.packageName == multiPkg },
        // The shadow only stores the test's drawables here (DECK-36 checks the real source).
        appIcon = { pkg -> ctx.packageManager.getApplicationIcon(pkg) },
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

    @Test
    fun aLaunchWithNoLauncherActivityLogsWithoutThePackageName() {
        assertFalse(launcher.launch(displayId = 1, pkg = absentPkg, activity = null, newInstance = false))

        assertNoPackage(absentPkg)
        assertEquals(listOf("no launcher activity"), logs)
    }

    @Test
    fun aFailedIconLogsTheErrorClassAndNeverThePackageName() {
        Shadows.shadowOf(ctx.packageManager).setApplicationIcon(absentPkg, throwingDrawable(absentPkg))
        assertNull(launcher.iconPng(absentPkg, null))

        assertNoPackage(absentPkg)
        assertEquals(listOf("icon failed: IllegalStateException"), logs)
    }

    @Test
    fun failedIconLayersLogTheErrorClassAndNeverThePackageName() {
        val broken = throwingDrawable(absentPkg)
        Shadows.shadowOf(ctx.packageManager).setApplicationIcon(absentPkg, AdaptiveIconDrawable(broken, broken))
        assertNull(launcher.iconLayers(absentPkg, null))

        assertNoPackage(absentPkg)
        assertEquals(listOf("layers failed: IllegalStateException"), logs)
    }

    private fun throwingDrawable(pkg: String): Drawable = object : ColorDrawable() {
        override fun draw(canvas: Canvas) {
            throw IllegalStateException("icon broken for $pkg")
        }
    }

    private fun assertNoPackage(pkg: String) {
        val written = logs.joinToString("\n")
        assertFalse("log carried $pkg", written.contains(pkg))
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
