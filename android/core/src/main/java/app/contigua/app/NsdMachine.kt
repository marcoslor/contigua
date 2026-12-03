package app.contigua.app

/**
 * The mDNS advertisement's lifecycle (docs/specs/phone-app.md PHONE-1, PHONE-2,
 * PHONE-26): one pure `(state, event) -> (state, actions)` so the card never
 * claims "Visible to Macs" for a registration that failed, and a failure is
 * retried with a bounded backoff before the card says so.
 *
 * The platform side (`NsdAdvertiser`) runs the actions and feeds back the
 * events; nothing here touches Android.
 */
sealed class NsdState {
    /** Not advertising and not asked to (no port, connections off, stopped). */
    data object Idle : NsdState()

    /** A registration is in flight; [attempt] counts from 1. */
    data class Registering(val attempt: Int) : NsdState()

    /** The system confirmed the registration: Macs on this network can find the phone. */
    data object Advertised : NsdState()

    /** Attempt [attempt] failed and a retry is scheduled. */
    data class Retrying(val attempt: Int) : NsdState()

    /** Every attempt failed: the card says "Not visible to Macs" with Try again. */
    data object GaveUp : NsdState()
}

sealed class NsdEvent {
    /** Advertise (again): the port, the name or a gate changed. */
    data object Start : NsdEvent()

    /** Stop advertising: connections off, the server stopped or the service ends. */
    data object Stop : NsdEvent()

    /** The current registration succeeded. */
    data object Registered : NsdEvent()

    /** The current registration failed with the platform's error code. */
    data class Failed(val errorCode: Int) : NsdEvent()

    /** The scheduled retry's delay ran out. */
    data object RetryDue : NsdEvent()

    /** The default network changed (another Wi-Fi, or Wi-Fi came back). */
    data object NetworkChanged : NsdEvent()

    /** The app came to the foreground, or the person tapped Try again. */
    data object Kick : NsdEvent()
}

sealed class NsdAction {
    /** Drop any earlier registration and register the service again. */
    data object Register : NsdAction()

    /** Unregister the service. */
    data object Unregister : NsdAction()

    /** Deliver [NsdEvent.RetryDue] after [delayMs]. */
    data class ScheduleRetry(val delayMs: Long) : NsdAction()

    /** Drop a scheduled [NsdEvent.RetryDue]. */
    data object CancelRetry : NsdAction()
}

data class NsdStep(val state: NsdState, val actions: List<NsdAction>)

object NsdMachine {
    /** Registrations tried before the card gives up (the first one included). */
    const val MAX_ATTEMPTS = 4

    /** The first retry's delay; each later one doubles it (2 s, 4 s, 8 s). */
    const val BASE_BACKOFF_MS = 2_000L

    /** The delay after attempt [attempt] failed. */
    fun backoffMs(attempt: Int): Long = BASE_BACKOFF_MS shl (attempt - 1).coerceIn(0, 10)

    /** Only a phone that gave up says it is not visible; retrying still is "trying". */
    fun notVisible(state: NsdState): Boolean = state == NsdState.GaveUp

    private val register = listOf(NsdAction.Register)
    private val restart = listOf(NsdAction.CancelRetry, NsdAction.Register)
    private val stop = listOf(NsdAction.CancelRetry, NsdAction.Unregister)

    fun step(state: NsdState, event: NsdEvent): NsdStep = when (state) {
        NsdState.Idle -> when (event) {
            NsdEvent.Start -> NsdStep(NsdState.Registering(1), register)
            // Nothing is wanted: a late callback, a network change or the app
            // coming back must not start an advertisement nobody asked for.
            NsdEvent.Stop, NsdEvent.Registered, is NsdEvent.Failed, NsdEvent.RetryDue,
            NsdEvent.NetworkChanged, NsdEvent.Kick -> NsdStep(state, emptyList())
        }

        is NsdState.Registering -> when (event) {
            NsdEvent.Start, NsdEvent.NetworkChanged -> NsdStep(NsdState.Registering(1), register)
            NsdEvent.Stop -> NsdStep(NsdState.Idle, stop)
            NsdEvent.Registered -> NsdStep(NsdState.Advertised, emptyList())
            is NsdEvent.Failed -> failed(state.attempt)
            // One registration is already in flight: its answer decides.
            NsdEvent.RetryDue, NsdEvent.Kick -> NsdStep(state, emptyList())
        }

        NsdState.Advertised -> when (event) {
            // A new port or name, or a new network: the old record is stale.
            NsdEvent.Start, NsdEvent.NetworkChanged -> NsdStep(NsdState.Registering(1), register)
            NsdEvent.Stop -> NsdStep(NsdState.Idle, stop)
            // The system dropped the registration after confirming it.
            is NsdEvent.Failed -> failed(1)
            NsdEvent.Registered, NsdEvent.RetryDue, NsdEvent.Kick -> NsdStep(state, emptyList())
        }

        is NsdState.Retrying -> when (event) {
            NsdEvent.RetryDue -> NsdStep(NsdState.Registering(state.attempt + 1), register)
            // A fresh reason to expect success: try now, with a fresh budget.
            NsdEvent.Start, NsdEvent.NetworkChanged, NsdEvent.Kick ->
                NsdStep(NsdState.Registering(1), restart)
            NsdEvent.Stop -> NsdStep(NsdState.Idle, stop)
            // No registration is in flight: a callback now is a stale one.
            NsdEvent.Registered, is NsdEvent.Failed -> NsdStep(state, emptyList())
        }

        NsdState.GaveUp -> when (event) {
            NsdEvent.Start, NsdEvent.NetworkChanged, NsdEvent.Kick ->
                NsdStep(NsdState.Registering(1), register)
            NsdEvent.Stop -> NsdStep(NsdState.Idle, stop)
            NsdEvent.Registered, is NsdEvent.Failed, NsdEvent.RetryDue -> NsdStep(state, emptyList())
        }
    }

    private fun failed(attempt: Int): NsdStep =
        if (attempt >= MAX_ATTEMPTS) {
            NsdStep(NsdState.GaveUp, emptyList())
        } else {
            NsdStep(NsdState.Retrying(attempt), listOf(NsdAction.ScheduleRetry(backoffMs(attempt))))
        }

    /** A closed token for logs: the state's name and attempt, never a name or address. */
    fun token(state: NsdState): String = when (state) {
        NsdState.Idle -> "idle"
        is NsdState.Registering -> "registering:${state.attempt}"
        NsdState.Advertised -> "advertised"
        is NsdState.Retrying -> "retrying:${state.attempt}"
        NsdState.GaveUp -> "gave_up"
    }
}
