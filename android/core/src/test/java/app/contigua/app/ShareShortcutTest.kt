package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** [SHARE-22] Direct Share's shortcuts: every input combination. */
class ShareShortcutTest {

    private val studio = ConnectedMac("c1", "Studio")
    private val book = ConnectedMac("c2", " Ana's MacBook ")
    private val generic = listOf(ShareShortcut("send-to-mac", "Send to Mac"))

    /** [SHARE-22] no paired Mac: no shortcut, whatever else is true. */
    @Test
    fun `SHARE-22 no paired Mac removes the shortcuts`() {
        for (paired in listOf(0, -1)) for (allowed in listOf(true, false)) for (macs in listOf(emptyList(), listOf(studio))) {
            assertEquals(emptyList<ShareShortcut>(), ShareShortcutPolicy.plan(paired, allowed, macs))
        }
    }

    /** [SHARE-22] Allow connections off: no shortcut, even with a Mac paired or still named. */
    @Test
    fun `SHARE-22 connections off removes the shortcuts`() {
        assertEquals(emptyList<ShareShortcut>(), ShareShortcutPolicy.plan(1, false, emptyList()))
        assertEquals(emptyList<ShareShortcut>(), ShareShortcutPolicy.plan(3, false, listOf(studio, book)))
    }

    /** [SHARE-22] paired and allowed, nothing connected: the generic label. */
    @Test
    fun `SHARE-22 paired and ready says Send to Mac`() {
        assertEquals(generic, ShareShortcutPolicy.plan(1, true, emptyList()))
        assertEquals(generic, ShareShortcutPolicy.plan(2, true, emptyList()))
        assertEquals("a blank name is no name", listOf("Send to Mac"),
            ShareShortcutPolicy.plan(1, true, listOf(ConnectedMac("c1", "  "))).map { it.label })
    }

    /** [SHARE-22], [SHARE-39] one target for each connected Mac, and back to the generic one. */
    @Test
    fun `SHARE-22 every connected Mac has its own shortcut`() {
        assertEquals(listOf(ShareShortcut("send-to-mac:c1", "Send to Studio")),
            ShareShortcutPolicy.plan(1, true, listOf(studio)))
        assertEquals(
            listOf(ShareShortcut("send-to-mac:c1", "Send to Studio"), ShareShortcut("send-to-mac:c2", "Send to Ana's MacBook")),
            ShareShortcutPolicy.plan(2, true, listOf(studio, book)),
        )
        assertEquals(generic, ShareShortcutPolicy.plan(2, true, emptyList()))
    }

    /** [SHARE-39] a picked target says which Mac it is; the generic one and strangers' ids say none. */
    @Test
    fun `SHARE-39 a shortcut names its Mac`() {
        assertEquals("c2", ShareShortcutPolicy.macOf(ShareShortcutPolicy.plan(1, true, listOf(book)).single().id))
        for (id in listOf(null, "", "send-to-mac", "send-to-mac:", "other:c2")) assertNull(id, ShareShortcutPolicy.macOf(id))
    }

    /** [SHARE-22] the id and the category match res/xml/shortcuts.xml. */
    @Test
    fun `SHARE-22 the shortcut id and category are stable`() {
        assertEquals("send-to-mac", ShareShortcutPolicy.SHORTCUT_ID)
        assertEquals("app.contigua.share.SEND_TO_MAC", ShareShortcutPolicy.CATEGORY)
    }
}
