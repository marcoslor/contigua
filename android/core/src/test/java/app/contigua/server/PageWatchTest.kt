package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SHARE-26] the passive webpage watch (`PageWatch`): every state × event,
 * as a pure `(state, event) -> (state, actions)`.
 */
class PageWatchTest {

    private val phone = PageTarget.Phone
    private val s3 = PageTarget.Stream(3)
    private val s4 = PageTarget.Stream(4)
    private val page = PageReadOutcome.Seen("https://example.org/a", "A")

    private fun step(state: PageWatchState, event: PageWatchEvent) = PageWatch.transition(state, event, 500)

    /** A live watch with the phone's own screen open (switch on, unlocked, lit). */
    private val open = PageWatchState(live = true, gate = true, unlocked = true, screenOn = true)

    /** A live watch with the switch off. */
    private val gated = PageWatchState(live = true, gate = false, unlocked = true, screenOn = true)

    private fun reading(target: PageTarget, base: PageWatchState = open) = base.copy(reading = target)

    // ---- Start ------------------------------------------------------------

    /** [SHARE-26] starting with the phone's screen open reads the page already in front, at once. */
    @Test
    fun startWithThePhoneOpenReadsAtOnce() {
        val (state, actions) = step(PageWatchState(), PageWatchEvent.Start(gate = true, unlocked = true, screenOn = true))
        assertEquals(listOf(PageWatchAction.Read(phone)), actions)
        assertEquals(phone, state.reading)
        assertTrue(state.live)
    }

    /** [SHARE-26] starting with the switch off, locked or dark reads nothing. */
    @Test
    fun startClosedReadsNothing() {
        for ((gate, unlocked, screenOn) in listOf(
            Triple(false, true, true), Triple(true, false, true), Triple(true, true, false),
        )) {
            val (state, actions) = step(PageWatchState(), PageWatchEvent.Start(gate, unlocked, screenOn))
            assertTrue(actions.isEmpty())
            assertTrue(state.live)
            assertEquals(null, state.reading)
        }
    }

    /** [SHARE-26] a second start changes nothing. */
    @Test
    fun aSecondStartIsIgnored() {
        val (state, actions) = step(gated, PageWatchEvent.Start(true, true, true))
        assertEquals(gated, state)
        assertTrue(actions.isEmpty())
    }

    /** [SHARE-26] before the start (no task listener), every event is ignored. */
    @Test
    fun beforeTheStartNothingHappens() {
        val idle = PageWatchState()
        val events = listOf(
            PageWatchEvent.Poke(phone), PageWatchEvent.Poke(s3), PageWatchEvent.GateChanged(true),
            PageWatchEvent.DeviceChanged(true, true), PageWatchEvent.TimerFired(phone, 1),
            PageWatchEvent.ReadDone(phone, page), PageWatchEvent.StreamClosed(3), PageWatchEvent.Stop,
        )
        for (event in events) {
            val (state, actions) = step(idle, event)
            assertEquals("$event", idle, state)
            assertTrue("$event", actions.isEmpty())
        }
    }

    // ---- Poke: the debounce -----------------------------------------------

    /** [SHARE-26] a callback arms one timer; a burst of callbacks arms nothing more. */
    @Test
    fun aBurstArmsOneTimer() {
        val (armed, first) = step(open, PageWatchEvent.Poke(phone))
        assertEquals(listOf(PageWatchAction.Arm(phone, 1, 500)), first)
        assertEquals(mapOf(phone to 1), armed.armed)
        var state = armed
        repeat(5) {
            val (next, actions) = step(state, PageWatchEvent.Poke(phone))
            assertTrue(actions.isEmpty())
            state = next
        }
        assertEquals(armed, state)
    }

    /** [SHARE-26] the phone's own screen is never armed while the switch is off, locked or dark. */
    @Test
    fun aClosedPhoneIsNeverArmed() {
        for (closed in listOf(gated, open.copy(unlocked = false), open.copy(screenOn = false))) {
            val (state, actions) = step(closed, PageWatchEvent.Poke(phone))
            assertEquals(closed, state)
            assertTrue(actions.isEmpty())
        }
    }

