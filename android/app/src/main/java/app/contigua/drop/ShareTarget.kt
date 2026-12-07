package app.contigua.drop

import android.content.Intent

/**
 * The aimed half of a drop's share (SHARE-17): [send] goes straight to the
 * window's package when that package resolves it, with no chooser. False
 * sends the caller to the chooser. Its log lines carry the outcome, the count
 * and the type, never the target package (R-PRIV-1).
 */
internal object ShareTarget {

    fun offer(
        send: Intent,
        target: String,
        count: Int,
        type: String,
        resolves: (Intent) -> Boolean,
        start: (Intent) -> Unit,
        log: (String) -> Unit,
    ): Boolean {
        val aimed = Intent(send).setPackage(target)
        val resolved = resolves(aimed)
        log("share: target resolves=$resolved")
        if (!resolved) return false
        val started = runCatching { start(aimed) }
            .onFailure { log("share: target did not start: ${it.javaClass.simpleName}") }
            .isSuccess
        if (started) log("share offered for $count file(s) to the target ($type)")
        return started
    }
}
