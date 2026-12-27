package app.contigua.app

import app.contigua.app.ListenerAction.ADVERTISE_SHELL
import app.contigua.app.ListenerAction.ARM_HOLD
import app.contigua.app.ListenerAction.CANCEL_HOLD
import app.contigua.app.ListenerAction.CLOSE_APP
import app.contigua.app.ListenerAction.OPEN_APP
import app.contigua.app.ListenerAction.START_SHELL
import app.contigua.app.ListenerAction.STOP_ADVERTISING
import app.contigua.server.SetupNeeds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [PAIR-39] Who listens for a Mac: every (state, event) pair, and what never happens on any path. */
class ListenerMachineTest {

    private val off = ListenerState.Off(shell = false)
    private val offShell = ListenerState.Off(shell = true)
    private val holding = ListenerState.Holding
    private val app = ListenerState.App(pairing = false)
    private val appPairing = ListenerState.App(pairing = true)
    private val waiting = ListenerState.ShellWaiting
    private val shell = ListenerState.Shell
    private val states = listOf(off, offShell, holding, app, appPairing, waiting, shell)

    private val allowed = ListenerEvent.Allowed(shellExpected = false)
    private val allowedSoon = ListenerEvent.Allowed(shellExpected = true)
    private val refused = ListenerEvent.Refused
    private val ready = ListenerEvent.ShellReady
    private val lost = ListenerEvent.ShellLost(shellExpected = false)
    private val lostSoon = ListenerEvent.ShellLost(shellExpected = true)
    private val notExpected = ListenerEvent.ShellNotExpected
    private val holdDue = ListenerEvent.HoldDue
    private val opened = ListenerEvent.PairingOpened
    private val closed = ListenerEvent.PairingClosed
    private val stopped = ListenerEvent.Stopped
    private val events = listOf(
        allowed, allowedSoon, refused, ready, lost, lostSoon, notExpected, holdDue, opened, closed, stopped,
    )

    /** Every pair that does something; a pair that is not here must change nothing. */
    private val table = mapOf(
        (off to allowed) to ListenerStep(app, listOf(OPEN_APP)),
        (off to allowedSoon) to ListenerStep(holding, listOf(ARM_HOLD)),
        (off to ready) to ListenerStep(offShell, listOf(START_SHELL)),

        (offShell to allowed) to ListenerStep(shell, listOf(ADVERTISE_SHELL)),
        (offShell to allowedSoon) to ListenerStep(shell, listOf(ADVERTISE_SHELL)),
        (offShell to ready) to ListenerStep(offShell, listOf(START_SHELL)),
        (offShell to lost) to ListenerStep(off, emptyList()),
        (offShell to lostSoon) to ListenerStep(off, emptyList()),
        (offShell to stopped) to ListenerStep(off, emptyList()),

        (holding to ready) to ListenerStep(shell, listOf(CANCEL_HOLD, START_SHELL, ADVERTISE_SHELL)),
        (holding to holdDue) to ListenerStep(app, listOf(OPEN_APP)),
        (holding to notExpected) to ListenerStep(app, listOf(CANCEL_HOLD, OPEN_APP)),
        (holding to lost) to ListenerStep(app, listOf(CANCEL_HOLD, OPEN_APP)),
        (holding to refused) to ListenerStep(off, listOf(CANCEL_HOLD)),
        (holding to stopped) to ListenerStep(off, listOf(CANCEL_HOLD)),

        (app to ready) to ListenerStep(shell, listOf(CLOSE_APP, START_SHELL, ADVERTISE_SHELL)),
        (app to opened) to ListenerStep(appPairing, emptyList()),
        (app to refused) to ListenerStep(off, listOf(STOP_ADVERTISING, CLOSE_APP)),
        (app to stopped) to ListenerStep(off, listOf(STOP_ADVERTISING, CLOSE_APP)),

        (appPairing to ready) to ListenerStep(waiting, emptyList()),
        (appPairing to closed) to ListenerStep(app, emptyList()),
        (appPairing to refused) to ListenerStep(off, listOf(STOP_ADVERTISING, CLOSE_APP)),
        (appPairing to stopped) to ListenerStep(off, listOf(STOP_ADVERTISING, CLOSE_APP)),

        (waiting to closed) to ListenerStep(shell, listOf(CLOSE_APP, START_SHELL, ADVERTISE_SHELL)),
        (waiting to lost) to ListenerStep(appPairing, emptyList()),
        (waiting to lostSoon) to ListenerStep(appPairing, emptyList()),
        (waiting to refused) to ListenerStep(offShell, listOf(STOP_ADVERTISING, CLOSE_APP, START_SHELL)),
        (waiting to stopped) to ListenerStep(off, listOf(STOP_ADVERTISING, CLOSE_APP)),

        (shell to ready) to ListenerStep(shell, listOf(START_SHELL, ADVERTISE_SHELL)),
        (shell to refused) to ListenerStep(offShell, listOf(STOP_ADVERTISING)),
        (shell to lost) to ListenerStep(app, listOf(OPEN_APP)),
        (shell to lostSoon) to ListenerStep(holding, listOf(STOP_ADVERTISING, ARM_HOLD)),
        (shell to stopped) to ListenerStep(off, listOf(STOP_ADVERTISING)),
    )

