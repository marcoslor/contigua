package app.contigua.server

import android.system.ErrnoException
import android.system.OsConstants
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.IOException
import java.lang.reflect.InvocationTargetException

/**
 * `failureClasses` (R-PRIV-1) names the platform's `ErrnoException` by its
 * errno without platform types: these pin it against the real class and the
 * platform's `OsConstants`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class FailureClassesTest {

    @Test
    fun `each named errno matches the platform's constant`() {
        mapOf(
            OsConstants.EACCES to "EACCES",
            OsConstants.EPERM to "EPERM",
            OsConstants.ENOENT to "ENOENT",
            OsConstants.EIO to "EIO",
            OsConstants.EPIPE to "EPIPE",
            OsConstants.ENOSPC to "ENOSPC",
        ).forEach { (errno, name) ->
            assertEquals("ErrnoException($name)", failureClasses(ErrnoException("open", errno)))
        }
    }

    @Test
    fun `another errno is its number`() {
        assertEquals("ErrnoException(${OsConstants.EBUSY})", failureClasses(ErrnoException("open", OsConstants.EBUSY)))
    }

    @Test
    fun `the chain follows causes and reflective targets, never a message`() {
        val errno = ErrnoException("open", OsConstants.EACCES)
        val io = IOException("/sdcard/private name", errno)
        val reflective = InvocationTargetException(SecurityException("uid 2000 has no access"))
        assertEquals("IOException<-ErrnoException(EACCES)", failureClasses(io))
        assertEquals("InvocationTargetException<-SecurityException", failureClasses(reflective))
    }
}
