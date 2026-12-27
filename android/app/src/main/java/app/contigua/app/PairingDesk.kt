package app.contigua.app

/** The one open pairing request and how far its answer is (PAIR-42); any thread. */
internal object PairingDesk {
    private var open = ""
    private var state = PairingCheckState.ENDED

    /** A Mac asks to pair. */
    @Synchronized
    fun open(requestId: String) {
        open = requestId
        state = PairingCheckState.ASKING
    }

    /** Where [requestId] is now; a request that is not the open one has ended. */
    @Synchronized
    fun state(requestId: String): PairingCheckState =
        if (requestId == open) state else PairingCheckState.ENDED

    @Synchronized
    fun on(requestId: String, event: PairingCheckEvent): PairingCheckState {
        if (requestId == open) state = PairingCheck.next(state, event)
        return state(requestId)
    }
}
