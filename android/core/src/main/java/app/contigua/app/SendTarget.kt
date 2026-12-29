package app.contigua.app

import app.contigua.server.PageShareStatus
import app.contigua.server.ShareStatus

/** Which Mac a share goes to (SHARE-39). */
sealed interface SendTarget {
    /** No Mac is connected; the send itself finds out why and says so (SHARE-15). */
    data object Nobody : SendTarget

    /** Straight to [mac]; the toast says its name when it is not the only one. */
    data class To(val mac: ConnectedMac, val saysName: Boolean) : SendTarget

    /** The person picks, the first on top. */
    data class Ask(val macs: List<ConnectedMac>) : SendTarget

    /** The Mac the person named is not connected: nothing goes to another. */
    data class Gone(val name: String) : SendTarget

    companion object {
        /**
         * [named] is the client id a Direct Share target carries; [nameOf] knows
         * the paired Macs. A forgotten Mac has no name left to say.
         */
        fun decide(
            connected: List<ConnectedMac>,
            named: String? = null,
            nameOf: (String) -> String? = { null },
        ): SendTarget {
            if (named != null) {
                val mac = connected.firstOrNull { it.clientId == named }
                    ?: return nameOf(named)?.let(::Gone) ?: Nobody
                return To(mac, saysName = connected.size > 1)
            }
            return when (connected.size) {
                0 -> Nobody
                1 -> To(connected.single(), saysName = false)
                else -> Ask(connected)
            }
        }

        /**
         * The sheet's rows: [byLastUse] first, in its order, then a Mac it does not
         * name, the last to connect first. Only the connected ones are left.
         */
        fun rows(connected: List<ConnectedMac>, byLastUse: List<String>): List<ConnectedMac> {
            val place = byLastUse.withIndex().associate { (i, id) -> id to i }
            return connected.reversed().sortedBy { place[it.clientId] ?: Int.MAX_VALUE }
        }
    }
}

/** The tile's page once the person has picked a Mac: what the plain send answered, as the tile says it. */
fun pageStatus(shareStatus: Int): Int = when (shareStatus) {
    ShareStatus.OK -> PageShareStatus.OK
    ShareStatus.NO_SESSION -> PageShareStatus.NO_SESSION
    ShareStatus.NO_SHELL -> PageShareStatus.NO_SHELL
    else -> PageShareStatus.FAILED
}
