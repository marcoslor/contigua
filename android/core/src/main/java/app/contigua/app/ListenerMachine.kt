package app.contigua.app

import app.contigua.server.SetupNeeds

/**
 * Who listens for a Mac on this phone (docs/specs/pairing.md PAIR-39): the
 * shell service, which serves everything, or the app itself, which can only
 * pair and say what setup still needs. One pure `(state, event) -> (state,
 * actions)`, so the phone never has two listeners or advertises two ports.
 */
sealed class ListenerState {
    /** Nothing is advertised. [shell]: the shell service serves behind the closed gate. */
    data class Off(val shell: Boolean) : ListenerState()

    /**
     * The shell service is about to serve (an app update, a restart), so the
     * app keeps quiet for a moment instead of advertising a port for a second.
     */
    data object Holding : ListenerState()

    /** The app listens. [pairing]: a Mac is pairing on it right now. */
    data class App(val pairing: Boolean) : ListenerState()

    /** The app still listens because a Mac is pairing on it; the shell service waits. */
    data object ShellWaiting : ListenerState()

    /** The shell service listens. */
    data object Shell : ListenerState()
}

sealed class ListenerEvent {
    /** The deck runs with connections on. [shellExpected]: the shell service should be here in a moment. */
    data class Allowed(val shellExpected: Boolean) : ListenerEvent()

    /** Connections were turned off. */
    data object Refused : ListenerEvent()

    /** The shell service is bound and can serve. */
    data object ShellReady : ListenerEvent()

    /** The shell service is gone. */
    data class ShellLost(val shellExpected: Boolean) : ListenerEvent()

    /** Something the person must fix stands before the shell service. */
    data object ShellNotExpected : ListenerEvent()

    /** [ListenerMachine.HOLD_MS] passed in [ListenerState.Holding]. */
    data object HoldDue : ListenerEvent()

    /** A Mac started pairing on the app's listener. */
    data object PairingOpened : ListenerEvent()

    /** That pairing is over and its last frame is out. */
    data object PairingClosed : ListenerEvent()

    /** The deck stops. */
    data object Stopped : ListenerEvent()
}

enum class ListenerAction {
    /** Start the app's listener and advertise its port. */
    OPEN_APP,

    /** End the app's sessions and stop its listener. */
    CLOSE_APP,

    /** Push the app's state to the shell service and start its server. */
    START_SHELL,

    /** Advertise the shell service's port. */
    ADVERTISE_SHELL,
    STOP_ADVERTISING,

    /** Deliver [ListenerEvent.HoldDue] after [ListenerMachine.HOLD_MS]. */
    ARM_HOLD,
    CANCEL_HOLD,
}

data class ListenerStep(val state: ListenerState, val actions: List<ListenerAction>)

object ListenerMachine {
    /** A bind that works takes a second or two; past this the Mac should hear something. */
    const val HOLD_MS = 5_000L

    /**
     * Whether the shell service should be here in a moment. A process that just
     * started has not heard from a Shizuku that runs, so a missing one proves
     * nothing until [HOLD_MS] after the start.
     */
    fun shellExpected(needs: SetupNeeds, sinceStartMs: Long): Boolean = when (needs) {
        SetupNeeds.STARTING -> true
        SetupNeeds.SHIZUKU_STOPPED -> sinceStartMs < HOLD_MS
        SetupNeeds.SHIZUKU_MISSING, SetupNeeds.SHIZUKU_PERMISSION, SetupNeeds.SHELL_FAILED -> false
    }

