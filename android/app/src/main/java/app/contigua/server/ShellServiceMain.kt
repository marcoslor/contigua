package app.contigua.server

import android.content.AttributionSource
import android.content.Context
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.system.ErrnoException
import android.system.Os
import android.util.Log
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream
import java.io.PrintStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicReference

/**
 * The UID-2000 child's entry point (issue #287). The root user service starts
 * it through `su` from the same APK; it builds the one [DeckService] that
 * serves the person's Macs, as the shell user, so the platform's package
 * checks (the virtual device, the clipboard) see `com.android.shell` owned by
 * its caller. Only the app's own UID may call that service.
 *
 * Its stdout is the frame pipe to the root service and nothing else; its
 * stdin carries the adoption nonces. When stdin reaches EOF the root service
 * is gone, and so is this process, even while it is still starting.
 */
internal object ShellServiceMain {

    private const val TAG = "ContiguaShell"

    /** What the stdin reader needs once the service is built. */
    private class Served(val service: DeckService, val userId: Int)

    @JvmStatic
    fun main(args: Array<String>) {
        val uid = Process.myUid()
        if (uid != SHELL_UID) {
            Log.w(TAG, "refusing non-shell uid=$uid") // log-ok: uid only
            System.exit(SHELL_CHILD_WRONG_UID_EXIT)
            return
        }
        val frames = framePipe()
        val appPkg = args.firstOrNull()?.takeIf { it.isNotBlank() } ?: APP_PACKAGE

        // Read stdin before the slow start: an EOF while the service is still
        // being built (the root service went) ends this process now, so no
        // shell-user child outlives its root service.
        val built = CountDownLatch(1)
        val served = AtomicReference<Served?>(null)
        Thread({ serveAdoptions(frames, built, served, appPkg) }, "contigua-shell-stdin").apply {
            isDaemon = true
            start()
        }

        val ready = try {
            start(frames, uid, appPkg)
        } catch (t: Throwable) {
            Log.w(TAG, "start failed ${t.javaClass.simpleName}") // log-ok: class only
            null
        }
        if (ready == null) {
            System.exit(SHELL_CHILD_START_FAILED_EXIT)
            return
        }
        served.set(ready)
        built.countDown()
        Looper.loop()
    }

    /**
     * The frame pipe is a copy of the real stdout, and fd 1 itself becomes
     * stderr: a stray print from Java or native code goes to stderr (counted,
     * never logged) instead of into a frame. Without `dup` the pipe stays on
     * fd 1 and only Java's own prints move.
     */
    private fun framePipe(): OutputStream {
        val pipe = try {
            Os.dup(FileDescriptor.out)
        } catch (e: ErrnoException) {
            Log.w(TAG, "stdout dup failed ${e.javaClass.simpleName}") // log-ok: class only
            null
        }
        if (pipe != null) {
            try {
                Os.dup2(FileDescriptor.err, 1)
            } catch (e: ErrnoException) {
                Log.w(TAG, "stdout redirect failed ${e.javaClass.simpleName}") // log-ok: class only
            }
        }
        System.setOut(PrintStream(FileOutputStream(FileDescriptor.err), true))
        return BufferedOutputStream(FileOutputStream(pipe ?: FileDescriptor.out))
    }

    /** Build the service and report READY; null (after a log line) when it cannot be built. */
    private fun start(frames: OutputStream, uid: Int, appPkg: String): Served? {
        // ActivityThread's handler needs a looper on this thread.
        Looper.prepareMainLooper()
        val systemContext = systemContext() ?: run {
            Log.w(TAG, "no system context")
            return null
        }
        val pkgContext = packageContext(systemContext, appPkg) ?: run {
            Log.w(TAG, "no package context")
            return null
        }
        val appUid = appUid(pkgContext, appPkg)
        if (appUid <= 0) {
            Log.w(TAG, "no app uid")
            return null
        }
        val service = DeckService(pkgContext, allowedCallerUid = appUid)
        val groups = ownGroups()
        ShellChildFrames.write(
            frames,
            ShellChildFrames.READY,
            0,
            ShellChildFrames.readyPayload(ShellChildReady(Os.getpid(), uid, Os.getgid(), groups)),
        )
        Log.i(TAG, "ready groups=${groups.size}")
        return Served(service, appUid / 100_000)
    }

    /**
     * Answer each ADOPT until stdin closes, then shut the service down and
     * exit. An ADOPT that arrives while the service is being built waits for
     * it; a start that fails exits the process from the main thread.
     */
    private fun serveAdoptions(
        frames: OutputStream,
        built: CountDownLatch,
        served: AtomicReference<Served?>,
        appPkg: String,
    ) {
        val input = BufferedInputStream(FileInputStream(FileDescriptor.`in`))
        runCatching {
            while (true) {
                val frame = ShellChildFrames.read(input) ?: break
                if (frame.type != ShellChildFrames.ADOPT) continue
                built.await()
                val ready = served.get() ?: break
                val nonce = ShellChildFrames.parseAdopt(frame.payload)
                val reason = if (nonce == null) {
                    "bad_frame"
                } else {
                    ShellAdoptClient.deliver(appPkg, ready.userId, ready.service.asBinder(), nonce)
                }
                if (reason == null) {
                    ShellChildFrames.write(frames, ShellChildFrames.ADOPT_OK, frame.id)
                } else {
                    ShellChildFrames.write(frames, ShellChildFrames.ADOPT_FAIL, frame.id, ShellChildFrames.failPayload(reason))
                }
                Log.i(TAG, "adopt id=${frame.id} result=${reason ?: "ok"}") // log-ok: closed tokens
            }
        }
        Log.i(TAG, "stdin closed")
        served.get()?.let { ready -> runCatching { ready.service.shutdownForExit() } }
        System.exit(0)
    }

