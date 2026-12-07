package app.contigua.server

import android.app.ActivityManager
import android.app.TaskInfo
import android.os.Binder
import android.os.Parcel
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * [SHARE-26] the task info `onTaskMovedToFront` and `onTaskDescriptionChanged`
 * carry, decoded as the platform writes it; a parcel this build cannot read is
 * ignored, never thrown into the system's callback.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class AndroidTaskStackEventsTest {

    /**
     * A task info as the system sends it: every task carries its window
     * container token (hidden), which `writeToParcel` needs.
     */
    private fun taskInfo(taskId: Int = 0, displayId: Int = 0): ActivityManager.RunningTaskInfo {
        val info = ActivityManager.RunningTaskInfo()
        info.taskId = taskId
        TaskInfo::class.java.getField("displayId").setInt(info, displayId)
        val iface = Class.forName("android.window.IWindowContainerToken")
        val binder = Binder()
        val real = java.lang.reflect.Proxy.newProxyInstance(iface.classLoader, arrayOf(iface)) { _, method, _ ->
            if (method.name == "asBinder") binder else null
        }
        val token = Class.forName("android.window.WindowContainerToken")
            .getDeclaredConstructor(iface)
            .apply { isAccessible = true }
            .newInstance(real)
        TaskInfo::class.java.getField("token").set(info, token)
        return info
    }

    private fun parcelOf(write: (Parcel) -> Unit): Parcel {
        val parcel = Parcel.obtain()
        write(parcel)
        parcel.setDataPosition(0)
        return parcel
    }

    /** [SHARE-26] the id and the display come out of a real `RunningTaskInfo`. */
    @Test
    fun aTaskInfoDecodesItsIdAndDisplay() {
        val info = taskInfo(taskId = 12, displayId = 5)
        val parcel = parcelOf {
            it.writeInt(1)
            info.writeToParcel(it, 0)
        }
        try {
            assertEquals(12 to 5, TaskInfoParcel.read(parcel))
        } finally {
            parcel.recycle()
        }
    }

    /** [SHARE-26] a null task info, an unset id or a truncated parcel is nothing. */
    @Test
    fun aMissingOrMalformedTaskInfoIsIgnored() {
        val empty = parcelOf { it.writeInt(0) }
        val noId = parcelOf {
            it.writeInt(1)
            taskInfo().writeToParcel(it, 0)
        }
        val truncated = parcelOf {
            it.writeInt(1)
            it.writeInt(12)
        }
        try {
            assertNull(TaskInfoParcel.read(empty))
            assertNull(TaskInfoParcel.read(noId))
            assertNull(TaskInfoParcel.read(truncated))
        } finally {
            empty.recycle()
            noId.recycle()
            truncated.recycle()
        }
    }
}
