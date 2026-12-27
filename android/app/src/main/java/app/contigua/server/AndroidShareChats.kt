package app.contigua.server

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.LauncherApps
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.util.Base64
import java.io.ByteArrayOutputStream

/**
 * The chats of the phone's own share sheet (SHARE-28): `getShareTargets`, which
 * the platform's chooser reads, held by MANAGE_APP_PREDICTIONS; the shell has it.
 * Both services check the caller's package against its UID, so [ctx] must be the
 * [ShellContext]. Before the first unlock after a boot they refuse, and there
 * are no chats. A failure is logged by its class only (R-PRIV-1).
 */
internal class AndroidShareChats(
    private val ctx: Context,
    private val log: (String) -> Unit,
) : ShareChats {

    private class Target(val chat: PhoneChat, val info: ShortcutInfo)

    /** The last list, for its pictures only, and for [KEEP_MS]: a chat is personal, and changes. */
    private class Kept(val targets: Map<String, Target>, val at: Long)

    @Volatile private var kept: Kept? = null

    override fun of(pkg: String?, mime: String): List<PhoneChat> = read(pkg, mime).map { it.chat }

    private fun read(pkg: String?, mime: String): List<Target> = targets(pkg, mime).also { list ->
        kept = Kept(list.associateBy { it.chat.id }, SystemClock.elapsedRealtime())
    }

    override fun picture(pkg: String, id: String, px: Int?): String? = runCatching {
        val size = IconSizes.flat(px)
        val last = kept?.takeIf { SystemClock.elapsedRealtime() - it.at < KEEP_MS }
        val target = last?.targets?.get(id) ?: read(pkg, ANY).firstOrNull { it.chat.id == id }
        val info = target?.takeIf { it.chat.pkg == pkg }?.info ?: return null
        val drawable = launcherApps()?.getShortcutIconDrawable(info, DENSITY) ?: return null
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(bitmap))
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
    }.onFailure { log("share: chat picture failed: ${failureClasses(it)}") }.getOrNull()

    private fun targets(pkg: String?, mime: String): List<Target> = runCatching {
        val filter = IntentFilter(Intent.ACTION_SEND).apply { addDataType(mime) }
        val found = ShortcutManager::class.java.getMethod("getShareTargets", IntentFilter::class.java)
            .invoke(shortcuts(), filter) as List<*>
        found.mapNotNull { share ->
            val info = share!!.javaClass.getMethod("getShortcutInfo").invoke(share) as ShortcutInfo
            val screen = share.javaClass.getMethod("getTargetComponent").invoke(share) as ComponentName
            if (info.`package` == Session.OWN_PACKAGE || (pkg != null && info.`package` != pkg)) return@mapNotNull null
            Target(PhoneChat(info.`package`, info.id, info.shortLabel?.toString().orEmpty(),
                             "${screen.packageName}/${screen.className}"), info)
        }.filter { it.chat.label.isNotEmpty() }.sortedBy { it.info.rank }
    }.onFailure { log("share: chats failed: ${failureClasses(it)}") }.getOrDefault(emptyList())

    private fun shortcuts(): ShortcutManager {
        val ctor = ShortcutManager::class.java.getDeclaredConstructor(Context::class.java)
        ctor.isAccessible = true
        return ctor.newInstance(ctx)
    }

    private fun launcherApps(): LauncherApps? {
        val iface = Hidden.iface(ILAUNCHER_APPS) ?: return null
        val service = Hidden.proxy(ILAUNCHER_APPS, "launcherapps") ?: return null
        val ctor = LauncherApps::class.java.getDeclaredConstructor(Context::class.java, iface)
        ctor.isAccessible = true
        return ctor.newInstance(ctx, service)
    }

    private companion object {
        const val ANY = "*/*"
        const val DENSITY = 480
        const val KEEP_MS = 60_000L
        const val ILAUNCHER_APPS = "android.content.pm.ILauncherApps"
    }
}
