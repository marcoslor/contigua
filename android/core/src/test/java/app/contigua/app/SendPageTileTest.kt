package app.contigua.app

import app.contigua.server.PageShareStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** [SHARE-21] [PHONE-27] the "Send Page to Mac" Quick Settings tile's rules. */
class SendPageTileTest {

    /** [SHARE-21] [PHONE-27] a locked phone shows the tile unavailable and a tap sends nothing. */
    @Test
    fun aLockedPhoneRefusesAndStaysLocked() {
        assertEquals(SendPageTile.Look.UNAVAILABLE, SendPageTile.look(locked = true))
        assertEquals(SendPageTile.Tap.REFUSE_LOCKED, SendPageTile.onTap(locked = true))
        // The shell's own locked answer shows nothing either.
        assertNull(SendPageTile.message(PageShareStatus.LOCKED))
    }

    /** [PHONE-27] unlocked, the tile is ready and a tap sends. */
    @Test
    fun anUnlockedPhoneSends() {
        assertEquals(SendPageTile.Look.INACTIVE, SendPageTile.look(locked = false))
        assertEquals(SendPageTile.Tap.SEND, SendPageTile.onTap(locked = false))
    }

    /** [SHARE-21] [PHONE-27] every status has its one toast. */
    @Test
    fun everyStatusHasItsToast() {
        assertEquals("Sent to your Mac", SendPageTile.message(PageShareStatus.OK))
        assertEquals("No webpage to send", SendPageTile.message(PageShareStatus.NO_PAGE))
        assertEquals("No Mac connected", SendPageTile.message(PageShareStatus.NO_SESSION))
        assertEquals("Couldn't send to your Mac", SendPageTile.message(PageShareStatus.FAILED))
        assertEquals("Couldn't send to your Mac", SendPageTile.message(99))
    }

    /** [SHARE-21] [PHONE-27] no shell bound names this phone's own fix, as SHARE-15 does. */
    @Test
    fun noShellSaysShizukuIsNeeded() {
        assertEquals("Start Shizuku to send to your Mac.", SendPageTile.message(PageShareStatus.NO_SHELL))
        assertEquals(
            ShareIntent.message(app.contigua.server.ShareStatus.NO_SHELL, ShareItem.Text("x", false)),
            SendPageTile.message(PageShareStatus.NO_SHELL),
        )
    }
}
