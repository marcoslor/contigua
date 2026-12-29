package app.contigua.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import app.contigua.IDeckCallback
import app.contigua.IDeckService
import app.contigua.BuildConfig
import app.contigua.R
import app.contigua.e2ee.AndroidTlsExporter
import app.contigua.e2ee.IdentityPin
import app.contigua.e2ee.PhoneIdentity
import app.contigua.proto.PathVersion
import app.contigua.server.DebugFlags
import app.contigua.server.DeckCallback
import app.contigua.server.GateSettings
import app.contigua.server.PathSocket
import app.contigua.server.SetupDevice
import app.contigua.server.SetupNeeds
import app.contigua.server.SetupServer
import app.contigua.server.TcpKeepalive
import app.contigua.server.failureClasses
import app.contigua.web.FdIo
import app.contigua.web.WebDesk
import app.contigua.web.WebInvites
import java.util.concurrent.Executors

/**
 * Keeps the deck reachable: binds the shell user service, starts the TCP server,
 * advertises it over mDNS and relays pairing prompts to the user. Low-importance
 * ongoing notification; START_STICKY so it survives being killed.
 */
class DeckForegroundService : Service() {

    /**
     * AIDL callbacks arrive on a binder thread; a separate stub object keeps
     * [Service] and the Binder base class from colliding.
     */
    private val callback: IDeckCallback = object : IDeckCallback.Stub() {
        override fun onPairingRequest(requestId: String, macName: String, code: String) =
            handlePairingRequest(requestId, macName, code)

        override fun onPairingEnded(requestId: String) = handlePairingEnded(requestId)

        override fun onPaired(clientId: String, name: String, macFp: String) =
            handlePaired(clientId, name, macFp)

        override fun onSessionChanged(connected: Boolean, clientId: String?, macName: String?, windows: Int) =
            handleSessionChanged(connected, clientId, macName, windows)

        override fun onVersionRefused(macV: Int) = handleVersionRefused(if (macV < 0) null else macV)

        override fun onNotifyState(forwarding: Boolean, reason: String?, asker: String?) {
            DeckState.notifyForward = forwarding
            DeckState.notifyNoAccess = reason == "no_access"
            DeckState.notifyChanged()
            // Every answered enable while forwarding is an active-set request
            // (NOTIFY-1/PATH-6): one resend, even when the gate did not move,
            // to the Mac that asked alone (NOTIFY-32).
            if (forwarding && asker != null) PdNotificationBridge.resyncSink?.invoke(asker)
        }

        override fun onMediaCommand(json: String?) {
            val command = json ?: return
            PdNotificationBridge.mediaSink?.invoke(command)
        }

        override fun onMediaChoose(key: String?) {
            PdNotificationBridge.chooseSink?.invoke(key ?: return)
        }

        override fun onRing(seconds: Int, macName: String?) {
            // PHONE-14: the face names the Mac that asked.
            RingController.start(this@DeckForegroundService, seconds, macName?.ifEmpty { null })
        }

        override fun onRingStop() {
            RingController.stop(this@DeckForegroundService)
        }

        override fun onNotifyOpen(id: String?, displayId: Int) {
            val key = id ?: return
            // An id the listener did not keep is answered with a null intent so
            // the server can log `notify.open unknown id` (no text).
            val intent = NotifyIntents.get(key)?.contentIntent
            ShizukuClient.current()?.openNotification(key, displayId, intent)
        }

        override fun onNotifyAction(id: String?, index: Int, text: String?) {
            PdNotificationBridge.actionSink?.invoke(id ?: return, index, text)
        }

        override fun onNotifySnooze(id: String?, ms: Long) {
            PdNotificationBridge.snoozeSink?.invoke(id ?: return, ms)
        }

        override fun onNotifyDismiss(id: String?) {
            PdNotificationBridge.dismissSink?.invoke(id ?: return)
        }

        /**
         * A Mac clipboard image (SHARE-2/16). The app owns the provider, so it
         * copies the pipe into `cacheDir/clip`, sets A2's URI-only item and
         * answers the shell; the copy runs off the binder thread.
         */
        override fun onClipImage(id: String?, mime: String?, data: ParcelFileDescriptor?) {
            val key = id
            if (key == null) {
                runCatching { data?.close() }
                return
            }
            val type = mime
            val descriptor = data
            if (type == null || descriptor == null) {
                runCatching { descriptor?.close() }
                answerClip(key, false)
                return
            }
            try {
                clipWriter.execute {
                    val ok = runCatching {
                        ParcelFileDescriptor.AutoCloseInputStream(descriptor).use {
                            ClipImageWriter.write(this@DeckForegroundService, type, it)
                        }
                    }.onFailure {
                        Log.i(TAG, "clip image: ${failureClasses(it)}")  // log-ok: class names only
                    }.getOrDefault(false)
                    answerClip(key, ok)
                }
            } catch (e: Throwable) {
                Log.i(TAG, "clip image: queue failed: ${failureClasses(e)}")  // log-ok: class names only
                runCatching { descriptor.close() }
                answerClip(key, false)
            }
        }

        /**
         * WIN-66: one no-frame episode for the private ring. The shell builds
         * the line (ids, counts, durations and closed tokens only); the file
         * write is small and runs on the binder thread like the pairing writes.
         */
        override fun onNoFrameEpisode(episode: Int, json: String?) {
            NoFrameStore.record(this@DeckForegroundService, episode, json ?: return)
        }

        override fun onForget(macFp: String?, whenOver: Boolean) {
            handleForget(macFp ?: return, whenOver)
        }

        /** SHARE-25, PHONE-31: the Mac's Browser switch moved; the home switch follows. */
        override fun onPageReadingChanged(on: Boolean) {
            PageReadingSync.fromMac(this@DeckForegroundService, on)
        }
    }

