package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * docs/PROTOCOL.md "UI tree" item 12: the refusals `ui.tree`, `ui.press` and
 * `ui.type` check before they read, press or type — `locked` for the Phone
 * Mirror of a locked phone (MCP-119, #411), `secure` for a display showing a
 * `FLAG_SECURE` window (MCP-120, #410).
 */
class UiGuardTest {

    @Test
    fun testALockedPhoneRefusesTheMirror_MCP119() {
        val refusal = UiGuard.check(phoneMirror = true, locked = { true }, secure = { false })
        assertEquals(UiCodes.LOCKED, refusal?.code)
    }

    @Test
    fun testAnUnlockedMirrorIsRead_MCP119() {
        assertNull(UiGuard.check(phoneMirror = true, locked = { false }, secure = { false }))
    }

    @Test
    fun testAnAppWindowIsNotRefusedForTheLock_MCP119() {
        var lockRead = false
        val refusal = UiGuard.check(phoneMirror = false, locked = { lockRead = true; true }, secure = { false })
        assertNull(refusal)
        assertFalse("an app window never reads the lock", lockRead)
    }

    @Test
    fun testAnUnreadableLockCountsAsLocked_MCP119() {
        val refusal = UiGuard.check(phoneMirror = true, locked = { error("no keyguard") }, secure = { false })
        assertEquals(UiCodes.LOCKED, refusal?.code)
    }

    @Test
    fun testASecureDisplayRefuses_MCP120() {
        assertEquals(UiCodes.SECURE, UiGuard.check(phoneMirror = false, locked = { true }, secure = { true })?.code)
        // An unlocked mirror showing a secure app is refused the same way.
        assertEquals(UiCodes.SECURE, UiGuard.check(phoneMirror = true, locked = { false }, secure = { true })?.code)
    }

    @Test
    fun testAnUnreadableDisplayFailsClosed_MCP120() {
        assertEquals(UiCodes.FAILED, UiGuard.check(phoneMirror = false, locked = { false }, secure = { null })?.code)
        assertEquals(UiCodes.FAILED,
            UiGuard.check(phoneMirror = false, locked = { false }, secure = { error("no dump") })?.code)
    }

    @Test
    fun testTheLockIsCheckedBeforeTheWindows_MCP120() {
        var windowsRead = false
        val refusal = UiGuard.check(phoneMirror = true, locked = { true }, secure = { windowsRead = true; true })
        assertEquals(UiCodes.LOCKED, refusal?.code)
        assertFalse("a locked mirror is refused before the window list is read", windowsRead)
    }

    @Test
    fun testAPhoneWithNoWindowProbeChecksOnlyTheLock_MCP120() {
        assertNull(UiGuard.check(phoneMirror = false, locked = { false }, secure = null))
        assertEquals(UiCodes.LOCKED, UiGuard.check(phoneMirror = true, locked = { true }, secure = null)?.code)
    }

    @Test
    fun testEveryRefusalCarriesASentence() {
        for (refusal in listOfNotNull(
            UiGuard.check(true, { true }, { false }),
            UiGuard.check(false, { false }, { true }),
            UiGuard.check(false, { false }, { null }),
        )) {
            assertFalse(refusal.code, refusal.sentence.isBlank())
        }
    }
}
