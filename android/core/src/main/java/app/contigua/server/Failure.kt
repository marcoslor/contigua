package app.contigua.server

import java.lang.reflect.InvocationTargetException

/**
 * A failure's classes only, for logcat: never a message, path, URI or name
 * (R-PRIV-1). Reflective clipboard calls hide the real cause in
 * [InvocationTargetException.targetException], and storage failures hide the
 * reason in the platform's `ErrnoException.errno`; both are followed here so
 * the log names `SecurityException` or `EACCES` instead of a message that may
 * carry a path.
 */
fun failureClasses(error: Throwable): String {
    val parts = mutableListOf<String>()
    var current: Throwable? = error
    var depth = 0
    while (current != null && depth < 4) {
        val e = current
        val errno = errnoOf(e)
        parts += if (errno != null) "ErrnoException(${errnoName(errno)})" else e.javaClass.simpleName
        current = when (e) {
            is InvocationTargetException -> e.targetException ?: e.cause
            else -> e.cause
        }
        depth += 1
    }
    return parts.joinToString("<-")
}

/** `android.system.ErrnoException` (a final class), read without platform types. */
private const val ERRNO_EXCEPTION = "android.system.ErrnoException"

/** The platform `ErrnoException`'s public `errno` field; null for any other failure. */
private fun errnoOf(error: Throwable): Int? {
    if (error.javaClass.name != ERRNO_EXCEPTION) return null
    return runCatching { error.javaClass.getField("errno").getInt(error) }.getOrNull()
}

/**
 * The Linux errno values `OsConstants` carries on every Android ABI
 * (FailureClassesTest pins them against the platform's).
 */
private fun errnoName(errno: Int): String = when (errno) {
    EACCES -> "EACCES"
    EPERM -> "EPERM"
    ENOENT -> "ENOENT"
    EIO -> "EIO"
    EPIPE -> "EPIPE"
    ENOSPC -> "ENOSPC"
    else -> errno.toString()
}

private const val EPERM = 1
private const val ENOENT = 2
private const val EIO = 5
private const val EACCES = 13
private const val ENOSPC = 28
private const val EPIPE = 32
