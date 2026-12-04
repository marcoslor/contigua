package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Test

/** [SHARE-22] Direct Share's one shortcut: every input combination. */
class ShareShortcutTest {

    private val remove = ShareShortcutPlan.Remove

    /** [SHARE-22] no paired Mac: no shortcut, whatever else is true. */
    @Test
    fun `SHARE-22 no paired Mac removes the shortcut`() {
        assertEquals(remove, ShareShortcutPolicy.plan(0, true, null))
        assertEquals(remove, ShareShortcutPolicy.plan(0, true, "Studio"))
        assertEquals(remove, ShareShortcutPolicy.plan(0, false, null))
        assertEquals(remove, ShareShortcutPolicy.plan(-1, true, null))
    }

    /** [SHARE-22] Allow connections off: no shortcut, even with a Mac paired or still named. */
    @Test
    fun `SHARE-22 connections off removes the shortcut`() {
        assertEquals(remove, ShareShortcutPolicy.plan(1, false, null))
        assertEquals(remove, ShareShortcutPolicy.plan(3, false, "Studio"))
    }

    /** [SHARE-22] paired and allowed, nothing connected: the generic label. */
    @Test
    fun `SHARE-22 paired and ready says Send to Mac`() {
        assertEquals(ShareShortcutPlan.Publish("Send to Mac"), ShareShortcutPolicy.plan(1, true, null))
        assertEquals(ShareShortcutPlan.Publish("Send to Mac"), ShareShortcutPolicy.plan(2, true, null))
        assertEquals("a blank name is no name", ShareShortcutPlan.Publish("Send to Mac"), ShareShortcutPolicy.plan(1, true, "  "))
    }

    /** [SHARE-22] a connected Mac names the shortcut; a disconnect goes back to the generic label. */
    @Test
    fun `SHARE-22 connected names the Mac and disconnected goes back`() {
        assertEquals(ShareShortcutPlan.Publish("Send to Studio"), ShareShortcutPolicy.plan(1, true, "Studio"))
        assertEquals(ShareShortcutPlan.Publish("Send to Ana's MacBook"), ShareShortcutPolicy.plan(2, true, " Ana's MacBook "))
        assertEquals(ShareShortcutPlan.Publish("Send to Mac"), ShareShortcutPolicy.plan(1, true, null))
    }

    /** [SHARE-22] the id and the category match res/xml/shortcuts.xml. */
    @Test
    fun `SHARE-22 the shortcut id and category are stable`() {
        assertEquals("send-to-mac", ShareShortcutPolicy.SHORTCUT_ID)
        assertEquals("app.contigua.share.SEND_TO_MAC", ShareShortcutPolicy.CATEGORY)
    }
}
