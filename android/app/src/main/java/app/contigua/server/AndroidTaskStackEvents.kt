package app.contigua.server

import android.app.ActivityManager
import android.app.TaskInfo
import android.content.ComponentName
import android.content.Intent
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import android.os.Process

/**
 * `ITaskStackListener` at shell UID (WIN-44, WIN-48, WIN-49, SHARE-26).
 *
 * The AIDL interface is hidden, so a dynamic proxy implements it and a plain
 * [Binder] decodes the callbacks the interface declares. Only the events the
 * product needs are read: `onTaskCreated` (id and optional component),
 * `onTaskDisplayChanged` (id and display), `onTaskRemoved` (id),
 * `onTaskMovedToFront` (id, display and root package, WIN-89 / SHARE-26),
 * `onTaskDescriptionChanged` (the task info's id and display, [TaskInfoParcel])
 * and `onTaskStackChanged` (no arguments). Everything else is acknowledged and
 * ignored.
 *
 * Registration needs `MANAGE_ACTIVITY_TASKS`, held by the shell manifest. A
 * refusal is logged as a code and returns false: the session then has no report
 * path, and every other window operation is untouched.
 */
internal class AndroidTaskStackEvents(private val log: (String) -> Unit) : TaskStackEvents {

    @Volatile private var handler: ((TaskStackEvent) -> Unit)? = null
    private var manager: Any? = null
    private var listener: Any? = null
    private var registered = false

    override fun start(onEvent: (TaskStackEvent) -> Unit): Boolean {
        if (registered) {
            handler = onEvent
            return true
        }
        handler = onEvent
        return try {
            val iface = Class.forName(DESCRIPTOR)
            val stub = Class.forName("$DESCRIPTOR\$Stub")
            val codes = codes(iface, stub)
            val binder = CallbackBinder(codes, { handler })
            val proxy = java.lang.reflect.Proxy.newProxyInstance(
                iface.classLoader ?: ClassLoader.getSystemClassLoader(),
                arrayOf(iface),
            ) { _, method, _ ->
                when (method.name) {
                    "asBinder" -> binder
                    "toString" -> "ContiguaTaskStackListener"
                    "hashCode" -> System.identityHashCode(binder)
                    "equals" -> false
                    else -> null
                }
            }
            val atmClass = Hidden.iface("android.app.IActivityTaskManager")
            val atm = Hidden.proxy("android.app.IActivityTaskManager", "activity_task")
            val register = Hidden.method(atmClass, "registerTaskStackListener", iface)
            if (atm == null || register == null) {
                log("task listener: refused (no register method)")
                handler = null
                return false
            }
            register.invoke(atm, proxy)
            manager = atm
            listener = proxy
            registered = true
            log("task listener: started uid=${Process.myUid()}")
            true
        } catch (t: Throwable) {
            val cause = (t as? java.lang.reflect.InvocationTargetException)?.cause ?: t
            log("task listener: refused (${cause.message ?: cause})")
            handler = null
            false
        }
    }

    override fun stop() {
        handler = null
        if (!registered) return
        registered = false
        val atm = manager
        val proxy = listener
        manager = null
        listener = null
        runCatching {
            val iface = Class.forName(DESCRIPTOR)
            val unregister = Hidden.method(
                Hidden.iface("android.app.IActivityTaskManager"),
                "unregisterTaskStackListener",
                iface,
            )
            if (atm != null && proxy != null && unregister != null) unregister.invoke(atm, proxy)
        }.onFailure { log("task listener: unregister failed (${it.message ?: it})") }
    }

    /**
     * The transaction codes, read from the Stub's declared fields (they are not
     * public), then the interface's, then the android16 declaration order.
     */
    private fun codes(iface: Class<*>, stub: Class<*>): Map<Int, Event> {
        val order = listOf(
            "onTaskStackChanged", "onActivityPinned", "onActivityUnpinned",
            "onActivityRestartAttempt", "onActivityForcedResizable",
            "onActivityDismissingDockedTask",
            "onActivityLaunchOnSecondaryDisplayFailed",
            "onActivityLaunchOnSecondaryDisplayRerouted",
            "onTaskCreated", "onTaskRemoved", "onTaskMovedToFront",
            "onTaskDescriptionChanged", "onActivityRequestedOrientationChanged",
            "onTaskRemovalStarted", "onTaskProfileLocked",
            "onTaskSnapshotChanged", "onTaskSnapshotInvalidated",
            "onBackPressedOnTaskRoot", "onTaskDisplayChanged",
            "onRecentTaskListUpdated", "onRecentTaskListFrozenChanged",
            "onRecentTaskRemovedForAddTask", "onTaskFocusChanged",
            "onTaskRequestedOrientationChanged", "onActivityRotation",
            "onTaskMovedToBack", "onLockTaskModeChanged",
        )
        fun code(name: String): Int {
            for (cls in listOf(iface, stub)) {
                val found = runCatching {
                    val field = cls.getDeclaredField("TRANSACTION_$name")
                    field.isAccessible = true
                    field.getInt(null)
                }.getOrNull()
                if (found != null) return found
            }
            return IBinder.FIRST_CALL_TRANSACTION + order.indexOf(name)
        }
        val map = HashMap<Int, Event>(6)
        map[code("onTaskCreated")] = Event.CREATED
        map[code("onTaskDisplayChanged")] = Event.DISPLAY_CHANGED
        map[code("onTaskRemoved")] = Event.REMOVED
        map[code("onTaskMovedToFront")] = Event.MOVED_TO_FRONT
        map[code("onTaskDescriptionChanged")] = Event.DESCRIPTION_CHANGED
        map[code("onTaskStackChanged")] = Event.STACK_CHANGED
        return map
    }

