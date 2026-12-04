package app.contigua.app

import android.content.Context
import app.contigua.IDeckService

/**
 * The app process's half of the "Share open webpage" switch (SHARE-25,
 * PHONE-31). The phone owns the stored value (off by default); the shell holds
 * a copy it is pushed at every bind and on every flip, and the Mac's flip
 * comes back through the callback.
 */
object PageReadingSync {

    /** The connected Mac flipped its Browser switch (`onPageReadingChanged`): store it, move the home switch. */
    fun fromMac(ctx: Context, on: Boolean) {
        Prefs.setAllowPageRead(ctx, on)
        DeckState.notifyChanged()
    }

    /**
     * Hands the stored value to the shell. A daemon too old to know the call
     * keeps its own value, which is off: nothing on display 0 is read then.
     */
    fun push(ctx: Context, svc: IDeckService?) {
        val service = svc ?: return
        runCatching { service.setPageReading(Prefs.isAllowPageRead(ctx)) }
    }
}
