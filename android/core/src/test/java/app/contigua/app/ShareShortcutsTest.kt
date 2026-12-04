package app.contigua.app

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** [SHARE-22] `res/xml/shortcuts.xml` matches the shortcut ShareShortcutPolicy publishes. */
class ShareShortcutsTest {

    /**
     * [SHARE-22] the share-target names the policy's category, takes any type,
     * and lands in ShareActivity like any other Send to Mac.
     */
    @Test
    fun theShareTargetMatchesTheShortcut() {
        val xml = listOf(
            File("../app/src/main/res/xml/shortcuts.xml"),
            File("app/src/main/res/xml/shortcuts.xml"),
        ).firstOrNull { it.isFile }?.readText() ?: error("res/xml/shortcuts.xml not found from the test's directory")
        assertTrue(xml.contains("android:targetClass=\"app.contigua.app.ShareActivity\""))
        assertTrue(xml.contains("android:name=\"${ShareShortcutPolicy.CATEGORY}\""))
        assertTrue(xml.contains("android:mimeType=\"*/*\""))
    }
}
