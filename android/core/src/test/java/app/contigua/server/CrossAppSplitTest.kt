package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [WIN-89] which arriving app may leave a window, and the probe's reads. */
class CrossAppSplitTest {

    private val chrome = "com.android.chrome"
    private val youtube = "com.google.android.youtube"
    private val launchable = setOf(chrome, youtube)

    private fun eligible(pkg: String?, home: Boolean = false, systemUi: Boolean = false, host: String = chrome) =
        CrossAppSplit.eligible(pkg, host, launchable, Session.OWN_PACKAGE, home, systemUi)

    @Test
    fun `WIN-89 a launchable other app may leave the window`() {
        assertTrue(eligible(youtube))
    }

    @Test
    fun `WIN-89 the window's own app, Contigua, home, SystemUI and unknown packages stay`() {
        assertFalse(eligible(chrome))
        assertFalse(CrossAppSplit.eligible(Session.OWN_PACKAGE, chrome, launchable + Session.OWN_PACKAGE, Session.OWN_PACKAGE))
        assertFalse(eligible(youtube, home = true))
        assertFalse(eligible(youtube, systemUi = true))
        // The chooser, the resolver and dialogs are not launchable apps.
        assertFalse(eligible("android"))
        assertFalse(eligible("com.android.intentresolver"))
        assertFalse(eligible(null))
        assertFalse(eligible(""))
        // A window with no app (a link still resolving) hosts nothing.
        assertFalse(eligible(youtube, host = ""))
    }

    @Test
    fun `WIN-89 a probe reads until the task is listed, then gives up after its reads`() {
        assertEquals(CrossAppSplit.Step.Judge, CrossAppSplit.afterRead(1, listed = true))
        assertEquals(CrossAppSplit.Step.Retry(CrossAppSplit.RETRY_MS), CrossAppSplit.afterRead(1, listed = false))
        assertEquals(
            CrossAppSplit.Step.Retry(CrossAppSplit.RETRY_MS),
            CrossAppSplit.afterRead(CrossAppSplit.MAX_READS - 1, listed = false),
        )
        assertEquals(CrossAppSplit.Step.GiveUp, CrossAppSplit.afterRead(CrossAppSplit.MAX_READS, listed = false))
        assertEquals(CrossAppSplit.Step.Judge, CrossAppSplit.afterRead(CrossAppSplit.MAX_READS, listed = true))
    }
}
