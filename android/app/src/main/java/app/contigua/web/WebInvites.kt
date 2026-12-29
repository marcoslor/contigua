package app.contigua.web

import android.content.Context
import android.content.Intent
import app.contigua.app.ConnectionsControl
import app.contigua.app.ConnectionsEvent
import app.contigua.app.DeckForegroundService
import app.contigua.app.DeckState
import app.contigua.app.Prefs

/** A browser's QR, from the link that opened the app to the deck that answers it (WEB-2). One at a time, in memory alone. */
object WebInvites {
    private var held: WebInvite? = null

    /** Does nothing for any other intent. */
    fun open(ctx: Context, intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        held = WebInvite.parse(intent.data?.encodedFragment) ?: return
        go(ctx)
    }

    /** Nothing is sent while a switch says no. */
    private fun go(ctx: Context) {
        val off = when {
            !Prefs.isAllowConnections(ctx) -> WebNotice.CONNECTIONS_OFF
            !Prefs.isAllowPairings(ctx) -> WebNotice.PAIRINGS_OFF
            else -> null
        }
        say(off ?: WebNotice.CONNECTING)
        if (off == null) DeckForegroundService.invited(ctx)
    }

    /** The card's own switch: on, and on with it. */
    fun turnOn(ctx: Context) {
        when (DeckState.web) {
            WebNotice.CONNECTIONS_OFF -> ConnectionsControl.send(ctx, ConnectionsEvent.TurnOn)
            WebNotice.PAIRINGS_OFF -> {
                Prefs.setAllowPairings(ctx, true)
                ConnectionsControl.pushGates(ctx)
            }
            else -> return
        }
        if (held != null) go(ctx)
    }

    fun dismiss(ctx: Context) {
        held = null
        say(null)
        if (DeckState.serviceRunning) DeckForegroundService.invited(ctx) // with nothing held: what it is doing ends
    }

    @Synchronized
    internal fun take(): WebInvite? = held.also { held = null }

    private fun say(notice: WebNotice?) {
        DeckState.web = notice
        DeckState.notifyChanged()
    }
}
