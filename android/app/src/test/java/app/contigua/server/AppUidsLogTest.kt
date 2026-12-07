package app.contigua.server

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * R-PRIV-1: a package the audio follow rules cannot map to a UID is logged as
 * a miss, never by name (#419).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [35])
class AppUidsLogTest {

    private val ctx: Context = ApplicationProvider.getApplicationContext()
    private val logs = ArrayList<String>()
    private val absentPkg = "com.test.logabsent"

    @Test
    fun aPackageWithNoUidIsLoggedWithoutItsName() {
        val uids = AppUids(ctx) { logs.add(it) }

        assertNull(uids.uidOf(absentPkg))

        assertFalse("log carried $absentPkg", logs.joinToString("\n").contains(absentPkg))
        assertEquals(listOf("audio: no uid"), logs)
    }
}
