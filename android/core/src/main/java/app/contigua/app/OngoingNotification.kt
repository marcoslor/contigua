package app.contigua.app

/**
 * What the foreground service's ongoing notification says (docs/specs/phone-app.md
 * PHONE-6). Plain Kotlin so every input → text choice is a JVM test.
 *
 * The notification is the only place the person sees the service's own state
 * when the app is closed, so it must never flatter it: with connections off it
 * says so instead of "Ready for your Mac", and a Shizuku that cannot serve says
 * which way it broke instead of "Starting…" forever. It never names a port
 * (PHONE-2, PHONE-6).
 */
enum class OngoingKind {
    /** Connected to <Mac name>, or to N Macs, · N window(s). */
    CONNECTED,

    /** The master gate is off: nothing is advertised and no Mac is served. */
    CONNECTIONS_OFF,

    /** Root Shizuku could not switch to the shell user (PHONE-20). */
    ROOT,

    /** Shizuku is not installed on this phone. */
    NOT_INSTALLED,

    /** Shizuku is installed but its server is not running. */
    NOT_RUNNING,

    /** Shizuku runs but Contigua's permission is missing. */
    PERMISSION,

    /** Shizuku answers but its shell service could not be bound or routed. */
    NOT_ANSWERING,

    /** Listening, nothing connected. */
    READY,

    /** Shizuku runs and is granted, and the port is not up yet. */
    STARTING,
}

/** The notification's content: a kind and, while connected, the Mac and its windows. */
data class OngoingUi(
    val kind: OngoingKind,
    /** The live Mac's name while [OngoingKind.CONNECTED]; null otherwise. */
    val macName: String? = null,
    /** The open windows of every connected Mac. */
    val windows: Int = 0,
    /** How many Macs are connected; with several the text counts them. */
    val macs: Int = 0,
) {
    /** Only "Connections are off" carries the one action that fixes it (PHONE-6). */
    val showTurnOn: Boolean get() = kind == OngoingKind.CONNECTIONS_OFF
}

/** Every fact the ongoing notification's text depends on. */
data class OngoingInput(
    /** The connected Macs; empty when none is. */
    val connected: List<ConnectedMac> = emptyList(),
    /** The master gate; false means the phone is deliberately unreachable. */
    val allowConnections: Boolean = true,
    /** The shell service answered and `startServer` returned a port. */
    val serviceReady: Boolean = false,
    val port: Int = -1,
    val shizukuInstalled: Boolean = true,
    val shizukuRunning: Boolean = true,
    val permissionGranted: Boolean = true,
    /** The binding's last failure, or null while nothing has failed. */
    val shellFailure: ShellFailure? = null,
)

/**
 * The notification's content, in PHONE-6's precedence: a connected Mac, then
 * the master gate, then the ways Shizuku cannot serve, then the port.
 *
 * A Shizuku that is not running, or a grant that is missing, is a standing
 * state of the phone rather than a step of the current try, so it is named at
 * once; "Starting…" is left for the one honest case — Shizuku runs and is
 * granted and the port is not up yet, which includes an in-flight bind round.
 */
fun ongoingUi(input: OngoingInput): OngoingUi = when {
    input.connected.isNotEmpty() ->
        OngoingUi(
            OngoingKind.CONNECTED,
            macName = input.connected.singleOrNull()?.name,
            windows = input.connected.sumOf { it.windows },
            macs = input.connected.size,
        )
    // Off by the person's own switch: no Mac can connect, so "Ready" would lie.
    !input.allowConnections -> OngoingUi(OngoingKind.CONNECTIONS_OFF)
    input.shellFailure?.isRootDropFailure() == true -> OngoingUi(OngoingKind.ROOT)
    input.shellFailure != null -> OngoingUi(OngoingKind.NOT_ANSWERING)
    !input.shizukuInstalled -> OngoingUi(OngoingKind.NOT_INSTALLED)
    !input.shizukuRunning -> OngoingUi(OngoingKind.NOT_RUNNING)
    !input.permissionGranted -> OngoingUi(OngoingKind.PERMISSION)
    input.serviceReady && input.port > 0 -> OngoingUi(OngoingKind.READY)
    else -> OngoingUi(OngoingKind.STARTING)
}