    /** [SHARE-26] a streamed window needs no Display-0 switch, lock or screen. */
    @Test
    fun aStreamIsArmedWithTheSwitchOff() {
        val closed = PageWatchState(live = true)
        val (state, actions) = step(closed, PageWatchEvent.Poke(s3))
        assertEquals(listOf(PageWatchAction.Arm(s3, 1, 500)), actions)
        assertEquals(mapOf<PageTarget, Int>(s3 to 1), state.armed)
    }

    /** [SHARE-26] targets debounce apart: each gets its own timer. */
    @Test
    fun targetsArmApart() {
        val (one, _) = step(open, PageWatchEvent.Poke(phone))
        val (two, actions) = step(one, PageWatchEvent.Poke(s3))
        assertEquals(listOf(PageWatchAction.Arm(s3, 2, 500)), actions)
        assertEquals(mapOf(phone to 1, s3 to 2), two.armed)
    }

    /** [SHARE-26] a callback during that target's read queues one follow-up, never a second read. */
    @Test
    fun aPokeDuringItsReadQueuesOnce() {
        val (state, actions) = step(reading(phone), PageWatchEvent.Poke(phone))
        assertTrue(actions.isEmpty())
        assertEquals(listOf<PageTarget>(phone), state.queued)
        val (again, more) = step(state, PageWatchEvent.Poke(phone))
        assertTrue(more.isEmpty())
        assertEquals(state, again)
    }

    /** [SHARE-26] a queued target is not armed by another callback. */
    @Test
    fun aQueuedTargetIsNotArmed() {
        val queued = reading(phone).copy(queued = listOf(s3))
        val (state, actions) = step(queued, PageWatchEvent.Poke(s3))
        assertEquals(queued, state)
        assertTrue(actions.isEmpty())
    }

    /** [SHARE-26] a callback for another target during a read arms that target. */
    @Test
    fun aPokeForAnotherTargetDuringAReadArms() {
        val (state, actions) = step(reading(phone), PageWatchEvent.Poke(s3))
        assertEquals(listOf(PageWatchAction.Arm(s3, 1, 500)), actions)
        assertEquals(phone, state.reading)
    }

    // ---- TimerFired -------------------------------------------------------

    /** [SHARE-26] the timer's fire reads the target. */
    @Test
    fun theTimerReads() {
        val (armed, _) = step(open, PageWatchEvent.Poke(phone))
        val (state, actions) = step(armed, PageWatchEvent.TimerFired(phone, 1))
        assertEquals(listOf(PageWatchAction.Read(phone)), actions)
        assertEquals(phone, state.reading)
        assertTrue(state.armed.isEmpty())
    }

    /** [SHARE-26] a stale timer (another id, or nothing armed) does nothing. */
    @Test
    fun aStaleTimerDoesNothing() {
        val (armed, _) = step(open, PageWatchEvent.Poke(phone))
        val (state, actions) = step(armed, PageWatchEvent.TimerFired(phone, 9))
        assertEquals(armed, state)
        assertTrue(actions.isEmpty())
        val (idle, none) = step(open, PageWatchEvent.TimerFired(s3, 1))
        assertEquals(open, idle)
        assertTrue(none.isEmpty())
    }

    /** [SHARE-26] a timer that fires while another target is read queues, never overlaps. */
    @Test
    fun aTimerDuringAnotherReadQueues() {
        val armed = reading(phone).copy(armed = mapOf(s3 to 4))
        val (state, actions) = step(armed, PageWatchEvent.TimerFired(s3, 4))
        assertTrue(actions.isEmpty())
        assertEquals(listOf<PageTarget>(s3), state.queued)
        assertEquals(phone, state.reading)
        // Already queued: a second fire adds nothing.
        val (again, _) = step(state.copy(armed = mapOf(s3 to 5)), PageWatchEvent.TimerFired(s3, 5))
        assertEquals(listOf<PageTarget>(s3), again.queued)
    }

    /** [SHARE-26] a timer that fires after the phone closed reads nothing. */
    @Test
    fun aTimerForAClosedPhoneReadsNothing() {
        val armed = open.copy(armed = mapOf(phone to 2), gate = false)
        val (state, actions) = step(armed, PageWatchEvent.TimerFired(phone, 2))
        assertTrue(actions.isEmpty())
        assertEquals(null, state.reading)
        assertTrue(state.armed.isEmpty())
    }

