package app.contigua.e2ee

import android.net.ssl.SSLSockets
import android.os.Build
import javax.net.ssl.SSLSocket

/** The platform side of [TlsExporter]: the phone's exporter bytes (docs/design/e2ee.md §4b). */
object AndroidTlsExporter {
    /**
     * Platform acquisition. `SSLSockets.exportKeyingMaterial` is API 31; the
     * app's minSdk is 34, so the SDK gate only keeps an older phone (which
     * cannot install the app) from reaching a call it lacks. The call is
     * guarded by `isSupportedSocket` and any engine refusal is null, never a
     * zero key, and the pairing path then fails closed with `pair_exporter`.
     *
     * The platform call is:
     *   android.net.ssl.SSLSockets.exportKeyingMaterial(sslSocket, LABEL,
     *       emptyContext, 32)
     */
    fun tryExportKeyingMaterial(socket: SSLSocket): ByteArray? {
        if (!TlsExporter.exportSupported(Build.VERSION.SDK_INT)) return null
        if (!SSLSockets.isSupportedSocket(socket)) return null
        return try {
            SSLSockets.exportKeyingMaterial(socket, TlsExporter.LABEL, ByteArray(0), 32)
        } catch (e: Throwable) {
            null
        }
    }
}
