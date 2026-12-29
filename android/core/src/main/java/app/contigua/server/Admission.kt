package app.contigua.server

/** What one Mac's slot is doing, as [Admission] needs it ([SlotState] without the session). */
internal enum class SlotUse { LIVE, DRAINING, HANDING }

/**
 * Who has a place on the phone (docs/specs/pairing.md "Who gets in"): a slot for
 * each connected Mac the phone pins, by its fingerprint, and one place for a
 * peer that is pairing. Nothing here is logged but the counts.
 */
internal data class AdmissionState(
    val slots: Map<String, SlotUse> = emptyMap(),
    /** A pairing runs in the one place there is for it. */
    val pairing: Boolean = false,
    /** Ending slots another Mac already waits for: one Mac waits per slot. */
    val awaited: Set<String> = emptySet(),
)

internal sealed interface AdmissionEvent {
    /** A TLS peer said hello; [mac] is null when its certificate cannot be read. */
    data class Connect(val mac: String?, val pinned: Boolean, val join: Boolean = false) : AdmissionEvent

    /** The pairing in the pairing place was allowed: its Mac is pinned now and wants a slot. */
    data class Paired(val mac: String) : AdmissionEvent
}

internal sealed interface AdmissionAnswer {
    /** The Mac has a slot: that slot's own machine decides (PAIR-21, PATH-3). */
    data object OwnSlot : AdmissionAnswer

    /** Create its session in a slot of its own. */
    data object NewSlot : AdmissionAnswer

    /** Create its session in the pairing place; it holds no slot (PAIR-45). */
    data object PairingPlace : AdmissionAnswer

    /** Wait, bounded, for [ending]'s teardown, then ask again (PAIR-43). */
    data class Await(val ending: String) : AdmissionAnswer

    /** `full`: as many Macs as the phone serves are connected. */
    data object Full : AdmissionAnswer

    /** `busy`: another pairing runs, or an unpinned peer named a session (PATH-11). */
    data object Busy : AdmissionAnswer

    /** `no_session`: a pinned Mac joins a session this phone does not have (PATH-11). */
    data object NoSession : AdmissionAnswer
}

/** The one pure rule of who gets in; what happens inside a slot is [SessionSlot]'s. */
internal object Admission {

    /** How many paired Macs the phone serves at once (PAIR-43). */
    const val MAX_MACS = 3

    fun decide(state: AdmissionState, event: AdmissionEvent): AdmissionAnswer = when (event) {
        is AdmissionEvent.Connect -> when {
            !event.pinned || event.mac == null -> when {
                // Never `no_session`: a stranger learns nothing about sessions.
                event.join -> AdmissionAnswer.Busy
                state.slots.size >= MAX_MACS -> AdmissionAnswer.Full
                state.pairing -> AdmissionAnswer.Busy
                else -> AdmissionAnswer.PairingPlace
            }
            event.mac in state.slots -> AdmissionAnswer.OwnSlot
            event.join -> AdmissionAnswer.NoSession
            state.slots.size < MAX_MACS -> AdmissionAnswer.NewSlot
            else -> state.slots.entries
                .firstOrNull { (mac, use) -> use == SlotUse.DRAINING && mac !in state.awaited }
                ?.let { AdmissionAnswer.Await(it.key) }
                ?: AdmissionAnswer.Full
        }
        is AdmissionEvent.Paired -> when {
            // Another connection of this Mac got in the moment it was pinned: that one has the slot.
            event.mac in state.slots -> AdmissionAnswer.Busy
            state.slots.size < MAX_MACS -> AdmissionAnswer.NewSlot
            else -> AdmissionAnswer.Full
        }
    }

    /** A closed token for the log. */
    fun describe(answer: AdmissionAnswer): String = when (answer) {
        AdmissionAnswer.OwnSlot -> "own slot"
        AdmissionAnswer.NewSlot -> "new slot"
        AdmissionAnswer.PairingPlace -> "pairing"
        is AdmissionAnswer.Await -> "wait"
        AdmissionAnswer.Full -> "full"
        AdmissionAnswer.Busy -> "busy"
        AdmissionAnswer.NoSession -> "no session"
    }
}
