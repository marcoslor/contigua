package app.contigua.app

import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import app.contigua.R
import app.contigua.server.failureClasses

/**
 * Publishes the **Send to Mac** Direct Share target (SHARE-21, PHONE-27) while
 * a Mac is paired and removes it when none is. The share sheet hands a picked
 * target to `ShareActivity` through `res/xml/shortcuts.xml`'s `<share-target>`;
 * the shortcut's own intent only opens Contigua (a launcher's long-press menu
 * may show it too).
 */
object ShareShortcuts {

    private const val TAG = "ContiguaApp"

    /** Brings the published target in line with the paired Macs; safe to call often. */
    fun sync(ctx: Context) {
        val publish = SendToMacShortcut.shouldPublish(Prefs.paired(ctx).size)
        runCatching {
            if (publish) {
                ShortcutManagerCompat.pushDynamicShortcut(ctx, build(ctx))
            } else {
                ShortcutManagerCompat.removeDynamicShortcuts(ctx, listOf(SendToMacShortcut.ID))
                ShortcutManagerCompat.removeLongLivedShortcuts(ctx, listOf(SendToMacShortcut.ID))
            }
        }.onFailure { Log.i(TAG, "share shortcut: ${failureClasses(it)}") } // log-ok: exception classes only
    }

    fun build(ctx: Context): ShortcutInfoCompat =
        ShortcutInfoCompat.Builder(ctx, SendToMacShortcut.ID)
            .setShortLabel(SendToMacShortcut.LABEL)
            .setLongLabel(SendToMacShortcut.LABEL)
            .setIcon(IconCompat.createWithResource(ctx, R.mipmap.ic_launcher))
            .setIntent(Intent(Intent.ACTION_MAIN).setClass(ctx, MainActivity::class.java))
            .setCategories(setOf(SendToMacShortcut.CATEGORY))
            .setLongLived(SendToMacShortcut.LONG_LIVED)
            .build()
}
