package app.contigua.app

/**
 * Trusting a new Mac takes Allow and then the phone's own fingerprint or PIN
 * (docs/specs/pairing.md PAIR-42). One request's way through that, pure: only
 * [Allowed][PairingCheckState.ALLOWED] may be answered with an allow.
 */
enum class PairingCheckState {
    /** The prompt is up; nobody has answered. */
    ASKING,

    /** Allow was tapped; the system asks for the fingerprint or PIN. */
    CHECKING,
    ALLOWED,
    DENIED,

    /** The Mac hung up, or 120 s passed. */
    ENDED,
}

sealed class PairingCheckEvent {
    /** Allow was tapped. [locks]: this phone has a screen lock to check against. */
    data class Allow(val locks: Boolean) : PairingCheckEvent()

    data object Deny : PairingCheckEvent()

    /** The system accepted the fingerprint or PIN. */
    data object Passed : PairingCheckEvent()

    /** The check was cancelled, failed, or could not be shown. */
    data object NotPassed : PairingCheckEvent()

    /** The request is over on the wire. */
    data object Ended : PairingCheckEvent()
}

object PairingCheck {
    fun next(state: PairingCheckState, event: PairingCheckEvent): PairingCheckState = when (state) {
        PairingCheckState.ASKING -> when (event) {
            is PairingCheckEvent.Allow -> if (event.locks) PairingCheckState.CHECKING else PairingCheckState.ALLOWED
            PairingCheckEvent.Deny -> PairingCheckState.DENIED
            PairingCheckEvent.Ended -> PairingCheckState.ENDED
            // A result nobody asked for proves nothing.
            PairingCheckEvent.Passed, PairingCheckEvent.NotPassed -> state
        }
        PairingCheckState.CHECKING -> when (event) {
            PairingCheckEvent.Passed -> PairingCheckState.ALLOWED
            PairingCheckEvent.NotPassed -> PairingCheckState.ASKING
            PairingCheckEvent.Deny -> PairingCheckState.DENIED
            PairingCheckEvent.Ended -> PairingCheckState.ENDED
            is PairingCheckEvent.Allow -> state
        }
        PairingCheckState.ALLOWED, PairingCheckState.DENIED, PairingCheckState.ENDED -> state
    }
}
