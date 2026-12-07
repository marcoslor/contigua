package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The `dumpsys window` shape below is taken from the API 36 emulator rig: the
 * flag names sit on their own `fl=` line, and a SystemUI window is titled
 * without a package. The parser must not depend on the old hex form alone.
 */
class SecureDumpTest {

    private fun dump(display0: String?, window: String): String = """
WINDOW MANAGER DISPLAY CONTENTS (dumpsys window displays)
  Display: mDisplayId=0 (organized)
    mCurrentFocus=${display0 ?: "null"}
  Display: mDisplayId=2
    mCurrentFocus=Window{feed01 u0 com.android.systemui/.Foo}

WINDOW MANAGER WINDOWS (dumpsys window windows)
  Window #0 Window{43ab7e3 u0 ScreenDecorOverlayBottom}:
    mAttrs={(0,0)(fillxwrap) gr=BOTTOM CENTER_VERTICAL}
      fl=NOT_FOCUSABLE NOT_TOUCHABLE NOT_TOUCH_MODAL
      pfl=SHOW_FOR_ALL_USERS
$window
""".trimIndent()

    private val shade = """
  Window #5 Window{f17b197 u0 NotificationShade}:
    mAttrs={(0,0)(fillxfill) gr=TOP CENTER_VERTICAL}
      fl=NOT_FOCUSABLE LAYOUT_IN_SCREEN
    pfl=SHOW_FOR_ALL_USERS
"""

    @Test
    fun `the focus line of a secondary display is not the mirror`() {
        val text = dump("Window{f17b197 u0 NotificationShade}", shade)
        assertEquals(false, SecureDump.focusedSecure(text))
    }

    @Test
    fun `a secure focused window is secure`() {
        val text = dump(
            "Window{f17b197 u0 NotificationShade}",
            shade.replace("fl=NOT_FOCUSABLE LAYOUT_IN_SCREEN", "fl=SECURE LAYOUT_IN_SCREEN"),
        )
        assertEquals(true, SecureDump.focusedSecure(text))
    }

    @Test
    fun `the numeric flag form is still understood`() {
        val text = dump(
            "Window{f17b197 u0 com.android.settings/.Settings}",
            """
  Window #5 Window{f17b197 u0 com.android.settings/.Settings}:
    mAttrs={(-1,-1) gr=TOP fl=0x00002000 fmt=-1}
""",
        )
        assertEquals(true, SecureDump.focusedSecure(text))
    }

    @Test
    fun `no display 0 focus is unreadable, not secure`() {
        assertEquals(null, SecureDump.focusedSecure(dump(null, shade)))
    }

    /**
     * MCP-120: the window list as `dumpsys window windows` prints it, kept to
     * the lines the probe greps for (each window's header, display, attrs,
     * flags and visibility). A secure activity sits on virtual display 62.
     */
    private fun windows(secureFlags: String = "fl=LAYOUT_IN_SCREEN SECURE HARDWARE_ACCELERATED",
                        secureVisible: String = "isVisible=true") = """
WINDOW MANAGER WINDOWS (dumpsys window windows)
  Window #0 Window{43ab7e3 u0 ScreenDecorOverlayBottom}:
    mDisplayId=0 rootTaskId=1 mSession=Session{4f2 1234:u0a10123} mClient=android.os.BinderProxy@1
    mAttrs={(0,0)(fillxwrap) gr=BOTTOM CENTER_VERTICAL}
      fl=NOT_FOCUSABLE NOT_TOUCHABLE NOT_TOUCH_MODAL
    isOnScreen=true
    isVisible=true
  Window #1 Window{9c0ffee u0 com.example.vault/com.example.vault.Main}:
    mDisplayId=62 rootTaskId=40 mSession=Session{77a 4321:u0a10200} mClient=android.os.BinderProxy@2
    mAttrs={(0,0)(fillxfill) sim={adjust=resize} ty=BASE_APPLICATION}
      $secureFlags
    isOnScreen=true
    $secureVisible
  Window #2 Window{feed01 u0 com.android.settings/com.android.settings.Settings}:
    mDisplayId=63 rootTaskId=41 mSession=Session{77b 4322:u0a10201} mClient=android.os.BinderProxy@3
    mAttrs={(0,0)(fillxfill) ty=BASE_APPLICATION}
      fl=LAYOUT_IN_SCREEN HARDWARE_ACCELERATED
    isOnScreen=true
    isVisible=true
""".trimIndent()

    @Test
    fun testASecureWindowOnTheDisplayIsSecure_MCP120() {
        assertEquals(true, SecureDump.displaySecure(windows(), 62))
        // The hex form some builds print inside the mAttrs line.
        val hex = windows(secureFlags = "").replace(
            "mAttrs={(0,0)(fillxfill) sim={adjust=resize} ty=BASE_APPLICATION}",
            "mAttrs={(0,0)(fillxfill) ty=BASE_APPLICATION fl=0x01812000}",
        )
        assertTrue(hex.contains("fl=0x01812000"))
        assertEquals(true, SecureDump.displaySecure(hex, 62))
        // Some builds print both visibility words on one line.
        val oneLine = windows(secureVisible = "").replace(
            "    isOnScreen=true\n    \n  Window #2", "    isOnScreen=true isVisible=true\n  Window #2")
        assertTrue(oneLine.contains("isOnScreen=true isVisible=true"))
        assertEquals(true, SecureDump.displaySecure(oneLine, 62))
    }

    @Test
    fun testASecureWindowOnAnotherDisplayIsNot_MCP120() {
        assertEquals(false, SecureDump.displaySecure(windows(), 63))
        assertEquals(false, SecureDump.displaySecure(windows(), 0))
        // A display with no window at all has nothing to hide.
        assertEquals(false, SecureDump.displaySecure(windows(), 70))
    }

    @Test
    fun testADisplayWithNoParsedFlagLineIsUnreadable_MCP120() {
        // #435: a newer Android or an OEM build may print the flags in a form
        // this parser does not know. The display has windows, but not one flag
        // line was parsed, so the display was not checked: unreadable, never
        // "not secure".
        val text = windows().lineSequence()
            .filterNot { it.trim().startsWith("fl=") }
            .joinToString("\n")
        assertFalse(text.contains("fl="))
        assertEquals(null, SecureDump.displaySecure(text, 62))
    }

    @Test
    fun testAnInvisibleSecureWindowIsNot_MCP120() {
        // A stopped activity behind another keeps its window, not shown.
        assertEquals(false, SecureDump.displaySecure(windows(secureVisible = "isVisible=false"), 62))
    }

    @Test
    fun testASecureWindowWithNoVisibilityLineCountsAsShown_MCP120() {
        assertEquals(true, SecureDump.displaySecure(windows(secureVisible = ""), 62))
    }

    @Test
    fun testADumpWithNoWindowDisplaysIsUnreadable_MCP120() {
        // A format with no per-window display line can't say which display
        // a secure window is on: unreadable, never "not secure".
        val text = windows().lineSequence().filterNot { it.trim().startsWith("mDisplayId=") }.joinToString("\n")
        assertEquals(null, SecureDump.displaySecure(text, 62))
        assertEquals(null, SecureDump.displaySecure("", 62))
    }

    @Test
    fun `the bouncer line is read only when it says true`() {
        assertTrue(SecureDump.bouncerShowing("  isBouncerShowing(): true\n"))
        assertFalse(SecureDump.bouncerShowing("  isBouncerShowing(): false\n"))
    }
}
