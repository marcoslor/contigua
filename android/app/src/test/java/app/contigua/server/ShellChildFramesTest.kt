package app.contigua.server

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream

/** The root shim ↔ UID-2000 child pipe frames (issue #287). */
class ShellChildFramesTest {

    private fun roundTrip(type: Int, id: Int, payload: ByteArray = ByteArray(0)): ShellChildFrame? {
        val out = ByteArrayOutputStream()
        ShellChildFrames.write(out, type, id, payload)
        return ShellChildFrames.read(ByteArrayInputStream(out.toByteArray()))
    }

    @Test
    fun `ready carries numbers only and round-trips`() {
        val ready = ShellChildReady(pid = 4321, uid = 2000, gid = 2000, groups = listOf(1004, 1007, 3003))
        val frame = roundTrip(ShellChildFrames.READY, 0, ShellChildFrames.readyPayload(ready))!!
        assertEquals(ShellChildFrames.READY, frame.type)
        assertEquals(ready, ShellChildFrames.parseReady(frame.payload))
    }

    @Test
    fun `ready with no groups round-trips`() {
        val ready = ShellChildReady(1, 2000, 2000, emptyList())
        assertEquals(ready, ShellChildFrames.parseReady(ShellChildFrames.readyPayload(ready)))
    }

    @Test
    fun `a malformed ready is refused`() {
        assertNull(ShellChildFrames.parseReady(ByteArray(0)))
        assertNull(ShellChildFrames.parseReady(ByteArray(15)))
        // A group count that the payload does not carry.
        val lying = ByteArrayOutputStream().also { bytes ->
            DataOutputStream(bytes).apply {
                writeInt(1)
                writeInt(2000)
                writeInt(2000)
                writeInt(3)
                writeInt(1004)
            }
        }.toByteArray()
        assertNull(ShellChildFrames.parseReady(lying))
        val negative = ByteArrayOutputStream().also { bytes ->
            DataOutputStream(bytes).apply {
                writeInt(1)
                writeInt(2000)
                writeInt(2000)
                writeInt(-1)
            }
        }.toByteArray()
        assertNull(ShellChildFrames.parseReady(negative))
    }

    @Test
    fun `adopt carries the nonce and the request id`() {
        val nonce = "0123456789abcdef0123456789abcdef"
        val frame = roundTrip(ShellChildFrames.ADOPT, 7, ShellChildFrames.adoptPayload(nonce))!!
        assertEquals(ShellChildFrames.ADOPT, frame.type)
        assertEquals(7, frame.id)
        assertEquals(nonce, ShellChildFrames.parseAdopt(frame.payload))
        assertNull(ShellChildFrames.parseAdopt(ByteArray(0)))
        assertNull(ShellChildFrames.parseAdopt(ByteArray(ShellChildFrames.MAX_NONCE_BYTES + 1) { 'a'.code.toByte() }))
    }

    @Test
    fun `adopt ok and fail round-trip with closed reasons`() {
        val ok = roundTrip(ShellChildFrames.ADOPT_OK, 9)!!
        assertEquals(ShellChildFrames.ADOPT_OK, ok.type)
        assertEquals(9, ok.id)
        assertArrayEquals(ByteArray(0), ok.payload)
        val fail = roundTrip(ShellChildFrames.ADOPT_FAIL, 9, ShellChildFrames.failPayload("bad_nonce"))!!
        assertEquals("bad_nonce", ShellChildFrames.parseFail(fail.payload))
        // Whatever the pipe carries, the log gets a closed token.
        assertEquals("rejected", ShellChildFrames.parseFail("/data/user/0/secret".toByteArray()))
        assertEquals("rejected", ShellChildFrames.parseFail(ShellChildFrames.failPayload("free text")))
        for (reason in SHELL_ADOPT_REASONS) assertEquals(reason, closedAdoptReason(reason))
    }

    @Test
    fun `several frames on one stream are read in order`() {
        val out = ByteArrayOutputStream()
        ShellChildFrames.write(out, ShellChildFrames.ADOPT_OK, 1)
        ShellChildFrames.write(out, ShellChildFrames.ADOPT_FAIL, 2, ShellChildFrames.failPayload("no_provider"))
        val input = ByteArrayInputStream(out.toByteArray())
        assertEquals(1, ShellChildFrames.read(input)!!.id)
        assertEquals(2, ShellChildFrames.read(input)!!.id)
        assertNull(ShellChildFrames.read(input))
    }

    @Test
    fun `eof, a short frame, a corrupt length and an oversized frame read as gone`() {
        assertNull(ShellChildFrames.read(ByteArrayInputStream(ByteArray(0))))
        assertNull(ShellChildFrames.read(ByteArrayInputStream(byteArrayOf(0, 0))))
        val out = ByteArrayOutputStream()
        ShellChildFrames.write(out, ShellChildFrames.ADOPT, 3, "abcd".toByteArray())
        val truncated = out.toByteArray().copyOf(out.size() - 2)
        assertNull(ShellChildFrames.read(ByteArrayInputStream(truncated)))
        fun header(length: Int) = ByteArrayOutputStream().also { DataOutputStream(it).writeInt(length) }.toByteArray()
        assertNull(ShellChildFrames.read(ByteArrayInputStream(header(4))))
        assertNull(ShellChildFrames.read(ByteArrayInputStream(header(-1))))
        assertNull(ShellChildFrames.read(ByteArrayInputStream(header(ShellChildFrames.MAX_FRAME_BYTES + 1))))
    }

    @Test(expected = IllegalArgumentException::class)
    fun `an oversized frame is never written`() {
        ShellChildFrames.write(ByteArrayOutputStream(), ShellChildFrames.ADOPT, 1, ByteArray(ShellChildFrames.MAX_FRAME_BYTES))
    }
}
