package app.contigua.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import android.util.Log
import app.contigua.server.failureClasses

/**
 * Advertises the server over DNS-SD as `_contigua._tcp` with the TXT records
 * from docs/PROTOCOL.md: v, id, name, model.
 *
 * Its lifecycle is [NsdMachine] (docs/specs/phone-app.md PHONE-26): a failed
 * registration is retried with a bounded backoff, a new default network or
 * the app coming back registers again, and [onStateChanged] hands every new
 * state to the service so the card never claims a visibility it does not have.
 * Every call and callback runs on the main thread.
 */
class NsdAdvertiser(
    context: Context,
    private val onStateChanged: (NsdState) -> Unit,
) {

    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val connectivity = appContext.getSystemService(ConnectivityManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var listener: NsdManager.RegistrationListener? = null
    private var service: NsdServiceInfo? = null
    private var state: NsdState = NsdState.Idle
    private var lastNetwork: Network? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val retry = Runnable { dispatch(NsdEvent.RetryDue) }

    /** Advertise [port] (again): the port, the name or a gate may have changed. */
    fun advertise(port: Int, deviceId: String, name: String, model: String) = onMain {
        service = NsdServiceInfo().apply {
            serviceName = "Contigua $name"
            serviceType = SERVICE_TYPE
            setPort(port)
            setAttribute("v", "1")
            setAttribute("id", deviceId)
            setAttribute("name", name)
            setAttribute("model", model)
        }
        watchNetwork()
        dispatch(NsdEvent.Start)
    }

    fun stop() = onMain {
        dispatch(NsdEvent.Stop)
        unwatchNetwork()
    }

    /** The app came to the foreground or the person tapped Try again. */
    fun kick() = onMain { dispatch(NsdEvent.Kick) }

    /** The binding's callbacks may arrive on a binder thread; the machine lives on main. */
    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else handler.post { block() }
    }

    private fun dispatch(event: NsdEvent) {
        val before = state
        val step = NsdMachine.step(before, event)
        state = step.state
        step.actions.forEach(::perform)
        if (step.state != before) {
            Log.i(TAG, "mdns ${NsdMachine.token(before)} -> ${NsdMachine.token(step.state)}")  // log-ok: closed state tokens and attempt counts only
            onStateChanged(step.state)
        }
    }

    private fun perform(action: NsdAction) {
        when (action) {
            NsdAction.Register -> register()
            NsdAction.Unregister -> unregister()
            is NsdAction.ScheduleRetry -> {
                handler.removeCallbacks(retry)
                handler.postDelayed(retry, action.delayMs)
            }
            NsdAction.CancelRetry -> handler.removeCallbacks(retry)
        }
    }

    private fun register() {
        unregister()
        val info = service
        if (info == null) {
            handler.post { dispatch(NsdEvent.Failed(NO_SERVICE)) }
            return
        }
        val l = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {
                handler.post { if (listener === this) dispatch(NsdEvent.Registered) }
            }

            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.i(TAG, "mdns registration failed: $errorCode")
                handler.post { if (listener === this) dispatch(NsdEvent.Failed(errorCode)) }
            }

            override fun onServiceUnregistered(info: NsdServiceInfo) = Unit

            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) = Unit
        }
        listener = l
        try {
            nsdManager.registerService(info, NsdManager.PROTOCOL_DNS_SD, l)
        } catch (e: Throwable) {
            Log.i(TAG, "mdns register threw: ${failureClasses(e)}")  // log-ok: class names only
            listener = null
            // Posted, not nested: the machine finishes this step first.
            handler.post { dispatch(NsdEvent.Failed(THREW)) }
        }
    }

    private fun unregister() {
        val l = listener ?: return
        listener = null
        runCatching { nsdManager.unregisterService(l) }
    }

    /**
     * A new default network (another Wi-Fi, or Wi-Fi back after a drop) makes
     * the old record stale. The first callback only names the current network.
     */
    private fun watchNetwork() {
        if (networkCallback != null || connectivity == null) return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val previous = lastNetwork
                lastNetwork = network
                if (previous != null && previous != network) dispatch(NsdEvent.NetworkChanged)
            }
        }
        networkCallback = cb
        runCatching { connectivity.registerDefaultNetworkCallback(cb, handler) }
            .onFailure {
                Log.i(TAG, "mdns network watch unavailable: ${failureClasses(it)}")  // log-ok: class names only
                networkCallback = null
            }
    }

    private fun unwatchNetwork() {
        val cb = networkCallback ?: return
        networkCallback = null
        lastNetwork = null
        runCatching { connectivity?.unregisterNetworkCallback(cb) }
    }

    private companion object {
        const val TAG = "ContiguaApp"
        const val SERVICE_TYPE = "_contigua._tcp"

        /** Our own error codes beside the platform's (which are 0..4). */
        const val NO_SERVICE = -1
        const val THREW = -2
    }
}
