package app.contigua.server

import app.contigua.server.AppsPush.Action
import app.contigua.server.AppsPush.Event
import app.contigua.server.AppsPush.State
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * [DECK-35] The `apps` push machine: every state × event, the quiet window, the
 * burst cap, stale ticks, and stop from every state.
 */
class AppsPushTest {

    private val machine = AppsPush(AppsPush.Timing(quietMs = 500, maxWaitMs = 2_000))

    /** A burst of two changes: first at 1000, latest at 1200, due at 1700. */
    private val pending = State.Pending(firstAtMs = 1_000, lastAtMs = 1_200, changes = 2)

    private fun step(state: State, event: Event) = machine.step(state, event)

    private fun assertStep(state: State, event: Event, next: State, vararg actions: Action) {
        assertEquals("$state + $event", next to actions.toList(), step(state, event))
    }

    // ---- Off ---------------------------------------------------------

    @Test
    fun offStartAsksForTheWatch_DECK35() =
        assertStep(State.Off, Event.Start, State.Starting, Action.Register)

    @Test
    fun offIgnoresEverythingButStartAndStop_DECK35() {
        assertStep(State.Off, Event.Registered(true), State.Off)
        assertStep(State.Off, Event.Registered(false), State.Off)
        assertStep(State.Off, Event.Changed(1_000), State.Off)
        assertStep(State.Off, Event.Tick(1_000), State.Off)
    }

    @Test
    fun offStopEndsWithNothingToUnregister_DECK35() =
        assertStep(State.Off, Event.Stop, State.Ended)

    // ---- Starting ----------------------------------------------------

    @Test
    fun startingRegisteredWatches_DECK35() =
        assertStep(State.Starting, Event.Registered(true), State.Watching)

    @Test
    fun startingRefusedIsUnavailable_DECK35() =
        assertStep(State.Starting, Event.Registered(false), State.Unavailable)

    @Test
    fun startingKeepsAChangeThatBeatTheAnswer_DECK35() =
        assertStep(State.Starting, Event.Changed(1_000), State.Pending(1_000, 1_000, 1), Action.WakeAt(1_500))

    @Test
    fun startingIgnoresASecondStartAndATick_DECK35() {
        assertStep(State.Starting, Event.Start, State.Starting)
        assertStep(State.Starting, Event.Tick(1_000), State.Starting)
    }

    @Test
    fun startingStopUnregisters_DECK35() =
        assertStep(State.Starting, Event.Stop, State.Ended, Action.Unregister)

    // ---- Watching ----------------------------------------------------

    @Test
    fun watchingAChangeWaitsForTheQuietWindow_DECK35() =
        assertStep(State.Watching, Event.Changed(3_000), State.Pending(3_000, 3_000, 1), Action.WakeAt(3_500))

    @Test
    fun watchingIgnoresStartRegisteredAndAStaleTick_DECK35() {
        assertStep(State.Watching, Event.Start, State.Watching)
        assertStep(State.Watching, Event.Registered(true), State.Watching)
        assertStep(State.Watching, Event.Registered(false), State.Watching)
        assertStep(State.Watching, Event.Tick(9_000), State.Watching)
    }

    @Test
    fun watchingStopUnregisters_DECK35() =
        assertStep(State.Watching, Event.Stop, State.Ended, Action.Unregister)

    // ---- Pending -----------------------------------------------------

    @Test
    fun pendingAnotherChangeRestartsTheQuietWindow_DECK35() =
        assertStep(pending, Event.Changed(1_300), State.Pending(1_000, 1_300, 3), Action.WakeAt(1_800))

    @Test
    fun pendingAChangeNearTheCapWakesAtTheCap_DECK35() =
        assertStep(pending, Event.Changed(2_800), State.Pending(1_000, 2_800, 3), Action.WakeAt(3_000))

    @Test
    fun pendingAnEarlyTickWaitsForTheLaterWake_DECK35() =
        assertStep(pending, Event.Tick(1_699), pending)

    @Test
    fun pendingTheDueTickPushesOnce_DECK35() =
        assertStep(pending, Event.Tick(1_700), State.Watching, Action.Push(2))

