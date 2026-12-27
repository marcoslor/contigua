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
 * takes one, and every log line carries the outcome, the count and the type,
 * never the target package (R-PRIV-1, #419).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [35])
class ShareTargetTest {

    private val target = "com.test.logtarget"
    private val logs = ArrayList<String>()
    private val started = ArrayList<Intent>()
    private val chosen = ArrayList<Intent>()
    private val send = Intent(Intent.ACTION_SEND).setType("image/png")

    @Test
    fun aResolvingTargetIsStartedAndLoggedWithoutItsPackage() {
        val ok = ShareTarget.offer(send, target, null, 1, "image/png", choices = { 1 }, start = { started.add(it) }, choose = { chosen.add(it) }, log = { logs.add(it) })

        assertTrue(ok)
        assertEquals(target, started.single().`package`)
        assertTrue(chosen.isEmpty())
        assertNoTarget()
        assertEquals(listOf("share: target choices=1", "share offered for 1 file(s) to the target (image/png)"), logs)
    }

    /** [SHARE-28] A chat goes with the screen it belongs to, and with nothing else. */
    @Test
    fun SHARE_28_aChatIsNamedToItsScreenOnly() {
        for (way in listOf("$target/$target.Picker", null)) {
            ShareTarget.offer(send, target, way, 1, "image/png", choices = { 1 }, start = { started.add(it) }, choose = { chosen.add(it) }, log = { logs.add(it) }, shortcut = "ana")
        }
        assertEquals(listOf("ana", null), started.map { it.getStringExtra(Intent.EXTRA_SHORTCUT_ID) })
        assertTrue(logs.none { it.contains("ana") })
    }

    @Test
    fun aTargetThatDoesNotResolveFallsBackAndIsLoggedWithoutItsPackage() {
        val ok = ShareTarget.offer(send, target, null, 2, "*/*", choices = { 0 }, start = { started.add(it) }, choose = { chosen.add(it) }, log = { logs.add(it) })

        assertFalse(ok)
        assertTrue(started.isEmpty())
        assertNoTarget()
        assertEquals(listOf("share: target choices=0"), logs)
    }

    @Test
    fun aTargetThatRefusesToStartIsLoggedWithTheErrorClassOnly() {
        val ok = ShareTarget.offer(
            send, target, null, 1, "image/png",
            choices = { 1 },
            start = { throw SecurityException("Permission Denial: starting $target") },
            choose = { chosen.add(it) },
            log = { logs.add(it) },
        )

        assertFalse(ok)
        assertNoTarget()
        assertEquals(listOf("share: target choices=1", "share: target did not start: SecurityException"), logs)
    }

    /** [SHARE-17] Several share screens are a choice among that app's own. */
    @Test
    fun aTargetWithSeveralShareScreensAsksWhichOne() {
        val ok = ShareTarget.offer(send, target, null, 1, "image/png", choices = { 3 }, start = { started.add(it) }, choose = { chosen.add(it) }, log = { logs.add(it) })

        assertTrue(ok)
        assertTrue(started.isEmpty())
        assertEquals(target, chosen.single().`package`)
        assertNoTarget()
    }

    /** [SHARE-27] A screen picked on the Mac opens with no second question. */
    @Test
    fun aScreenPickedOnTheMacIsStartedAtOnce() {
        val way = "$target/$target.Story"
        val ok = ShareTarget.offer(send, target, way, 1, "image/png", choices = { 3 }, start = { started.add(it) }, choose = { chosen.add(it) }, log = { logs.add(it) })

        assertTrue(ok)
        assertTrue(chosen.isEmpty())
        assertEquals("$target.Story", started.single().component?.className)
        assertNoTarget()
    }

    private fun assertNoTarget() {
        assertFalse("log carried $target", logs.joinToString("\n").contains(target))
    }
}