    private fun systemContext(): Context? = runCatching {
        val threadClass = Class.forName("android.app.ActivityThread")
        val thread = threadClass.getMethod("systemMain").invoke(null)
        threadClass.getMethod("getSystemContext").invoke(thread) as Context
    }.getOrNull()

    /**
     * The app's own package context, as Shizuku builds one for its user
     * services; null when there is none. The system context is never a
     * stand-in: its package is `android`, so every check would name the wrong
     * package.
     */
    private fun packageContext(system: Context, appPkg: String): Context? =
        runCatching {
            system.createPackageContext(appPkg, Context.CONTEXT_INCLUDE_CODE or Context.CONTEXT_IGNORE_SECURITY)
        }.recoverCatching {
            system.createPackageContext(appPkg, Context.CONTEXT_IGNORE_SECURITY)
        }.getOrNull()?.takeIf { it.packageName == appPkg }

    private fun appUid(ctx: Context, appPkg: String): Int =
        runCatching { ctx.packageManager.getPackageUid(appPkg, 0) }.getOrNull()?.takeIf { it > 0 }
            ?: runCatching { ctx.applicationInfo.uid }.getOrNull()?.takeIf { it > 0 && ctx.packageName == appPkg }
            ?: -1

    /** `Groups:` from /proc/self/status, numbers only. */
    private fun ownGroups(): List<Int> = runCatching {
        File("/proc/self/status").useLines { lines ->
            lines.firstOrNull { it.startsWith("Groups:") }
                ?.removePrefix("Groups:")
                ?.trim()
                ?.split(Regex("\\s+"))
                ?.mapNotNull { it.toIntOrNull() }
                .orEmpty()
        }
    }.getOrDefault(emptyList())
}

/**
 * Hands the child's binder to the app's `ShellAdoptProvider` with the nonce
 * the root service passed on stdin. The call names the shell user and its
 * package, which is who this process is; the provider checks the UID itself.
 */
internal object ShellAdoptClient {
    const val METHOD = "adopt"
    const val EXTRA_NONCE = "nonce"
    const val EXTRA_BINDER = "binder"
    const val AUTHORITY_SUFFIX = ".shell"
    private const val SHELL_PACKAGE = "com.android.shell"
    private const val TOKEN_TAG = "contigua-shell"

    /** Null when the app accepted the binder, else a closed reason token. */
    fun deliver(appPkg: String, userId: Int, binder: IBinder, nonce: String): String? {
        val authority = appPkg + AUTHORITY_SUFFIX
        val am = activityManager() ?: return "no_am"
        val amClass = Hidden.iface("android.app.IActivityManager") ?: return "no_am"
        val token = Binder()
        var holder: Any? = null
        return try {
            holder = amClass.getMethod(
                "getContentProviderExternal",
                String::class.java,
                Int::class.javaPrimitiveType,
                IBinder::class.java,
                String::class.java,
            ).invoke(am, authority, userId, token, TOKEN_TAG)
            val provider = holder?.let { it.javaClass.getField("provider").get(it) }
            if (provider == null) {
                "no_provider"
            } else {
                val extras = Bundle().apply {
                    putString(EXTRA_NONCE, nonce)
                    putBinder(EXTRA_BINDER, binder)
                }
                val source = AttributionSource.Builder(SHELL_UID).setPackageName(SHELL_PACKAGE).build()
                val reply = Class.forName("android.content.IContentProvider").getMethod(
                    "call",
                    AttributionSource::class.java,
                    String::class.java,
                    String::class.java,
                    String::class.java,
                    Bundle::class.java,
                ).invoke(provider, source, authority, METHOD, null, extras) as? Bundle
                when {
                    reply == null -> "call_failed"
                    reply.getBoolean("ok") -> null
                    else -> closedAdoptReason(reply.getString("reason"))
                }
            }
        } catch (_: ReflectiveOperationException) {
            "call_failed"
        } catch (_: RuntimeException) {
            "call_failed"
        } finally {
            if (holder != null) release(am, amClass, authority, token, userId)
        }
    }

    private fun activityManager(): Any? =
        runCatching { Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null) }.getOrNull()
            ?: Hidden.proxy("android.app.IActivityManager", "activity")

    private fun release(am: Any, amClass: Class<*>, authority: String, token: IBinder, userId: Int) {
        val released = runCatching {
            amClass.getMethod(
                "removeContentProviderExternalAsUser",
                String::class.java,
                IBinder::class.java,
                Int::class.javaPrimitiveType,
            ).invoke(am, authority, token, userId)
        }.isSuccess
        if (!released) {
            runCatching {
                amClass.getMethod("removeContentProviderExternal", String::class.java, IBinder::class.java)
                    .invoke(am, authority, token)
            }
        }
    }
}
