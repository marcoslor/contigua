package app.contigua.server

/**
 * What the phone answers one Mac's `hello` (docs/PROTOCOL.md "Session
 * handshake" 3). One pure judgement for every session that takes a `hello`, so
 * the app's own listener (PAIR-39) can never be more lenient than the shell's.
 */
internal sealed interface HelloVerdict {
    /** The phone pins this Mac and its certificate is the pinned one. */
    data class Known(val client: PairedClient) : HelloVerdict

    /** An unknown Mac whose person asked to pair: wait for its `pair.request`. */
    data object Pair : HelloVerdict

    /** Send this error, then close. [why] is a closed reason for the log. */
    data class Refuse(val code: String, val message: String, val why: String) : HelloVerdict

    /** PAIR-12: a peer the phone pins nothing for learns nothing at all. */
    data object CloseSilent : HelloVerdict

    companion object {
        fun judge(
            gates: GateSettings?,
            clients: List<PairedClient>,
            clientId: String,
            isPairing: Boolean,
            peerFingerprint: () -> ByteArray,
        ): HelloVerdict {
            // The Mac names itself by a stable id; the TLS channel then has to
            // prove it is still that Mac (docs/design/e2ee.md §7).
            val client = clients.firstOrNull { it.clientId == clientId }
            val decision = ConnectionGate.decide(gates, isPaired = client != null, isPairing = isPairing)
            refusal(decision)?.let { return it }
            if (decision == GateDecision.CLOSE_SILENT) return CloseSilent
            if (client == null) return Pair
            val peer = peerFingerprint()
            val stored = runCatching { hexToBytes(client.macFpHex) }.getOrNull()
                ?: return Refuse("bad_pin", "bad stored pin", "bad stored pin")
            if (peer.size != 32 || stored.size != 32 || !peer.contentEquals(stored)) {
                return Refuse("bad_pin", "this Mac's certificate changed; pair again", "certificate changed")
            }
            return Known(client)
        }

        /** The gate's refusal as it goes on the wire; null when the gate refuses nothing out loud. */
        fun refusal(decision: GateDecision): Refuse? = when (decision) {
            GateDecision.REFUSE_CONNECTIONS_OFF ->
                Refuse("connections_off", "the phone is not accepting connections", "connections off")
            GateDecision.REFUSE_PAIRING_OFF ->
                Refuse("pairing_off", "the phone is not accepting new pairings", "pairing off")
            // The Mac holds our pin but we hold none of its: say so at once
            // instead of waiting for a pair.request it will never send.
            GateDecision.NOT_PAIRED ->
                Refuse("not_paired", "this phone has no pairing with this Mac", "no pairing for this Mac")
            GateDecision.CLOSE_SILENT, GateDecision.ACCEPT -> null
        }
    }
}
