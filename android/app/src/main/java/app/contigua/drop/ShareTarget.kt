package app.contigua.drop

import android.content.ComponentName
import android.content.Intent

/**
 * The aimed half of a drop's share (SHARE-17): [send] goes to the window's
 * package. One way in is started at once; several are the person's choice, in
 * a chooser of that package alone. False, for a package with none, sends the
 * caller to the chooser of every app. Its log lines carry the outcome, the count
 * and the type, never the target package (R-PRIV-1).
 */
internal object ShareTarget {

    fun offer(
        send: Intent,
        target: String,
        way: String?,
        count: Int,
        type: String,
        choices: (Intent) -> Int,
        start: (Intent) -> Unit,
        choose: (Intent) -> Unit,
        log: (String) -> Unit,
        shortcut: String? = null,
    ): Boolean {
        val aimed = Intent(send).setPackage(target)
        // The person already chose on the Mac (SHARE-27).
        val picked = way?.let(ComponentName::unflattenFromString)
        if (picked != null) {
            aimed.component = picked
            // SHARE-28: the chat, as Android's own share sheet names it to the app.
            shortcut?.let { aimed.putExtra(Intent.EXTRA_SHORTCUT_ID, it) }
        }
        val ways = if (picked != null) 1 else choices(aimed)
        log("share: target choices=$ways")
        if (ways == 0) return false
        val started = runCatching { if (ways == 1) start(aimed) else choose(aimed) }
            .onFailure { log("share: target did not start: ${it.javaClass.simpleName}") }
            .isSuccess
        if (started) log("share offered for $count file(s) to the target ($type)")
        return started
    }
}
