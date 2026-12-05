package app.contigua.server

import android.os.Handler
import android.os.Looper
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The running `ui.settle` watches on their looper (docs/PROTOCOL.md "UI tree" item 7). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SettleWatchesTest {

    /** A port whose window list the test changes; records the masks it was set to. */
    private class Port(var listed: Map<Int, List<Int>>) : SettlePort {
        val masks = ArrayList<Int>()
        override fun windows(): Map<Int, List<Int>> = listed
        override fun loading(displayId: Int, stale: () -> Boolean): Boolean = false
        override fun setEventTypes(mask: Int) { masks.add(mask) }
    }

    private val looper = shadowOf(Looper.getMainLooper())

    private fun watches(port: SettlePort) =
        SettleWatches(Handler(Looper.getMainLooper()), port, log = {}, now = { 0L }, runCheck = {})

    private fun events(watch: SettleWatches.Watch): Int = when (val s = watch.state) {
        is SettleWatch.State.Watching -> s.events
        is SettleWatch.State.Checking -> s.events
        SettleWatch.State.Idle -> -1
    }

    /**
     * A dialog closing on display 5: the platform's windows-changed names the
     * removed window, which the re-read no longer lists. It was on the display
     * before the read, so it counts.
     */
    @Test
    fun aWindowRemovedFromTheDisplayCountsAsAChange() { // [MCP-107]
        val port = Port(mapOf(5 to listOf(9, 11)))
        val all = watches(port)
        val watch = all.start(Any(), 5, 300, 2_000, 0)!!
        looper.idle()
        assertEquals(0, events(watch))
        port.listed = mapOf(5 to listOf(9))
        all.deliver(SettleWatch.TYPE_WINDOWS_CHANGED, 11)
        looper.idle()
        assertEquals(1, events(watch))
    }

    /**
     * The session ends while `settle()` is still connecting (the connect runs
     * on the looper, so the cancel queues ahead of the watch's start): the
     * watch never listens and answers nothing. Another session still watches.
     */
    @Test
    fun aCancelBeforeTheWatchStartsSendsNothing() { // [MCP-81]
        val port = Port(mapOf(5 to listOf(9)))
        val all = watches(port)
        val ended = Any()
        all.cancel(ended)
        val watch = all.start(ended, 5, 300, 2_000, 0)!!
        looper.idle()
        assertEquals(SettleAnswer.Cancelled, watch.answer)
        assertEquals(0L, watch.gate.count)
        assertEquals(emptyList<Int>(), port.masks)
        // A live session's watch is not held back by another's end.
        val live = all.start(Any(), 5, 300, 2_000, 0)!!
        looper.idle()
        assertEquals(null, live.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
    }

    /** A clock the test moves, and loading checks that run inline. */
    private var clock = 0L

    private fun timedWatches(port: SettlePort) =
        SettleWatches(Handler(Looper.getMainLooper()), port, log = {}, now = { clock }, runCheck = { it.run() })

    /** Moves the clock and the looper together by [ms]. */
    private fun advance(ms: Long) {
        clock += ms
        looper.idleFor(Duration.ofMillis(ms))
    }

    /**
     * Two displays settle at once (MCP-115): one session's watches on display
     * 5 and display 7 both run, each counting only its own display's changes.
     */
    @Test
    fun twoDisplaysWatchAtOnce() { // [MCP-115]
        val port = Port(mapOf(5 to listOf(9), 7 to listOf(21)))
        val all = watches(port)
        val session = Any()
        val a = all.start(session, 5, 300, 2_000, 0)!!
        val b = all.start(session, 7, 300, 2_000, 0)!!
        looper.idle()
        assertNull(a.answer)
        assertNull(b.answer)
        all.deliver(SettleWatch.TYPE_WINDOW_CONTENT_CHANGED, 9)
        looper.idle()
        assertEquals(1, events(a))
        assertEquals(0, events(b))
        all.deliver(SettleWatch.TYPE_VIEW_SCROLLED, 21)
        all.deliver(SettleWatch.TYPE_VIEW_SCROLLED, 21)
        looper.idle()
        assertEquals(1, events(a))
        assertEquals(2, events(b))
        // One listener for both: the mask was asked for once.
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
    }

    /**
     * A second settle on a display one of the session's watches already
     * watches answers `busy` from the running watch's machine, which keeps
     * watching; another session's watch on that display runs (MCP-115).
     */
    @Test
    fun aSecondWatchOnTheSameDisplayIsBusy() { // [MCP-115]
        val port = Port(mapOf(5 to listOf(9)))
        val all = watches(port)
        val session = Any()
        val first = all.start(session, 5, 300, 2_000, 0)!!
        val second = all.start(session, 5, 300, 2_000, 0)!!
        looper.idle()
        assertNull(first.answer)
        val busy = second.answer as SettleAnswer.Failure
        assertEquals(UiCodes.BUSY, busy.code)
        assertEquals(0L, second.gate.count)
        assertTrue(first.state is SettleWatch.State.Watching)
        val other = all.start(Any(), 5, 300, 2_000, 0)!!
        looper.idle()
        assertNull(other.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
    }

    /**
     * The mask across overlapping watches (MCP-107, MCP-115): on when the
     * first starts, still on when display 5's settles while display 7's runs,
     * off only when the last one ends.
     */
    @Test
    fun theMaskStaysOnUntilTheLastWatchEnds() { // [MCP-107] [MCP-115]
        val port = Port(mapOf(5 to listOf(9), 7 to listOf(21)))
        val all = timedWatches(port)
        val session = Any()
        val short = all.start(session, 5, 300, 2_000, 0)!!
        val long = all.start(session, 7, 1_000, 2_000, 0)!!
        looper.idle()
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
        advance(300)
        looper.idle()
        assertEquals(SettleAnswer.Settled(300, 0), short.answer)
        assertNull(long.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
        advance(700)
        looper.idle()
        assertEquals(SettleAnswer.Settled(1_000, 0), long.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK, 0), port.masks)
    }

    /**
     * A session's end cancels every watch it runs, on every display, with no
     * answer (MCP-81); another session's watch keeps the mask on until it ends.
     */
    @Test
    fun aSessionEndCancelsEveryWatchItRuns() { // [MCP-81] [MCP-115]
        val port = Port(mapOf(5 to listOf(9), 7 to listOf(21)))
        val all = watches(port)
        val session = Any()
        val other = Any()
        val a = all.start(session, 5, 300, 2_000, 0)!!
        val b = all.start(session, 7, 300, 2_000, 0)!!
        val kept = all.start(other, 5, 300, 2_000, 0)!!
        looper.idle()
        all.cancel(session)
        looper.idle()
        assertEquals(SettleAnswer.Cancelled, a.answer)
        assertEquals(SettleAnswer.Cancelled, b.answer)
        assertNull(kept.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK), port.masks)
        all.cancel(other)
        looper.idle()
        assertEquals(SettleAnswer.Cancelled, kept.answer)
        assertEquals(listOf(SettleWatch.EVENT_MASK, 0), port.masks)
    }
}
