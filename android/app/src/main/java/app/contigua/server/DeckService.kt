package app.contigua.server

import android.app.KeyguardManager
import android.app.PendingIntent
import android.content.Context
import android.net.ssl.SSLSockets
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import app.contigua.IDeckCallback
import app.contigua.IDeckService
import app.contigua.drop.ShareStaging
import app.contigua.proto.Crypto
import app.contigua.e2ee.AndroidTlsExporter
import app.contigua.proto.Json
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLSocket

/**
 * The Shizuku user-service entry point. Run as shell (UID 2000) it owns the TCP
 * server and the virtual displays, and talks to the app process over AIDL for
 * the pairing prompt and session state.
 *
 * Shizuku started as root runs it as UID 0 instead, which owns no package, so
 * the platform refuses its virtual device and its clipboard (issue #287). In
 * that process it is only a shim: it serves nothing, holds no keys, and
 * [routeShell] starts one UID-2000 child ([ShellServiceMain], through `su`)
 * whose own DeckService serves and is handed to the app.
 *
 * [allowedCallerUid] is set in that child: its binder reaches the app through
 * a provider rather than through Shizuku, so it answers the app's UID only.
 */
class DeckService internal constructor(
    private val appContext: Context?,
    private val processUid: () -> Int = { android.os.Process.myUid() },
    private val allowedCallerUid: Int? = null,
    private val shellChildFactory: ((Context?, (String) -> Unit) -> ShellChildPort)? = null,
    private val exit: (Int) -> Unit = { code -> System.exit(code) },
    /** Runs a block after a delay in ms (PHONE-36's wait); the test seam. */
    private val later: (Long, () -> Unit) -> Unit = { ms, block ->
        Thread({
            SystemClock.sleep(ms)
            block()
        }, "contigua-app-wait").apply { isDaemon = true }.start()
    },
) :
    IDeckService.Stub(),
    PairingStore,
    DeviceSource,
    DeckCallback,
    ClipImageHost {

    /** Shizuku constructs the service with a Context (reflection: keep this signature). */
    constructor(appContext: Context?) : this(appContext, { android.os.Process.myUid() })

    /** Shizuku may construct the service with nothing. */
    constructor() : this(null)

    /** Who this process is, decided by its UID on every call (never cached). */
    private enum class Mode { SERVE, SHIM, WRONG_UID }

    private fun mode(): Mode = when (processUid()) {
        SHELL_UID -> Mode.SERVE
        0 -> Mode.SHIM
        else -> Mode.WRONG_UID
    }

    private val shellChildLock = Any()
    @Volatile private var shellChild: ShellChildPort? = null

    @Volatile private var callback: IDeckCallback? = null

    /** The staged names a pending SEND may still open (SHARE-17). */
    private val staging = ShareStaging(log = ::log)

    /** Mac -> phone clipboard images: the app owns the provider and the clip. */
    private val clipBridge = ClipImageBridge(
        callback = {
            callback?.let { cb ->
                ClipImageBridge.ClipImageCallback { id, mime, data -> cb.onClipImage(id, mime, data) }
            }
        },
        scratch = {
            appContext?.let {
                File(DropPolicy.STORAGE_ROOT, "Android/media/${it.applicationInfo.packageName}/clip")
            }
        },
        log = ::log,
    )
    @Volatile private var deviceId: String = ""
    @Volatile private var deviceName: String = "Android"

    /**
     * What the app process currently vouches for: its TLS identity and the Macs
     * it trusts (never written, never logged). Unlinked — nothing served — until
     * the first push, and again the moment the app's binder dies. The app owns
     * both values; the shell service outlives an app whose data was cleared,
     * which is the bug this state machine closes (docs/design/e2ee.md §10).
     */
    @Volatile private var link: AppLink.State = AppLink.State.Unlinked

    @Volatile private var appBinder: IBinder? = null

    /**
     * Clear data kills the app process, and uninstall removes it: in both the
     * app's binder dies. That notification is immediate and needs no broadcast
     * permission, so it works on API 34–36 (see docs/design/e2ee.md §10).
     */
    private val appDeath = object : IBinder.DeathRecipient {
        override fun binderDied() {
            log("app binder died")
            appBinder = null
            callback = null
            apply(AppLink.Event.AppGone)
            absence(AppAbsence.Event.AppGone)
        }
    }

    private val absenceLock = Any()
    private var absenceState: AppAbsence.State = AppAbsence.State.Here
    private var lastWait = 0

    /**
     * PHONE-36: a service nobody comes back for ends itself. The root shim's
     * child ends with its shim instead (PHONE-20), which would start it again.
     */
    private fun absence(event: AppAbsence.Event) {
        if (allowedCallerUid != null) return
        val actions = synchronized(absenceLock) {
            val before = absenceState
            val next = AppAbsence.transition(before, event, lastWait)
            absenceState = next.state
            (next.state as? AppAbsence.State.Away)?.let { lastWait = it.wait }
            if (next.state != before) log("app absence: ${AppAbsence.describe(before)} -> ${AppAbsence.describe(next.state)}")
            next.actions
        }
        for (action in actions) when (action) {
            is AppAbsence.Action.StartWait ->
                later(AppAbsence.WAIT_MS) { absence(AppAbsence.Event.WaitOver(action.wait)) }
            AppAbsence.Action.EndService -> destroy()
        }
    }

    @Volatile private var server: Server? = null
    @Volatile private var power: AndroidPower? = null

    /** SHARE-24's seams, built with the server: the task list and the assist read. */
    @Volatile private var taskMove: AndroidTaskMove? = null
    @Volatile private var pageProbe: AndroidPageProbe? = null

    /**
     * The phone's notification-listener grant, as the app last reported it
     * (via `listenerAccess`, pushed whenever it changes).
     */
    @Volatile private var listenerAccessStore = false

    /** It has had that grant before: without it now, the person took it away (NOTIFY-2). */
    @Volatile private var listenerHeld = false

    /**
     * The app's connection gates (pushed via setGates). Null until the app
     * delivers them, which refuses every Mac: the server never assumes the
     * permissive defaults on its own.
     */
    @Volatile private var gates: GateSettings? = null

    /**
     * SHARE-25: the "Share open webpage" switch, shared by every session. Off
     * until the app pushes its stored value ([setPageReading]); a Mac's
     * `page.enable` changes it here and is relayed to the app.
     */
    private val pageReading = PageReadingSwitch()

    /** Last battery reading relayed by the app process (this process cannot receive it). */
    @Volatile private var batteryPercent = 0
    @Volatile private var batteryCharging = false

    /** The phone's DND, shared by every session (docs/design/focus.md). */
    private var zen: ZenControl? = null

    /** The phone's ringer mode, read for the first `state` of every session. */
    private var ringer: RingerControl? = null

    /** STREAM_MUSIC's level, shared by every session (docs/PROTOCOL.md "Volume"). */
    private var volume: VolumeControl? = null

    /** The phone's hotspot; it outlives the session that turned it on (CTRL-20). */
    private var hotspot: HotspotControl? = null

    /** The window streams and their virtual device, while the server runs. */
    private var display: AndroidWindowDisplays? = null

    /** The connected Macs together: their windows, their names, who was used last. */
    @Volatile private var macs: MacsTogether? = null

    /** The state watchers of the live sessions, one each. */
    private val stateWatchers = CopyOnWriteArrayList<AndroidDeviceState>()

    /** Clipboard images' ids towards the app: every Mac numbers its own from 1. */
    private val clipOffers = AtomicInteger()

    /**
     * One `UiAutomation` connection per process, shared by every session and
     * disconnected only when the service stops — never when a session ends
     * (WIN-79 F3). The one-read-at-a-time lock lives in [UiAutomationTree].
     */
    internal val uiTreeSource = UiTreeSourceOwner(::log)

    /**
     * Only [allowedCallerUid] may call this service's methods, when it is set
     * (the UID-2000 child). A service that does not serve (the root shim, a
     * wrong UID) answers only [SHIM_CALLS]. Binder's own transactions (ping,
     * interface) pass.
     */
    override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
        if (code in IBinder.FIRST_CALL_TRANSACTION..IBinder.LAST_CALL_TRANSACTION &&
            code !in SHIM_CALLS && mode() != Mode.SERVE
        ) {
            log("call refused: shim code=$code")
            throw SecurityException("service in shim mode")
        }
        val allowed = allowedCallerUid
        if (allowed != null && code in IBinder.FIRST_CALL_TRANSACTION..IBinder.LAST_CALL_TRANSACTION) {
            if (Binder.getCallingUid() != allowed) {
                log("caller refused: uid mismatch code=$code")
                throw SecurityException("unauthorized caller")
            }
        }
        return super.onTransact(code, data, reply, flags)
    }

    override fun destroy() {
        log("destroy")
        shellChild?.let { child -> runCatching { child.stopSync() } }
        shutdownForExit()
        exit(0)
    }

    /** Everything [destroy] does but the exit; the UID-2000 child runs it at its stdin's EOF. */
    internal fun shutdownForExit() {
        appBinder?.let { runCatching { it.unlinkToDeath(appDeath, 0) } }
        appBinder = null
        runCatching { power?.shutdown() }
        runCatching { stopServer() }
        runCatching { uiTreeSource.disconnect() }
        staging.close()
        clipBridge.close()
    }

    /**
     * Where the app's session must be served (issue #287): here at UID 2000,
     * or, at UID 0, by this shim's UID-2000 child, whose binder the child
     * hands to the app's provider under [nonce]. Returns a [RouteResult] code.
     */
    override fun routeShell(nonce: String?): Int = when (mode()) {
        Mode.SERVE -> RouteResult.SELF
        Mode.WRONG_UID -> {
            log("routeShell refused: uid=${processUid()}")
            RouteResult.WRONG_UID
        }
        // Only the app's own 128-bit hex nonce goes on to the child's stdin.
        Mode.SHIM -> if (nonce == null || nonce.length != NONCE_HEX_CHARS || !NONCE_HEX.matches(nonce)) {
            RouteResult.NOT_ADOPTED
        } else {
            val child = synchronized(shellChildLock) {
                shellChild ?: (shellChildFactory?.invoke(appContext, ::log) ?: ShellChild(appContext, ::log))
                    .also { shellChild = it }
            }
            val result = child.route(nonce)
            log("routeShell: ${RouteResult.describe(result)} child=${child.stateLabel()}")
            result
        }
    }

    @Synchronized
    override fun startServer(): Int {
        when (mode()) {
            Mode.SERVE -> Unit
            // The shim serves nothing: its child does (issue #287).
            Mode.SHIM -> {
                log("startServer refused: uid=0")
                return -1
            }
            Mode.WRONG_UID -> {
                log("startServer refused: uid=${processUid()}")
                return -1
            }
        }
        server?.let { return it.port }
        val base = appContext ?: run {
            log("startServer: no context in service process")
            return -1
        }
        val shell = ShellContext(base)
        val display = AndroidWindowDisplays(shell, ::log)
        this.display = display
        val clip = ShellClipboard(
            shell, ::log,
            helper = ClipHelper(shell, ::log),
            readDevice = VirtualClipReadDevice(::log),
        )
        val injector = AndroidInjector(::log, clipboard = clip, fields = uiTreeSource.get())
        val launcher = AndroidLauncher(shell, ::log)
        val power = AndroidPower(base, ::log)
        this.power = power
        // One phone, a seat for each connected Mac's session (#558).
        val powerSeats = PowerSeats(power)
        val sharedClip = SharedClipboard(clip)
        // One zen memory for the whole service: a session ending must not make
        // Contigua forget that it owns the phone's DND.
        val zenControl = ZenControl(AndroidZenSettings(base, ::log), ShellZenSetter(::log), ::log)
        zen = zenControl
        // One ringer reader for the whole service. The DND check inside it is a
        // second gate: a ringer change while DND is on could end that DND.
        val ringerControl = RingerControl(
            AndroidRingerSettings(base, ::log),
            ShellRingerSetter(::log),
            { zenControl.current() },
            ::log,
        )
        ringer = ringerControl
        // One volume reader for the whole service: the Mac's slider and the
        // state stream must name the same stream (STREAM_MUSIC) at all times.
        val volumeControl = VolumeControl(AndroidVolumeSettings(base, ::log), ::log)
        volume = volumeControl
        val hotspotControl = HotspotControl(
            AndroidHotspot(shell, ::log), { server?.sessionReady == true }, ::log,
        )
        hotspot = hotspotControl
        val titles = AndroidWindowObserver(shell, ::log)
        val uids = AppUids(base, ::log)
        val audio = AudioSeats(
            make = { alone, refused -> AudioCapture(shell, ::log, uids::uidOf, alone, refused) },
            uidOf = uids::uidOf,
            log = ::log,
        )
        val taskMove = AndroidTaskMove(shell, ::log)
        this.taskMove = taskMove
        // SHARE-25/24: one assist reader per process; a phone without the call
        // answers `not_available` rather than holding a probe that cannot read.
        val pageProbe = AndroidPageProbe(titles, ::log).takeIf { it.available }
        this.pageProbe = pageProbe

        // One quiet window per server process, shared by every session: a
        // reconnect must not reset it (review M-1).
        val pairCooldown = PairCooldown()
        val macs = MacsTogether(::servedClients, ::log)
        this.macs = macs
        // The app has one listener for every Mac's switch (NOTIFY-32).
        val notifySeats = NotifySeats { forward, reason, asker ->
            sendToApp { it.onNotifyState(forward, reason, asker) }
        }
        // One probe per session serves both seams: `state.secure` and the
        // ui.* refusal of a secure display (MCP-120) read the same window manager.
        val factory = SessionFactory { socket, plain, hello ->
            val secureProbe = AndroidSecureProbe(base, ::log)
            val sound = audio.seat()
            val tls = Session.TlsView.from(socket, AndroidTlsExporter::tryExportKeyingMaterial)
            // K4/e2e evidence, debug builds only: the platform stack
            // really backs the v2 pairing (isSupportedSocket gates the
            // exporter). R5: the exporter's hash never goes to a log,
            // not even a prefix; only its state does. Release builds
            // log neither line.
            if (app.contigua.BuildConfig.DEBUG) {
                if (socket is SSLSocket) log("v2 ssl socket supported: ${SSLSockets.isSupportedSocket(socket)}")
                log(if (tls.exporter() == null) "v2 exporter unavailable" else "v2 exporter ready")
            }
            Session(
                socket = socket,
                plainSocket = plain,
                display = display.seat(),
                catalog = launcher,
                launcher = launcher,
                injector = injector,
                power = powerSeats.seat(),
                device = this,
                store = this,
                callback = this,
                titleObserver = titles,
                taskPresence = titles,
                clipboard = sharedClip,
                clipImages = clip,
                clipImageHost = this,
                packages = ShellPackages(shell, ::log),
                taskMove = taskMove,
                taskEvents = AndroidTaskStackEvents(::log),
                dropLanding = ShellLanding(appContext, staging, ::log),
                shareWays = launcher,
                shareChats = AndroidShareChats(shell, ::log),
                // The shared storage root. Environment.getExternalStorageDirectory()
                // asks StorageManager, which refuses a caller that is not the
                // app's own uid; the shell service is uid 2000. This is the real
                // path of /sdcard (docs/design/files.md §4).
                filesRoot = File(DropPolicy.STORAGE_ROOT),
                fsStats = AndroidFsStats,
                fsPlatform = AndroidFsPlatform(appContext, ::log),
                fsWatch = AndroidFsWatchSource(appContext, ::log),
                fsThumb = AndroidThumbSource(),
                now = { SystemClock.uptimeMillis() },
                log = ::log,
                // Read when this session starts, never cached: the property can
                // be set or cleared between connections (review I-1).
                autoApprovePairing = DebugFlags.autoApprovePairing(),
                pairCooldown = pairCooldown,
                selfCertProvider = ::servedCertPem,
                gateProvider = { gates },
                audioCapture = sound,
                onUsed = sound::used,
                notifyAccess = { listenerAccessStore },
                notifyGrant = { runListenerGrant() },
                // The gate's answer for the app: the bridge's push gate and the
                // home's attention item both read it (DeckState relay).
                notifyState = notifySeats::set,
                mediaCommand = { command -> sendToApp { it.onMediaCommand(command) } },
                mediaChoose = { key -> sendToApp { it.onMediaChoose(key) } },
                notifyOpen = { id, displayId -> sendToApp { it.onNotifyOpen(id, displayId) } },
                notifyAction = { id, index, text -> sendToApp { it.onNotifyAction(id, index, text) } },
                notifyDismiss = { id -> sendToApp { it.onNotifyDismiss(id) } },
                notifySnooze = { id, ms -> sendToApp { it.onNotifySnooze(id, ms) } },
                // phone.ring: the app process shows the alarm over the lock
                // screen (the shell service has no UI and no audio device).
                ringer = object : Ringer {
                    override fun start(seconds: Int, mac: String) = sendToApp { it.onRing(seconds, mac) }
                    override fun stop() = sendToApp { it.onRingStop() }
                },
                zen = zenControl,
                ringerMode = ringerControl,
                volume = volumeControl,
                hotspot = hotspotControl,
                secureProbe = secureProbe,
                // WIN-79: the window displays' accessibility trees, at shell UID.
                // One source per process, shared across sessions (F3).
                uiTree = uiTreeSource.get(),
                pageProbe = pageProbe,
                // SHARE-25: the Display-0 switch, the Mac's flip relayed to the
                // app, and the browser check before any assist read.
                pageReading = pageReading,
                onPageEnableFromMac = { on -> sendToApp { it.onPageReadingChanged(on) } },
                isBrowserPackage = { pkg -> BrowserClassifier.isBrowser(shell.packageManager, pkg) },
                displaySecure = secureProbe,
                encoderReportProbe = AndroidEncoderReport::probe,
                // DECK-35: the phone's own package changes push a fresh `apps`.
                packageEvents = AndroidPackageEvents(shell, ::log),
                preReadHello = hello,
                macs = macs,
                claimSlot = { session -> server?.claimSlot(session, tls.peerFingerprint()) == true },
                tlsView = tls,
            )
        }
        val srv = Server(factory, ::log, ::servedCertPem, ::servedKeyP8, { gates },
            { servedClients().map { it.macFpHex } },
            onVersionRefused = { v -> onVersionRefused(v) },
            applyKeepalive = TcpKeepalive::apply,
            applyNotSentLowat = TcpNotSentLowat::apply)
        server = srv
        return srv.start()
    }

    @Synchronized
    override fun stopServer() {
        hotspot?.close()
        hotspot = null
        server?.stop()
        server = null
        macs = null
        display?.shutdown()
        display = null
        staging.clear()
    }

    /**
     * The trampoline's read side (SHARE-17): an fd for a bare name the shell
     * staged for a pending SEND, or null. The app cannot open the staged path
     * itself (boot 5); the fd crosses the binder so only the shell touches it.
     */
    override fun openStaged(name: String?): ParcelFileDescriptor? =
        name?.let { staging.open(it) }

    override fun offer(id: Int, mime: String, bytes: ByteArray, done: (Boolean) -> Unit) =
        clipBridge.offer(clipOffers.incrementAndGet().toString(), mime, bytes, done)

    override fun clipImageDone(id: String?, ok: Boolean) {
        id?.let { clipBridge.answer(it, ok) }
    }

    override fun setCallback(cb: IDeckCallback?) {
        if (mode() != Mode.SERVE) return
        val previous = appBinder
        callback = cb
        appBinder = null
        if (previous != null) runCatching { previous.unlinkToDeath(appDeath, 0) }
        if (cb == null) return
        val binder = cb.asBinder()
        val watching = runCatching { binder.linkToDeath(appDeath, 0) }.isSuccess
        if (!watching) {
            // No death notification means the app could outlive the state it
            // vouched for: fail closed instead of serving blind.
            log("app binder death watch refused; not serving")
            callback = null
            apply(AppLink.Event.AppGone)
            absence(AppAbsence.Event.AppGone)
            return
        }
        appBinder = binder
        absence(AppAbsence.Event.AppCame)
    }

    /**
     * The app's identity and paired Macs on every bind and every change. The
     * declared fingerprint is trusted only when it matches the certificate it
     * arrived with; a push with no usable identity is the app being gone.
     */
    override fun setPairedClients(json: String) {
        // The shim never holds the identity or the paired Macs.
        if (mode() != Mode.SERVE) return
        val push = AppPush.parse(json) ?: return
        push.deviceId?.let { deviceId = it }
        push.deviceName?.let { deviceName = it }
        if (push.notifyHeld) listenerHeld = true
        if (push.skipped > 0) log("skipping clients without a v2 pin: ${push.skipped}")
        apply(push.linked)
        log("paired clients: ${push.linked.pairs.size}, device=$deviceId, self=${push.linked.identityFp.isNotEmpty()}")
        // PHONE-24: Forget all removes Contigua's companion association.
        // Off the binder thread: the shell command takes a moment, and the
        // push's own reconcile (the dropped session) must not wait for it.
        if (push.forgetAssociation) {
            Thread({
                ShellAssociations(
                    user = android.os.Process.myUid() / 100_000,
                    run = ShellAssociations::runCommand,
                    log = ::log,
                ).remove()
            }, "contigua-association").apply { isDaemon = true }.start()
        }
    }

    /** The current state, for the log/`status`; never key material. */
    private fun servedCertPem(): String = (link as? AppLink.State.Linked)?.certPem.orEmpty()

    private fun servedKeyP8(): String = (link as? AppLink.State.Linked)?.keyP8.orEmpty()

    private fun servedClients(): List<PairedClient> =
        (link as? AppLink.State.Linked)?.pairs.orEmpty()

    /**
     * Runs one transition of the app-link machine and its returned actions.
     * Never touches the network or the session directly: the machine decides,
     * this applies.
     */
    private fun apply(event: AppLink.Event) {
        val before = link
        val transition = AppLink.transition(before, event)
        link = transition.state
        log(
            "app link: ${AppLink.describe(before)} --${AppLink.describe(event)}--> " +
                AppLink.describe(transition.state),
        )
        transition.actions.forEach { action ->
            when (action) {
                is AppLink.Action.NOTIFY_FORGOTTEN -> server?.notifyForgotten(action.macClientIds)
                is AppLink.Action.DROP_MACS -> server?.dropMacs(action.macFps)
                AppLink.Action.DROP_SESSIONS -> server?.dropSessions()
                AppLink.Action.FORGET_CACHE -> server?.forgetCachedIdentity()
            }
        }
    }

    override fun respondPairing(requestId: String, allow: Boolean) {
        server?.respondPairing(requestId, allow)
    }

    override fun status(): String {
        when (mode()) {
            Mode.SERVE -> Unit
            Mode.SHIM -> return "uid=${processUid()} pid=${android.os.Process.myPid()} mode=shim " +
                "child=${shellChild?.stateLabel() ?: "none"} ctx=${appContext != null}"
            Mode.WRONG_UID -> return "uid=${processUid()} pid=${android.os.Process.myPid()} mode=wrong_uid " +
                "ctx=${appContext != null}"
        }
        val srv = server
        return "uid=${android.system.Os.getuid()} pid=${android.system.Os.getpid()} " +
            "port=${srv?.port ?: -1} clients=${servedClients().size} " +
            "link=${AppLink.describe(link)} ctx=${appContext != null}"
    }

    override fun shareText(text: String?, mac: String?): Int =
        server?.shareText(text ?: "", mac) ?: ShareStatus.NO_SESSION

    override fun connectedMacs(): Array<String> =
        macs?.byLastUse().orEmpty().filter { it.takesShares }.mapNotNull { it.macClientId }.toTypedArray()

    /**
     * SHARE-24: the tile's send. The root shim never reaches here (its
     * [onTransact] refuses every serving call), so the app reads that refusal
     * as "no shell". Logs only the status code and the time ([PageShare]).
     */
    override fun shareFrontPage(page: Array<String?>?): Int {
        val srv = server ?: return PageShareStatus.NO_SESSION
        return PageShare(
            locked = ::lockedOrDark,
            ready = { srv.sessionReady },
            tasks = { taskMove?.tasks() },
            probe = pageProbe,
            sendText = { srv.shareText(it) },
            choose = { url -> (connectedMacs().size > 1 && !page.isNullOrEmpty()).also { if (it) page!![0] = url } },
            now = { SystemClock.uptimeMillis() },
            log = ::log,
        ).share()
    }

    override fun shareFile(name: String?, mime: String?, data: ParcelFileDescriptor?, mac: String?): Int {
        val pfd = data ?: return ShareStatus.FAILED
        val srv = server ?: return ShareStatus.NO_SESSION
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).use {
            srv.shareFile(name ?: "image", mime ?: "application/octet-stream", it, mac)
        }
    }

    /**
     * The app's two connection gates. Pushed before `startServer` at every
     * bind, so a fresh server never listens with unknown values; a later push
     * also drops sessions the new values refuse.
     */
    override fun setGates(allowConnections: Boolean, allowPairings: Boolean) {
        if (mode() != Mode.SERVE) return
        gates = GateSettings(allowConnections, allowPairings)
        log("gates: connections=$allowConnections pairings=$allowPairings")
        server?.applyGates()
    }

    /**
     * SHARE-25, PHONE-31: the home's "Share open webpage" switch, pushed at
     * every bind and on every flip. A change reaches a live Mac as
     * `page.state`. The root shim never reaches here ([onTransact]).
     */
    override fun setPageReading(on: Boolean) {
        if (mode() != Mode.SERVE) return
        val before = pageReading.state
        val actions = pageReading.apply(PageGateEvent.PhoneSaid(on))
        if (pageReading.state != before) log("page gate: ${before.name.lowercase()} -> ${pageReading.state.name.lowercase()} (phone)")
        for (action in actions) {
            when (action) {
                is PageGateAction.SendState -> server?.pageReadingChanged(action.on)
                // The app made this change itself: nothing to tell it.
                is PageGateAction.NotifyApp -> Unit
            }
        }
    }

    /**
     * The app's notification-listener grant. It is the phone-side half of the
     * gate (the Mac's `notify.enable` is the person-facing switch); a grant
     * that arrives after a failed attempt turns forwarding on by itself.
     */
    override fun listenerAccess(granted: Boolean) {
        listenerAccessStore = granted
        if (granted) listenerHeld = true
        server?.listenerAccess(granted)
    }

    /**
     * The app listener's event push (notifications + the media session). Text is
     * never logged; the session validates and forwards.
     */
    override fun pushDeviceEvent(json: String?, mac: String?) {
        if (json.isNullOrEmpty()) return
        val obj = runCatching { Json.parseObject(json) }.getOrNull() ?: return
        val t = Json.str(obj["t"]) ?: return
        server?.onDeviceEvent(t, obj, mac)
    }

    /**
     * The app's answer to `onNotifyOpen` (docs/design/notify.md): send the
     * notification's own action on the display the Mac asked for. The shell UID
     * does the send because it owns the virtual display; a null intent means
     * the id is not in the app's map (an unknown id is a no-op).
     */
    override fun openNotification(id: String?, displayId: Int, intent: PendingIntent?) {
        if (intent == null) {
            log("notify.open unknown id")
            return
        }
        val base = appContext ?: run {
            log("notify.open fallback reason=no_context")
            return
        }
        val reason = NotifyOpen.send(base, intent, displayId)
        if (reason != null) {
            log("notify.open fallback reason=$reason")
        } else {
            log("notify.open sent on display $displayId")
        }
    }

    /**
     * `cmd notification allow_listener` at shell UID (docs/design/notify.md):
     * the phone's one attempt to honour the Mac's opt-in by itself, and only
     * while nobody has taken that access away.
     */
    private fun runListenerGrant(): Boolean = ListenerGrant.attempt(
        "${app.contigua.BuildConfig.APPLICATION_ID}/app.contigua.app.PdNotificationListener",
        held = listenerHeld,
        run = { argv -> run(*argv) },
        log = ::log,
    )

    /** Runs argv (no shell) and returns its output; "" on any failure. */
    private fun run(vararg argv: String): String = runCatching {
        val process = ProcessBuilder(*argv).redirectErrorStream(true).start()
        val out = process.inputStream.bufferedReader().readText()
        process.waitFor(10, TimeUnit.SECONDS)
        out.trim()
    }.getOrDefault("")

    // ---- PairingStore -------------------------------------------------

    override fun snapshot(): List<PairedClient> = servedClients()

    override fun add(client: PairedClient) = apply(AppLink.Event.PhonePaired(client))

    // ---- DeviceSource -------------------------------------------------

    override fun info(): DeviceInfo {
        if (deviceId.isEmpty()) deviceId = Crypto.toHex(Crypto.randomBytes(8))
        val dm = runCatching { appContext?.resources?.displayMetrics }.getOrNull()
        return DeviceInfo(
            id = deviceId,
            name = deviceName,
            model = Build.MODEL ?: "Android",
            sdk = Build.VERSION.SDK_INT,
            screenW = dm?.widthPixels ?: 0,
            screenH = dm?.heightPixels ?: 0,
            dpi = dm?.densityDpi ?: 0,
            locked = isLocked(),
        )
    }

    override fun state(): DeviceState {
        val level = volume?.read()
        return DeviceState(
            locked = isLocked(),
            battery = batteryPercent,
            charging = batteryCharging,
            dnd = zen?.current(),
            ringer = ringer?.current(),
            screen = ScreenState.read(appContext),
            volume = level?.first,
            volumeMax = level?.second,
            lockSource = LockSource.INITIAL_READ,
            hotspot = hotspot?.status(),
        )
    }

    /** Event-driven updates; null when the service has no context to register with. */
    override fun subscribeState(onChange: (DeviceState) -> Unit): AutoCloseable? {
        val base = appContext ?: return null
        val watcher = AndroidDeviceState(base, { batteryPercent to batteryCharging }, ::log)
        stateWatchers.add(watcher)
        // Every state build reads zen_mode: the state the person sees always
        // names the DND as it is at that moment.
        return runCatching {
            val handle = watcher.start { state ->
                val level = volume?.read()
                onChange(state.copy(
                    dnd = zen?.current(),
                    ringer = ringer?.current(),
                    volume = level?.first,
                    volumeMax = level?.second,
                    hotspot = hotspot?.status(),
                ))
            }
            AutoCloseable {
                stateWatchers.remove(watcher)
                handle.close()
            }
        }
            .onFailure { stateWatchers.remove(watcher) }
            .getOrNull()
    }

    /** Battery relay from the app process: cache it and forward to a live session. */
    override fun setBatteryState(percent: Int, charging: Boolean) {
        batteryPercent = percent
        batteryCharging = charging
        for (watcher in stateWatchers) watcher.onBatteryEvent(percent, charging)
    }

    /** Keyguard relay from the app process, used when the shell has no listener. */
    override fun setLockedState(locked: Boolean) {
        for (watcher in stateWatchers) watcher.onLockEvent(locked)
    }

    // ---- DeckCallback (to the app process) ----------------------------

    override fun onPairingRequest(requestId: String, macName: String, code: String) =
        sendToApp { it.onPairingRequest(requestId, macName, code) }

    override fun onPairingEnded(requestId: String) =
        sendToApp { it.onPairingEnded(requestId) }

    override fun onPaired(clientId: String, name: String, macFpHex: String) =
        sendToApp { it.onPaired(clientId, name, macFpHex) }

    override fun onForget(macFp: String, whenOver: Boolean) = sendToApp { it.onForget(macFp, whenOver) }

    override fun handOver(end: ParcelFileDescriptor?, fingerprint: ByteArray?, exporter: ByteArray?) {
        if (end == null) return
        val running = server
        if (running == null || fingerprint?.size != 32) {
            runCatching { end.close() }
            return
        }
        running.handOver(PathSocket(app.contigua.web.FdIo(end), fingerprint, exporter?.takeIf { it.size == 32 }))
    }

    override fun onSessionChanged(connected: Boolean, clientId: String?, macName: String?, windows: Int) =
        sendToApp { it.onSessionChanged(connected, clientId, macName, windows) }

    /** R-8/D-4: a refused hello's version reaches the app's status card. */
    override fun onVersionRefused(macV: Int?) =
        sendToApp { it.onVersionRefused(macV ?: -1) }

    /** WIN-66: the app owns the private ring of no-frame episodes. */
    override fun onNoFrameEpisode(episode: Int, json: String) =
        sendToApp { it.onNoFrameEpisode(episode, json) }

    // ------------------------------------------------------------------

    private inline fun sendToApp(block: (IDeckCallback) -> Unit) {
        val cb = callback ?: return
        runCatching { block(cb) }
    }

    private fun isLocked(): Boolean = runCatching {
        (appContext?.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)?.isDeviceLocked ?: false
    }.getOrDefault(false)

    /**
     * SHARE-24's gate, closed when unsure: a phone whose keyguard cannot be
     * read counts as locked, and so does a dark screen. It only reads; the
     * phone stays locked.
     */
    private fun lockedOrDark(): Boolean = runCatching {
        val keyguard = appContext?.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            ?: return@runCatching true
        keyguard.isDeviceLocked || ScreenState.read(appContext) == ScreenState.OFF
    }.getOrDefault(true)

    private fun log(message: String) {
        Log.i(TAG, message)
    }

    private companion object {
        const val TAG = "ContiguaSvc"

        /**
         * The calls a service that does not serve answers, as the generated
         * stub numbers them (`FIRST_CALL_TRANSACTION` + the AIDL id):
         * `routeShell` (19), `status` (6) and Shizuku's `destroy` (16777114).
         */
        val SHIM_CALLS = setOf(
            IBinder.FIRST_CALL_TRANSACTION + 19,
            IBinder.FIRST_CALL_TRANSACTION + 6,
            IBinder.FIRST_CALL_TRANSACTION + 16_777_114,
        )

        /** [app.contigua.app.ShellAdoption]'s nonce: 16 bytes as hex. */
        const val NONCE_HEX_CHARS = 32
        val NONCE_HEX = Regex("[0-9a-fA-F]{32}")
    }
}
