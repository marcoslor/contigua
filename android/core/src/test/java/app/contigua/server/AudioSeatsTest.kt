package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [MEDIA-22] Which Mac hears what (#558): the shares, and the order the captures move to them. */
class AudioSeatsTest {

    private val uids = mapOf("music" to 1, "video" to 2, "chat" to 3)
    private fun app(pkg: String) = CaptureWindow.App(pkg)

    private fun share(
        a: List<CaptureWindow>,
        b: List<CaptureWindow>,
        lastUsed: String? = null,
        mixes: Boolean = true,
    ): List<List<CaptureWindow>> = SoundShare.share(linkedMapOf("a" to a, "b" to b), lastUsed, mixes, uids::get)
        .let { listOf(it.getValue("a"), it.getValue("b")) }

    @Test
    fun oneMacHearsWhatItAlwaysDid() {
        for (windows in listOf(listOf(app("music")), listOf(CaptureWindow.Phone), emptyList(), listOf(app("none")))) {
            assertEquals(mapOf("a" to windows), SoundShare.share(mapOf("a" to windows), null, true, uids::get))
        }
    }

    @Test
    fun eachMacHearsItsOwnApps() {
        val a = listOf(app("music"))
        val b = listOf(app("video"), app("chat"))
        assertEquals(listOf(a, b), share(a, b, lastUsed = "a"))
    }

    @Test
    fun anAppOnBothMacsIsHeardWhereItWasUsedLast() {
        val a = listOf(app("music"), app("chat"))
        val b = listOf(app("music"))
        assertEquals(listOf(a, emptyList<CaptureWindow>()), share(a, b, lastUsed = "a"))
        assertEquals(listOf(listOf(app("chat")), b), share(a, b, lastUsed = "b"))
        assertEquals("before any use, the Mac that asked last", listOf(listOf(app("chat")), b), share(a, b))
    }

    @Test
    fun theWholePhonesSoundGoesToOneMac() {
        val mirror = listOf(CaptureWindow.Phone)
        val link = listOf(CaptureWindow.Unresolved("link"))
        val apps = listOf(app("music"))
        assertEquals(listOf(mirror, emptyList<CaptureWindow>()), share(mirror, apps, lastUsed = "a"))
        assertEquals(listOf(emptyList<CaptureWindow>(), apps), share(mirror, apps, lastUsed = "b"))
        assertEquals(listOf(emptyList<CaptureWindow>(), mirror), share(link, mirror))
    }

    @Test
    fun aMacWithNothingToHearTakesNothingFromTheOther() {
        val mirror = listOf(CaptureWindow.Phone)
        val silent = listOf(CaptureWindow.Silent)
        assertEquals(listOf(mirror, silent), share(mirror, silent, lastUsed = "b"))
    }

    @Test
    fun aPhoneThatCannotMixGivesOneMacItsSound() {
        val a = listOf(app("music"))
        val b = listOf(app("video"))
        assertEquals(listOf(a, emptyList<CaptureWindow>()), share(a, b, lastUsed = "a", mixes = false))
    }

    // ---- the captures themselves

    private val steps = ArrayList<String>()

    /** A capture as [AudioCaptureLayer] promises it: it follows its windows, and idles with none. */
    private inner class Capture(
        val name: String,
        val alone: () -> Boolean,
        val refused: () -> Unit,
    ) : AudioCaptureLayer {
        private var sink: AudioSink? = null
        private var windows: () -> List<CaptureWindow> = { emptyList() }
        var plan: FollowPlan = FollowPlan.Idle
        override val isRunning: Boolean get() = plan !is FollowPlan.Idle

        override fun start(sink: AudioSink, preferredCodecs: List<Int>, windows: () -> List<CaptureWindow>) {
            this.sink = sink
            this.windows = windows
            follow()
        }

        override fun onWindowsChanged(owner: AudioSink?) {
            if (sink != null && sink === owner) follow()
        }

        private fun follow() {
            val next = AudioFollow.plan(windows(), uids::get)
            if (next == plan) return
            if (isRunning) steps.add("$name off")
            plan = FollowPlan.Idle
            if (next is FollowPlan.Idle) return
            if (next is FollowPlan.PerApp && !phoneMixes && !alone()) return refused()
            plan = next
            steps.add("$name on")
        }

        override fun stop() {
            if (isRunning) steps.add("$name off")
            plan = FollowPlan.Idle
            sink = null
        }
    }

    private var phoneMixes = true
    private val captures = ArrayList<Capture>()
    private val seats = AudioSeats(
        make = { alone, refused -> Capture("ab"[captures.size].toString(), alone, refused).also(captures::add) },
        uidOf = uids::get,
        background = { it.run() },
    )
    private val a = seats.seat()
    private val b = seats.seat()
    private val sinkA = Sink()
    private val sinkB = Sink()

    private class Sink : AudioSink {
        override fun onAudioConfig(codec: Int, sampleRate: Int, channels: Int, frameMs: Int, setup: ByteArray) = Unit
        override fun onAudioFrame(ptsUs: Long, data: ByteArray) = Unit
    }

    @Test
    fun twoMacsCaptureSideBySideAndOneLeavesAlone() {
        a.start(sinkA) { listOf(app("music")) }
        b.start(sinkB) { listOf(app("video")) }
        assertTrue(a.isRunning && b.isRunning)
        a.stop()
        assertEquals("the other Mac's sound was touched", listOf("a on", "b on", "a off"), steps)
        assertTrue(b.isRunning)
    }

    @Test
    fun theSoundMovesToTheMacUsedLastAndNeverOverlaps() {
        a.start(sinkA) { listOf(CaptureWindow.Phone) }
        b.start(sinkB) { listOf(app("video")) }
        assertEquals("the one that lost it must let go first", listOf("a on", "a off", "b on"), steps)
        steps.clear()
        a.used()
        assertEquals(listOf("b off", "a on"), steps)
        steps.clear()
        a.used()
        assertEquals("the same Mac again changes nothing", emptyList<String>(), steps)
        a.stop()
        assertEquals("the sound did not come back", listOf("a off", "b on"), steps)
    }

    @Test
    fun aPhoneThatRefusesASecondCaptureFallsBackToOne() {
        phoneMixes = false
        a.start(sinkA) { listOf(app("music")) }
        b.start(sinkB) { listOf(app("video")) }
        assertFalse(a.isRunning)
        assertTrue("nobody has the sound", b.isRunning)
        a.used()
        assertTrue(a.isRunning)
        assertFalse("two captures on a phone that can't", b.isRunning)
    }

    @Test
    fun aWindowThatOpensOnOneMacIsFollowedThere() {
        var windows = listOf<CaptureWindow>(app("music"))
        a.start(sinkA) { windows }
        b.start(sinkB) { listOf(app("video")) }
        windows = listOf(app("music"), app("chat"))
        a.onWindowsChanged(sinkA)
        assertEquals(FollowPlan.PerApp(listOf(1, 3)), captures[0].plan)
        assertEquals(FollowPlan.PerApp(listOf(2)), captures[1].plan)
    }
}
