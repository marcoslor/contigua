package app.contigua.app

import android.content.Context
import app.contigua.IDeckService

/**
 * The app process's half of "Share notifications and Now Playing" (NOTIFY-1,
 * PHONE-36). The phone owns the stored choice, which is absent until a person
 * makes one; the shell holds a copy it is pushed at every bind and on every
 * flip, and a Mac's flip comes back through the callback.
 */
object NotifySharing {

    /** The person flipped the home's tile. The caller pushes it off the main thread. */
    @Synchronized
    fun choose(ctx: Context, on: Boolean) = Prefs.setShareNotifications(ctx, on)

    /**
     * A Mac changed the switch (`onNotifySharingChanged`): store it and move
     * the home's tile. An [ifUnset] value is a Mac's choice from before the
     * phone owned the switch, and it never replaces one made here, even one
     * made while it was on its way (NOTIFY-27).
     */
    @Synchronized
    fun fromMac(ctx: Context, on: Boolean, ifUnset: Boolean) {
        if (!ifUnset || Prefs.shareNotifications(ctx) == null) Prefs.setShareNotifications(ctx, on)
        DeckState.notifyChanged()
    }

    /**
     * Hands the stored choice to the shell, and again if it changed meanwhile,
     * so two pushes that cross still end on what is stored.
     */
    fun push(ctx: Context, svc: IDeckService?) {
        val service = svc ?: return
        do {
            val stored = Prefs.shareNotifications(ctx)
            val sent = runCatching { service.setNotifySharing(stored != null, stored == true) }.isSuccess
        } while (sent && Prefs.shareNotifications(ctx) != stored)
    }
}
