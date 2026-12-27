package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** SHARE-17: a drop's share opens in the window it was dropped on, not on the phone's own screen. */
class DropLandingTest {
    private val app = "com.example.app"

    @Test
    fun theShareOpensOnTheDisplayOfTheWindowUsedLast() {
        val windows = listOf(
            DropWindow(1, app, 11, 500),
            DropWindow(2, "com.example.other", 12, 900),
            DropWindow(3, app, 13, 200),
        )
        assertEquals(11, dropDisplay(windows, app))
        assertEquals(12, dropDisplay(windows, "com.example.other"))
    }

    @Test
    fun anUntouchedPairPicksTheNewestWindow() {
        assertEquals(13, dropDisplay(listOf(DropWindow(1, app, 11, 0), DropWindow(3, app, 13, 0)), app))
    }

    @Test
    fun noTargetNoWindowAndThePhonesOwnScreenNameNoDisplay() {
        assertNull(dropDisplay(listOf(DropWindow(1, app, 11, 0)), null))
        assertNull(dropDisplay(emptyList(), app))
        assertNull(dropDisplay(listOf(DropWindow(1, app, ShareArrivalPolicy.PHONE_DISPLAY, 5)), app))
    }

    /** A share left open must not swallow the next one: each start has a task of its own. */
    @Test
    fun everyShareStartsInATaskOfItsOwnOnTheWindowsDisplay() {
        val args = shareCommand("a/.B", listOf("one.png"), listOf("image/png"), app, "$app/$app.Story", 11)!!
        assertEquals("0x18000000", args[args.indexOf("-f") + 1])
        assertEquals("11", args[args.indexOf("--display") + 1])
        assertTrue(app in args)
        assertEquals("$app/$app.Story", args[args.indexOf("way") + 1])
    }

    /** Nothing opens on the phone's own locked screen: the files are saved, and that is all. */
    @Test
    fun aDropWithoutAnAppWindowIsOnlySaved() {
        assertNull(shareCommand("a/.B", listOf("one.png"), listOf("image/png"), null, null, null))
        assertNull(shareCommand("a/.B", listOf("one.png"), listOf("image/png"), app, null, null))
        assertNull(shareCommand("a/.B", listOf("one.png"), listOf("image/png"), null, null, 11))
    }

    /** [SHARE-27] A way is a screen of the app the drop is for, and of no other. */
    @Test
    fun aWayBelongsToItsTarget() {
        assertEquals("$app/$app.Story", DropPolicy.shareWay("$app/$app.Story", app))
        assertNull(DropPolicy.shareWay("com.example.other/com.example.other.Story", app))
        assertNull(DropPolicy.shareWay("$app/$app.Story", null))
        assertNull(DropPolicy.shareWay("$app/a b; rm", app))
        assertNull(DropPolicy.shareWay(app, app))
    }
}
