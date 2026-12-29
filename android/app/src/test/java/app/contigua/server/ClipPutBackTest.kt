package app.contigua.server

import android.content.ClipData
import android.content.ClipDescription
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * SHARE-36 (#240): typing that pastes borrows the clipboard and gives it back.
 * What comes back may have been copied while sharing was off, so it never goes
 * to the Mac by itself.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ClipPutBackTest : SessionFixture() {

    /** An IClipboard that keeps the clip it is given and tells of every write. */
    private class Service : ClipboardService {
        @Volatile private var clip: ClipData? = null
        @Volatile var listener: ClipChangeListener? = null

        fun copy(text: String) = setPrimaryClip(ClipData.newPlainText("app", text), "app.synthetic", 10_001)

        override fun getPrimaryClip(packageName: String, uid: Int, deviceId: Int): ClipData? = clip
        override fun getPrimaryClipDescription(packageName: String, uid: Int, deviceId: Int): ClipDescription? = clip?.description
        override fun setPrimaryClip(clip: ClipData, packageName: String, uid: Int) {
            this.clip = clip
            listener?.onPrimaryClipChanged()
        }
        override fun addClipListener(listener: ClipChangeListener): Boolean {
            this.listener = listener
            return true
        }
        override fun removeClipListener(listener: ClipChangeListener) {
            this.listener = null
        }
    }

    private val service = Service()
    private val port = ShellClipboard(ctx = null, log = {}, callerUid = 2000, service = service)

    /** The person copied with sharing off, turned it on, and typed a run that pastes. */
    private fun pasteOverAnOldCopy(old: String) {
        connect(clipboard = port, clipImages = port)
        await { service.listener != null }
        service.copy(old)
        send(mapOf("t" to "clip.enable", "on" to true))
        await { session?.clipboardGateOn == true }
        val saved = checkNotNull(port.saveClip())
        assertTrue(port.putBack(saved))
        assertTrue(port.setTyping("synth\u00e9tic"))
        assertTrue(port.putBack(saved))
    }

    @Test
    fun `SHARE-36 a clip put back after a paste is not sent, the next copy is`() {
        pasteOverAnOldCopy("synthetic-copied-while-off")

        service.copy("synthetic-new-copy")

        assertEquals("the old copy crossed", "synthetic-new-copy", readUntil("clip.set")["text"])
    }

    @Test
    fun `SHARE-36 copying the same text again is a new copy`() {
        pasteOverAnOldCopy("synthetic-same")

        service.copy("synthetic-same")

        assertEquals("synthetic-same", readUntil("clip.set")["text"])
    }

    @Test
    fun `SHARE-36 Paste from Phone still reads a clip that was put back`() {
        pasteOverAnOldCopy("synthetic-pulled")

        send(mapOf("t" to "clip.pull", "seq" to 1))

        assertEquals("synthetic-pulled", readUntil("clip.pull.result")["text"])
    }
}
