package app.contigua.server

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.TetheringInterface
import android.net.TetheringManager
import android.net.TetheringManager.StartTetheringCallback
import android.net.TetheringManager.TetheringEventCallback
import android.net.TetheringManager.TetheringRequest
import android.net.wifi.SoftApConfiguration
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.SystemClock
import android.telephony.AccessNetworkConstants
import android.telephony.NetworkRegistrationInfo
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.Supplier

/**
 * The person's own Wi-Fi hotspot at shell UID (docs/design/controls.md
 * "Hotspot"): `com.android.shell` holds `TETHER_PRIVILEGED`, `NETWORK_SETTINGS`
 * and `OVERRIDE_WIFI_CONFIG`. A request with no configuration starts the saved
 * one, so its name and password are read and never written.
 *
 * The manager is built by hand with [shell] as its context: the system's own
 * instance names its package `android`, and the service refuses a caller whose
 * package does not match its UID.
 */
@SuppressLint("NewApi", "MissingPermission") // system API since 30, public in 36; minSdk is 34
internal class AndroidHotspot(
    private val shell: Context,
    private val log: (String) -> Unit,
) : HotspotPlatform {

    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "contigua-tether").apply { isDaemon = true }
    }

    private val waiter = Executors.newSingleThreadExecutor { task ->
        Thread(task, "contigua-tether-stop").apply { isDaemon = true }
    }

    private val deadlines = Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task, "contigua-tether-check").apply { isDaemon = true }
    }

    /** Starts the platform has not answered yet. */
    private val starting = AtomicInteger()

    /** What this service must undo; in the shell's own folder, so it outlives the process. */
    private val marker = File("/data/local/tmp/contigua-hotspot")

    private val tethering: TetheringManager? by lazy {
        runCatching {
            val connector = Supplier<IBinder?> { Hidden.binder("tethering") }
            TetheringManager::class.java
                .getDeclaredConstructor(Context::class.java, Supplier::class.java)
                .apply { isAccessible = true }
                .newInstance(shell, connector)
        }.onFailure { log("hotspot: no tethering manager (${it.javaClass.simpleName})") }.getOrNull()
    }

    private val wifi: WifiManager? by lazy {
        runCatching { shell.getSystemService(WifiManager::class.java) }.getOrNull()
    }

    /** This phone has said it can run one. A no is asked again: the service may still be starting. */
    @Volatile private var supported = false

    private fun isSupported(): Boolean {
        if (!supported) {
            supported = runCatching {
                val manager = checkNotNull(tethering)
                manager.javaClass.getMethod("isTetheringSupported").invoke(manager) == true
            }.getOrDefault(false)
        }
        return supported
    }

    override fun saved(): HotspotNetwork? = runCatching {
        val manager = wifi ?: return null
        val config = manager.javaClass.getMethod("getSoftApConfiguration").invoke(manager) as? SoftApConfiguration
        val ssid = config?.wifiSsid?.bytes?.takeIf { it.isNotEmpty() } ?: return null
        HotspotNetwork(ssid.joinToString("") { "%02x".format(it) }, config.passphrase)
    }.onFailure { log("hotspot: saved network unreadable (${it.javaClass.simpleName})") }.getOrNull()

    override fun isOn(): Boolean? {
        if (!isSupported()) return null
        return apState()?.let { it == WIFI_AP_STATE_ENABLED }
    }

    override fun start(done: (Boolean) -> Unit) {
        val answered = AtomicBoolean(false)
        val once = { ok: Boolean -> if (answered.compareAndSet(false, true)) { starting.decrementAndGet(); done(ok) } }
        starting.incrementAndGet()
        runCatching {
            val builder = TetheringRequest.Builder(TetheringManager.TETHERING_WIFI)
            // A carrier check that needs a screen fails here rather than put a
            // dialog on a phone nobody is looking at.
            builder.javaClass.getMethod("setShouldShowEntitlementUi", Hidden.T_BOOL).invoke(builder, false)
            checkNotNull(tethering).startTethering(builder.build(), executor, object : StartTetheringCallback {
                override fun onTetheringStarted() = once(true)
                override fun onTetheringFailed(error: Int) {
                    log("hotspot: start failed code=$error")
                    once(false)
                }
            })
        }.onFailure {
            log("hotspot: start threw ${it.javaClass.simpleName}")
            once(false)
        }
    }

    // Android shares the connection the phone is on, so staying on Wi-Fi takes a
    // radio that can be a client and an access point at once.
    override fun sharesWifi(): Boolean =
        runCatching { wifi?.isStaApConcurrencySupported == true }.getOrDefault(false) && (onWifi() || read() == MARK_WIFI)

    // The default network is the one Android shares. A reading that fails keeps
    // Wi-Fi on offer, as with mobile data.
    override fun onWifi(): Boolean = runCatching {
        val manager = checkNotNull(connectivity)
        manager.getNetworkCapabilities(manager.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    }.getOrDefault(true)

    /**
     * `TelephonyManager` throws in a bare shell process, which never registers
     * the telephony services. Registering them is what an app's process does.
     */
    private val telephony: TelephonyManager? by lazy {
        runCatching {
            val services = Class.forName("android.os.TelephonyServiceManager")
            runCatching {
                Class.forName("android.telephony.TelephonyFrameworkInitializer")
                    .getMethod("setTelephonyServiceManager", services)
                    .invoke(null, services.getDeclaredConstructor().newInstance())
            }
            TelephonyManager::class.java.getDeclaredConstructor(Context::class.java)
                .apply { isAccessible = true }.newInstance(shell)
        }.onFailure { log("hotspot: no telephony (${it.javaClass.simpleName})") }.getOrNull()
    }

    // A reading that fails says nothing against mobile data: checkInternet decides.
    override fun mobileData(): MobileData {
        if (Hidden.systemProperty("gsm.sim.state").orEmpty().split(',').none { it.trim() in SIM_READY }) {
            return MobileData.NO_SIM
        }
        return runCatching {
            // The SIM the phone uses for data, which need not be the first.
            val data = checkNotNull(telephony).createForSubscriptionId(SubscriptionManager.getDefaultDataSubscriptionId())
            val service = data.serviceState
            when {
                !data.isDataEnabled -> MobileData.OFF
                // Only the cell radio counts: Wi-Fi calling registers for data
                // too, so the phone's one overall state says "in service" on it.
                service != null && service.networkRegistrationInfoList.none {
                    it.transportType == AccessNetworkConstants.TRANSPORT_TYPE_WWAN &&
                        it.domain and NetworkRegistrationInfo.DOMAIN_PS != 0 && it.isNetworkRegistered
                } -> MobileData.NO_SIGNAL
                else -> MobileData.READY
            }
        }.onFailure {
            if (Hidden.firstTime("hotspot-mobile")) log("hotspot: mobile data unreadable (${it.javaClass.simpleName})")
        }.getOrDefault(MobileData.READY)
    }

    /** Built by hand for the same reason as [tethering]: its calls name their package. */
    private val connectivity: ConnectivityManager? by lazy {
        runCatching {
            ConnectivityManager::class.java
                .getDeclaredConstructor(Context::class.java, Class.forName("android.net.IConnectivityManager"))
                .apply { isAccessible = true }
                .newInstance(shell, checkNotNull(Hidden.proxy("android.net.IConnectivityManager", "connectivity")))
        }.onFailure { log("hotspot: no connectivity manager (${it.javaClass.simpleName})") }.getOrNull()
    }

    /**
     * Asks Android for the mobile network next to the Wi-Fi, and takes its own
     * verdict. "Validated" outlives the signal, so "not suspended" goes with it.
     */
    override fun checkInternet(done: (Boolean) -> Unit) {
        val answered = AtomicBoolean(false)
        val asked = SystemClock.elapsedRealtime()
        val answer = { ok: Boolean, callback: ConnectivityManager.NetworkCallback ->
            if (answered.compareAndSet(false, true)) {
                runCatching { connectivity?.unregisterNetworkCallback(callback) }
                log("hotspot: mobile internet ${if (ok) "ok" else "none"} ms=${SystemClock.elapsedRealtime() - asked}")
                done(ok)
            }
        }
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
                ) answer(true, this)
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        runCatching { checkNotNull(connectivity).requestNetwork(request, callback) }.onFailure {
            log("hotspot: mobile check threw ${it.javaClass.simpleName}")
            return answer(false, callback)
        }
        deadlines.schedule({ answer(false, callback) }, HotspotMachine.CHECK_SECONDS, TimeUnit.SECONDS)
    }

    override fun stop(done: () -> Unit) {
        // The by-type call exists on every version we support and also stops a
        // hotspot the person started, which a request-based stop may not.
        runCatching {
            val manager = checkNotNull(tethering)
            manager.javaClass.getMethod("stopTethering", Hidden.T_INT).invoke(manager, TetheringManager.TETHERING_WIFI)
        }.onFailure { log("hotspot: stop threw ${it.javaClass.simpleName}") }
        waiter.execute {
            // Down means the access point is disabled and no start is still
            // unanswered: a start sent before that fails with error 5.
            val deadline = SystemClock.elapsedRealtime() + STOP_TIMEOUT_MS
            while (SystemClock.elapsedRealtime() < deadline && (starting.get() > 0 || apState() != WIFI_AP_STATE_DISABLED)) {
                Thread.sleep(STOP_POLL_MS)
            }
            done()
        }
    }

    // The phone's own Wi-Fi switch, the one the person sees and can flip back.
    override fun wifiOff(): Boolean {
        // Coming up counts as on: it was, or is about to be, the person's.
        val state = wifi?.wifiState
        if (state != WifiManager.WIFI_STATE_ENABLED && state != WifiManager.WIFI_STATE_ENABLING) return true
        // Written down first: a service that dies in between still undoes it.
        write(MARK_WIFI)
        return setWifi(false)
    }

    override fun wifiBack() {
        if (read() != MARK_WIFI) return
        if (!setWifi(true)) return log("hotspot: wifi did not come back")
        write(MARK_HELD)
        findWifi(SystemClock.elapsedRealtime(), WIFI_SCANS)
    }

    /**
     * With its screen off a phone can take over a minute to look for its network
     * (69 s on 2026-12-28), and the Mac waits for it there: ask for the scan.
     */
    private fun findWifi(since: Long, left: Int) {
        deadlines.schedule({
            if (onWifi()) return@schedule log("hotspot: wifi joined ms=${SystemClock.elapsedRealtime() - since}")
            if (left == 0) return@schedule
            runCatching {
                ProcessBuilder("cmd", "wifi", "start-scan").redirectErrorStream(true)
                    .redirectOutput(File("/dev/null")).start().waitFor(2, TimeUnit.SECONDS)
            }
            findWifi(since, left - 1)
        }, WIFI_SCAN_SECONDS, TimeUnit.SECONDS)
    }

    private fun setWifi(on: Boolean): Boolean = runCatching {
        val process = ProcessBuilder("cmd", "wifi", "set-wifi-enabled", if (on) "enabled" else "disabled")
            .redirectErrorStream(true).start()
        process.outputStream.close()
        process.inputStream.bufferedReader().readText()
        val finished = process.waitFor(5, TimeUnit.SECONDS)
        if (!finished) process.destroy()
        val ok = finished && process.exitValue() == 0
        log("hotspot: wifi ${if (on) "on" else "off"} -> ${if (ok) "ok" else "failed"}")
        ok
    }.getOrDefault(false)

    override fun remember(held: Boolean) {
        // A Wi-Fi that did not come back keeps its mark, for the next recover().
        if (held) { if (read() == null) write(MARK_HELD) } else if (read() != MARK_WIFI) runCatching { marker.delete() }
    }

    override fun recover() {
        if (read() == null) return
        log("hotspot: undoing an earlier run's")
        val stopped = CountDownLatch(1)
        stop { stopped.countDown() }
        stopped.await(STOP_TIMEOUT_MS * 2, TimeUnit.MILLISECONDS)
        wifiBack()
        remember(false)
    }

    private fun read(): String? = runCatching { marker.readText() }.getOrNull()

    private fun write(mark: String) {
        runCatching { marker.writeText(mark) }.onFailure { log("hotspot: mark not written (${it.javaClass.simpleName})") }
    }

    private fun apState(): Any? = runCatching {
        wifi?.let { it.javaClass.getMethod("getWifiApState").invoke(it) }
    }.getOrNull()

    override fun listen(onChange: (Boolean) -> Unit): AutoCloseable? = runCatching {
        val manager = checkNotNull(tethering)
        val callback = object : TetheringEventCallback {
            override fun onTetheredInterfacesChanged(interfaces: Set<TetheringInterface>) {
                onChange(interfaces.any { it.type == TetheringManager.TETHERING_WIFI })
            }
        }
        manager.registerTetheringEventCallback(executor, callback)
        AutoCloseable { runCatching { manager.unregisterTetheringEventCallback(callback) } }
    }.onFailure { log("hotspot: no listener (${it.javaClass.simpleName})") }.getOrNull()

    private companion object {
        val SIM_READY = setOf("READY", "LOADED")
        const val MARK_HELD = "held"
        const val MARK_WIFI = "wifi"
        const val STOP_TIMEOUT_MS = 10_000L
        const val STOP_POLL_MS = 100L
        const val WIFI_SCANS = 10
        const val WIFI_SCAN_SECONDS = 2L

        /** `WifiManager.WIFI_AP_STATE_*`, hidden. */
        const val WIFI_AP_STATE_DISABLED = 11
        const val WIFI_AP_STATE_ENABLED = 13
    }
}
