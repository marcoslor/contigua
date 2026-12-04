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
 * [ShareShortcutPolicy]. It publishes or removes this app's one dynamic sharing
 * shortcut with the platform `ShortcutManager` (no new dependency), off the
 * caller's thread, and only when the plan changes. It touches only this app's
 * own shortcut.
 */
object ShareShortcuts {

    private const val TAG = "ContiguaApp"

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "contigua-share-shortcut").apply { isDaemon = true }
    }

    /** The last plan the system accepted; null until the first one this process. */
    @Volatile private var published: ShareShortcutPlan? = null

    /**
     * Re-reads the inputs and applies the plan. The paired list is the live
     * one while the service runs (a forget empties it before the store does),
     * the stored one otherwise.
     */
    fun update(ctx: Context) {
        val app = ctx.applicationContext ?: ctx
        val paired = if (DeckState.serviceRunning) DeckState.paired.size else Prefs.paired(app).size
        val plan = ShareShortcutPolicy.plan(paired, Prefs.isAllowConnections(app), DeckState.connectedMac)
        if (plan == published) return
        worker.execute { apply(app, plan) }
    }

    private fun apply(ctx: Context, plan: ShareShortcutPlan) {
        if (plan == published) return
        val manager = ctx.getSystemService(ShortcutManager::class.java) ?: return
        runCatching {
            when (plan) {
                ShareShortcutPlan.Remove -> {
                    val ids = listOf(ShareShortcutPolicy.SHORTCUT_ID)
                    manager.removeDynamicShortcuts(ids)
                    manager.removeLongLivedShortcuts(ids)
                }
                is ShareShortcutPlan.Publish -> manager.pushDynamicShortcut(shortcut(ctx, plan.label))
            }
        }.onSuccess {
            published = plan
            // Closed tokens only: never the Mac's name (R-PRIV-1).
            Log.i(TAG, "share shortcut: ${if (plan is ShareShortcutPlan.Publish) "published" else "removed"}") // log-ok: closed tokens
        }.onFailure {
            Log.i(TAG, "share shortcut: failed: ${failureClasses(it)}") // log-ok: class names only
        }
    }

    private fun shortcut(ctx: Context, label: String): ShortcutInfo =
        ShortcutInfo.Builder(ctx, ShareShortcutPolicy.SHORTCUT_ID)
            .setShortLabel(label)
            .setLongLabel(label)
            .setIcon(Icon.createWithResource(ctx, R.mipmap.ic_launcher))
            // Picked from the share sheet, the system delivers the share to
            // ShareActivity (res/xml/shortcuts.xml); from a launcher's
            // long-press it opens the app, never a send with nothing in it.
            .setIntent(Intent(Intent.ACTION_MAIN).setClass(ctx, MainActivity::class.java))
            .setCategories(setOf(ShareShortcutPolicy.CATEGORY))
            .setLongLived(true)
            .setRank(0)
            .build()
}