    @Test
    fun `PAIR-39 every state answers every event as the table says`() {
        for (state in states) for (event in events) {
            assertEquals(
                "$state + $event",
                table[state to event] ?: ListenerStep(state, emptyList()),
                ListenerMachine.step(state, event),
            )
        }
    }

    /** What the actions leave behind, so the rules below hold on every path and not only in the table. */
    private data class World(
        val state: ListenerState,
        val appListens: Boolean = false,
        val shellServes: Boolean = false,
        val advertised: String? = null,
        val held: Boolean = false,
    ) {
        fun after(event: ListenerEvent): World {
            var next = when (event) {
                // The service died with its server.
                is ListenerEvent.ShellLost -> copy(shellServes = false)
                ListenerEvent.HoldDue -> copy(held = false)
                else -> this
            }
            val step = ListenerMachine.step(state, event)
            for (action in step.actions) {
                next = when (action) {
                    OPEN_APP -> next.copy(appListens = true, advertised = "app")
                    CLOSE_APP -> next.copy(appListens = false)
                    START_SHELL -> {
                        assertFalse("two listeners: $this + $event", next.appListens)
                        next.copy(shellServes = true)
                    }
                    ADVERTISE_SHELL -> next.copy(advertised = "shell")
                    STOP_ADVERTISING -> next.copy(advertised = null)
                    ARM_HOLD -> next.copy(held = true)
                    CANCEL_HOLD -> next.copy(held = false)
                }
            }
            return next.copy(state = step.state)
        }
    }

    @Test
    fun `PAIR-39 no path has two listeners or advertises a port nobody serves`() {
        val seen = LinkedHashSet<World>()
        val open = ArrayDeque(listOf(World(off)))
        while (open.isNotEmpty()) {
            val world = open.removeFirst()
            if (!seen.add(world)) continue
            assertEquals("$world", world.state is ListenerState.App || world.state == waiting, world.appListens)
            if (world.advertised == "app") assertTrue("$world", world.appListens)
            if (world.advertised == "shell") assertTrue("$world", world.shellServes)
            when (world.state) {
                is ListenerState.Off, holding -> assertEquals("$world", null, world.advertised)
                is ListenerState.App, waiting -> assertEquals("$world", "app", world.advertised)
                else -> assertEquals("$world", "shell", world.advertised)
            }
            assertEquals("a timer nobody waits for: $world", world.state == holding, world.held)
            for (event in events) {
                if (event == holdDue && !world.held) continue
                open.addLast(world.after(event))
            }
        }
        assertEquals("every state is reachable", states.toSet(), seen.map { it.state }.toSet())
    }

    @Test
    fun `PAIR-39 a fresh process waits for a Shizuku it has not heard from yet`() {
        fun expected(needs: SetupNeeds, sinceStartMs: Long) = ListenerMachine.shellExpected(needs, sinceStartMs)
        assertTrue(expected(SetupNeeds.SHIZUKU_STOPPED, 0))
        assertFalse(expected(SetupNeeds.SHIZUKU_STOPPED, ListenerMachine.HOLD_MS))
        for (at in listOf(0L, ListenerMachine.HOLD_MS)) {
            assertTrue(expected(SetupNeeds.STARTING, at))
            for (needs in listOf(SetupNeeds.SHIZUKU_MISSING, SetupNeeds.SHIZUKU_PERMISSION, SetupNeeds.SHELL_FAILED)) {
                assertFalse("$needs", expected(needs, at))
            }
        }
    }

    @Test
    fun `PAIR-39 every state and event has its own log token`() {
        assertEquals(states.size, states.map(ListenerMachine::token).toSet().size)
        // The two flavours of Allowed and of ShellLost share a token.
        assertEquals(events.size - 2, events.map(ListenerMachine::token).toSet().size)
    }
}