    // ---- ReadDone: push and dedupe ------------------------------------------

    /** [SHARE-26] a page is pushed and remembered. */
    @Test
    fun aSeenPageIsPushed() {
        val (state, actions) = step(reading(phone), PageWatchEvent.ReadDone(phone, page))
        assertEquals(listOf(PageWatchAction.Push(phone, page.url, "A")), actions)
        assertEquals(page, state.last[phone])
        assertEquals(null, state.reading)
    }

    /** [SHARE-26] the same page again is not pushed. */
    @Test
    fun theSamePageIsNotPushedTwice() {
        val seen = reading(phone).copy(last = mapOf(phone to page))
        val (state, actions) = step(seen, PageWatchEvent.ReadDone(phone, page))
        assertTrue(actions.isEmpty())
        assertEquals(page, state.last[phone])
        // Nor with the title missing this time.
        val (_, untitled) = step(seen, PageWatchEvent.ReadDone(phone, page.copy(title = null)))
        assertTrue(untitled.isEmpty())
    }

    /** [SHARE-26] another URL is pushed; so is the same URL with a new title. */
    @Test
    fun anotherPageOrANewTitleIsPushed() {
        val seen = reading(phone).copy(last = mapOf(phone to page))
        val other = PageReadOutcome.Seen("https://example.org/b", null)
        val (state, actions) = step(seen, PageWatchEvent.ReadDone(phone, other))
        assertEquals(listOf(PageWatchAction.Push(phone, other.url, null)), actions)
        assertEquals(other, state.last[phone])
        val renamed = page.copy(title = "A, loaded")
        val (_, titled) = step(seen, PageWatchEvent.ReadDone(phone, renamed))
        assertEquals(listOf(PageWatchAction.Push(phone, page.url, "A, loaded")), titled)
    }

    /** [SHARE-26] the last page is kept per target: the same URL on another target is pushed. */
    @Test
    fun dedupeIsPerTarget() {
        val seen = reading(s3).copy(last = mapOf(phone to page))
        val (state, actions) = step(seen, PageWatchEvent.ReadDone(s3, page))
        assertEquals(listOf(PageWatchAction.Push(s3, page.url, "A")), actions)
        assertEquals(mapOf(phone to page, s3 to page), state.last)
    }

    /** [SHARE-26] no page (a private tab, not a browser, a refused URL) pushes nothing and keeps the last. */
    @Test
    fun nothingPushesNothing() {
        val seen = reading(phone).copy(last = mapOf(phone to page))
        val (state, actions) = step(seen, PageWatchEvent.ReadDone(phone, PageReadOutcome.Nothing))
        assertTrue(actions.isEmpty())
        assertEquals(page, state.last[phone])
        assertEquals(null, state.reading)
    }

    /** [SHARE-26] an explicit `page.front` running defers the read: it is armed again. */
    @Test
    fun busyArmsAgain() {
        val (state, actions) = step(reading(phone), PageWatchEvent.ReadDone(phone, PageReadOutcome.Busy))
        assertEquals(listOf(PageWatchAction.Arm(phone, 1, 500)), actions)
        assertEquals(null, state.reading)
        assertTrue(state.queued.isEmpty())
    }

    /** [SHARE-26] the queued follow-ups are armed when the read ends, after the push. */
    @Test
    fun queuedTargetsAreArmedWhenTheReadEnds() {
        val busy = reading(phone).copy(queued = listOf(phone, s3))
        val (state, actions) = step(busy, PageWatchEvent.ReadDone(phone, page))
        assertEquals(
            listOf(
                PageWatchAction.Push(phone, page.url, "A"),
                PageWatchAction.Arm(phone, 1, 500),
                PageWatchAction.Arm(s3, 2, 500),
            ),
            actions,
        )
        assertTrue(state.queued.isEmpty())
        assertEquals(mapOf(phone to 1, s3 to 2), state.armed)
    }

