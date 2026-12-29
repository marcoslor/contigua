package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Two Macs' sessions on the phone's one power policy (#558), with the hold's
 * real machine below: the windows of both together ([CTRL-35]), and the one
 * hold of the screen both may ask for ([MIRROR-28]).
 */
class PowerSeatsTest {

    /** [AndroidPower]'s own order of things over the real [PanelHoldMachine], without the platform. */
    private class Phone : Power {
        val hold = PanelHoldMachine()
        var displays: List<Int> = emptyList()
        var allPaused = false
        var pushes = 0
        var ends = 0
        override var onPanelChanged: ((Boolean) -> Unit)? = null
        override val panelHeldOff: Boolean get() = hold.holdsPanel

        private fun run(event: PanelHoldEvent) {
            for (action in hold.dispatch(event)) if (action is PanelHoldAction.ReportPanel) onPanelChanged?.invoke(action.off)
        }

        override fun onInput(displayId: Int) = Unit

        override fun setActiveStreams(displayIds: List<Int>, allPaused: Boolean, mirroring: Boolean, phoneWindowOpen: Boolean) {
            pushes++
            displays = displayIds
            this.allPaused = allPaused
            when {
                !phoneWindowOpen -> if (hold.mirror != PanelMirror.Closed) run(PanelHoldEvent.WindowClosed)
                mirroring -> when (hold.mirror) {
                    PanelMirror.Closed -> run(PanelHoldEvent.WindowOpened)
                    PanelMirror.Paused -> run(PanelHoldEvent.WindowResumed)
                    PanelMirror.Open -> Unit
                }
                else -> if (hold.mirror != PanelMirror.Paused) run(PanelHoldEvent.WindowPaused)
            }
        }

        override fun setMirrorPanelOff(off: Boolean, ignorePower: Boolean): Boolean {
            run(if (off) PanelHoldEvent.RequestOff(ignorePower) else PanelHoldEvent.RequestOn)
            return true
        }

        override fun onSessionEnded() {
            ends++
            run(PanelHoldEvent.SessionEnded)
            displays = emptyList()
        }

        fun powerPress() = run(PanelHoldEvent.PowerPress)
    }

    private val phone = Phone()
    private val seats = PowerSeats(phone)
    private val a = seats.seat()
    private val b = seats.seat()

    private fun Power.mirror(open: Boolean = true, seen: Boolean = open) =
        setActiveStreams(emptyList(), mirroring = seen, phoneWindowOpen = open)

    @Test
    fun oneMacAloneIsPassedThroughAsItIs() {
        a.setActiveStreams(listOf(4, 5), allPaused = true, mirroring = false, phoneWindowOpen = false)
        assertEquals(listOf(4, 5), phone.displays)
        assertTrue(phone.allPaused)
        assertEquals("one call became several", 1, phone.pushes)

        a.setActiveStreams(emptyList())
        a.onSessionEnded()
        assertEquals(1, phone.ends)
    }

    @Test
    fun aMacThatLeavesTakesOnlyItsOwnWindows() {
        a.setActiveStreams(listOf(4))
        b.setActiveStreams(listOf(7, 8))
        assertEquals(listOf(4, 7, 8), phone.displays)

        a.setActiveStreams(emptyList())
        a.onSessionEnded()
        assertEquals("the other Mac's windows lost their wake", listOf(7, 8), phone.displays)
        assertEquals("the phone was told every session ended", 0, phone.ends)

        b.onSessionEnded()
        assertEquals(1, phone.ends)
    }

    @Test
    fun coveredWindowsOnOneMacDoNotEndTheEpisodeOfAnother() {
        a.setActiveStreams(listOf(4), allPaused = true)
        assertTrue(phone.allPaused)
        b.setActiveStreams(listOf(7))
        assertFalse("a live window on the other Mac was not counted", phone.allPaused)
        b.setActiveStreams(listOf(7), allPaused = true)
        assertTrue(phone.allPaused)
    }

    @Test
    fun aSessionWithNothingOpenIsNotAWindow() {
        b.setActiveStreams(emptyList())
        a.setActiveStreams(listOf(4), allPaused = true)
        assertTrue("an idle Mac kept covered windows live", phone.allPaused)
    }

    @Test
    fun theScreenComesBackWhenTheLastAskerLooksAway() {
        a.mirror()
        b.mirror()
        a.setMirrorPanelOff(true)
        b.setMirrorPanelOff(true)
        assertTrue(a.panelHeldOff && b.panelHeldOff)

        a.mirror(open = false)
        assertTrue("the other asker still mirrors", phone.panelHeldOff)
        b.mirror(open = true, seen = false)
        assertFalse("nobody who asked is looking", phone.panelHeldOff)
        b.mirror()
        assertTrue("a covered mirror's request was forgotten", phone.panelHeldOff)
        b.mirror(open = false)
        b.onSessionEnded()
        assertFalse(phone.panelHeldOff)
    }

    @Test
    fun aMirrorThatDidNotAskDoesNotKeepTheScreenDark() {
        a.mirror()
        b.mirror()
        a.setMirrorPanelOff(true)

        a.mirror(open = true, seen = false)
        assertFalse("the other Mac's mirror kept the hold", phone.panelHeldOff)
        a.mirror()
        assertTrue(phone.panelHeldOff)
        a.mirror(open = false)
        assertFalse("the hold outlived the only Mac that asked", phone.panelHeldOff)
        assertEquals(PanelMirror.Open, phone.hold.mirror)
    }

    @Test
    fun anAskerThatLeavesWithoutClosingGivesTheScreenBack() {
        b.mirror()
        a.mirror()
        a.setMirrorPanelOff(true)
        a.onSessionEnded()
        assertFalse(phone.panelHeldOff)
        assertEquals("the other Mac's mirror was closed", PanelMirror.Open, phone.hold.mirror)
    }

    @Test
    fun eitherMacCanTurnTheScreenOn() {
        a.mirror()
        b.mirror()
        a.setMirrorPanelOff(true)
        b.setMirrorPanelOff(false)
        assertFalse(phone.panelHeldOff)
        a.mirror(open = true, seen = false)
        a.mirror()
        assertFalse("a withdrawn request came back", phone.panelHeldOff)
    }

    @Test
    fun aPowerPressEndsTheRequestsOfBoth() {
        a.mirror()
        b.mirror()
        a.setMirrorPanelOff(true)
        b.setMirrorPanelOff(true)
        phone.powerPress()
        assertFalse(phone.panelHeldOff)

        b.mirror(open = false)
        a.mirror(open = true, seen = false)
        a.mirror()
        assertFalse("a request the person ended came back", phone.panelHeldOff)
    }

    @Test
    fun oneMacsKeepItOffStandsWhileThatMacAsks() {
        a.mirror()
        b.mirror()
        a.setMirrorPanelOff(true, ignorePower = true)
        b.setMirrorPanelOff(true, ignorePower = false)
        phone.powerPress()
        assertTrue("the other Mac's request undid Keep the phone screen off", phone.panelHeldOff)

        a.mirror(open = false)
        phone.powerPress()
        assertFalse("a Mac that left still overrules the power button", phone.panelHeldOff)
    }

    @Test
    fun everyMacHearsThePanelChange() {
        val heard = ArrayList<String>()
        a.onPanelChanged = { off -> heard.add("a:$off") }
        b.onPanelChanged = { off -> heard.add("b:$off") }
        a.mirror()
        a.setMirrorPanelOff(true)
        assertEquals(listOf("a:true", "b:true"), heard)

        b.onPanelChanged = null
        phone.powerPress()
        assertEquals("a session that ended still hears", listOf("a:true", "b:true", "a:false"), heard)
    }

    @Test
    fun aLateCallFromAnEndedSessionChangesNothing() {
        b.setActiveStreams(listOf(7))
        a.onSessionEnded()
        a.setActiveStreams(listOf(4))
        assertFalse(a.setMirrorPanelOff(true))
        a.onSessionEnded()
        assertEquals(listOf(7), phone.displays)
        assertEquals(0, phone.ends)
    }
}