    fun step(state: ListenerState, event: ListenerEvent): ListenerStep = when (state) {
        is ListenerState.Off -> when (event) {
            is ListenerEvent.Allowed ->
                if (state.shell) to(ListenerState.Shell, ListenerAction.ADVERTISE_SHELL) else open(event.shellExpected)
            // Serving behind the closed gate: a Mac that has the address is
            // refused by name (PROTOCOL "Transport").
            ListenerEvent.ShellReady -> to(ListenerState.Off(shell = true), ListenerAction.START_SHELL)
            is ListenerEvent.ShellLost, ListenerEvent.Stopped -> to(ListenerState.Off(shell = false))
            ListenerEvent.Refused, ListenerEvent.ShellNotExpected, ListenerEvent.HoldDue,
            ListenerEvent.PairingOpened, ListenerEvent.PairingClosed -> to(state)
        }

        ListenerState.Holding -> when (event) {
            ListenerEvent.ShellReady -> to(
                ListenerState.Shell,
                ListenerAction.CANCEL_HOLD, ListenerAction.START_SHELL, ListenerAction.ADVERTISE_SHELL,
            )
            ListenerEvent.HoldDue -> to(APP, ListenerAction.OPEN_APP)
            ListenerEvent.ShellNotExpected -> to(APP, ListenerAction.CANCEL_HOLD, ListenerAction.OPEN_APP)
            is ListenerEvent.ShellLost ->
                if (event.shellExpected) to(state) else to(APP, ListenerAction.CANCEL_HOLD, ListenerAction.OPEN_APP)
            ListenerEvent.Refused, ListenerEvent.Stopped ->
                to(ListenerState.Off(shell = false), ListenerAction.CANCEL_HOLD)
            is ListenerEvent.Allowed, ListenerEvent.PairingOpened, ListenerEvent.PairingClosed -> to(state)
        }

        is ListenerState.App -> when (event) {
            ListenerEvent.ShellReady -> if (state.pairing) to(ListenerState.ShellWaiting) else handOver()
            ListenerEvent.PairingOpened -> to(ListenerState.App(pairing = true))
            ListenerEvent.PairingClosed -> to(APP)
            ListenerEvent.Refused, ListenerEvent.Stopped -> closeApp(shell = false)
            is ListenerEvent.Allowed, is ListenerEvent.ShellLost, ListenerEvent.ShellNotExpected,
            ListenerEvent.HoldDue -> to(state)
        }

        ListenerState.ShellWaiting -> when (event) {
            ListenerEvent.PairingClosed -> handOver()
            is ListenerEvent.ShellLost -> to(ListenerState.App(pairing = true))
            ListenerEvent.Refused -> closeApp(shell = true, ListenerAction.START_SHELL)
            ListenerEvent.Stopped -> closeApp(shell = false)
            is ListenerEvent.Allowed, ListenerEvent.ShellReady, ListenerEvent.ShellNotExpected,
            ListenerEvent.HoldDue, ListenerEvent.PairingOpened -> to(state)
        }

        ListenerState.Shell -> when (event) {
            // A new binder for a service that never said it was gone: it holds
            // nothing the app vouched for, and its port may be a new one.
            ListenerEvent.ShellReady -> to(state, ListenerAction.START_SHELL, ListenerAction.ADVERTISE_SHELL)
            ListenerEvent.Refused -> to(ListenerState.Off(shell = true), ListenerAction.STOP_ADVERTISING)
            ListenerEvent.Stopped -> to(ListenerState.Off(shell = false), ListenerAction.STOP_ADVERTISING)
            is ListenerEvent.ShellLost -> open(event.shellExpected).let {
                if (it.state == ListenerState.Holding) {
                    it.copy(actions = listOf(ListenerAction.STOP_ADVERTISING) + it.actions)
                } else {
                    it
                }
            }
            is ListenerEvent.Allowed, ListenerEvent.ShellNotExpected, ListenerEvent.HoldDue,
            ListenerEvent.PairingOpened, ListenerEvent.PairingClosed -> to(state)
        }
    }

    private val APP = ListenerState.App(pairing = false)

    private fun open(shellExpected: Boolean): ListenerStep =
        if (shellExpected) to(ListenerState.Holding, ListenerAction.ARM_HOLD) else to(APP, ListenerAction.OPEN_APP)

    private fun handOver(): ListenerStep = to(
        ListenerState.Shell,
        ListenerAction.CLOSE_APP, ListenerAction.START_SHELL, ListenerAction.ADVERTISE_SHELL,
    )

    private fun closeApp(shell: Boolean, vararg then: ListenerAction): ListenerStep = to(
        ListenerState.Off(shell),
        ListenerAction.STOP_ADVERTISING, ListenerAction.CLOSE_APP, *then,
    )

    private fun to(state: ListenerState, vararg actions: ListenerAction) = ListenerStep(state, actions.toList())

    /** A closed token for logs. */
    fun token(state: ListenerState): String = when (state) {
        is ListenerState.Off -> if (state.shell) "off_shell" else "off"
        ListenerState.Holding -> "holding"
        is ListenerState.App -> if (state.pairing) "app_pairing" else "app"
        ListenerState.ShellWaiting -> "shell_waiting"
        ListenerState.Shell -> "shell"
    }

    fun token(event: ListenerEvent): String = when (event) {
        is ListenerEvent.Allowed -> "allowed"
        ListenerEvent.Refused -> "refused"
        ListenerEvent.ShellReady -> "shell_ready"
        is ListenerEvent.ShellLost -> "shell_lost"
        ListenerEvent.ShellNotExpected -> "shell_not_expected"
        ListenerEvent.HoldDue -> "hold_due"
        ListenerEvent.PairingOpened -> "pairing_opened"
        ListenerEvent.PairingClosed -> "pairing_closed"
        ListenerEvent.Stopped -> "stopped"
    }
}
