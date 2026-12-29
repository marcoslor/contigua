package app.contigua.app

/** One connected Mac as the app shows it: its paired client id, its name, its open windows. */
data class ConnectedMac(val clientId: String, val name: String, val windows: Int = 0)

/** Folds the shell's one-Mac-at-a-time session changes into the list, in the order they connected. Pure. */
object ConnectedMacs {
    fun changed(
        macs: List<ConnectedMac>,
        connected: Boolean,
        clientId: String?,
        name: String?,
        windows: Int,
    ): List<ConnectedMac> {
        // A session that ended before it had an id was never in the list.
        if (clientId == null) return macs
        if (!connected) return macs.filterNot { it.clientId == clientId }
        val now = ConnectedMac(clientId, name.orEmpty(), windows)
        return if (macs.any { it.clientId == clientId }) {
            macs.map { if (it.clientId == clientId) now else it }
        } else {
            macs + now
        }
    }
}

/**
 * Client ids to the names the phone says (PAIR-46): of two Macs with one name,
 * the one paired later gets " 2". [paired] is in the order they paired.
 */
fun distinctNames(paired: List<Pair<String, String>>): Map<String, String> {
    val taken = HashSet<String>()
    return paired.associate { (id, given) ->
        var name = given
        var next = 2
        while (!taken.add(name)) name = "$given ${next++}"
        id to name
    }
}