    private enum class Event { CREATED, DISPLAY_CHANGED, REMOVED, MOVED_TO_FRONT, DESCRIPTION_CHANGED, STACK_CHANGED }

    private class CallbackBinder(
        private val codes: Map<Int, Event>,
        private val handler: () -> ((TaskStackEvent) -> Unit)?,
    ) : Binder() {

        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code == IBinder.INTERFACE_TRANSACTION) return super.onTransact(code, data, reply, flags)
            val event = codes[code] ?: return true
            val emit = handler() ?: return true
            try {
                data.enforceInterface(DESCRIPTOR)
                when (event) {
                    Event.CREATED -> {
                        val taskId = data.readInt()
                        val component = if (data.readInt() != 0) {
                            ComponentName.CREATOR.createFromParcel(data)
                        } else {
                            null
                        }
                        emit(TaskStackEvent.Created(taskId, component?.packageName))
                    }
                    Event.DISPLAY_CHANGED -> {
                        val taskId = data.readInt()
                        emit(TaskStackEvent.DisplayChanged(taskId, data.readInt()))
                    }
                    Event.REMOVED -> emit(TaskStackEvent.Removed(data.readInt()))
                    Event.MOVED_TO_FRONT -> {
                        if (data.readInt() == 0) return true
                        val info = ActivityManager.RunningTaskInfo.CREATOR.createFromParcel(data)
                        if (info.taskId <= 0) return true
                        val displayId = TaskInfoParcel.displayOf(info)
                        emit(TaskStackEvent.MovedToFront(info.taskId, displayId, rootPkgOf(info)))
                    }
                    Event.DESCRIPTION_CHANGED -> TaskInfoParcel.read(data)?.let { (taskId, displayId) ->
                        emit(TaskStackEvent.DescriptionChanged(taskId, displayId))
                    }
                    Event.STACK_CHANGED -> emit(TaskStackEvent.StackChanged)
                }
            } catch (_: Throwable) {
                // A parcel this build cannot read is not a reason to break the
                // system's callback or the stream.
            }
            return true
        }
    }

    internal companion object {
        const val DESCRIPTOR = "android.app.ITaskStackListener"

        /**
         * WIN-89: the event of one `onTaskMovedToFront`, or null when the
         * task names no id or display. The package is the task's root
         * (`baseActivity`, then `baseIntent`), the top activity's only when
         * neither is reported.
         */
        fun movedToFront(info: Any): TaskStackEvent.MovedToFront? {
            val taskId = member(info, "taskId") as? Int ?: return null
            val displayId = member(info, "displayId") as? Int ?: return null
            return TaskStackEvent.MovedToFront(taskId, displayId, rootPkgOf(info))
        }

        internal fun rootPkgOf(info: Any): String? =
            (member(info, "baseActivity") as? ComponentName)?.packageName
                ?: (member(info, "baseIntent") as? Intent)?.component?.packageName
                ?: (member(info, "topActivity") as? ComponentName)?.packageName

        /** A public field first, then a getter with the field's name; null when absent. */
        private fun member(info: Any, name: String): Any? {
            var cls: Class<*>? = info.javaClass
            while (cls != null) {
                val field = runCatching { cls.getDeclaredField(name) }.getOrNull()
                if (field != null) {
                    return runCatching { field.isAccessible = true; field.get(info) }.getOrNull()
                }
                cls = cls.superclass
            }
            val getter = "get${name.replaceFirstChar { it.uppercase() }}"
            return runCatching { info.javaClass.getMethod(getter).invoke(info) }.getOrNull()
        }
    }
}

/**
 * The `in RunningTaskInfo` of `onTaskMovedToFront` and
 * `onTaskDescriptionChanged` (SHARE-26): only its task id and display are
 * kept, never its package, intent or description. A parcel this build cannot
 * read — another release's or an OEM's layout — is null, never a throw into
 * the system's callback.
 */
internal object TaskInfoParcel {
    /** (taskId, displayId); displayId is -1 when this phone's task info does not expose it. */
    fun read(data: Parcel): Pair<Int, Int>? = try {
        if (data.readInt() == 0) {
            null
        } else {
            val info = ActivityManager.RunningTaskInfo.CREATOR.createFromParcel(data)
            info.taskId.takeIf { it > 0 }?.let { it to displayOf(info) }
        }
    } catch (_: Throwable) {
        null
    }

    internal fun displayOf(info: TaskInfo): Int =
        runCatching { TaskInfo::class.java.getField("displayId").getInt(info) }.getOrDefault(-1)
}