    @Test
    fun pendingALateTickStillPushes_DECK35() =
        assertStep(pending, Event.Tick(2_500), State.Watching, Action.Push(2))

    @Test
    fun pendingTheCapPushesABurstThatNeverGoesQuiet_DECK35() {
        val burst = State.Pending(firstAtMs = 1_000, lastAtMs = 2_900, changes = 5)
        assertStep(burst, Event.Tick(2_999), burst)
        assertStep(burst, Event.Tick(3_000), State.Watching, Action.Push(5))
    }

    @Test
    fun pendingIgnoresStartAndRegistered_DECK35() {
        assertStep(pending, Event.Start, pending)
        assertStep(pending, Event.Registered(true), pending)
        assertStep(pending, Event.Registered(false), pending)
    }

    @Test
    fun pendingStopUnregistersAndDropsThePush_DECK35() =
        assertStep(pending, Event.Stop, State.Ended, Action.Unregister)

    // ---- Unavailable -------------------------------------------------

    @Test
    fun unavailablePushesNothing_DECK35() {
        assertStep(State.Unavailable, Event.Start, State.Unavailable)
        assertStep(State.Unavailable, Event.Registered(true), State.Unavailable)
        assertStep(State.Unavailable, Event.Registered(false), State.Unavailable)
        assertStep(State.Unavailable, Event.Changed(1_000), State.Unavailable)
        assertStep(State.Unavailable, Event.Tick(1_000), State.Unavailable)
    }

    @Test
    fun unavailableStopEndsWithNothingToUnregister_DECK35() =
        assertStep(State.Unavailable, Event.Stop, State.Ended)

    // ---- Ended -------------------------------------------------------

    @Test
    fun endedIsTerminal_DECK35() {
        for (event in allEvents) assertStep(State.Ended, event, State.Ended)
    }

    // ---- Whole runs --------------------------------------------------

    @Test
    fun everyStateAnswersEveryEvent_DECK35() {
        val states = listOf(State.Off, State.Starting, State.Watching, pending, State.Unavailable, State.Ended)
        for (state in states) for (event in allEvents) step(state, event)
        // Stop ends every state, and only a state with a watch unregisters.
        for (state in states) {
            val (next, actions) = step(state, Event.Stop)
            assertEquals(State.Ended, next)
            val registered = state == State.Starting || state == State.Watching || state is State.Pending
            assertEquals("$state", if (registered) listOf(Action.Unregister) else emptyList<Action>(), actions)
        }
    }

    @Test
    fun aSteadyStreamOfChangesPushesAtTheCapThenAgain_DECK35() {
        var state: State = machine.step(State.Off, Event.Start).first
        state = machine.step(state, Event.Registered(true)).first
        val pushes = ArrayList<Pair<Long, Int>>()
        val wakes = sortedSetOf<Long>()
        // A change every 400 ms for 3.6 s never leaves 500 ms of quiet.
        var t = 1_000L
        while (t <= 10_000L) {
            if (t <= 4_600L && (t - 1_000L) % 400L == 0L) {
                val (next, actions) = machine.step(state, Event.Changed(t))
                state = next
                actions.filterIsInstance<Action.WakeAt>().forEach { wakes.add(it.atMs) }
            }
            if (t in wakes) {
                val (next, actions) = machine.step(state, Event.Tick(t))
                state = next
                actions.filterIsInstance<Action.Push>().forEach { pushes.add(t to it.changes) }
            }
            t += 100L
        }
        // 1000…3000: the 2 s cap pushes those six at 3000 (the change at 3000
        // lands before that tick); the rest (3400…4600, four) go quiet at 5100.
        assertEquals(listOf(3_000L to 6, 5_100L to 4), pushes)
        assertEquals(State.Watching, state)
    }

    private val allEvents = listOf(
        Event.Start, Event.Registered(true), Event.Registered(false),
        Event.Changed(1_000), Event.Tick(1_000), Event.Tick(5_000), Event.Stop,
    )
}