    /** [SHARE-26] a queued target already armed, or closed meanwhile, is not armed again. */
    @Test
    fun queuedButArmedOrClosedIsSkipped() {
        val busy = reading(s3).copy(queued = listOf(s4, phone), armed = mapOf(s4 to 7), gate = false)
        val (state, actions) = step(busy, PageWatchEvent.ReadDone(s3, PageReadOutcome.Nothing))
        assertTrue(actions.isEmpty())
        assertTrue(state.queued.isEmpty())
        assertEquals(mapOf<PageTarget, Int>(s4 to 7), state.armed)
    }

    /** [SHARE-26] an answer for a target not being read is stale and ignored. */
    @Test
    fun aStaleAnswerIsIgnored() {
        val (state, actions) = step(reading(s3), PageWatchEvent.ReadDone(phone, page))
        assertEquals(reading(s3), state)
        assertTrue(actions.isEmpty())
        val (idle, none) = step(open, PageWatchEvent.ReadDone(phone, page))
        assertEquals(open, idle)
        assertTrue(none.isEmpty())
    }

    /** [SHARE-26] a read that ends after the phone closed is dropped, never pushed. */
    @Test
    fun aReadEndingClosedIsDropped() {
        for (closed in listOf(reading(phone, gated), reading(phone, open.copy(unlocked = false)))) {
            val (state, actions) = step(closed, PageWatchEvent.ReadDone(phone, page))
            assertTrue(actions.isEmpty())
            assertFalse(state.last.containsKey(phone))
        }
    }

    // ---- GateChanged --------------------------------------------------------

    /** [SHARE-26] switching on with the phone unlocked and lit reads at once. */
    @Test
    fun switchingOnReadsAtOnce() {
        val (state, actions) = step(gated, PageWatchEvent.GateChanged(true))
        assertEquals(listOf(PageWatchAction.Read(phone)), actions)
        assertEquals(phone, state.reading)
        assertTrue(state.gate)
    }

    /** [SHARE-26] switching on during another read queues the phone; on a locked phone it reads nothing. */
    @Test
    fun switchingOnWhileBusyOrLocked() {
        val (queued, none) = step(reading(s3, gated), PageWatchEvent.GateChanged(true))
        assertTrue(none.isEmpty())
        assertEquals(listOf<PageTarget>(phone), queued.queued)
        val (again, _) = step(queued.copy(gate = false), PageWatchEvent.GateChanged(true))
        assertEquals(listOf<PageTarget>(phone), again.queued)
        val (locked, nothing) = step(gated.copy(unlocked = false), PageWatchEvent.GateChanged(true))
        assertTrue(nothing.isEmpty())
        assertTrue(locked.gate)
        assertEquals(null, locked.reading)
    }

    /** [SHARE-26] switching on cancels an armed phone timer: the read is now. */
    @Test
    fun switchingOnReplacesTheTimer() {
        val armed = gated.copy(armed = mapOf(phone to 3))
        val (state, actions) = step(armed, PageWatchEvent.GateChanged(true))
        assertEquals(listOf(PageWatchAction.Read(phone)), actions)
        assertTrue(state.armed.isEmpty())
    }

    /** [SHARE-26] switching off forgets the phone's timer, queue entry, last page and running read. */
    @Test
    fun switchingOffForgetsThePhone() {
        val busy = reading(phone).copy(armed = mapOf(s3 to 1), queued = listOf(phone), last = mapOf(phone to page, s3 to page))
        val (state, actions) = step(busy, PageWatchEvent.GateChanged(false))
        assertTrue(actions.isEmpty())
        assertFalse(state.gate)
        assertTrue(state.queued.isEmpty())
        assertEquals(mapOf<PageTarget, PageReadOutcome.Seen>(s3 to page), state.last)
        assertTrue(state.discard)
        // Switched on again during that read: its answer is dropped, then one fresh read follows.
        val (back, none) = step(state, PageWatchEvent.GateChanged(true))
        assertTrue(none.isEmpty())
        assertEquals(listOf<PageTarget>(phone), back.queued)
        val (after, done) = step(back, PageWatchEvent.ReadDone(phone, page))
        assertEquals(listOf(PageWatchAction.Arm(phone, 1, 500)), done)
        assertFalse(after.discard)
        assertFalse(after.last.containsKey(phone))
    }

