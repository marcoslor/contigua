package app.contigua.server

import android.content.Context
import android.content.pm.LauncherApps
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.os.UserHandle

/**
 * The phone's package changes at shell UID, for the `apps` push (DECK-35).
 *
 * The shell process' own context receives no broadcasts on current Android
 * builds (see `AndroidDeviceState`), so `ACTION_PACKAGE_*` never arrive here.
 * The launcher-apps callback is a binder callback instead: system_server's own
 * package monitor turns every added, removed, replaced or changed package into
 * one call, filtered to the packages the caller can see (the shell sees all).
 * The service checks the caller's package against its UID, so the
 * [LauncherApps] is built over [ShellContext] (`com.android.shell`, UID 2000)
 * with the hidden two-argument constructor.
 *
 * Only this user's changes count: the list is this user's launcher activities.
 * Nothing about a package is kept or logged: each change is one call.
 */
internal class AndroidPackageEvents(
    private val ctx: Context,
    private val log: (String) -> Unit,
) : PackageEvents {

    @Volatile private var onChange: (() -> Unit)? = null
    private var launcherApps: LauncherApps? = null
    private var thread: HandlerThread? = null
    private val me: UserHandle = Process.myUserHandle()

    private val callback = object : LauncherApps.Callback() {
        override fun onPackageRemoved(packageName: String?, user: UserHandle?) = changed(user)
        override fun onPackageAdded(packageName: String?, user: UserHandle?) = changed(user)
        override fun onPackageChanged(packageName: String?, user: UserHandle?) = changed(user)
        override fun onPackagesAvailable(packageNames: Array<out String>?, user: UserHandle?, replacing: Boolean) =
            changed(user)
        override fun onPackagesUnavailable(packageNames: Array<out String>?, user: UserHandle?, replacing: Boolean) =
            changed(user)
        override fun onPackagesSuspended(packageNames: Array<out String>?, user: UserHandle?) = changed(user)
        override fun onPackagesUnsuspended(packageNames: Array<out String>?, user: UserHandle?) = changed(user)
    }

    private fun changed(user: UserHandle?) {
        if (user != null && user != me) return
        onChange?.invoke()
    }

    @Synchronized
    override fun start(onChange: () -> Unit): Boolean {
        if (launcherApps != null) {
            this.onChange = onChange
            return true
        }
        val apps = build() ?: return false
        val t = HandlerThread("contigua-packages").also { it.start() }
        this.onChange = onChange
        val registered = runCatching { apps.registerCallback(callback, Handler(t.looper)) }
        registered.exceptionOrNull()?.let {
            log("packages: watch refused (${it.javaClass.simpleName})")
            this.onChange = null
            t.quitSafely()
            return false
        }
        launcherApps = apps
        thread = t
        return true
    }

    @Synchronized
    override fun stop() {
        onChange = null
        val apps = launcherApps ?: return
        launcherApps = null
        runCatching { apps.unregisterCallback(callback) }
            .onFailure { log("packages: unregister failed (${it.javaClass.simpleName})") }
        runCatching { thread?.quitSafely() }
        thread = null
    }

    /**
     * `new LauncherApps(ShellContext, ILauncherApps)`: the service is asked
     * with the context's package, which must be the shell's own.
     */
    private fun build(): LauncherApps? {
        val iface = Hidden.iface(ILAUNCHER_APPS)
        val service = Hidden.proxy(ILAUNCHER_APPS, "launcherapps")
        if (iface == null || service == null) {
            log("packages: watch refused (no launcher-apps service)")
            return null
        }
        return runCatching {
            val ctor = LauncherApps::class.java.getDeclaredConstructor(Context::class.java, iface)
            ctor.isAccessible = true
            ctor.newInstance(ctx, service)
        }.onFailure { log("packages: watch refused (${it.javaClass.simpleName})") }.getOrNull()
    }

    private companion object {
        const val ILAUNCHER_APPS = "android.content.pm.ILauncherApps"
    }
}
