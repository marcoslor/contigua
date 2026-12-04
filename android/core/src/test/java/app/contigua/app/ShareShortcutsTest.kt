package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** [SHARE-21] [PHONE-27] the "Send to Mac" Direct Share target's rules. */
class ShareShortcutsTest {

    /** [SHARE-21] [PHONE-27] the target is published only while a Mac is paired. */
    @Test
    fun publishedOnlyWhileAMacIsPaired() {
        assertFalse(SendToMacShortcut.shouldPublish(0))
        assertTrue(SendToMacShortcut.shouldPublish(1))
        assertTrue(SendToMacShortcut.shouldPublish(3))
    }

    /** [SHARE-21] [PHONE-27] one long-lived shortcut, its id, label, category and type. */
    @Test
    fun theShortcutsIdentity() {
        assertEquals("send_to_mac", SendToMacShortcut.ID)
        assertEquals("Send to Mac", SendToMacShortcut.LABEL)
        assertEquals("app.contigua.share.TEXT_TARGET", SendToMacShortcut.CATEGORY)
        assertEquals("text/plain", SendToMacShortcut.MIME)
        assertTrue(SendToMacShortcut.LONG_LIVED)
    }

    /**
     * [PHONE-27] the share-target in `res/xml/shortcuts.xml` names the same
     * category and type, and lands in ShareActivity (share.text, SHARE-4).
     */
    @Test
    fun theShareTargetMatchesTheShortcut() {
        val xml = listOf(
            File("../app/src/main/res/xml/shortcuts.xml"),
            File("app/src/main/res/xml/shortcuts.xml"),
        ).firstOrNull { it.isFile }?.readText() ?: error("res/xml/shortcuts.xml not found from the test's directory")
        assertTrue(xml.contains("android:targetClass=\"app.contigua.app.ShareActivity\""))
        assertTrue(xml.contains("android:name=\"${SendToMacShortcut.CATEGORY}\""))
        assertTrue(xml.contains("android:mimeType=\"${SendToMacShortcut.MIME}\""))
    }
}
