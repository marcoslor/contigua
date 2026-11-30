package app.contigua.server

import android.content.Context
import android.os.PowerManager
import android.view.Display

/**
 * Maps the platform's values. An unknown display state (some builds
 * report UNKNOWN for the default display) follows display 0's own
 * interactive flag instead of guessing "off".
 */
fun ScreenState.Companion.of(displayState: Int, interactive: Boolean): ScreenState = when (displayState) {
    Display.STATE_ON -> ScreenState.ON
    Display.STATE_OFF,
    Display.STATE_DOZE,
    Display.STATE_DOZE_SUSPEND,
    Display.STATE_ON_SUSPEND,
    -> ScreenState.OFF
    else -> if (interactive) ScreenState.ON else ScreenState.OFF
}

/**
 * Display 0's state at the caller's UID; null when it cannot be read.
 * Never the global `PowerManager.isInteractive()`: an app window's
 * display group keeps the global wakefulness awake while display 0
 * dozes (WIN-74), so the fallback asks about display 0 by id.
 */
fun ScreenState.Companion.read(ctx: Context?): ScreenState? {
    ctx ?: return null
    return runCatching {
        val pm = ctx.getSystemService(Context.POWER_SERVICE)
            as? PowerManager ?: return@runCatching null
        val state = DisplayProbe.state(Display.DEFAULT_DISPLAY)
        if (state == Display.STATE_UNKNOWN) {
            of(state, panelInteractive(pm))
        } else {
            of(state, interactive = false)
        }
    }.getOrNull()
}

/** Hidden `PowerManager.isInteractive(int displayId)` (Android 14+); false without it. */
private val isInteractiveById: java.lang.reflect.Method? = runCatching {
    PowerManager::class.java.getMethod("isInteractive", Int::class.javaPrimitiveType)
}.getOrNull()

private fun panelInteractive(pm: PowerManager): Boolean =
    runCatching { isInteractiveById?.invoke(pm, Display.DEFAULT_DISPLAY) as? Boolean }
        .getOrNull() ?: false
