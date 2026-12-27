package app.contigua.app

import app.contigua.server.AppPush
import app.contigua.server.SetupServer

/**
 * The running deck's own listener (PAIR-39), for the callers that change what
 * the app vouches for without knowing who listens: [Prefs.pushState] and
 * [ConnectionsControl.pushGates]. Nothing is held while the deck is off.
 */
internal object SetupListener {

    @Volatile private var server: SetupServer? = null

    fun attach(server: SetupServer) {
        this.server = server
    }

    fun detach() {
        server = null
    }

    /** The identity and the paired Macs, as the shell service gets them. */
    fun vouch(json: String) {
        val running = server ?: return
        AppPush.parse(json)?.let { running.push(it.linked) }
    }

    fun applyGates() {
        server?.applyGates()
    }
}
