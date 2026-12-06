package app.contigua.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import rikka.shizuku.Shizuku

/**
 * Shizuku's binder reaching this process starts the deck when the background
 * switch is on and no deck runs (docs/specs/phone-app.md PHONE-32, issue #288).
 *
 * A Shizuku server that starts or restarts pushes its binder to the app's
 * Shizuku provider, and starts the app's process for it when the process is
 * gone. Such a process runs no deck: [ShizukuClient] is attached only by the
 * deck and the notification listener, so it never heard the binder and the
 * shell service stayed unbound until the person opened the app. This listener
 * is registered from [DeckApplication], before any component of the process
 * runs, and lives as long as the process. The deck's own attach then binds;
 * nothing here binds or keeps binding state.
 */
object BinderStart {

    private const val TAG = "ContiguaApp"

    private val main = Handler(Looper.getMainLooper())

    @Volatile private var app: Context? = null

    @Volatile private var listening = false

    private val listener = Shizuku.OnBinderReceivedListener {
        val ctx = app ?: return@OnBinderReceivedListener
        if (Looper.myLooper() == Looper.getMainLooper()) onBinder(ctx) else main.post { onBinder(ctx) }
    }

    /** Whether the process-wide listener is registered. */
    fun isListening(): Boolean = listening

    /**
     * Listen for the binder for the life of the process. Sticky: a binder the
     * provider received before this ran is replayed at once.
     */
    fun register(context: Context) {
        app = context.applicationContext
        if (listening) return
        listening = runCatching { Shizuku.addBinderReceivedListenerSticky(listener) }
            .onFailure { Log.i(TAG, "deck start: binder listener refused ${it.javaClass.simpleName}") } // log-ok: class only
            .isSuccess
    }

    /** The binder is here: start the deck if the switch asks for it and none runs. */
    fun onBinder(ctx: Context) {
        if (!startsDeckOnBinder(Prefs.isEnabled(ctx), DeckState.serviceRunning)) return
        Log.i(TAG, "deck start: binder --start-deck--> Starting") // log-ok: closed tokens
        // A start the system refuses (a background start limit) must not crash
        // the process the provider just started.
        runCatching { DeckForegroundService.start(ctx) }
            .onFailure { Log.i(TAG, "deck start: binder start refused ${it.javaClass.simpleName}") } // log-ok: class only
    }
}