    /** The app's answer to the shell's `onClipImage` (SHARE-2/16). */
    private fun answerClip(id: String, ok: Boolean) {
        runCatching { ShizukuClient.current()?.clipImageDone(id, ok) }
    }

    /** The app's own listener (PAIR-39): what the shell service's callback is to it, this is to the app. */
    private val setup by lazy {
        SetupServer(
            device = { SetupDevice(Prefs.deviceId(this), Prefs.deviceName(this), Build.MODEL ?: "Android") },
            gates = { GateSettings(Prefs.isAllowConnections(this), Prefs.isAllowPairings(this)) },
            needs = ::setupNeeds,
            callback = object : DeckCallback {
                override fun onPairingRequest(requestId: String, macName: String, code: String) =
                    handlePairingRequest(requestId, macName, code)

                override fun onPairingEnded(requestId: String) = handlePairingEnded(requestId)

                override fun onPaired(clientId: String, name: String, keyHex: String) =
                    handlePaired(clientId, name, keyHex)

                override fun onForget(macFp: String, whenOver: Boolean) = handleForget(macFp, whenOver)

                // A Mac that waits for setup is not a connected Mac.
                override fun onSessionChanged(
                    connected: Boolean,
                    clientId: String?,
                    macName: String?,
                    windows: Int,
                ) = Unit

                override fun onVersionRefused(macV: Int?) = handleVersionRefused(macV)
            },
            pairingChanged = { open ->
                DeckState.pairingOnApp = open
                if (!open) ShizukuClient.restartIfOwed()
                listen(if (open) ListenerEvent.PairingOpened else ListenerEvent.PairingClosed)
            },
            exporter = AndroidTlsExporter::tryExportKeyingMaterial,
            log = { Log.i(TAG, "setup: $it") }, // log-ok: the core's own lines, closed tokens and hashes only
            autoApprove = DebugFlags::autoApprovePairing,
            applyKeepalive = TcpKeepalive::apply,
        )
    }

    /** Browsers (docs/specs/web.md). */
    private val web by lazy {
        WebDesk(
            this, BuildConfig.MEET_ORIGIN, ::serveBrowser, ::serving,
            notice = {
                DeckState.web = it
                DeckState.notifyChanged()
            },
            log = { Log.i(TAG, it) }, // log-ok: states, counts and codes only
        )
    }

    private fun serving(): Boolean = (shell != null && serviceReady && DeckState.port > 0) || setup.running

