package app.contigua.server

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri

/**
 * Which installed packages are web browsers (`apps.browser`, #367): the ones
 * that resolve `ACTION_VIEW` + `CATEGORY_BROWSABLE` for an `https://` URL no
 * app claims as its own link. An app with verified links answers only for its
 * own hosts, so the `.invalid` probe host (RFC 2606) leaves exactly the
 * general-purpose web handlers. No package name is ever listed here.
 */
internal object BrowserClassifier {

    /** A host no app can own: `.invalid` never resolves. */
    const val PROBE_URL = "https://unclaimed-contigua-probe.invalid/"

    fun probeIntent(): Intent =
        Intent(Intent.ACTION_VIEW, Uri.parse(PROBE_URL)).addCategory(Intent.CATEGORY_BROWSABLE)

    /**
     * The browser packages; empty when the package manager cannot answer.
     * `MATCH_ALL` keeps a default browser from hiding the others.
     */
    fun browsers(pm: PackageManager): Set<String> = runCatching {
        pm.queryIntentActivities(probeIntent(), PackageManager.MATCH_DEFAULT_ONLY or PackageManager.MATCH_ALL)
            .mapNotNull { it.activityInfo?.packageName }
            .toSet()
    }.getOrDefault(emptySet())

    /**
     * SHARE-24: whether [pkg] is one of [browsers], asked fresh each time (a
     * Display-0 `page.front` is a person's request, never a timer). False when
     * the package manager cannot answer: nothing is read then.
     */
    fun isBrowser(pm: PackageManager, pkg: String): Boolean = pkg.isNotEmpty() && pkg in browsers(pm)
}
