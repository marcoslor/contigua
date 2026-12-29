package app.contigua.app

import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.util.Log
import app.contigua.R
import app.contigua.server.failureClasses
import java.util.concurrent.Executors

/**
 * Direct Share (docs/specs/share-clipboard.md SHARE-22): the platform side of
 * [ShareShortcutPolicy]. It publishes this app's dynamic sharing shortcuts, one
 * for each connected Mac, with the platform `ShortcutManager` (no new
 * dependency), off the caller's thread, and only when the plan changes. It
 * touches only this app's own shortcuts.
 */
object ShareShortcuts {

    private const val TAG = "ContiguaApp"

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "contigua-share-shortcut").apply { isDaemon = true }
    }

    /** The last plan the system accepted; null until the first one this process. */
    @Volatile private var published: List<ShareShortcut>? = null

    /**
     * Re-reads the inputs and applies the plan. The paired list is the live
     * one while the service runs (a forget empties it before the store does),
     * the stored one otherwise.
     */
    fun update(ctx: Context) {
        val app = ctx.applicationContext ?: ctx
        val paired = if (DeckState.serviceRunning) DeckState.paired.count { !it.isBrowser } else Prefs.paired(app).count { !it.isBrowser }
        val plan = ShareShortcutPolicy.plan(paired, Prefs.isAllowConnections(app), DeckState.shareTargets)
        if (plan == published) return
        worker.execute { apply(app, plan) }
    }

    private fun apply(ctx: Context, plan: List<ShareShortcut>) {
        if (plan == published) return
        val manager = ctx.getSystemService(ShortcutManager::class.java) ?: return
        runCatching {
            // What an earlier process published counts too: a Mac may have left since.
            val old = manager.getShortcuts(ShortcutManager.FLAG_MATCH_DYNAMIC or ShortcutManager.FLAG_MATCH_CACHED)
                .map { it.id } - plan.map { it.id }.toSet()
            if (old.isNotEmpty()) {
                manager.removeDynamicShortcuts(old)
                manager.removeLongLivedShortcuts(old)
            }
            plan.forEachIndexed { rank, one -> manager.pushDynamicShortcut(shortcut(ctx, one, rank)) }
        }.onSuccess {
            published = plan
            // Closed tokens only: never the Mac's name (R-PRIV-1).
            Log.i(TAG, "share shortcuts: ${plan.size}") // log-ok: a count
        }.onFailure {
            Log.i(TAG, "share shortcut: failed: ${failureClasses(it)}") // log-ok: class names only
        }
    }

    private fun shortcut(ctx: Context, one: ShareShortcut, rank: Int): ShortcutInfo =
        ShortcutInfo.Builder(ctx, one.id)
            .setShortLabel(one.label)
            .setLongLabel(one.label)
            .setIcon(Icon.createWithResource(ctx, R.mipmap.ic_launcher))
            // Picked from the share sheet, the system delivers the share to
            // ShareActivity (res/xml/shortcuts.xml); from a launcher's
            // long-press it opens the app, never a send with nothing in it.
            .setIntent(Intent(Intent.ACTION_MAIN).setClass(ctx, MainActivity::class.java))
            .setCategories(setOf(ShareShortcutPolicy.CATEGORY))
            .setLongLived(true)
            .setRank(rank)
            .build()
}