    private fun serveBrowser(end: ParcelFileDescriptor, fingerprint: ByteArray, exporter: ByteArray?): Boolean {
        val svc = shell
        if (svc != null && serviceReady && DeckState.port > 0) {
            svc.handOver(end, fingerprint, exporter)
            end.close() // the service has its own copy
            return true
        }
        return setup.handOver(PathSocket(FdIo(end), fingerprint, exporter))
    }

    /** Two Macs' session changes can arrive on two binder threads. */
    private val sessionsLock = Any()

    private val main = Handler(Looper.getMainLooper())
    private var listener: ListenerState = ListenerState.Off(shell = false)
    private val holdDue = Runnable { listen(ListenerEvent.HoldDue) }
    private var createdAtMs = 0L

    /** The bound shell service the listener machine starts; null while there is none. */
    private var shell: IDeckService? = null

    private val nsd by lazy {
        NsdAdvertiser(this) { state ->
            // PHONE-26: the card reads this; only GaveUp says "Not visible to Macs".
            DeckState.advertising = state
            DeckState.notifyChanged()
        }
    }
    private val clipWriter = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "contigua-clip-write").apply { isDaemon = true }
    }
    private var serviceReady = false

    /** The last content posted, so a change that does not alter the text posts nothing. */
    private var lastOngoing: OngoingUi? = null
    private val deckListener: () -> Unit = {
        updateOngoing()
        setupMoved()
        // SHARE-22: pairings, the gate and the live Mac's name move Direct Share.
        ShareShortcuts.update(this)
    }
    private val clientListener: (IDeckService?) -> Unit = { svc ->
        if (svc != null) onServiceReady(svc) else onServiceLost()
    }

    override fun onCreate() {
        super.onCreate()
        DeckState.serviceRunning = true
        createdAtMs = SystemClock.elapsedRealtime()
        SetupListener.attach(setup)
        DiagnosticsLog.record("service", "stopped", "create", "running")
        createChannels()
        DeckState.enabled = Prefs.isEnabled(this)
        // WEB-14: a session that was to end with its browser's pairing did not get to it.
        Prefs.paired(this).filter { it.temporary }.forEach { Prefs.forget(this, it.clientId) }
        DeckState.paired = Prefs.paired(this)
        // PHONE-29: a pause that ended while nothing ran ends now, and a live
        // one gets its alarm back, before the gates are first pushed.
        ConnectionsControl.checkDue(this)
        updateShizukuState()
        DeviceStateRelay.start(this)
        ShizukuClient.addListener(clientListener)
        // The binding's failures, the gates and Shizuku's own state all reach
        // the ongoing notification through this one subscription (PHONE-6).
        DeckState.addListener(deckListener)
        // Bind now and keep listening: Shizuku's server can die and come back
        // while this service runs (PHONE-20), and the machine rebinds by itself.
        ShizukuClient.attach(this)
        listen(connectionsEvent())
        startForeground(NOTIF_ONGOING, ongoingNotification(ongoingUi(ongoingInput())))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            // PAIR-42: Allow counts only once the phone's own check has passed.
            ACTION_ALLOW -> intent.getStringExtra(EXTRA_REQUEST_ID)
                ?.takeIf { PairingDesk.state(it) == PairingCheckState.ALLOWED }
                ?.let { respondPairing(it, true) }
            ACTION_DENY -> intent.getStringExtra(EXTRA_REQUEST_ID)?.let {
                PairingDesk.on(it, PairingCheckEvent.Deny)
                respondPairing(it, false)
            }
            ACTION_FORGET -> intent.getStringExtra(EXTRA_CLIENT_ID)?.let { forget(it) }
            ACTION_INVITE -> WebInvites.take()?.let(web::invited) ?: web.cancelled()
            ACTION_GATES -> {
                ConnectionsControl.pushGates(this)
                web.changed()
                listen(connectionsEvent())
                // PHONE-6: a gate toggled from the home changes what the
                // notification may claim, so it is reposted now.
                updateOngoing()
            }
            // PHONE-26: the app came back or the person tapped Try again.
            // The machine behind it ignores a kick while nothing is advertised.
            ACTION_READVERTISE -> {
                nsd.kick()
                // Shizuku may have been installed, or have allowed Contigua in
                // its own app, while this one was away.
                ShizukuClient.recheckPermission()
                setupMoved()
            }
            ACTION_ALLOW_CONNECTIONS -> {
                // The card's own write (PHONE-6), through the gate's machine so
                // a pause ends and its alarm goes with it (PHONE-29).
                ConnectionsControl.send(this, ConnectionsEvent.TurnOn)
                ConnectionsControl.pushGates(this)
                web.changed()
                listen(connectionsEvent())
                updateOngoing()
                // An open HomeScreen observes DeckState to flip its switch and card.
                DeckState.notifyChanged()
            }
            else -> {
                updateShizukuState()
                ShizukuClient.ensureBound(this)
            }
        }
        // With the background switch off the service lives with the task, so
        // the system must not bring it back on its own after a kill.
        return if (Prefs.isEnabled(this)) START_STICKY else START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /**
     * The person swiped Contigua away from Recents. With the switch on the
     * deck keeps serving; with it off this is the stop the switch promises.
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        val keep = Prefs.isEnabled(this)
        DiagnosticsLog.record("service", "running", "task_removed", if (keep) "running" else "stopping")
        if (!keep) stopServing()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        DeckState.serviceRunning = false
        DiagnosticsLog.record("service", "running", "destroy", "stopped")
        DeckState.removeListener(deckListener)
        ShizukuClient.removeListener(clientListener)
        // Stop listening before the process keeps a binder nobody serves: with
        // the deck off, nothing may be bound (PHONE-7).
        ShizukuClient.detach()
        clipWriter.shutdownNow()
        web.stop()
        listen(ListenerEvent.Stopped)
        SetupListener.detach()
        DeckState.pairingOnApp = false
        super.onDestroy()
    }

    /** Close the listening socket before the service goes away, not just the UI. */
    private fun stopServing() {
        runCatching { ShizukuClient.current()?.stopServer() }
        listen(ListenerEvent.Stopped)
        stopSelf()
    }

    // ------------------------------------------------------------------

    // ---- who listens (PAIR-39) ----------------------------------------

    private fun connectionsEvent(): ListenerEvent =
        if (Prefs.isAllowConnections(this)) ListenerEvent.Allowed(shellExpected()) else ListenerEvent.Refused

    /** What stands between this phone and a whole session, as a waiting Mac hears it (PAIR-40). */
    private fun setupNeeds(): SetupNeeds = SetupNeeds.of(
        installed = isShizukuInstalled(),
        running = ShizukuClient.hasBinder(),
        granted = ShizukuClient.permission() ?: DeckState.shizukuGranted,
        failed = DeckState.shellFailure != null,
    )

    private fun shellExpected(): Boolean =
        ListenerMachine.shellExpected(setupNeeds(), SystemClock.elapsedRealtime() - createdAtMs)

    /** Who listens now, as the log says it. */
    internal fun listenerToken(): String = ListenerMachine.token(listener)

    /** Shizuku, its permission or the binding may have moved. */
    private fun setupMoved() {
        if (!shellExpected()) listen(ListenerEvent.ShellNotExpected)
        setup.needsChanged()
    }

    /** The one way to change who listens. The machine lives on the main thread. */
    private fun listen(event: ListenerEvent) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { listen(event) }
            return
        }
        val before = listener
        val step = ListenerMachine.step(before, event)
        listener = step.state
        if (step.state != before) {
            val line = "${ListenerMachine.token(before)} --${ListenerMachine.token(event)}--> " +
                ListenerMachine.token(step.state)
            Log.i(TAG, "listener: $line") // log-ok: closed tokens
            DiagnosticsLog.record("listener", ListenerMachine.token(before), ListenerMachine.token(event),
                ListenerMachine.token(step.state))
        }
        step.actions.forEach(::perform)
    }

    private fun perform(action: ListenerAction) {
        when (action) {
            ListenerAction.OPEN_APP -> openSetup()
            ListenerAction.CLOSE_APP -> setup.stop()
            ListenerAction.START_SHELL -> shell?.let(::startShell)
            ListenerAction.ADVERTISE_SHELL -> advertise(DeckState.port)
            ListenerAction.STOP_ADVERTISING -> nsd.stop()
            ListenerAction.ARM_HOLD -> main.postDelayed(holdDue, ListenerMachine.HOLD_MS)
            ListenerAction.CANCEL_HOLD -> main.removeCallbacks(holdDue)
        }
    }

    private fun openSetup() {
        try {
            ensureIdentity()
            SetupListener.vouch(Prefs.serviceStateJson(this))
            advertise(setup.start())
            web.changed()
        } catch (e: Throwable) {
            Log.i(TAG, "setup listener failed: ${failureClasses(e)}")  // log-ok: class names only
        }
    }

    internal fun onServiceReady(svc: IDeckService) {
        shell = svc
        listen(ListenerEvent.ShellReady)
    }

    /** Push the app's vouches to the shell service, then start its server. */
    private fun startShell(svc: IDeckService) {
        try {
            svc.setCallback(callback)
            // ISS-15: the server starts with the phone's identity, so it has
            // to exist here, in this client callback path, before the push and
            // the start. The app owns it; this is the one generator and store.
            ensureIdentity()
            Prefs.pushState(this) { svc.setPairedClients(it) }
            // Before startServer: a server that has not received the gates
            // refuses everything, so this order has no permissive window.
            // A daemon too old to know setGates cannot be gated: stop it
            // instead of letting it serve (fail closed).
            try {
                svc.setGates(Prefs.isAllowConnections(this), Prefs.isAllowPairings(this))
            } catch (e: Throwable) {
                Log.i(TAG, "setGates unavailable; stopping the un-gated server: ${failureClasses(e)}")  // log-ok: class names only
                runCatching { svc.stopServer() }
                serviceReady = false
                DeckState.port = -1
                updateOngoing()
                return
            }
            // SHARE-25: the stored "Share open webpage" value, before any
            // session can reach `welcome` and announce it.
            PageReadingSync.push(this, svc)
            val port = svc.startServer()
            DeckState.port = port
            serviceReady = true
            web.changed()
            updateShizukuState()
            updateOngoing()
            // The shell process cannot read the battery itself: hand it the last
            // reading (and the keyguard state) as soon as it is reachable.
            DeviceStateRelay.push(svc)
            DeviceStateRelay.pushLocked(svc)
            // The listener grant lives in the system, not the app: hand the
            // current value over so the session can answer `notify.state`.
            syncListenerAccess()
        } catch (e: Throwable) {
            Log.i(TAG, "startServer failed: ${failureClasses(e)}")  // log-ok: class names only
        }
    }

    /**
     * ISS-15: the service start's identity step. A fresh app has no
     * `identity_v2.json`; this makes one before the server can read it from the
     * pushed state, through `PhoneIdentity.ensure` (the same generator and store
     * every other path uses). An existing identity is loaded, never replaced.
     * The log carries a fingerprint prefix, never key material.
     */
    private fun ensureIdentity(): PhoneIdentity.Identity? =
        runCatching { PhoneIdentity.ensure(this) }
            .onSuccess { Log.i(TAG, "identity: ready fp=${IdentityPin.of(it.certPem).orEmpty().take(8)}") } // log-ok: hash prefix only
            .onFailure { Log.i(TAG, "identity: generation failed: ${failureClasses(it)}") } // log-ok: class names only
            .getOrNull()

    private fun syncListenerAccess() {
        val granted = NotifyAccess.isGranted(this)
        if (granted) Prefs.setNotifyHeld(this)
        ShizukuClient.current()?.let { svc ->
            runCatching { svc.listenerAccess(granted) }
        }
    }

    private fun onServiceLost() {
        shell = null
        serviceReady = false
        DeckState.port = -1
        DeckState.connected = emptyList()
        DeckState.versionSentence = null
        updateShizukuState()
        listen(ListenerEvent.ShellLost(shellExpected()))
        updateOngoing()
        DeckState.notifyChanged()
    }

    private fun advertise(port: Int) {
        if (port <= 0) return
        nsd.advertise(port, Prefs.deviceId(this), Prefs.deviceName(this), Build.MODEL ?: "Android")
    }

    private fun respondPairing(requestId: String, allow: Boolean) {
        // Only the listener that asked knows this id.
        setup.respondPairing(requestId, allow)
        runCatching { ShizukuClient.current()?.respondPairing(requestId, allow) }
        DeckState.pending = null
        getSystemService(NotificationManager::class.java).cancel(NOTIF_PAIRING)
        DeckState.notifyChanged()
    }

    fun forget(clientId: String) {
        val gone = Prefs.paired(this).firstOrNull { it.clientId == clientId }
        Prefs.forget(this, clientId)
        if (gone?.isBrowser == true) {
            web.forgotten(gone.macFp)
            web.changed()
        }
        DeckState.paired = Prefs.paired(this)
        runCatching { Prefs.pushState(this) { checkNotNull(ShizukuClient.current()).setPairedClients(it) } }
        DeckState.notifyChanged()
    }

    private fun updateShizukuState() {
        val wasRunning = DeckState.shizukuRunning
        DeckState.shizukuRunning = ShizukuClient.hasBinder()
        if (wasRunning != DeckState.shizukuRunning) {
            DiagnosticsLog.record("shizuku", if (wasRunning) "running" else "not_running", "probe",
                if (DeckState.shizukuRunning) "running" else "not_running")
        }
        // Shizuku keeps the grant across a restart of its server, so a check it
        // cannot answer (no binder, not attached yet) is not a denial: keep the
        // last answer instead of asking the person to allow Contigua again.
        DeckState.shizukuGranted = ShizukuClient.permission() ?: DeckState.shizukuGranted
    }

    // ---- IDeckCallback ------------------------------------------------

    /** R-8/D-4: the status card shows the sentence until a session succeeds. */
    private fun handleVersionRefused(macV: Int?) {
        DeckState.versionSentence = PathVersion.phoneSentence(macV)
        DeckState.notifyChanged()
    }

    private fun handlePairingRequest(requestId: String, macName: String, code: String) {
        PairingDesk.open(requestId)
        DeckState.pending = DeckState.PendingPairing(requestId, macName, code)
        DeckState.notifyChanged()
        showPairingNotification(requestId, macName, code)
    }

    private fun handlePairingEnded(requestId: String) {
        PairingDesk.on(requestId, PairingCheckEvent.Ended)
        if (DeckState.pending?.requestId != requestId) return
        DeckState.pending = null
        getSystemService(NotificationManager::class.java).cancel(NOTIF_PAIRING)
        DeckState.notifyChanged()
    }

    private fun handleForget(macFp: String, whenOver: Boolean) {
        val browser = Prefs.paired(this).firstOrNull { it.macFp == macFp && it.isBrowser } ?: return
        if (whenOver) {
            Prefs.setTemporary(this, macFp)
            DeckState.paired = Prefs.paired(this)
        } else {
            forget(browser.clientId)
        }
    }

    private fun handlePaired(clientId: String, name: String, macFp: String) {
        val now = System.currentTimeMillis()
        Prefs.addPaired(this, Prefs.PairedMac(clientId, name, macFp, now, web.paired(macFp)))
        web.changed()
        // PAIR-38: the home says "Paired with <Mac>." once.
        DeckState.lastPaired = DeckState.PairedEvent(clientId, name, now)
        DeckState.paired = Prefs.paired(this)
        DeckState.pending = null
        getSystemService(NotificationManager::class.java).cancel(NOTIF_PAIRING)
        runCatching { Prefs.pushState(this) { checkNotNull(ShizukuClient.current()).setPairedClients(it) } }
        DeckState.notifyChanged()
    }

    internal fun handleSessionChanged(connected: Boolean, clientId: String?, macName: String?, windows: Int) {
        // Both ends of a session are "last connected": a row that comes back
        // must not keep an older time until the next pairing.
        if (clientId != null) {
            Prefs.touchLastConnected(this, clientId, System.currentTimeMillis())
            DeckState.paired = Prefs.paired(this)
        }
        // Counts and states only: never the Mac's name or id (PHONE-25).
        val before = DeckState.connected
        val macs = synchronized(sessionsLock) {
            ConnectedMacs.changed(DeckState.connected, connected, clientId, macName, windows)
                .also { DeckState.connected = it }
        }
        DiagnosticsLog.record("session", if (before.isNotEmpty()) "live" else "idle", "changed",
            if (macs.isNotEmpty()) "live" else "idle", "windows:${macs.sumOf { it.windows }}")
        // A live session is the way out of the version card (R-8/D-4).
        if (connected) DeckState.versionSentence = null
        updateOngoing()
        DeckState.notifyChanged()
    }

    // ---- notifications ------------------------------------------------

    private fun createChannels() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ONGOING, getString(R.string.channel_ongoing), NotificationManager.IMPORTANCE_LOW),
        )
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_PAIRING, getString(R.string.channel_pairing), NotificationManager.IMPORTANCE_HIGH),
        )
    }

    private fun ongoingNotification(ui: OngoingUi): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ONGOING)
            .setSmallIcon(R.drawable.ic_mark)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(ongoingText(ui))
            .setContentIntent(mainIntent())
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
        // PHONE-6: "Connections are off" is the one state the person can undo
        // from here, and the action is the card's own Turn on.
        if (ui.showTurnOn) {
            builder.addAction(
                0,
                getString(R.string.action_turn_on),
                PendingIntent.getService(
                    this,
                    REQUEST_TURN_ON,
                    Intent(this, DeckForegroundService::class.java).setAction(ACTION_ALLOW_CONNECTIONS),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        return builder.build()
    }

    /** PHONE-2/PHONE-6: the same words as the card, and never a port number. */
    private fun ongoingText(ui: OngoingUi): String = when (ui.kind) {
        OngoingKind.CONNECTED -> if (ui.macs > 1) {
            resources.getQuantityString(R.plurals.notif_connected_macs, ui.windows, ui.macs, ui.windows)
        } else {
            resources.getQuantityString(R.plurals.notif_connected, ui.windows, ui.macName, ui.windows)
        }
        OngoingKind.CONNECTIONS_OFF -> getString(R.string.notif_connections_off)
        OngoingKind.ROOT -> getString(R.string.notif_root)
        OngoingKind.NOT_INSTALLED -> getString(R.string.notif_not_installed)
        OngoingKind.NOT_RUNNING -> getString(R.string.notif_not_running)
        OngoingKind.PERMISSION -> getString(R.string.notif_permission)
        OngoingKind.NOT_ANSWERING -> getString(R.string.notif_shell_not_answering)
        OngoingKind.READY -> getString(R.string.notif_listening)
        OngoingKind.STARTING -> getString(R.string.notif_starting)
    }

    /** Every fact PHONE-6's precedence reads, from the one place each lives. */
    private fun ongoingInput(): OngoingInput = OngoingInput(
        connected = DeckState.connected,
        allowConnections = Prefs.isAllowConnections(this),
        serviceReady = serviceReady,
        port = DeckState.port,
        // A live binder means Shizuku is there, whatever the package query says.
        shizukuInstalled = DeckState.shizukuRunning || isShizukuInstalled(),
        shizukuRunning = DeckState.shizukuRunning,
        permissionGranted = DeckState.shizukuGranted,
        shellFailure = DeckState.shellFailure,
    )

    private fun isShizukuInstalled(): Boolean =
        runCatching { packageManager.getApplicationInfo(SHIZUKU_PACKAGE, 0) }.isSuccess

    /**
     * The ongoing notification follows the state at once: called from every path
     * that moves it (PHONE-6): the shell binding's callbacks, a session change,
     * a gate push and the state listeners. The same content is not posted twice.
     * `internal` so a K1 test drives these real inputs, not a copy of them.
     */
    internal fun updateOngoing() {
        val ui = ongoingUi(ongoingInput())
        if (ui == lastOngoing) return
        lastOngoing = ui
        getSystemService(NotificationManager::class.java).notify(NOTIF_ONGOING, ongoingNotification(ui))
    }

    private fun showPairingNotification(requestId: String, macName: String, code: String) {
        // An activity, not the service: Allow asks for the fingerprint or PIN (PAIR-42).
        val allow = PendingIntent.getActivity(
            this,
            requestId.hashCode(),
            PairingCheckActivity.intent(this, requestId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val deny = serviceAction(ACTION_DENY, requestId, requestId.hashCode() + 1)
        val notification = NotificationCompat.Builder(this, CHANNEL_PAIRING)
            .setSmallIcon(R.drawable.ic_mark)
            .setContentTitle(getString(R.string.pairing_title, macName))
            .setContentText(getString(R.string.pairing_text, formatPairingCode(code)))
            .setStyle(
                NotificationCompat.BigTextStyle()
                    .bigText(getString(R.string.pairing_text, formatPairingCode(code))),
            )
            .setContentIntent(mainIntent())
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setOnlyAlertOnce(true)
            .setTimeoutAfter(PAIRING_TIMEOUT_MS)
            .setAutoCancel(true)
            .addAction(0, getString(R.string.allow), allow)
            .addAction(0, getString(R.string.deny), deny)
            .build()
        getSystemService(NotificationManager::class.java).notify(NOTIF_PAIRING, notification)
    }

    private fun serviceAction(action: String, requestId: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, DeckForegroundService::class.java)
            .setAction(action)
            .putExtra(EXTRA_REQUEST_ID, requestId)
        return PendingIntent.getService(this, requestCode, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun mainIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    companion object {
        private const val TAG = "ContiguaApp"
        /** The "Connection status" channel; a failed share posts on it too (SHARE-15). */
        internal const val CHANNEL_ONGOING = "deck"
        private const val CHANNEL_PAIRING = "pairing"
        private const val NOTIF_ONGOING = 1
        private const val NOTIF_PAIRING = 2

        /** The ongoing notification's Turn on action. */
        private const val REQUEST_TURN_ON = 3

        /** The Shizuku package the phone needs; the same one DeckViewModel opens. */
        const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"

        /** The prompt stops being answerable after two minutes (docs/DESIGN.md §2). */
        private const val PAIRING_TIMEOUT_MS = 120_000L

        const val ACTION_ALLOW = "app.contigua.action.ALLOW"
        const val ACTION_DENY = "app.contigua.action.DENY"
        const val ACTION_FORGET = "app.contigua.action.FORGET"
        const val ACTION_GATES = "app.contigua.action.GATES"
        /** WEB-2: a browser's QR was opened here; [WebInvites] holds it, or nothing once the person cancelled. */
        const val ACTION_INVITE = "app.contigua.action.INVITE"
        /** PHONE-26: register the advertisement again now (app resumed, Try again). */
        const val ACTION_READVERTISE = "app.contigua.action.READVERTISE"
        /** The ongoing notification's one action: the same write as the card's Turn on. */
        const val ACTION_ALLOW_CONNECTIONS = "app.contigua.action.ALLOW_CONNECTIONS"
        const val EXTRA_REQUEST_ID = "request_id"
        const val EXTRA_CLIENT_ID = "client_id"

        fun invited(context: android.content.Context) {
            context.startForegroundService(Intent(context, DeckForegroundService::class.java).setAction(ACTION_INVITE))
        }

        fun start(context: android.content.Context) {
            val intent = Intent(context, DeckForegroundService::class.java)
            context.startForegroundService(intent)
        }

        /**
         * PHONE-26: register the advertisement again if it is not confirmed;
         * a running service only, like [gatesChanged].
         */
        fun readvertise(context: android.content.Context) {
            if (!DeckState.serviceRunning) return
            val intent = Intent(context, DeckForegroundService::class.java).setAction(ACTION_READVERTISE)
            runCatching { context.startService(intent) }
        }

        /** A gate changed: push it to the server and fix the advertisement. */
        fun gatesChanged(context: android.content.Context) {
            // Never start a stopped service just to re-advertise; the next
            // start pushes the stored values before it listens. The background
            // switch is not the question here: an open task keeps it running.
            if (!DeckState.serviceRunning) return
            val intent = Intent(context, DeckForegroundService::class.java).setAction(ACTION_GATES)
            runCatching { context.startService(intent) }
        }
    }
}
