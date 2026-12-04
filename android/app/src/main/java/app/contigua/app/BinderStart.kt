package app.contigua.app

import android.content.Context

/** PHONE-32 (issue #288): the process-wide binder hook; the failing tests come first. */
object BinderStart {
    fun isListening(): Boolean = false

    fun onBinder(ctx: Context) = Unit
}
