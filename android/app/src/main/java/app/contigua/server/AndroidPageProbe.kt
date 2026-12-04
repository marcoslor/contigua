package app.contigua.server

import android.app.assist.AssistContent
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Parcel
import java.lang.reflect.Method
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * `page.front`'s read at shell UID (SHARE-20, docs/PROTOCOL.md "Current
 * webpage"): the task's assist content through the hidden
 * `IActivityTaskManager.requestAssistDataForTask`, the browser's own
 * `AssistContent.webUri`.
 *
 * The shell holds `GET_TOP_ACTIVITY_INFO`. No screenshot is asked for and no
 * accessibility connection is made. A private or incognito tab reports no web
 * URI, which answers the generic `no_page` like any other non-page. The
 * method's parameter list differs across releases (receiver, task id, calling
 * package, then an attribution tag and a screenshot flag on newer ones), so the
 * arguments are built from whichever overload this phone has.
 *
 * The receiver interface is hidden: a dynamic proxy implements it and a plain
 * [Binder] decodes its one callback, as [AndroidTaskStackEvents] does. Logs
 * carry codes and times only — never the URL, its host or the app.
 */
internal class AndroidPageProbe(
    private val tasks: TaskPresence?,
    private val log: (String) -> Unit,
    private val timeoutMs: Long = TIMEOUT_MS,
) : PageProbe {

    private val atm: Any? = Hidden.proxy("android.app.IActivityTaskManager", "activity_task")
    private val receiverIface: Class<*>? = Hidden.iface(RECEIVER)
    private val request: Method? = Hidden.iface("android.app.IActivityTaskManager")
        ?.methods
        ?.filter { it.name == "requestAssistDataForTask" && it.parameterTypes.size in 3..5 }
        ?.maxByOrNull { it.parameterTypes.size }

    /** Whether this phone has the call at all; false answers `not_available`. */
    val available: Boolean get() = atm != null && receiverIface != null && request != null

    override fun readPage(displayId: Int, taskId: Int?): PageProbeResult {
        val manager = atm ?: return missing(PageCodes.NOT_AVAILABLE, "no_atm")
        val iface = receiverIface ?: return missing(PageCodes.NOT_AVAILABLE, "no_receiver")
        val method = request ?: return missing(PageCodes.NOT_AVAILABLE, "no_method")
        val task = taskId ?: runCatching { tasks?.taskId(displayId) }.getOrNull()
            ?: return missing(PageCodes.NO_PAGE, "no_task")
        if (task <= 0) return missing(PageCodes.NO_PAGE, "no_task")

        val latch = CountDownLatch(1)
        val content = AtomicReference<Bundle?>(null)
        val binder = ReceiverBinder { bundle ->
            content.compareAndSet(null, bundle)
            latch.countDown()
        }
        val receiver = java.lang.reflect.Proxy.newProxyInstance(
            iface.classLoader ?: ClassLoader.getSystemClassLoader(),
            arrayOf(iface),
        ) { _, m, _ ->
            when (m.name) {
                "asBinder" -> binder
                "toString" -> "ContiguaAssistReceiver"
                "hashCode" -> System.identityHashCode(binder)
                "equals" -> false
                else -> null
            }
        }
        val args = argumentsFor(method, receiver, task) ?: return missing(PageCodes.NOT_AVAILABLE, "bad_signature")
        val accepted = try {
            method.invoke(manager, *args) as? Boolean ?: true
        } catch (t: Throwable) {
            val cause = (t as? java.lang.reflect.InvocationTargetException)?.cause ?: t
            return missing(PageCodes.NOT_AVAILABLE, cause.javaClass.simpleName)
        }
        if (!accepted) return missing(PageCodes.NO_PAGE, "refused")
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) return missing(PageCodes.NO_PAGE, "timeout")
        val uri = runCatching { webUriOf(content.get()) }.getOrNull()
            ?: return missing(PageCodes.NO_PAGE, "no_uri")
        val scheme = uri.substringBefore(':', "").lowercase()
        if (scheme != "http" && scheme != "https") return missing(PageCodes.NO_PAGE, "scheme")
        return PageProbeResult.Found(uri, exact = true, source = SOURCE)
    }

    /** The overload's arguments: receiver, task id, the shell's package, then a null tag and no screenshot. */
    private fun argumentsFor(method: Method, receiver: Any, taskId: Int): Array<Any?>? {
        val types = method.parameterTypes
        if (types.size < 3 || types[1] != Hidden.T_INT) return null
        var strings = 0
        val args = arrayOfNulls<Any?>(types.size)
        args[0] = receiver
        args[1] = taskId
        for (i in 2 until types.size) {
            args[i] = when (types[i]) {
                String::class.java -> if (strings++ == 0) SHELL_PACKAGE else null
                Hidden.T_BOOL -> false
                else -> return null
            }
        }
        return args
    }

    /** `content` is unparcelled only here, lazily, and only its web URI is kept. */
    private fun webUriOf(bundle: Bundle?): String? {
        val data = bundle ?: return null
        data.classLoader = AssistContent::class.java.classLoader
        val assist = data.getParcelable(KEY_CONTENT, AssistContent::class.java) ?: return null
        return assist.webUri?.toString()
    }

    private fun missing(code: String, why: String): PageProbeResult.Missing {
        log("page probe: $code ($why)")
        return PageProbeResult.Missing(code)
    }

    /** Decodes `onHandleAssistData(in Bundle)`; the screenshot callback is never asked for. */
    private class ReceiverBinder(private val onData: (Bundle?) -> Unit) : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code == IBinder.INTERFACE_TRANSACTION) return super.onTransact(code, data, reply, flags)
            if (code != IBinder.FIRST_CALL_TRANSACTION) return true
            val bundle = runCatching {
                data.enforceInterface(RECEIVER)
                if (data.readInt() != 0) Bundle.CREATOR.createFromParcel(data) else null
            }.getOrNull()
            onData(bundle)
            return true
        }
    }

    private companion object {
        const val RECEIVER = "android.app.IAssistDataReceiver"
        const val SHELL_PACKAGE = "com.android.shell"
        const val KEY_CONTENT = "content"
        const val SOURCE = "assist"
        const val TIMEOUT_MS = 1_000L
    }
}
