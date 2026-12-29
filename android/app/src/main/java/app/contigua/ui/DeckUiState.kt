package app.contigua.ui

/**
 * The pure half of the UI: the shape of the state the screens render, and the
 * input → card-state mapping from docs/DESIGN.md §2. No Android types live here
 * so the mappings are JVM-testable.
 */

/** The status-card states in docs/DESIGN.md §2. */
enum class StatusState { READY, CONNECTED, NEEDS_ATTENTION, ERROR }

/** Why the card needs an action; drives the fix button. */
enum class AttentionKind {
    NONE,
    CONNECTIONS_OFF,
    SHIZUKU_NOT_RUNNING,
    SHIZUKU_PERMISSION,
    /** The Mac asked for notifications but this phone's listener grant is missing. */
    NOTIFY_ACCESS,
    /** A pairing prompt is waiting and this phone's notification permission is denied. */
    PAIR_NOTIFY,
    /** R-8/D-4: the Mac app is another protocol version; update that side. */
    VERSION,
    /** ISS-100: the shell binding keeps timing out while Shizuku itself answers. */
    SHELL_NOT_ANSWERING,
    /** Issue #287: Shizuku runs as root and Contigua could not switch to the shell user. */
    SHIZUKU_ROOT_FAILED,
    /** PHONE-26: every mDNS registration failed, so no Mac can find this phone. */
    NOT_VISIBLE,
    RETRY,
}

data class DeckStatus(
    val state: StatusState,
    val attention: AttentionKind,
    /** Ready, but only while the app's task lives (background switch off). */
    val untilTaskClosed: Boolean = false,
    /** PHONE-29: Connections are off until this moment (epoch ms); null when not paused. */
    val pausedUntilMs: Long? = null,
)

/** The inputs the status card depends on. */
data class StatusInput(
    val enabled: Boolean,
    val shizukuRunning: Boolean,
    val shizukuGranted: Boolean,
    val port: Int,
    val connectedMac: String?,
    /** The master gate; false also means "needs attention" while the service runs. */
    val allowConnections: Boolean = true,
    /** The Mac asked for notifications and the phone's listener grant is missing. */
    val notifyNoAccess: Boolean = false,
    /** A pairing prompt is pending and POST_NOTIFICATIONS is denied: its notification cannot show. */
    val pairNotifyMissing: Boolean = false,
    /** R-8/D-4: the sentence naming the other app to update; null until refused. */
    val versionSentence: String? = null,
    /** ISS-100: the binder pings but every bind round times out. */
    val shellNotAnswering: Boolean = false,
    /** Issue #287: root Shizuku's shell-user handoff failed (a root-drop token). */
    val shellRootFailed: Boolean = false,
    /** PHONE-26: the advertisement gave up after its bounded retries. */
    val notVisible: Boolean = false,
    /** PHONE-29: connections are off until this moment; null when not paused. */
    val connectionsPausedUntil: Long? = null,
)

/**
 * Status card mapping. Allow connections off and a broken Shizuku are both
 * "needs attention"; the background switch being off is only information. Only
 * a running server with nothing connected is "ready".
 */
fun mapStatus(input: StatusInput): DeckStatus = when {
    // PHONE-29: a pause is "off" to the card too; it carries its end.
    !input.allowConnections -> DeckStatus(
        StatusState.NEEDS_ATTENTION,
        AttentionKind.CONNECTIONS_OFF,
        pausedUntilMs = input.connectionsPausedUntil,
    )
    !input.shizukuRunning -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_NOT_RUNNING)
    !input.shizukuGranted -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_PERMISSION)
    // ISS-100: Shizuku answers but its shell service never bound; the card
    // names the helper instead of "Couldn't start" and Try again restarts it.
    input.shellNotAnswering ->
        DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHELL_NOT_ANSWERING)
    // Issue #287: a root Shizuku that cannot reach the shell user cannot open
    // windows; the card names the fix (start Shizuku another way).
    input.shellRootFailed ->
        DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_ROOT_FAILED)
    input.notifyNoAccess -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.NOTIFY_ACCESS)
    // A prompt the person cannot see anywhere but the foreground: the home
    // names the permission that would show it (PAIR-6, M8).
    input.pairNotifyMissing -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.PAIR_NOTIFY)
    // R-8/D-4: a refused Mac version stays on the card until a session succeeds.
    // RR-13: a connected Mac wins: another Mac's old app must not overwrite the
    // card of the one serving right now.
    input.connectedMac != null -> DeckStatus(StatusState.CONNECTED, AttentionKind.NONE)
    input.versionSentence != null -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.VERSION)
    // PHONE-26: "Visible to Macs" is a claim; a registration that gave up says
    // so with Try again, and a connected Mac (above) does not need it.
    input.notVisible -> DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.NOT_VISIBLE)
    !input.enabled -> DeckStatus(StatusState.READY, AttentionKind.NONE, untilTaskClosed = true)
    input.port > 0 -> DeckStatus(StatusState.READY, AttentionKind.NONE)
    else -> DeckStatus(StatusState.ERROR, AttentionKind.RETRY)
}

