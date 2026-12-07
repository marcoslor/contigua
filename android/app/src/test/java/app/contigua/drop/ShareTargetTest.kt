package app.contigua.drop

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * SHARE-17's aimed share: the send goes to the window's package when it
 * resolves, and every log line carries the outcome, the count and the type,
 * never the target package (R-PRIV-1, #419).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [35])
class ShareTargetTest {

    private val target = "com.test.logtarget"
    private val logs = ArrayList<String>()
    private val started = ArrayList<Intent>()
    private val send = Intent(Intent.ACTION_SEND).setType("image/png")

    @Test
    fun aResolvingTargetIsStartedAndLoggedWithoutItsPackage() {
        val ok = ShareTarget.offer(send, target, 1, "image/png", resolves = { true }, start = { started.add(it) }, log = { logs.add(it) })

        assertTrue(ok)
        assertEquals(target, started.single().`package`)
        assertNoTarget()
        assertEquals(listOf("share: target resolves=true", "share offered for 1 file(s) to the target (image/png)"), logs)
    }

    @Test
    fun aTargetThatDoesNotResolveFallsBackAndIsLoggedWithoutItsPackage() {
        val ok = ShareTarget.offer(send, target, 2, "*/*", resolves = { false }, start = { started.add(it) }, log = { logs.add(it) })

        assertFalse(ok)
        assertTrue(started.isEmpty())
        assertNoTarget()
        assertEquals(listOf("share: target resolves=false"), logs)
    }

    @Test
    fun aTargetThatRefusesToStartIsLoggedWithTheErrorClassOnly() {
        val ok = ShareTarget.offer(
            send, target, 1, "image/png",
            resolves = { true },
            start = { throw SecurityException("Permission Denial: starting $target") },
            log = { logs.add(it) },
        )

        assertFalse(ok)
        assertNoTarget()
        assertEquals(listOf("share: target resolves=true", "share: target did not start: SecurityException"), logs)
    }

    private fun assertNoTarget() {
        assertFalse("log carried $target", logs.joinToString("\n").contains(target))
    }
}
