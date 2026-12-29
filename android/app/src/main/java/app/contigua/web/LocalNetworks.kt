package app.contigua.web

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap

/**
 * The phone's addresses on Wi-Fi and Ethernet, with their prefix lengths: where browsers can call (WEB-10) and what "the same
 * network" means (WEB-7). A request leaves out VPNs by itself. The phone's own hotspot is no network of its own to Android, so
 * a computer on it does not count.
 */
internal class LocalNetworks(private val manager: ConnectivityManager?, private val changed: () -> Unit) {
    private val held = ConcurrentHashMap<Network, List<Pair<InetAddress, Int>>>()
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var last: WebPlace? = null

    fun addresses(): List<Pair<ByteArray, Int>> = held.values.flatten().map { (address, prefix) -> address.address to prefix }

    /** Where browsers can call; the last one for as long as it is there. */
    @Synchronized
    fun place(): WebPlace? = bestPlace(held.map { (network, own) -> network.networkHandle to own.map { it.first } }, last).also { last = it }

    /** Followed only while a browser is paired or being paired (WEB-10); it only listens to what Android says anyway. */
    @Synchronized
    fun follow(on: Boolean) {
        val manager = manager ?: return
        if (on == (callback != null)) return
        val old = callback
        if (old != null) {
            callback = null
            runCatching { manager.unregisterNetworkCallback(old) }
            held.clear()
            return
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .build()
        val next = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
                held[network] = link.linkAddresses.map { it.address to it.prefixLength }
                changed()
            }
            override fun onLost(network: Network) {
                held.remove(network)
                changed()
            }
        }
        runCatching { manager.registerNetworkCallback(request, next) }.onSuccess { callback = next }
    }
}