/** The Shizuku onboarding row's four states (docs/UX.md step 2). */
enum class ShizukuUiState { NOT_INSTALLED, NOT_RUNNING, PERMISSION_NEEDED, READY }

fun shizukuUiState(installed: Boolean, running: Boolean, granted: Boolean): ShizukuUiState = when {
    !installed -> ShizukuUiState.NOT_INSTALLED
    !running -> ShizukuUiState.NOT_RUNNING
    !granted -> ShizukuUiState.PERMISSION_NEEDED
    else -> ShizukuUiState.READY
}

/** The first run's screens (PHONE-35): what is true now decides, so nothing is asked twice. */
enum class SetupPage { WELCOME, PAIR, CHECKLIST }

/** What this phone still needs after pairing, in the order it can be done. */
enum class SetupItem { GET_SHIZUKU, START_SHIZUKU, ALLOW_CONTIGUA, KEEP_RUNNING, NOTIFICATIONS }

data class SetupInput(
    val shizuku: ShizukuUiState,
    val keepRunning: Boolean,
    val notificationsGranted: Boolean,
    val pairedCount: Int,
)

/** Each item and whether the phone reports it done. A later Shizuku step stands on the ones before it. */
fun setupItems(input: SetupInput): List<Pair<SetupItem, Boolean>> = listOf(
    SetupItem.GET_SHIZUKU to (input.shizuku != ShizukuUiState.NOT_INSTALLED),
    SetupItem.START_SHIZUKU to
        (input.shizuku == ShizukuUiState.PERMISSION_NEEDED || input.shizuku == ShizukuUiState.READY),
    SetupItem.ALLOW_CONTIGUA to (input.shizuku == ShizukuUiState.READY),
    SetupItem.KEEP_RUNNING to input.keepRunning,
    SetupItem.NOTIFICATIONS to input.notificationsGranted,
)

/** The screen to show; null once there is nothing left to set up. */
fun setupPage(started: Boolean, pairLater: Boolean, input: SetupInput): SetupPage? = when {
    !started && input.pairedCount == 0 -> SetupPage.WELCOME
    input.pairedCount == 0 && !pairLater -> SetupPage.PAIR
    setupItems(input).any { !it.second } -> SetupPage.CHECKLIST
    else -> null
}

data class PairedMacUi(
    val clientId: String,
    val name: String,
    val lastConnected: Long,
    /** True while this Mac has a live session; the row then says "In touch". */
    val connected: Boolean = false,
)

data class PendingPairingUi(
    val requestId: String,
    val macName: String,
    val code: String,
    /** When the prompt stops being answerable (PHONE-8); null shows no countdown. */
    val expiresAtMs: Long? = null,
)

/**
 * The keep-running row's state: the stored pref together with the battery
 * exemption. "On" alone is not honest — Android can still stop the service
 * without the exemption (docs/specs/phone-app.md PHONE-19).
 */
enum class KeepRunningState { OFF, ON_RESTRICTED, ON_EXEMPT }

fun keepRunningState(enabled: Boolean, exempt: Boolean): KeepRunningState = when {
    !enabled -> KeepRunningState.OFF
    exempt -> KeepRunningState.ON_EXEMPT
    else -> KeepRunningState.ON_RESTRICTED
}

data class DeckUiState(
    /** What became of a browser's QR (WEB-2, WEB-7); null with nothing to say. */
    val web: app.contigua.web.WebNotice? = null,
    val onboardingDone: Boolean = false,
    val enabled: Boolean = false,
    /** The pref plus the battery exemption: what the keep-running row says. */
    val keepRunning: KeepRunningState = KeepRunningState.OFF,
    val allowConnections: Boolean = true,
    /** PHONE-29: connections are off until this moment; null when not paused. */
    val connectionsPausedUntil: Long? = null,
    val allowPairings: Boolean = true,
    /** PHONE-31: "Share open webpage" (SHARE-25); off until the person turns it on. */
    val allowPageRead: Boolean = false,
    /** The Mac asked for notifications but this phone's listener grant is missing. */
    val notifyNoAccess: Boolean = false,
    val shizukuInstalled: Boolean = false,
    val shizukuRunning: Boolean = false,
    val shizukuGranted: Boolean = false,
    val port: Int = -1,
    /** What names who is connected: the Mac, or "2 Macs" (PHONE-9); null when none is. */
    val connectedMac: String? = null,
    val windows: Int = 0,
    val paired: List<PairedMacUi> = emptyList(),
    val pending: PendingPairingUi? = null,
    /** R-8/D-4: the other app's update sentence while a version refusal stands. */
    val versionSentence: String? = null,
    val notificationsGranted: Boolean = false,
    val batteryRequested: Boolean = false,
    val wifiName: String? = null,
    val shizuku: ShizukuUiState = ShizukuUiState.NOT_INSTALLED,
    val status: DeckStatus = DeckStatus(StatusState.ERROR, AttentionKind.NONE),
) {
    val setup: SetupInput
        get() = SetupInput(
            shizuku = shizuku,
            keepRunning = keepRunning != KeepRunningState.OFF,
            notificationsGranted = notificationsGranted,
            pairedCount = paired.size,
        )
}
