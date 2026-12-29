package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList

/**
 * The phone's one clipboard, heard by several Macs' sessions (#558). The port
 * below has one live listener; this is it, and it tells every registration.
 * A registration is stopped by its own handle only, so one session's end, a late
 * one included, never silences another (ISS-13).
 */
class SharedClipboard(private val port: ClipboardPort) : ClipboardPort by port {

    /** Guards starting and stopping the port's listener, never a delivery. */
    private val lock = Any()
    private val registrations = CopyOnWriteArrayList<ClipRegistration>()
    private var below: ClipRegistration? = null

    override fun listen(onChange: () -> Unit): ClipRegistration {
        val registration = ClipRegistration(onChange)
        synchronized(lock) {
            registrations.add(registration)
            if (below == null) below = port.listen { for (one in registrations) runCatching { one.onChange() } }
        }
        return registration
    }

    override fun stop(registration: ClipRegistration?) {
        registration ?: return
        synchronized(lock) {
            if (!registrations.remove(registration)) return
            if (registrations.isNotEmpty()) return
            port.stop(below)
            below = null
        }
    }
}