    /** [SHARE-26] the same value again changes nothing. */
    @Test
    fun anUnchangedSwitchDoesNothing() {
        assertEquals(PageWatchStep(open, emptyList()), step(open, PageWatchEvent.GateChanged(true)))
        assertEquals(PageWatchStep(gated, emptyList()), step(gated, PageWatchEvent.GateChanged(false)))
    }

    // ---- DeviceChanged ------------------------------------------------------

    /** [SHARE-26] a lock or a dark screen forgets the phone's last page; streams keep theirs. */
    @Test
    fun lockingForgetsThePhone() {
        val seen = open.copy(armed = mapOf(phone to 1), last = mapOf(phone to page, s3 to page))
        for ((unlocked, screenOn) in listOf(false to true, true to false)) {
            val (state, actions) = step(seen, PageWatchEvent.DeviceChanged(unlocked, screenOn))
            assertTrue(actions.isEmpty())
            assertTrue(state.armed.isEmpty())
            assertEquals(mapOf<PageTarget, PageReadOutcome.Seen>(s3 to page), state.last)
        }
    }

    /** [SHARE-26] unlocking a lit phone with the switch on arms one read. */
    @Test
    fun unlockingArmsARead() {
        val locked = open.copy(unlocked = false)
        val (state, actions) = step(locked, PageWatchEvent.DeviceChanged(unlocked = true, screenOn = true))
        assertEquals(listOf(PageWatchAction.Arm(phone, 1, 500)), actions)
        assertTrue(state.unlocked)
    }

    /** [SHARE-26] a device change that leaves the phone as it was does nothing more. */
    @Test
    fun anUnchangedDeviceDoesNothing() {
        val (stillOpen, a) = step(open, PageWatchEvent.DeviceChanged(true, true))
        assertEquals(open, stillOpen)
        assertTrue(a.isEmpty())
        val (stillGated, b) = step(gated, PageWatchEvent.DeviceChanged(false, true))
        assertTrue(b.isEmpty())
        assertFalse(stillGated.unlocked)
    }

    // ---- StreamClosed and Stop ------------------------------------------------

    /** [SHARE-26] a closed stream is forgotten; its running read is dropped. */
    @Test
    fun aClosedStreamIsForgotten() {
        val busy = reading(s3).copy(armed = mapOf(s4 to 1), queued = listOf(s3), last = mapOf(s3 to page, s4 to page))
        val (state, actions) = step(busy, PageWatchEvent.StreamClosed(3))
        assertTrue(actions.isEmpty())
        assertEquals(mapOf<PageTarget, PageReadOutcome.Seen>(s4 to page), state.last)
        assertTrue(state.queued.isEmpty())
        val (after, none) = step(state, PageWatchEvent.ReadDone(s3, PageReadOutcome.Seen("https://example.org/z", null)))
        assertTrue(none.isEmpty())
        assertFalse(after.last.containsKey(s3))
    }

    /** [SHARE-26] the session's end forgets everything; nothing fires afterwards. */
    @Test
    fun stopForgetsEverything() {
        val busy = reading(phone).copy(armed = mapOf(s3 to 1), last = mapOf(phone to page))
        val (state, actions) = step(busy, PageWatchEvent.Stop)
        assertTrue(actions.isEmpty())
        assertEquals(PageWatchState(), state)
        assertTrue(step(state, PageWatchEvent.TimerFired(s3, 1)).actions.isEmpty())
        assertTrue(step(state, PageWatchEvent.ReadDone(phone, page)).actions.isEmpty())
    }

    // ---- A whole burst -------------------------------------------------------

    /** [SHARE-26] a page load's burst of callbacks costs one read and one push. */
    @Test
    fun aBurstCostsOneRead() {
        var state = open
        val actions = ArrayList<PageWatchAction>()
        fun feed(event: PageWatchEvent) {
            val next = step(state, event)
            state = next.state
            actions += next.actions
        }
        repeat(6) { feed(PageWatchEvent.Poke(phone)) }
        feed(PageWatchEvent.TimerFired(phone, 1))
        feed(PageWatchEvent.ReadDone(phone, page))
        assertEquals(
            listOf(PageWatchAction.Arm(phone, 1, 500), PageWatchAction.Read(phone), PageWatchAction.Push(phone, page.url, "A")),
            actions,
        )
    }
}
