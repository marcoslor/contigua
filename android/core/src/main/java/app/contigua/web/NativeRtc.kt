package app.contigua.web

import java.net.InetAddress

/** libdatachannel, built from android/webrtc. Nothing touches it before the door opens (WEB-10). */
object NativeRtc : RtcLibrary {
    init {
        System.loadLibrary("contigua_rtc")
    }

    override fun listen(at: RtcDoor, calls: RtcCalls) = listen(at.address, at.port, at.network, at.certificate, at.key, calls)
    override fun hush() = silence()
    override fun answer(name: String, theirs: String, password: String, events: RtcEvents): RtcPeer = Peer(open(name, theirs, password, events))

    private class Peer(private val id: Long) : RtcPeer {
        override fun drained(below: Int): Boolean = drained(id, below)
        override fun send(channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean = send(id, channel, bytes, offset, length)
        // Digits from the library, never a name: nothing is looked up.
        override fun remoteAddress(): ByteArray? =
            remote(id)?.substringBefore('%')?.takeIf { s -> s.all { it in "0123456789abcdefABCDEF.:" } }?.let { InetAddress.getByName(it).address }
        override fun certificate(): ByteArray? = browser(id)?.replace(":", "")?.takeIf { it.length == 64 }?.let(::unhex)
        override fun close() = close(id)
    }

    @JvmStatic private external fun listen(address: String, port: Int, network: Long, certificate: String, key: String, calls: RtcCalls)
    @JvmStatic private external fun silence()
    @JvmStatic private external fun open(name: String, theirs: String, password: String, events: RtcEvents): Long
    @JvmStatic private external fun drained(id: Long, below: Int): Boolean
    @JvmStatic private external fun send(id: Long, channel: Int, bytes: ByteArray, offset: Int, length: Int): Boolean
    @JvmStatic private external fun remote(id: Long): String?
    @JvmStatic private external fun browser(id: Long): String?
    @JvmStatic private external fun close(id: Long)
}
