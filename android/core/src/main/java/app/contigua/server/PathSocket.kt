package app.contigua.server

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.net.SocketException

/**
 * A path's bytes when they do not come from a TCP socket: the app's end of a
 * browser's connection (docs/design/web-client.md §6).
 */
interface PathIo {
    /**
     * Blocks for at least one byte; -1 at the end. After [timeoutMs] without one
     * it throws [java.net.SocketTimeoutException], and the next read still gets
     * every byte. 0 waits for ever.
     */
    fun read(buffer: ByteArray, offset: Int, length: Int, timeoutMs: Int): Int

    /** Blocks until every byte is taken: that wait is the path's backpressure. */
    fun write(buffer: ByteArray, offset: Int, length: Int)

    /** Ends both directions, and a read or a write blocked on another thread, at once. Safe to repeat. */
    fun close()
}

/**
 * A [PathIo] as the [Socket] every session, path and setup session already
 * serves. There is no TLS inside it: whoever hands it over has proved the peer,
 * and says who that is.
 */
class PathSocket(
    private val io: PathIo,
    /** SHA-256 of the peer's public point, as a pin holds it. */
    val peerFingerprint: ByteArray,
    /** 32 bytes only this connection's two ends share, for a pairing's code; null fails a pairing closed. */
    val exporter: ByteArray?,
) : Socket() {
    @Volatile private var ended = false
    @Volatile private var timeoutMs = 0

    private val input = object : InputStream() {
        override fun read(): Int {
            val one = ByteArray(1)
            return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (ended) throw SocketException("closed")
            return io.read(b, off, len, timeoutMs)
        }
    }

    private val output = object : OutputStream() {
        override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)

        override fun write(b: ByteArray, off: Int, len: Int) {
            if (ended) throw IOException("closed")
            io.write(b, off, len)
        }
    }

    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): OutputStream = output
    override fun setSoTimeout(timeout: Int) { timeoutMs = timeout }
    override fun getSoTimeout(): Int = timeoutMs

    /** Nothing to delay: the bytes go to a process on this phone. */
    override fun setTcpNoDelay(on: Boolean) = Unit
    override fun isConnected(): Boolean = true
    override fun isClosed(): Boolean = ended

    // A session shuts both directions down only to cut the connection (PAIR-20).
    override fun shutdownInput() = close()
    override fun shutdownOutput() = close()

    override fun close() {
        ended = true
        io.close()
    }
}
