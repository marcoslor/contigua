package app.contigua.web

import android.os.ParcelFileDescriptor
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import app.contigua.server.PathIo
import java.io.IOException
import java.net.SocketTimeoutException

/**
 * One end of the socket pair a browser's connection crosses between the app and the phone server (web-client.md §6). It holds
 * little, so a link that is slow is felt at once at the other end.
 */
class FdIo(private val fd: ParcelFileDescriptor) : PathIo {
    private val lock = Any()
    private var users = 0
    private var closed = false

    init {
        runCatching { Os.setsockoptInt(fd.fileDescriptor, OsConstants.SOL_SOCKET, OsConstants.SO_SNDBUF, HELD) }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int, timeoutMs: Int): Int = use {
        if (timeoutMs > 0) {
            val poll = StructPollfd().apply {
                fd = this@FdIo.fd.fileDescriptor
                events = OsConstants.POLLIN.toShort()
            }
            if (again { Os.poll(arrayOf(poll), timeoutMs) } == 0) throw SocketTimeoutException("nothing yet")
        }
        val n = again { Os.read(fd.fileDescriptor, buffer, offset, length) }
        if (n == 0) -1 else n
    }

    override fun write(buffer: ByteArray, offset: Int, length: Int) = use {
        var at = 0
        while (at < length) at += again { Os.write(fd.fileDescriptor, buffer, offset + at, length - at) }
    }

    /** Wakes whoever waits; the last one out closes the descriptor, so its number is never someone else's meanwhile. */
    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            runCatching { Os.shutdown(fd.fileDescriptor, OsConstants.SHUT_RDWR) }
            if (users == 0) runCatching { fd.close() }
        }
    }

    private inline fun <T> use(run: () -> T): T {
        synchronized(lock) {
            if (closed) throw IOException("closed")
            users++
        }
        try {
            return run()
        } catch (e: ErrnoException) {
            throw IOException("errno ${e.errno}")
        } finally {
            synchronized(lock) { if (--users == 0 && closed) runCatching { fd.close() } }
        }
    }

    private inline fun again(call: () -> Int): Int {
        while (true) {
            try {
                return call()
            } catch (e: ErrnoException) {
                if (e.errno != OsConstants.EINTR) throw e
            }
        }
    }

    companion object {
        private const val HELD = 32 * 1024

        fun pair(): Pair<ParcelFileDescriptor, ParcelFileDescriptor> = ParcelFileDescriptor.createSocketPair().let { it[0] to it[1] }
    }
}
