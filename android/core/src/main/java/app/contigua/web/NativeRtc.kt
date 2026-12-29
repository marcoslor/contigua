package app.contigua.web

import java.net.InetAddress

/** libdatachannel, built from android/webrtc. Only a gate that has a note to answer touches it, so nothing is loaded before. */
object NativeRtc : RtcLibrary {
    init {
        System.loadLibrary("contigua_rtc")
    }

    override fun answer(offer: String, events: RtcEvents): RtcPeer = Peer(open(offer, events))

    private class Peer(private val id: Long) : RtcPeer {
        override fun drained(below: Int): Boolean = drained(id, below)
        override fun send(channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean = send(id, channel, bytes, offset, length)
        // Digits from the library, never a name: nothing is looked up.
        override fun remoteAddress(): ByteArray? =
            remote(id)?.substringBefore('%')?.takeIf { s -> s.all { it in "0123456789abcdefABCDEF.:" } }?.let { InetAddress.getByName(it).address }
        override fun close() = close(id)
    }

    @JvmStatic private external fun open(offer: String, events: RtcEvents): Long
    @JvmStatic private external fun drained(id: Long, below: Int): Boolean
    @JvmStatic private external fun send(id: Long, channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean
    @JvmStatic private external fun remote(id: Long): String?
    @JvmStatic private external fun close(id: Long)
}
