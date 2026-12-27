package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
}
