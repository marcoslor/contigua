package app.contigua.server

import app.contigua.app.MediaArtRules
import app.contigua.app.MediaControl
import app.contigua.app.NotifyEvents
import app.contigua.app.NotifyImageRules
import app.contigua.proto.Crypto
import app.contigua.proto.Frame
import app.contigua.proto.FrameReader
import app.contigua.proto.Frames
import app.contigua.proto.Json
import app.contigua.proto.PathCodec
import app.contigua.proto.PathIds
import app.contigua.proto.PathKind
import app.contigua.proto.ReorderWindow
import app.contigua.proto.VideoConfigPayload
import app.contigua.proto.VideoFramePayload
import app.contigua.proto.AudioConfigPayload
import app.contigua.proto.AudioFramePayload
import java.io.BufferedOutputStream
import java.io.File
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.ArrayDeque
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

import app.contigua.e2ee.KeyPin
import javax.net.ssl.SSLSocket
import java.security.cert.X509Certificate
/**
 * One Mac ⇄ phone session, multiplexed over a single TCP socket.
 *
 * Everything device-specific goes through the injected platform interfaces, so
 * the whole handshake/queueing/dispatch path is testable on the JVM. The
 * implementation follows docs/PROTOCOL.md exactly; where the doc is silent the
 * choice is noted in the report.
 */
class Session(
    private val socket: Socket,
    /**
     * The plain socket under the TLS one, when the caller has it. A drop shuts
     * this down first: the platform TLS socket's own close waits for a reader
     * blocked in `SSL_read`, which is the whole of PAIR-20's 29 s. Defaults to
     * [socket] for the plain-socket sessions the JVM tests hand in.
     */
    private val plainSocket: Socket = socket,
    private val display: DisplayLayer,
    private val catalog: AppCatalog,
    private val launcher: Launcher,
    private val injector: Injector,
    private val power: Power,
    private val device: DeviceSource,
    private val store: PairingStore,
    private val callback: DeckCallback,
    private val titleObserver: WindowObserver? = null,
    private val taskPresence: TaskPresence? = null,
    /** Plain-text clipboard sync; null leaves the clipboard alone. */
    private val clipboard: ClipboardPort? = null,
    /** APK installs at shell UID; null refuses them (docs/design/apk.md). */
    private val packages: PackageShell? = null,
    /** Task list + task-to-display moves for `task.continue` and `window.adopt`; null refuses them. */
    private val taskMove: TaskMove? = null,
    /** The system's task-stack callbacks (WIN-44…WIN-49); null has no report path. */
    private val taskEvents: TaskStackEvents? = null,
    /** File drops into /sdcard/Download/Contigua (docs/design/dragdrop.md); null refuses. */
    private val dropLanding: DropLanding? = null,
    /** The screens of an app that take a file (SHARE-27); null answers with none. */
    private val shareWays: ShareWays? = null,
    /** The phone's chats that take a share (SHARE-28); null has none. */
    private val shareChats: ShareChats? = null,
    /** Shared-storage root for read-only phone files (docs/design/files.md); null refuses fs.*. */
    private val filesRoot: File? = null,
    /** Metadata source for fs.*; the tests hand in a deterministic one. */
    private val fsStats: FsStats = FsStats.Default,
    /** Rename/scan seam for writes (docs/design/files.md §2); tests fake it. */
    private val fsPlatform: FsPlatform = FsPlatform.None,
    /** Change source for `fs.watch` (docs/design/files.md §5); tests fake it. */
    private val fsWatch: FsWatchSource = FsWatchSource.None,
    /** Decode/encode seam for `fs.thumb` (docs/design/files.md "Thumbnails (S6)"); tests fake it. */
    private val fsThumb: ThumbSource = ThumbSource.None,
    /** Clipboard image read port (the phone -> Mac poll); null leaves images unsynced. */
    private val clipImages: ClipboardImagePort? = null,
    /** The app-owned clipboard write (Mac -> phone); null answers ok=false. */
    private val clipImageHost: ClipImageHost? = null,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    /** The stream clock: CLOCK_MONOTONIC microseconds, as VIDEO_FRAME's ptsUs. */
    private val monoUs: () -> Long = { System.nanoTime() / 1_000 },
    private val log: (String) -> Unit = {},
    private val handshakeTimeoutMs: Int = 15_000,
    /** How long a person has to tap Allow or Deny before the request expires. */
    private val pairDecisionTimeoutMs: Long = 120_000,
    private val exitPollIntervalMs: Long = 2_000,
    maxDeltaBytesPerStream: Int = SendQueue.DEFAULT_MAX_DELTA_BYTES,
    /**
     * The ISS-40 switches as the live system properties read them. Read once
     * per stream when its first delta is queued (never per frame), so a bench
     * sets the properties and then opens a window.
     */
    private val strategy: () -> StreamStrategy = { StreamStrategy.read() },
    private val autoApprovePairing: Boolean = false,
    /** Process-wide quiet window after a denied/timed-out prompt (review M-1). */
    private val pairCooldown: PairCooldown = PairCooldown(),
    private val selfCertProvider: () -> String = { "" },
    /**
     * The app's two connection gates. Null means the values were never
     * delivered; [ConnectionGate] then refuses every Mac (fail closed).
     */
    private val gateProvider: () -> GateSettings? = { null },
    /** The TLS session view: the Mac's point fingerprint and the exporter. Production
     * derives both from this session's SSLSocket; the JVM tests inject deterministic
     * values (docs/design/e2ee.md §4b: the HKDF math is pinned without an engine). */
    private val tlsView: TlsView? = null,
    private val audioCapture: AudioCaptureLayer? = null,
    /** The phone's notification-listener grant, as the app last reported it. */
    private val notifyAccess: () -> Boolean = { false },
    /**
     * Try `cmd notification allow_listener` at shell UID (docs/design/notify.md).
     * Returns whether the listener is granted afterwards.
     */
    private val notifyGrant: () -> Boolean = { false },
    /** `media.command`: the validated command as JSON, for the app process. */
    private val mediaCommand: ((String) -> Unit)? = null,
    /** `media.choose`: which phone session Now Playing follows. */
    private val mediaChoose: ((String) -> Unit)? = null,
    /** This session's gate for the app; the asker is set when this Mac wants the active set (NOTIFY-1). */
    private val notifyState: ((session: Any, gate: NotifyGate, asker: String?) -> Unit)? = null,
    /** Asks the app for the forwarded notification's action; it answers over AIDL. */
    private val notifyOpen: ((String, Int) -> Unit)? = null,
    /** `notify.action`: press an advertised action (id, index, reply text). */
    private val notifyAction: ((String, Int, String?) -> Unit)? = null,
    /** `notify.dismiss`: clear the forwarded notification on the phone. */
    private val notifyDismiss: ((String) -> Unit)? = null,
    /** `notify.snooze`: put it away on the phone for so many milliseconds (NOTIFY-34). */
    private val notifySnooze: ((String, Long) -> Unit)? = null,
    /** `phone.ring` (docs/PROTOCOL.md "Ring"); null refuses it. */
    private val ringer: Ringer? = null,
    /** The phone's DND, shared by the service (docs/design/focus.md); null refuses `phone.dnd`. */
    private val zen: ZenControl? = null,
    /** The phone's ringer mode (docs/design/controls.md); null refuses `phone.ringer`. */
    private val ringerMode: RingerControl? = null,
    /** STREAM_MUSIC's level (docs/PROTOCOL.md "Volume"); null refuses `phone.volume`. */
    private val volume: VolumeControl? = null,
    /** The phone's Wi-Fi hotspot (docs/PROTOCOL.md "Personal Hotspot"); null refuses `phone.hotspot`. */
    private val hotspot: HotspotControl? = null,
    /**
     * Display 0's secure-surface state (`state.secure`, docs/PROTOCOL.md "Secure
     * screens"); null never reports it (tests, or a phone that cannot read it).
     */
    private val secureProbe: SecureProbe? = null,
    /** The hello the server already read to decide a join (PATH-3); null = read it here. */
    private val preReadHello: Map<String, Any?>? = null,
    /** This path's provider class (the public build's is LAN). */
    private val pathKind: PathKind = PathKind.LAN,
    /** Test seam: every [startPathReader] call, by path id. */
    private val onPathReaderStart: (String) -> Unit = {},
    /** Test seam: a new path writer's first wake, by path id. */
    private val onPathWriterStart: (String) -> Unit = {},
    /**
     * `ui.tree`: the display's accessibility tree for the Mac's `ui_tree` tool
     * (docs/PROTOCOL.md "UI tree", WIN-79); null refuses it.
     */
    private val uiTree: UiTreeSource? = null,
    /**
     * `page.front`: the webpage a window's task shows, from its assist content
     * (docs/PROTOCOL.md "Current webpage", SHARE-23); null answers `not_available`.
     */
    private val pageProbe: PageProbe? = null,
    /**
     * SHARE-25: the Display-0 webpage switch the shell shares across sessions
     * (`page.enable` / `page.state`). A fresh one is off: nothing on the
     * phone's own screen is read until the app pushes its stored value.
     */
    private val pageReading: PageReadingSwitch = PageReadingSwitch(),
    /** SHARE-25: the Mac flipped the switch; the app persists it and moves the Home switch. */
    private val onPageEnableFromMac: (Boolean) -> Unit = {},
    /**
     * SHARE-25: whether a package is a browser (the app's `BrowserClassifier`).
     * Display 0 asks for assist content only from a browser; the default reads nothing.
     */
    private val isBrowserPackage: (String) -> Boolean = { false },
    /**
     * Whether a stream's display shows a secure window (docs/PROTOCOL.md "UI
     * tree" item 12, MCP-120); null checks only the lock (tests, the C4 harness).
     */
    private val displaySecure: DisplaySecureProbe? = null,
    /**
     * The encoder's limits for `welcome.device.encoder` (ISS-39), probed once
     * per session; the platform's is `AndroidEncoderReport.probe`. Null keeps
     * the Mac on its own rule.
     */
    private val encoderReportProbe: () -> EncoderReport? = { null },
    /** The phone's package changes for the `apps` push (DECK-35); null pushes nothing. */
    private val packageEvents: PackageEvents? = null,
    /** The push's debounce (DECK-35); the tests shorten it. */
    private val appsPushTiming: AppsPush.Timing = AppsPush.Timing(),
    /** SHARE-26: how long a burst of task callbacks is gathered before one page read; the tests shorten it. */
    private val pageWatchDebounceMs: Long = PageWatch.DEBOUNCE_MS,
    /**
     * The person opened a window from this Mac, or clicked, typed or scrolled in
     * one: it is the Mac used last (#558). A pointer passing over says nothing.
     */
    private val onUsed: () -> Unit = {},
    /** The other Macs' sessions on this phone (#558); null serves this one alone (tests, the C4 harness). */
    private val macs: MacsTogether? = null,
    /** PAIR-45: takes a slot for this session once its pairing is allowed; false when none is left. */
    private val claimSlot: (Session) -> Boolean = { true },
) : VideoSink, AudioSink, ServedSession, MacMember {

    /** What the TLS layer knows about this connection (§1/§4b). */
    class TlsView(
        val peerFingerprint: () -> ByteArray = { ByteArray(0) },
        /** The phone's own fingerprint; null falls back to [selfCertProvider]. */
        val selfFingerprint: (() -> ByteArray)? = null,
        val exporter: () -> ByteArray? = { null },
    ) {
        companion object {
            /**
             * The real view: read both from the platform SSLSocket. [export]
             * is the platform's TLS exporter (`AndroidTlsExporter` on the
             * phone); null fails a v2 pairing closed with `pair_exporter`.
             * A [PathSocket] has no TLS and brings both itself (PATH-56).
             */
            fun from(socket: Socket, export: (SSLSocket) -> ByteArray?): TlsView = TlsView(
                peerFingerprint = {
                    if (socket is PathSocket) return@TlsView socket.peerFingerprint
                    val s = socket as? SSLSocket ?: return@TlsView ByteArray(0)
                    runCatching {
                        val cert = s.session.peerCertificates.firstOrNull() as? X509Certificate
                            ?: return@runCatching ByteArray(0)
                        val pub = cert.publicKey as? java.security.interfaces.ECPublicKey
                            ?: return@runCatching ByteArray(0)
                        KeyPin.fingerprint(pub)
                    }.getOrDefault(ByteArray(0))
                },
                exporter = {
                    if (socket is PathSocket) return@TlsView socket.exporter
                    val s = socket as? SSLSocket ?: return@TlsView null
                    export(s)
                },
            )
        }
    }

    private enum class Phase { HELLO, PAIR, READY }
    private class StreamState(val stream: Int, val displayId: Int, var size: IntSize, val openedAtMs: Long = 0L) {
        /** Read by contigua-watch; written by the reader thread. */
        @Volatile var paused = false

        /** Another Mac is taking the app (WIN-92): an empty display is not its exit. */
        @Volatile var leaving = false

        /** The display's top task id (`window.opened`, `window.close`); 0 when unknown. */
        @Volatile var taskId = 0

        /** Written before the state is published under `streams`; never reassigned. */
        var content: WindowContent? = null

        /** WIN-89: a link window's settled app package once its initial redirect finishes. */
        @Volatile var resolvedLinkPkg: String? = null

        /** Written by contigua-watch, read by the audio thread's capture plan. */
        @Volatile var lastTitle: TopTask? = null

        /** contigua-watch only: an app stream's `window.title` throttle (WIN-28). */
        var title = TaskLabelThrottle.State()

        /** contigua-watch only: a browser is on the display's top task (WIN-84, #443). */
        var browser: Boolean? = null

        /** contigua-watch only: the app whose screen is on top of this app's own task (WIN-91). */
        var over: String? = null

        /** contigua-watch, and a WIN-89 redirect that fills the display. */
        @Volatile var hadTask = false
        @Volatile var gestureDownTime = 0L
        @Volatile var lastEventTime = 0L
        var keyDownTime = 0L
    }

    /** P4: the writer's recent goodput, the cap the TCP recovery may not cross. */
    private val goodput = GoodputMeter()
    /** PATH-47: the writer's queue delay, the early signal's input (always on). */
    private val queueDelay = QueueDelayMeter()
    private val delayEvalAtUs = HashMap<Int, Long>()
    private val delayLock = Any()
    private val queue = SendQueue(
        maxDeltaBytesPerStream,
        nowUs = monoUs,
        // The ticker and the suspend clock are the session's own milliseconds.
        nowMs = { now() },
        onDeltaDrop = { stream -> onDeltaDrop(stream) },
        policyFor = { stream ->
            strategy().let { QueuePolicy.of(it, maxDeltaBytesPerStream, SendQueue.DEFAULT_MAX_DELTA_DURATION_US) }
        },
        onOverflow = { stream -> onQueueOverflow(stream) },
        onSuspendChanged = { stream -> applyEncoderSuspend(stream) },
        // A drop episode still waiting for its key asks again (no new
        // backpressure step: the bitrate already went down at the drop).
        onKeyRetry = { stream -> runCatching { display.requestKeyframeAfterDrop(stream) } },
        codecFor = { stream -> streamCodecs[stream] ?: VideoCodec.Avc },
        // The overrun budget follows the measured link when the writer has a
        // sample; without one the queue uses the encoder's own output rate.
        linkBpsFor = { stream -> goodput.rateBps(stream, monoUs()) },
        log = { message -> log(message) },
    )
    /** Q1: one apply lock per stream; the last apply lands the latest state. */
    private val suspendApplies = HashMap<Int, Any>()
    private val pairLock = Object()

    @Volatile private var phase = Phase.HELLO
    /** This session's teardown; [SessionTeardown.State.LIVE] while it serves. */
    private val teardown = AtomicReference(SessionTeardown.State.LIVE)
    /** The thread that owns the socket before `welcome`; set at [run]'s start. */
    @Volatile private var readerThread: Thread? = null

    private val streams = LinkedHashMap<Int, StreamState>()

    /**
     * One instantaneous `ui.*` request (`ui.tree`, `ui.press`, `ui.type`,
     * `ui.scroll`) at a time per session (WIN-79 item 4, PROTOCOL "UI tree" item 6). A
     * `ui.settle` never takes it: its wait is idle (MCP-115). It is free before the
     * reply goes out, so a request sent on reading that reply is never refused.
     */
    private val uiBusy = java.util.concurrent.atomic.AtomicBoolean(false)

    /** One `page.front` read at a time per session, apart from `ui.*`'s (SHARE-23). */
    private val pageBusy = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * SHARE-26: the passive page watch. Its machine, its timers and its reads
     * all run on this one thread, so [pageWatchState] needs no lock; the thread
     * exists only once an event arrives and idles with nothing armed.
     */
    private val pageWatchExecutor = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "contigua-page-watch").apply { isDaemon = true }
    }
    private var pageWatchState = PageWatchState()
    /** The task listener runs, so the watch takes events (SHARE-26). */
    @Volatile private var pageWatchOn = false

    /**
     * The displays a `ui.settle` of this session watches now: one watch per
     * display, so a second on the same display answers `busy` while one on
     * another display runs beside it (PROTOCOL "UI tree" item 6, MCP-115).
     * Guarded by itself.
     */
    private val settling = HashSet<Int>()

    /** Each stream's negotiated codec, for the drop line's NAL scan. */
    private val streamCodecs = java.util.concurrent.ConcurrentHashMap<Int, VideoCodec>()
    /** The task-arrival rules (WIN-44, WIN-48, WIN-49); actions run in [performArrival]. */
    private val arrival = TaskArrival { message -> log(message) }
    /**
     * `window.opened` before any video (PROTOCOL "Video rules"), while the opener
     * waits for the task id it carries.
     */
    private val gate = OpenGate(
        sendJson = { stream, json -> queue.enqueueControl(stream, Frames.encodeJson(stream, json)) },
        sendControl = { stream, bytes -> queue.enqueueControl(stream, bytes) },
        sendKeyframe = { stream, ptsUs, bytes -> queue.enqueueControl(stream, bytes, ptsUs) },
        sendDelta = { stream, ptsUs, bytes -> queue.enqueueDelta(stream, ptsUs, bytes) },
    )
    private val clipSync = ClipSync()
    /** This session's clipboard listener; only its handle may stop it (ISS-13). */
    @Volatile private var clipRegistration: ClipRegistration? = null
    /** How many sensitive clips were kept on the phone this session (a count, never text). */
    @Volatile private var sensitiveClipsSkipped = 0
    /** The Mac's clipboard gate for this session; Off until it says otherwise. */
    @Volatile private var clipGateState = ClipGate.OFF

    /** Whether the Mac's clipboard gate is on; the tests order a copy after it. */
    val clipboardGateOn: Boolean get() = clipGateState == ClipGate.ON
    private val apk = packages?.let { ApkInstaller(it, ::sendJson, log) }
    private val share = ShareSender(::sendJson, queue::enqueueBulk, log)
    /** When each app stream last sent a paste key or offered a drop's SEND (ISS-51). */
    private val shareAt = HashMap<Int, Long>()
    private val shareLock = Any()
    /** Runs the arrival watch's re-reads, 16 ms apart, off the listener thread. */
    private val shareArrivalScheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "contigua-share-arrival").apply { isDaemon = true }
    }
    /** The share list and its pictures: the platform's read can take a second, and the reader thread carries touches. */
    private val shareListExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-share-list").apply { isDaemon = true }
    }
    private val drop = dropLanding?.let { landing ->
        DropReceiver({ file, mime, target, way, shortcut, index, count ->
            // The share screen follows the batch's last file (SHARE-17), and
            // the trigger is noted before the SEND starts: the target's task
            // can be listed before land() returns.
            if (index >= count) noteShareTrigger(target)
            landing.land(file, mime, target, way, shortcut, index, count, dropDisplay(dropWindows(), target))
        }, ::sendJson, log, shortcutOf = { desk ->
            shortcutOf(desk.target, desk.way, desk.chat)
        })
    }
    /** Read-only phone files; absent on a platform without shared storage. */
    private val files = filesRoot?.let { root ->
        runCatching { FsView(FsPaths(root, fsStats)) }.getOrElse {
            // A storage root that cannot be resolved must not cost the session:
            // fs.* then answers fs_denied, everything else works.
            log("fs: the shared-storage root is unavailable (${it.javaClass.simpleName})")
            null
        }
    }
    private val fsReader = files?.let { FsReader(it.paths, queue::enqueueBulk, ::sendJson, log) }
    private val fsWriter = files?.let { FsWriter(it.paths, fsPlatform, ::sendJson, log) }
    private val fsOps = files?.let { FsMutations(it.paths, fsPlatform, log) }
    private val fsThumbnailer = files?.let {
        FsThumbnailer(it.paths, fsThumb, queue::enqueueBulk, ::sendJson, log)
    }
    private val fsWatcher = files?.let {
        FsWatcher(it.paths, fsWatch, ::sendJson, log = log)
    }
    private val clipImageSync = ClipImageSync()
    private val clipImageSender = ClipImageSender(queue::enqueueBulk, log)
    private val clipImageReceiver = ClipImageReceiver(
        ClipImageLand(clipImageHost, log, landed = ::imageLanded), log,
        done = { id, ok -> sendJson(mapOf("t" to "clip.image.done", "id" to id, "ok" to ok)) },
    )
    private var clipImagePoll: Thread? = null
    /** One Paste from Phone read at a time (SHARE-21); a second answers `unavailable`. */
    private val clipPullBusy = AtomicBoolean(false)

    // The reader's; the other Macs' threads read who this is.
    @Volatile private var clientId = ""

    /** "Forget when I close this" (WEB-14). */
    @Volatile private var temporary = false

    @Volatile override var takesShares = true
        private set
    @Volatile private var clientName = "Mac"

    // ---- paths (docs/design/paths.md §3) ------------------------------
    private val hub = PathHub(
        log = log,
        now = now,
        wake = ::wakeTicker,
        // E-10/PATH-9: one removal point reports every detach route — a socket
        // error, EOF, a Mac close, the phone's own ClosePath — to the machine.
        onDetached = { id -> inbound.put(Inbound.Down(id)) },
        onWriterStart = onPathWriterStart,
    )
    private val pathMachine = PathSessionMachine()
    private val pathRanking = PathRanking()
    private var sessionId = ""
    @Volatile private var liveSessionId: String? = null
    override val pathSessionId: String? get() = liveSessionId
    private var firstPathId = ""
    private var firstTransport: PathHub.Transport? = null
    private class InboundQueue(private val maxBytes: Int) {
        private val lock = Object()
        private val items = ArrayDeque<Inbound>()
        private var bytes = 0
        private var closed = false

        private fun cost(item: Inbound): Int =
            if (item is Inbound.Deliver) item.frame.payload.size + PATH_FRAME_OVERHEAD else 0

        /** Blocks the reader until the session has room: never drops an event. */
        fun put(item: Inbound) {
            val cost = cost(item)
            synchronized(lock) {
                while (!closed && items.isNotEmpty() && bytes + cost > maxBytes) lock.wait()
                if (closed) return
                items.addLast(item)
                bytes += cost
                lock.notifyAll()
            }
        }

        fun poll(timeoutMs: Long): Inbound? {
            synchronized(lock) {
                if (items.isEmpty() && !closed) lock.wait(timeoutMs)
                if (items.isEmpty()) return null
                val item = items.removeFirst()
                bytes -= cost(item)
                lock.notifyAll()
                return item
            }
        }

        fun close() {
            synchronized(lock) {
                closed = true
                items.clear()
                bytes = 0
                lock.notifyAll()
            }
        }
    }

    private val inbound = InboundQueue(INBOX_MAX_BYTES)
    private var pathTicker: Thread? = null

    /** A wake landed before the ticker entered `wait`: it must not be lost. */
    @Volatile private var tickWoken = false

    /** `stream.stats` is on for this session, and the next message's deadline. */
    @Volatile private var statsOn = false
    @Volatile private var statsNextAtMs = 0L
    private val statsLock = Any()
    private val sendStats = HashMap<Int, SendStats>()
    /** X0: the system-wide TCP counters, deltas between stats ticks. */
    private val tcpCounters = TCPCounterDeltas()
    /** R4: the audio path's enqueue → socket wait, one 5 s line. */
    private val audioWait = AudioWaitStats()
    @Volatile private var audioStatsNextAtMs = 0L
    /** `stream.stats` messages sent per stream this session, for the field log. */
    private val statsSent = HashMap<Int, Int>()
    /** WIN-66: episode states waiting for the stream's next stats message. */
    private val noFramePending = HashMap<Int, ArrayDeque<NoFrameEpisode>>()
    private val tickSignal = Object()
    // Joined from the server thread and read from the session thread.
    private val pathReaders = CopyOnWriteArrayList<Thread>()
    /** The last AUDIO_CONFIG: repeated after a switch (docs/design/paths.md §5.6). */
    @Volatile private var lastAudioConfig: ByteArray? = null

    private sealed interface Inbound {
        class Deliver(val frame: Frame) : Inbound
        class Down(val path: String) : Inbound
        class Up(val path: String, val joined: Boolean) : Inbound
        class PeerSwitch(val path: String, val seq: Long, val arrivedOn: String) : Inbound
        class Pong(val path: String, val rttMs: Double) : Inbound
        class PingLost(val path: String) : Inbound
        data object Tick : Inbound
        data object AckAboveSent : Inbound
        data object ProtocolError : Inbound
    }

    /** The code pairing (PairingRoom.kt). The work queue is the one hand-off
     * from another thread, and [pairLock] guards both. */
    private val pairing = PairingRoom(
        lock = pairLock,
        peerFingerprint = { tlsFacts.peerFingerprint() },
        selfFingerprint = { tlsView?.selfFingerprint?.invoke() ?: selfFingerprint(selfCertProvider()) },
        exporter = { tlsFacts.exporter() },
        store = store,
        callback = callback,
        cooldown = pairCooldown,
        decisionTimeoutMs = pairDecisionTimeoutMs,
        autoApprove = autoApprovePairing,
        log = log,
        send = ::sendJson,
        refuse = ::finishWithError,
        post = { readerWork.addLast(ReaderWork.Pair(it)) },
        paired = { client ->
            currentMacName = client.name
            // The pin stays: this Mac connects by itself when a slot is free.
            if (claimSlot(this)) welcome() else finishFull()
        },
    )
    @Volatile private var currentMacName: String? = null

    /**
     * Pre-welcome work another thread recorded for the reader: the reader is
     * the only thread that may write before `welcome` (PATH-2). Android's TLS
     * socket refused the binder thread's `pair.ok` write while the reader was
     * in its 250 ms poll (boot 5), so the answer is a queue, not a callback.
     */
    private sealed interface ReaderWork {
        data class Pair(val answer: PairingRoom.Answer) : ReaderWork
        data class Refuse(val code: String, val message: String) : ReaderWork
    }

    /** Queued under [pairLock], drained by the reader only. */
    private val readerWork = ArrayDeque<ReaderWork>()

    private val loggedUnknown = HashSet<String>()

    /**
     * Hover moves arrive faster than the input service takes them sometimes.
     * One slot holds the newest move; a single thread drains it, so stale
     * points are replaced, never queued. Enter/exit go straight through: they
     * must keep their order with the touch DOWN that follows an exit.
     */
    private class PendingHover(val displayId: Int, val nx: Float, val ny: Float, val size: IntSize)
    private val hoverLock = Any()
    private var hoverPending: PendingHover? = null
    private var hoverDraining = false
    private val hoverExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-hover").apply { isDaemon = true }
    }

    /**
     * A closed window's task removal (WIN-31): it re-reads the task list and
     * waits for the system to settle, so it must not run on the reader thread,
     * which is the one that answers every other window meanwhile. One thread
     * for the session, and its answer never blocks the close itself.
     */
    private val closeTasks = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-close").apply { isDaemon = true }
    }

    /** The Mac asked for notifications; forwarding also needs the listener grant. */
    @Volatile private var notifyWanted = false
    @Volatile private var notifyGranted = false
    @Volatile private var notifyForwarding = false
    @Volatile private var notifyGateState = NotifyGate.OFF

    /** `state.panel` is the phone's hold (PanelHold.kt), never a local guess. */

    private var writerThread: Thread? = null
    /**
     * The on-demand link stall (ISS-40 round 2), created only from the debug
     * properties at a stream's configure. Null is today's writer.
     */
    @Volatile private var stall: StallGate? = null
    private var stateHandle: AutoCloseable? = null
    private var dndHandle: AutoCloseable? = null
    private var ringerHandle: AutoCloseable? = null
    private var volumeHandle: AutoCloseable? = null
    private var hotspotHandle: AutoCloseable? = null
    private var watchThread: Thread? = null

    /** The protocol's `state` stream: one emission per real change. */
    private val stateTracker = DeviceStateTracker { state ->
        sendState(state)
        pageWatchDevice(state)
    }

    private fun sendState(state: DeviceState) {
        val message = linkedMapOf<String, Any?>(
            "t" to "state",
            "locked" to state.locked,
            "battery" to state.battery,
            "charging" to state.charging,
        )
        // Absent (not null) for a phone that cannot read its zen mode / ringer / screen.
        state.dnd?.let { message["dnd"] = it.wire }
        state.ringer?.let { message["ringer"] = it.wire }
        state.screen?.let { message["screen"] = it.wire }
        state.secure?.let { message["secure"] = it }
        state.lockSource?.let { message["lockSource"] = it.wire }
        state.hotspot?.let { hotspot ->
            message["hotspot"] = if (hotspot.on) "on" else "off"
            hotspot.share?.let { message["hotspotShare"] = it.wire }
            message["hotspotShares"] = hotspot.shares.map { it.wire }
            hotspot.mobile.wire?.let { message["hotspotMobile"] = it }
        }
        // Both or neither: an old phone omits the pair, and the Mac then
        // disables its slider with a reason instead of guessing a level.
        if (state.volume != null && state.volumeMax != null) {
            message["volume"] = state.volume
            message["volumeMax"] = state.volumeMax
        }
        // The phone's panel, when the person's Mac holds it off for the mirror.
        message["panel"] = if (power.panelHeldOff) "off" else "on"
        // WIN-32: the most app windows this phone runs at once.
        message["maxWindows"] = WindowCap.MAX_WINDOWS
        // PAIR-46: absent while this Mac is the only one.
        val others = macs?.others(this).orEmpty()
        othersSent = others
        if (others.isNotEmpty()) {
            message["others"] = others.map { mapOf("name" to it.name, "windows" to it.windows) }
        }
        sendJson(message)
    }

    /**
     * Gone: dropped or finished. A dropped session has its transport cut, so no
     * byte can be served from it again even while its reader cleans up.
     */
    override val isClosed: Boolean
        get() = when (teardown.get()) {
            SessionTeardown.State.LIVE, SessionTeardown.State.ENDING -> false
            SessionTeardown.State.DROPPED, SessionTeardown.State.FINISHED -> true
        }

    /** Authenticated and still open: shares may go out (docs/design/sharein.md). */
    override val isReady: Boolean
        get() = phase == Phase.READY && teardown.get() == SessionTeardown.State.LIVE

    /** The Mac's client id after its hello; null before it. */
    override val macClientId: String? get() = clientId.ifEmpty { null }

    /**
     * PAIR-30: the person forgot this Mac (or every Mac). The authenticated
     * session is told `forgotten` and ends after its own writer drained, so the
     * notice is not lost to the app push's drop that follows. Runs on the
     * dropper's own thread, never on the app's UI/binder thread.
     */
    override fun forgotten() {
        if (teardown.get() != SessionTeardown.State.LIVE || phase != Phase.READY) return
        log("forgotten: the person removed this Mac")
        finishWithError("forgotten", "the person forgot this Mac")
        // finishWithError stops the reader and closes the queue; the writer
        // drains the error before the reader's cleanup cuts the transport.
        val deadline = System.currentTimeMillis() + 1_000
        while (teardown.get() != SessionTeardown.State.FINISHED &&
            System.currentTimeMillis() < deadline) {
            Thread.sleep(10)
        }
    }

    // ---- the other Macs (docs/specs/pairing.md "What the Macs share")

    /** The last `state.others` that went out. */
    @Volatile private var othersSent: List<OtherMac> = emptyList()

    override fun appWindows(): List<MacWindow<MacMember>> = synchronized(streams) {
        streams.values.filter { WindowCap.counted(it.content) }
            .map { MacWindow(this, it.stream, it.displayId, hostPkgOf(it), it.taskId) }
    }

    override fun othersChanged() {
        if (!isReady || macs?.others(this).orEmpty() == othersSent) return
        sendState(stateTracker.current ?: device.state())
    }

    override fun leaving(stream: Int, on: Boolean) {
        synchronized(streams) { streams[stream] }?.leaving = on
    }

    override fun movedToMac(stream: Int, mac: String) = closePhoneClosed(stream, "moved_to_computer", mac)

    override fun imageCopied(image: ClipImage) {
        if (!isReady || clipGateState == ClipGate.OFF) return
        if (clipImageSync.shouldSend(image)) clipImageSender.send(image)
    }

    /** This Mac as the phone names it, told apart from another of the same name (PAIR-46). */
    private fun macName(): String = macs?.nameOf(this)?.ifEmpty { null } ?: currentMacName ?: clientName

    /** The app and the other Macs hear how many windows this one has now. */
    private fun windowsChanged() {
        runCatching { callback.onSessionChanged(true, clientId, macName(), windowCount()) }
        macs?.changed(this)
    }

    private fun used() {
        macs?.used(this)
        onUsed()
    }

    override fun shareText(text: String): Int = if (isReady) share.text(text) else ShareStatus.NO_SESSION

    override fun shareFile(name: String, mime: String, input: java.io.InputStream): Int =
        if (isReady) share.file(name, mime, input) else ShareStatus.NO_SESSION

    /**
     * A gate changed in the app process. The master switch drops every live
     * session at once; the pairing switch drops only a session that has not
     * authenticated yet. Paired sessions keep running with pairings off.
     */
    override fun applyGates() {
        if (teardown.get() != SessionTeardown.State.LIVE) return
        val settings = gateProvider()
        val decision = when {
            settings?.allowConnections != true -> GateDecision.REFUSE_CONNECTIONS_OFF
            phase == Phase.PAIR && settings?.allowPairings != true -> GateDecision.REFUSE_PAIRING_OFF
            else -> return
        }
        HelloVerdict.refusal(decision)?.let(::refuse)
    }

    /**
     * Send the refusal, then let the writer drain the queue and close the
     * socket (the same write-then-close shape as the other handshake errors).
     */
    private fun refuse(refusal: HelloVerdict.Refuse) {
        log("refused: ${refusal.why} mac=${macIdHash(clientId)}")
        finishWithError(refusal.code, refusal.message)
    }

    // ------------------------------------------------------------------
    // lifecycle
    // ------------------------------------------------------------------

    /**
     * Request teardown from another thread (the server's drop, a gate change,
     * the service shutting down). Never waits for the peer: the plain socket
     * goes first, the TLS socket's own close — which takes the reader's read
     * lock — finishes on the one daemon (docs/specs/pairing.md PAIR-20).
     */
    override fun close() = apply(SessionTeardown.Event.Drop)

    /**
     * True from the moment this session starts closing. A reader must not ack
     * a frame after a refusal/bye was queued: that ACK would land behind the
     * last frame on the wire. Derived from the teardown machine, not a parallel
     * flag (AGENTS.md).
     */
    private val closing: Boolean
        get() = when (teardown.get()) {
            SessionTeardown.State.ENDING, SessionTeardown.State.DROPPED -> true
            SessionTeardown.State.LIVE, SessionTeardown.State.FINISHED -> false
        }

    /**
     * Runs one step of the teardown machine and its returned actions. The state
     * is the compare-and-set, so a drop racing the reader's own end runs one
     * transition, not two.
     */
    private fun apply(event: SessionTeardown.Event) {
        while (true) {
            val before = teardown.get()
            val step = SessionTeardown.transition(before, event)
            if (!teardown.compareAndSet(before, step.to)) continue
            if (step.to != before) {
                log(
                    "session teardown: ${SessionTeardown.describe(before)} " +
                        "--${SessionTeardown.describe(event)}--> ${SessionTeardown.describe(step.to)}",
                )
            }
            for (action in step.actions) {
                when (action) {
                    SessionTeardown.Action.ABORT -> abortTransport()
                }
            }
            return
        }
    }

    /**
     * Cuts the connection now without waiting for the peer. The plain socket
     * under TLS goes first: that is what ends a reader stuck in `SSL_read`, and
     * the platform TLS close waits for exactly that reader.
     */
    private fun abortTransport() {
        runCatching { plainSocket.shutdownInput() }
        runCatching { plainSocket.shutdownOutput() }
        runCatching { plainSocket.close() }
        closeTlsSocketLater()
    }

    /** Closes the transport at the end of a session's own cleanup. */
    private fun closeTransport() {
        runCatching { plainSocket.close() }
        closeTlsSocketLater()
    }

    /**
     * The TLS socket's close, off every other thread: it can wait on a peer that
     * went quiet, and a plain session socket is already closed.
     */
    private fun closeTlsSocketLater() {
        if (plainSocket === socket) return
        tlsCloser.execute { runCatching { socket.close() } }
    }

    override fun run() {
        readerThread = Thread.currentThread()
        // The hold decides `state.panel` on its own (the person's power
        // button, a paused window, the session ending): tell the Mac at once —
        // but only once it has authenticated (nothing but the pairing machine
        // goes out before `welcome`).
        power.onPanelChanged = { _ ->
            if (phase == Phase.READY) {
                val state = stateTracker.current ?: device.state()
                if (!stateTracker.update(state)) sendState(state)
            }
        }
        writerThread = Thread({ writerLoop() }, "contigua-writer").also { it.start() }
        try {
            socket.tcpNoDelay = true
            // E-1/RRR-2: the send buffer is sized once, in Server.serve, for
            // the founder and every join (the raw socket under this one), so
            // the protocol's ~250 ms of queued video holds on every path.
            socket.soTimeout = handshakeTimeoutMs
            // A provisional name so a refusal before the hello still reaches the
            // peer; the hello's own `path` renames it (PATH-1).
            if (firstTransport == null) {
                firstPathId = PathIds.pathId(emptySet())
                firstTransport = PathHub.Transport(firstPathId, socket, plainSocket, pathKind)
                hub.start(firstTransport!!)
            }
            val reader = FrameReader(socket.getInputStream())
            if (preReadHello != null) {
                onHello(preReadHello)
                runCatching { socket.soTimeout = 0 }
            }
            // A pairing may take minutes (a person reads two screens), so that
            // phase polls instead of blocking forever: this thread checks the
            // decision queue after every timeout (PATH-3).
            if (phase == Phase.PAIR) runCatching { socket.soTimeout = PAIR_POLL_MS }
            var pending: Frame? = null
            while (teardown.get() == SessionTeardown.State.LIVE && phase != Phase.READY) {
                // Another thread records the pairing answer; this thread writes
                // it. Android's TLS socket throws for a write from the binder
                // thread while this one polls the read (boot 5, PATH-2).
                drainReaderWork()
                if (phase == Phase.READY) break
                val frame = try {
                    reader.readFrame()
                } catch (e: SocketTimeoutException) {
                    if (phase == Phase.PAIR) continue
                    log("handshake timeout")
                    break
                }
                if (frame == null) break
                // The session became ready while this read was in flight: the
                // frame belongs to the path layer, not the handshake router.
                if (phase == Phase.READY) {
                    pending = frame
                    break
                }
                handle(frame)
            }
            // A gate push can record a refusal while `welcome` is going out.
            drainReaderWork()
            if (phase == Phase.READY && teardown.get() == SessionTeardown.State.LIVE) {
                startPathReader(firstTransport!!, reader, pending)
                startPathTicker()
                while (teardown.get() == SessionTeardown.State.LIVE) {
                    // A refusal recorded as `welcome` went out still wins.
                    drainReaderWork()
                    if (teardown.get() != SessionTeardown.State.LIVE) break
                    val item = try {
                        inbound.poll(500)
                    } catch (e: InterruptedException) {
                        break
                    } ?: continue
                    consume(item)
                }
            }
        } catch (e: Throwable) {
            log("reader ended: ${e.message}")
        } finally {
            shutdown()
            readerThread = null
        }
    }

    /** The session thread consumes every path event here, serially. */
    private fun consume(item: Inbound) {
        when (item) {
            is Inbound.Deliver -> handle(item.frame)
            is Inbound.Down -> {
                // E-10/PATH-9: the hub is the one removal point and it already
                // reported this detach; every route is a PathDown, whichever
                // path the phone happens to be sending on. A CurrentFailed for
                // an id that was not the machine's current used to be ignored
                // without removing it from `live` (boot 14).
                handlePathEvent(PathSessionEvent.PathDown(item.path))
            }
            is Inbound.Up -> {
                hub.transport(item.path)?.let { startPathReader(it) }
                handlePathEvent(PathSessionEvent.PathUp(item.path, item.joined))
            }
            is Inbound.PeerSwitch -> followSwitch(item)
            is Inbound.Pong -> {
                val at = now() / 1000.0
                pathRanking.addSample(item.path, item.rttMs, at)
                pathMachine.scores[item.path] = pathRanking.score(item.path, at) ?: -1
            }
            is Inbound.PingLost -> {
                val at = now() / 1000.0
                pathRanking.addSample(item.path, null, at)
                if (item.path == hub.currentPath) {
                    handlePathEvent(PathSessionEvent.CurrentFailed(item.path))
                }
            }
            Inbound.Tick -> tickPaths()
            Inbound.AckAboveSent -> {
                log("paths: ack above what was sent")
                apply(SessionTeardown.Event.Stop)
            }
            Inbound.ProtocolError -> {
                log("paths: protocol error")
                apply(SessionTeardown.Event.Stop)
            }
        }
    }

    private fun handlePathEvent(event: PathSessionEvent) {
        val at = now() / 1000.0
        val before = pathMachine.state
        for (id in pathMachine.live) {
            pathMachine.scores[id] = pathRanking.score(id, at) ?: -1
        }
        val actions = pathMachine.handle(event, at)
        val after = pathMachine.state
        if (after != before) log(PathSessionLog.line(before, event, after))
        for (action in actions) {
            when (action) {
                is PathSessionAction.StartPing, is PathSessionAction.StopPing -> Unit
                is PathSessionAction.Ranking -> pathRanking.handle(action.event, at)
                is PathSessionAction.ClosePath -> hub.detach(action.path)
                // PATH-8: only the Mac decides. The phone moves its sending
                // path in followSwitch, when the Mac's marker names it.
                is PathSessionAction.SwitchTo -> Unit
                PathSessionAction.ReplayFromLastAck -> hub.replayOnCurrent()
                PathSessionAction.RequestKeyframes -> Unit
                PathSessionAction.MarkReconnecting -> log("paths: reconnecting")
                is PathSessionAction.End -> {
                    log("paths: ended ${action.reason}")
                    apply(SessionTeardown.Event.Stop)
                }
                PathSessionAction.Ignore -> Unit
            }
        }
        // A transition changes the grace/drain/ping deadlines: recompute.
        wakeTicker()
    }

    /** The Mac named the path: follow it, and answer with our own marker (PATH-9). */
    private fun followSwitch(item: Inbound.PeerSwitch) {
        val plannedFrom = if (item.arrivedOn != item.path && hub.hasPath(item.arrivedOn)) item.arrivedOn else null
        val from = hub.currentPath
        // E-3: the old path stays attached as a standby (still read, still
        // answering pings); the Mac decides when it goes. E-6: the replay goes
        // out before the marker, which never waits for credit.
        hub.followSwitch(item.path, plannedFrom ?: item.path)
        if (from != null && from != item.path) {
            // The sending path moved on the Mac's marker: from, to and whether
            // the Mac planned it (path.switch on the old path) or fled a fault.
            log("paths: sending $from -> ${item.path} (${if (plannedFrom != null) "planned" else "failure"})")
        }
        // A lost AUDIO_CONFIG costs one frame, not the rest of the audio (§5.6).
        lastAudioConfig?.let { queue.enqueueControl(0, it) }
        handlePathEvent(PathSessionEvent.PeerSwitch(item.path, item.seq, item.path))
    }

    private fun tickPaths() {
        tickAudioStats(now())
        hub.flushAck()
        hub.pingAll(transferRunning())
        // During a switch the phone's sending path is still the old one until
        // the Mac's marker arrives; the path the session is moving to is the
        // current one for the pong rule (PATH-7), or a lost pong on it would
        // never reach the machine.
        val current = pongWatchPath(pathMachine.state, hub.currentPath)
        for (loss in hub.pongLosses()) {
            val at = now() / 1000.0
            pathRanking.addSample(loss.path, null, at)
            pongFailure(loss, current)?.let { handlePathEvent(it) }
        }
        for (stale in hub.joinedTimeouts()) {
            // The detach reports its own PathDown (E-10).
            hub.detach(stale)
            log("path joined without a pong: dropped")
        }
        // E-10/PATH-21: the migrating state carries the orphan's deadline.
        if (pathMachine.state.graceDeadline() != null) {
            handlePathEvent(PathSessionEvent.GraceExpired)
        }
        val at = now() / 1000.0
        pathRanking.handle(PathRankingEvent.Tick(at), at)
        queue.tick(now())
        tickStats()
    }

    private fun startPathTicker() {
        if (pathTicker != null) return
        pathTicker = Thread({
            while (teardown.get() == SessionTeardown.State.LIVE) {
                var interrupted = false
                var woken = false
                val at = now()
                val wait = nextTickDelay(at)
                synchronized(tickSignal) {
                    if (tickWoken) {
                        // A wake arrived before the wait: handle it as a wake.
                        tickWoken = false
                        woken = true
                    } else if (wait > 0) {
                        try {
                            tickSignal.wait(wait)
                        } catch (e: InterruptedException) {
                            interrupted = true
                        }
                    }
                }
                if (interrupted) break
                // Woken for a new (earlier) deadline: recompute instead of
                // ticking early. A flag-only wake is consumed here.
                if (!woken && now() < at + wait) continue
                if (teardown.get() != SessionTeardown.State.LIVE) break
                inbound.put(Inbound.Tick)
            }
        }, "contigua-paths").also { it.start() }
    }

    /** R-15/D-1: a new deadline (an ACK timer, a join, a state change). */
    private fun wakeTicker() {
        tickWoken = true
        synchronized(tickSignal) { tickSignal.notifyAll() }
    }

    /**
     * D-1: the ticker wakes for the next timer (ping policy, pong, joined drop,
     * drain, grace), not on a fixed poll. A session with no timer at all only
     * needs a keepalive wake.
     */
    internal fun nextTickDelay(at: Long): Long {
        var next = hub.nextDeadline(transferRunning())
        pathMachine.state.graceDeadline()?.let { deadline ->
            val graceAt = (deadline * 1000).toLong()
            if (graceAt in (at + 1) until next) next = graceAt
        }
        // Q1: a suspended encoder's timeout is a real deadline for the ticker.
        queue.nextSuspendDeadlineMs()?.let { deadline ->
            if (deadline < next) next = deadline
        }
        // An overdue stats deadline must still wake the ticker: a tick may
        // have been missed while the session was busy with a resize.
        if (statsOn) {
            val statsAt = statsNextAtMs.coerceAtLeast(at + 1)
            if (statsAt < next) next = statsAt
        }
        // R4: the audio wait line's own deadline.
        if (audioStatsNextAtMs != 0L && audioStatsNextAtMs < next) next = audioStatsNextAtMs
        if (next == Long.MAX_VALUE) return TICK_KEEPALIVE_MS
        return (next - at).coerceIn(TICK_MIN_MS, TICK_KEEPALIVE_MS)
    }

    /** D-1: the screen is on or a transfer runs (a stream, drop, APK, fs bulk). */
    private fun transferRunning(): Boolean =
        synchronized(streams) { streams.isNotEmpty() } ||
            stateTracker.current?.screen == ScreenState.ON ||
            hub.bulkActive()

    private fun startPathReader(
        t: PathHub.Transport,
        reader: FrameReader = FrameReader(t.socket.getInputStream()),
        first: Frame? = null,
    ) {
        onPathReaderStart(t.id)
        if (pathReaders.any { it.name == "contigua-path-${t.id}" }) return
        val thread = Thread({
            var pending: Frame? = first
            // R-11: frames ahead of a gap that this same path must fill wait
            // here, never dropped and never behind a paused reader. RR-10:
            // bounded by bytes (one window, PATH-15), not by a frame count.
            val held = ArrayDeque<Frame>()
            var heldBytes = 0
            try {
                while (teardown.get() == SessionTeardown.State.LIVE && !t.closed) {
                    val frame = when {
                        pending != null -> pending!!.also { pending = null }
                        held.isNotEmpty() && hub.canBuffer() ->
                            held.removeFirst().also { heldBytes -= it.payload.size }
                        else -> reader.readFrame() ?: break
                    }
                    val read = hub.receive(t.id, frame)
                    val events = read.events
                    val pressure = events.filterIsInstance<PathHub.Event.Backpressure>().firstOrNull()
                    if (pressure != null) {
                        if (pressure.stop) {
                            pending = frame
                            hub.awaitReorderSpace(t.id)
                        } else {
                            // The gap is earlier in this same path's stream:
                            // pausing the reader would never fill it (PATH-10).
                            held.addLast(frame)
                            heldBytes += frame.payload.size
                            if (held.size > ReorderWindow.MAX_FRAMES ||
                                heldBytes > ReorderWindow.MAX_BYTES
                            ) {
                                inbound.put(Inbound.ProtocolError)
                                return@Thread
                            }
                        }
                        continue
                    }
                    for (event in events) {
                        when (event) {
                            is PathHub.Event.Deliver -> inbound.put(Inbound.Deliver(event.frame))
                            is PathHub.Event.Down -> {
                                inbound.put(Inbound.Down(event.path))
                                return@Thread
                            }
                            is PathHub.Event.Pong -> inbound.put(Inbound.Pong(event.path, event.rttMs))
                            is PathHub.Event.Ping -> Unit
                            is PathHub.Event.PeerSwitch ->
                                inbound.put(Inbound.PeerSwitch(event.path, event.seq, event.arrivedOn))
                            PathHub.Event.AckAboveSent -> inbound.put(Inbound.AckAboveSent)
                            PathHub.Event.ProtocolError -> {
                                inbound.put(Inbound.ProtocolError)
                                return@Thread
                            }
                            is PathHub.Event.Backpressure -> Unit
                        }
                    }
                    // R-1: the ACK leaves only after every frame the hub
                    // delivered is in the session's hand-off, so a slow handler
                    // pushes back through TCP instead of losing an acked frame.
                    // RR-8: only a delivered RELIABLE frame earns one; the
                    // Mac's ACKs, pings and lossy input would be pure airtime.
                    // A closing session never acks: the refusal/bye is the last
                    // frame the Mac may see.
                    if (!closing && read.deliveredReliable) hub.ackHandled(t.id)
                }
            } catch (e: Throwable) {
                if (teardown.get() == SessionTeardown.State.LIVE) {
                    log("path reader ended: ${e.message}")
                }
            } finally {
                // E-10/PATH-9: EOF and a Mac close are detaches here; the hub
                // reports the PathDown from its single removal point.
                if (teardown.get() == SessionTeardown.State.LIVE) hub.detach(t.id)
            }
        }, "contigua-path-${t.id}")
        thread.isDaemon = true
        pathReaders.add(thread)
        thread.start()
    }

    /**
     * A join (PATH-3): the same session, one more path. The slot already
     * decided; this attaches the socket and answers `welcome.session`.
     */
    override fun attachPath(pathId: String, socket: Socket, plain: Socket): AttachResult {
        if (phase != Phase.READY || teardown.get() != SessionTeardown.State.LIVE) return AttachResult.BUSY
        if (hub.hasPath(pathId) || hub.pathCount >= PathHub.MAX_PATHS) return AttachResult.TOO_MANY
        runCatching { socket.tcpNoDelay = true }
        runCatching { socket.soTimeout = 0 }
        val t = PathHub.Transport(pathId, socket, plain, pathKind)
        if (!hub.attach(t)) return AttachResult.TOO_MANY
        hub.expectFirstPong(pathId)
        sendWelcomeOn(pathId)
        // E-10: the machine learns the path before its reader can hand over a
        // marker. The session thread starts the reader (Inbound.Up) and is the
        // only caller: two startPathReader calls on one socket raced, and the
        // losing reader read the first frame's body as its length ("frame
        // length too large: 16777216", a probe join's first ping, 11-02).
        inbound.put(Inbound.Up(pathId, joined = true))
        // D-1: a joined path is pinged at once so its ranking starts (the
        // welcome is already queued; the ping follows it on the same writer).
        hub.pingPath(pathId)
        wakeTicker()
        log("paths: joined $pathId (paths ${hub.pathCount})")
        return AttachResult.ATTACHED
    }

    private fun shutdown() {
        // The reader loop is the one caller; a drop racing it has already cut
        // the transport, so only the cleanup below is left.
        if (teardown.get() == SessionTeardown.State.FINISHED) return
        apply(SessionTeardown.Event.Ended)
        // MCP-81: a settle watch this session started stops listening and answers nothing.
        runCatching { uiTree?.cancel(this) }
        // The Mac's session ended: stop forwarding and tell the app.
        notifyWanted = false
        // The app's attention item is local state and must go even when the
        // session never forwarded (no access): clear it from the close path,
        // which runs whatever the phase was.
        if (notifyGateState != NotifyGate.OFF) {
            log("notify gate: ${notifyGateState.name.lowercase()} -> off")
            notifyGateState = NotifyGate.OFF
            notifyForwarding = false
            runCatching { notifyState?.invoke(this, NotifyGate.OFF, null) }
        }
        val abandoned = synchronized(pairLock) {
            val open = pairing.abandon()
            readerWork.clear()
            pairLock.notifyAll()
            open
        }
        // The Mac went away (Cancel, network) before anyone answered: the
        // phone's prompt must not linger.
        abandoned?.let { runCatching { callback.onPairingEnded(it) } }
        stopStateWatch()
        stopClipboardSync()
        stopClipImagePoll()
        runCatching { apk?.close() }
        runCatching { drop?.close() }
        runCatching { fsReader?.close() }
        runCatching { fsWriter?.close() }
        runCatching { fsThumbnailer?.close() }
        runCatching { fsWatcher?.close() }
        stopStreamWatch()
        runCatching { taskEvents?.stop() }
        // SHARE-26: the watch forgets everything and no timer or read survives.
        pageWatchOn = false
        pageWatchExecutor.shutdownNow()
        // DECK-35: the watch stops and a pending push is dropped.
        appsPushOn(AppsPush.Event.Stop)
        appsPushScheduler.shutdownNow()
        hoverExecutor.shutdownNow()
        shareArrivalScheduler.shutdownNow()
        shareListExecutor.shutdownNow()
        // A removal already running finishes; no close can arrive now.
        closeTasks.shutdown()
        runCatching { audioCapture?.stop() }
        queue.clearAudio()
        // Close outside the lock: a stream's close stops an encoder and joins
        // its drain thread, and the watch thread's snapshot needs the lock.
        val closing = synchronized(streams) {
            val open = streams.values.toList()
            streams.clear()
            open
        }
        for (s in closing) {
            arrival.on(TaskArrivalEvent.StreamClosed(s.stream))
            runCatching { display.close(s.stream) }
        }
        macs?.leave(this)
        runCatching { power.setActiveStreams(emptyList()) }
        runCatching { power.onSessionEnded() }
        runCatching { power.onPanelChanged = null }
        pathTicker?.interrupt()
        pathTicker = null
        // Wake a reader blocked in the hand-off: the session is going.
        inbound.close()
        // The writer drains the queue through the path hub: close the hub only
        // after it has written the last frame (a refusal's error, a bye).
        queue.close()
        runCatching { writerThread?.join(1000) }
        hub.closeAll()
        for (t in pathReaders) runCatching { t.join(200) }
        pathReaders.clear()
        closeTransport()
        if (phase == Phase.READY) {
            runCatching { callback.onSessionChanged(false, clientId.ifEmpty { null }, null, 0) }
            if (temporary) forgetPeer(whenOver = false)
        }
    }

    private fun writerLoop() {
        try {
            while (true) {
                val entry = queue.poll() ?: break
                stall?.takeIf { it.stream == entry.stream }?.let { gate ->
                    val step = gate.beforeWrite(monoUs() / 1000)
                    for (action in step.actions) {
                        when (action) {
                            is StallAction.LogInjected ->
                                log("stream ${action.stream} injected stall ${action.ms}")
                            is StallAction.Wait -> Thread.sleep(action.ms.toLong())
                        }
                    }
                }
                // A frame's socket write is both the end of its queue delay
                // (ISS-40) and the goodput sample P4's recovery cap reads. The
                // stats part runs only for a queued delta while the Mac asked;
                // the goodput note runs for every video entry (keyframes
                // included), because the fallback cap must see all the bytes
                // the link actually carried.
                val written = when {
                    entry.audio -> {
                        val enqueued = entry.enqueuedUs
                        {
                            if (enqueued > 0) audioWait.note(monoUs() - enqueued)
                        }
                    }
                    entry.stream != 0 -> {
                        val enqueued = entry.enqueuedUs
                        val stream = entry.stream
                        val size = entry.bytes.size
                        {
                            if (statsOn && enqueued > 0) {
                                val delay = monoUs() - enqueued
                                synchronized(statsLock) {
                                    sendStats.getOrPut(stream) { SendStats() }.onWritten(delay)
                                }
                            }
                            val writtenUs = monoUs()
                            // PATH-43: only bytes that waited for the link measure it.
                            goodput.note(stream, size, writtenUs,
                                         limited = enqueued > 0 &&
                                             writtenUs - enqueued >= GoodputMeter.BACKLOG_WAIT_US)
                            // PATH-47: the same wait is the early signal, once a window.
                            noteQueueDelay(stream, enqueued, writtenUs, size)
                        }
                    }
                    else -> null
                }
                // Reliable frames are wrapped and kept for a switch; lossy ones
                // go bare on the current path (docs/design/paths.md §5.5).
                hub.send(entry.bytes, written)
            }
            // Drained after a stop (e.g. pair_denied): the reader is still in a
            // blocking read, and closing the transport is what wakes it. The
            // path writers flush first (R-2): a refusal must not lose its race
            // with this close.
            hub.drain()
            closeTransport()
        } catch (e: Throwable) {
            log("writer ended: ${e.message}")
            // A failed write is the transport's death, not the caller's wait.
            apply(SessionTeardown.Event.Drop)
        }
    }

    /** A stream is gone: no meter may pair its samples with a reused id. */
    private fun forgetStreamMeters(stream: Int) {
        goodput.forget(stream)
        queueDelay.forget(stream)
        synchronized(delayLock) { delayEvalAtUs.remove(stream) }
    }

    /**
     * PATH-47: one written delta's wait feeds the early signal; once a second
     * the newest two-second window goes to the display. A window without writes
     * is not sent, so a drop episode cannot read as calm.
     */
    private fun noteQueueDelay(stream: Int, enqueuedUs: Long, writtenUs: Long, bytes: Int) {
        if (enqueuedUs <= 0) return
        val wait = writtenUs - enqueuedUs
        queueDelay.note(stream, writtenUs, wait, bytes)
        val due = synchronized(delayLock) {
            val last = delayEvalAtUs[stream] ?: 0L
            // A frame that waited this long may be 100 ms from the drop rule's
            // budget: evaluate now, not on the next window.
            if (wait < EARLY_DELAY_US && writtenUs - last < DELAY_EVAL_US) {
                false
            } else {
                delayEvalAtUs[stream] = writtenUs
                true
            }
        }
        if (!due) return
        val p95 = queueDelay.p95Us(stream, writtenUs) ?: return
        val p50 = queueDelay.p50Us(stream, writtenUs) ?: return
        // The link's pace from the newest deep run: a shallow queue would report
        // the app's own rate and talk the belief down.
        val link = queueDelay.deepRateBps(stream, writtenUs)
        runCatching { display.onQueueDelay(stream, p95, p50, link) }
    }

    // ------------------------------------------------------------------
    // dispatch
    // ------------------------------------------------------------------
    private fun handle(frame: Frame) {
        if (frame.type != Frames.TYPE_JSON) {
            if (phase != Phase.READY) {
                rejectProtocol("unexpected binary frame before welcome")
            } else {
                handleInput(frame)
            }
            return
        }
        val text = String(frame.payload, Charsets.UTF_8)
        val obj = try {
            Json.parseObject(text)
        } catch (e: Exception) {
            log("bad json: ${e.message}")
            return
        }
        val t = Json.str(obj["t"])
        if (t == null) {
            log("json without t")
            return
        }
        when (phase) {
            Phase.HELLO -> if (t == "hello") onHello(obj) else rejectProtocol("expected hello, got '$t'")
            Phase.PAIR -> when (t) {
                // A second hello in one session is not a new handshake: the
                // pairing phase it is already in decides.
                "hello" -> logOnce("second hello ignored")
                "pair.request" -> onPairRequest()
                "pair.nonce" -> pairing.nonce(obj)
                else -> rejectProtocol("expected handshake, got '$t'")
            }
            Phase.READY -> dispatch(obj, frame, t)
        }
    }

    private fun onHello(obj: Map<String, Any?>) {
        val v = Json.int(obj["v"])
        // The path id names this connection; a v4 hello always carries one.
        val pathId = Json.str(obj["path"]) ?: PathIds.pathId(emptySet())
        if (firstTransport == null) {
            firstPathId = pathId
            firstTransport = PathHub.Transport(pathId, socket, plainSocket, pathKind)
            hub.start(firstTransport!!)
        } else if (pathId != firstPathId) {
            hub.rekey(firstPathId, pathId)
            firstPathId = pathId
            firstTransport?.id = pathId
        }
        if (app.contigua.proto.PathVersion.refused(v)) {
            // PATH-1: the refusal carries this phone's own version; the screen
            // names the Mac's side from the hello's v.
            log("version: ${app.contigua.proto.PathVersion.phoneSentence(v)}")
            runCatching { callback.onVersionRefused(v) }
            sendJson(mapOf(
                "t" to "error",
                "code" to "version",
                "v" to app.contigua.proto.PathVersion.CURRENT,
            ))
            apply(SessionTeardown.Event.Stop)
            return
        }
        clientId = Json.str(obj["clientId"]) ?: ""
        clientName = Json.str(obj["name"]) ?: "Mac"
        temporary = Json.bool(obj["temporary"]) == true
        takesShares = obj["client"] != "web"
        // WIN-59: the Mac names the codecs it decodes in hardware. Absent means
        // an older Mac and AVC only; a join repeats the list, so read it here.
        display.setMacCodecs(CodecChoice.macCodecs(obj["codecs"]))
        // R4: a Mac that reassembles VIDEO_CHUNK says so here; an older Mac
        // keeps whole VIDEO_FRAMEs, which it has always understood.
        queue.videoChunks = Json.bool(obj["videoChunks"]) == true
        // A user-driven pairing says so in its hello (PAIR-23); a Mac that
        // believes it is paired sends a bare one.
        val verdict = HelloVerdict.judge(
            gates = gateProvider(),
            clients = store.snapshot(),
            clientId = clientId,
            isPairing = Json.bool(obj["pair"]) == true,
            peerFingerprint = tlsFacts.peerFingerprint,
        )
        when (verdict) {
            is HelloVerdict.Refuse -> refuse(verdict)
            HelloVerdict.CloseSilent -> {
                log("refused: no pairing for this Mac, pairings off mac=${macIdHash(clientId)}")
                apply(SessionTeardown.Event.Stop)
                queue.close()
            }
            // Left in PAIR for the Mac's pair.request.
            HelloVerdict.Pair -> phase = Phase.PAIR
            is HelloVerdict.Known -> {
                currentMacName = verdict.client.name
                // Pinned in the moment between its connection and its hello: no session without a slot.
                if (claimSlot(this)) welcome() else finishFull()
            }
        }
    }

    private fun onPairRequest() = pairing.request(clientId, clientName) {
        // A person decides on the phone while this thread only watches for the
        // Mac going away: poll so a decision on another thread is seen at once.
        runCatching { socket.soTimeout = PAIR_POLL_MS }
        phase = Phase.PAIR
    }

    /**
     * Called from the app process (binder thread) when the person answers the
     * prompt. Only the decision is recorded here: the reader thread writes
     * `pair.ok` or the denial, because before `welcome` it is the one thread
     * that may touch the TLS socket (PATH-2, boot 5).
     */
    override fun respondPairing(requestId: String, allow: Boolean) {
        if (!isClosed) pairing.answer(requestId, allow)
    }

    /**
     * Runs the pre-welcome work another thread recorded. Only the reader calls
     * this; [finishWithError] hands a refusal here too, so no binder thread
     * ever writes on the TLS socket (PATH-2).
     */
    private fun drainReaderWork() {
        while (true) {
            val work = synchronized(pairLock) { readerWork.pollFirst() } ?: return
            if (teardown.get() != SessionTeardown.State.LIVE) return
            // The pairing frames must not wait out the 250 ms read poll: clear
            // the read timeout before the first write, as main did.
            runCatching { socket.soTimeout = 0 }
            when (work) {
                is ReaderWork.Pair -> pairing.settle(work.answer)
                is ReaderWork.Refuse -> finishWithError(work.code, work.message)
            }
        }
    }

    private val tlsFacts: TlsView get() = tlsView ?: TlsView()
    // NB: `tlsFacts` forces the injected view; without one the production
    // default reads the SSLSocket.

    /** `full` (PAIR-43): the reader's own, before `welcome`, right after `pair.ok`. */
    private fun finishFull() {
        log("refused: paired, but ${Admission.MAX_MACS} Macs are connected mac=${macIdHash(clientId)}")
        sendJson(mapOf("t" to "error", "code" to "full", "max" to Admission.MAX_MACS,
            "message" to "already connected to ${Admission.MAX_MACS} Macs"))
        queue.close()
        apply(SessionTeardown.Event.Stop)
    }

    /** Sends [code], lets it flush, then ends the session. */
    private fun finishWithError(code: String, message: String) {
        if (phase != Phase.READY && Thread.currentThread() !== readerThread) {
            // A pre-welcome refusal may not write from a caller thread (the
            // app's gate push, a binder decision): hand it to the reader.
            if (teardown.get() != SessionTeardown.State.LIVE) return
            synchronized(pairLock) {
                readerWork.addLast(ReaderWork.Refuse(code, message))
                pairLock.notifyAll()
            }
            return
        }
        if (phase == Phase.READY) {
            queue.refuse(Frames.encodeJson(0, Json.encode(
                mapOf("t" to "error", "code" to code, "message" to message, "stream" to 0))))
        } else {
            sendError(code, message)
            queue.close()
        }
        apply(SessionTeardown.Event.Stop)
    }

    private fun forgetPeer(whenOver: Boolean) {
        val fp = runCatching { tlsFacts.peerFingerprint() }.getOrNull()?.takeIf { it.size == 32 } ?: return
        runCatching { callback.onForget(app.contigua.proto.Crypto.toHex(fp), whenOver) }
    }

    private fun welcome() {
        // WEB-14: told first, so an app that dies meanwhile still forgets it.
        if (temporary) forgetPeer(whenOver = true)
        if (sessionId.isEmpty()) sessionId = PathIds.sessionId()
        liveSessionId = sessionId
        // The first path is live before `welcome` is queued: after a pairing the
        // reader may see the Mac's first request as soon as the frame is out.
        hub.sendJSONOn(firstPathId, welcomeMessage())
        phase = Phase.READY
        // The read timeout only guards the handshake; a live session may be
        // silent for long stretches (static content, no input).
        runCatching { socket.soTimeout = 0 }
        pathMachine.startLive(firstPathId)
        log("session ${sessionId.take(8)}: welcome (protocol ${app.contigua.proto.PathVersion.CURRENT})")
        windowsChanged()
        // SHARE-25: the phone's stored switch goes first, so a Mac that comes
        // back after the person turned it off here can never turn it on again
        // by itself.
        performPageGate(pageReading.apply(PageGateEvent.Welcome))
        macs?.join(this)
        startStateWatch()
        startClipboardSync()
        startClipImagePoll()
        startTaskListener()
        appsPushOn(AppsPush.Event.Start)
    }

    /** A `welcome` on a joined path echoes the same session id (PATH-3). */
    private fun sendWelcomeOn(pathId: String) {
        // PATH-3: the welcome must precede every path frame, and the join ping
        // (PATH-12/D-1) is a priority frame: both take the priority lane in
        // queue order, or the ping would overtake the welcome.
        hub.sendJSONOn(pathId, welcomeMessage(), priority = true)
    }

    /** The encoder's limits, probed once per session (ISS-39). */
    private val encoderReport: EncoderReport? by lazy { encoderReportProbe() }

    private fun welcomeMessage(): Map<String, Any?> {
        val d = device.info()
        val device = linkedMapOf<String, Any?>(
            "id" to d.id,
            "name" to d.name,
            "model" to d.model,
            "sdk" to d.sdk,
            "screen" to mapOf("w" to d.screenW, "h" to d.screenH, "dpi" to d.dpi),
            "locked" to d.locked,
        )
        // A phone that cannot probe its encoder sends none: the Mac keeps its
        // 16 px / 2560 rule.
        encoderReport?.let { device["encoder"] = it.wire() }
        return mapOf(
            "t" to "welcome",
            "session" to sessionId,
            "device" to device,
        )
    }

    /**
     * The READY-phase router. A handler failure is a failed message, not a
     * failed session: one unsupported or vendor-broken request must not close
     * every window. The handshake phases keep their fail-closed behaviour.
     */
    private fun dispatch(obj: Map<String, Any?>, frame: Frame, t: String) {
        try {
            when (t) {
                "ping" -> sendJson(
                    mapOf(
                        "t" to "pong",
                        "ts" to obj["ts"],
                        // The stream's clock: MediaCodec surface input carries
                        // CLOCK_MONOTONIC timestamps (System.nanoTime), the same
                        // unit and base VIDEO_FRAME's ptsUs uses.
                        "now" to monoUs(),
                    ),
                )
                "stream.stats" -> onStreamStats(obj)
                "web.forget" -> forgetPeer(whenOver = false)
                "apps.list" -> onAppsList()
                "apps.icon" -> onAppsIcon(obj)
                "window.open" -> onWindowOpen(obj, frame)
                "window.adopt" -> onWindowAdopt(obj, frame)
                "link.open" -> onLinkOpen(obj, frame)
                "link.navigate" -> onLinkNavigate(obj)
                "window.resize" -> onWindowResize(obj, frame)
                "window.close" -> onWindowClose(obj, frame)
                "window.pause" -> onWindowPause(obj, frame)
                "window.resume" -> onWindowResume(obj, frame)
                "window.keyframe" -> onWindowKeyframe(obj, frame)
                "window.quality" -> onWindowQuality(obj, frame)
                "window.launch" -> onWindowLaunch(obj, frame)
                "task.continue" -> onTaskContinue(obj, frame)
                "task.front" -> onTaskFront(obj)
                "share.ways" -> onShareWays(obj)
                "chat.icon" -> onChatIcon(obj)
                "page.front" -> onPageFront(obj)
                "page.enable" -> onPageEnable(obj)
                "task.release" -> onTaskRelease(obj, frame)
                "ui.tree" -> onUiTree(obj)
                "ui.settle" -> onUiSettle(obj)
                "ui.press" -> onUiPress(obj)
                "ui.scroll" -> onUiScroll(obj)
                "ui.type" -> onUiType(obj)
                "nav" -> onNav(obj, frame)
                "text" -> onText(obj, frame)
                "clip.set" -> onClipSet(obj)
                "clip.enable" -> onClipEnable(obj)
                "apk.install" -> onApkInstall(obj)
                "apk.cancel" -> (obj["id"] as? Number)?.let { apk?.cancel(it.toLong()) }
                "drop.start" -> onDropStart(obj)
                "drop.cancel" -> (obj["id"] as? Number)?.let { drop?.cancel(it.toLong()) }
                "fs.list" -> onFsList(obj)
                "fs.stat" -> onFsStat(obj)
                "fs.digest" -> onFsDigest(obj)
                "fs.read" -> onFsRead(obj)
                "fs.thumb" -> onFsThumb(obj)
                "fs.write" -> fsWriter?.begin(obj)
                "fs.move" -> onFsMove(obj)
                "fs.delete" -> onFsDelete(obj)
                "fs.mkdir" -> onFsMkdir(obj)
                "fs.setAttrs" -> onFsSetAttrs(obj)
                "fs.share" -> onFsShare(obj)
                "fs.watch" -> onFsWatch(obj, on = true)
                "fs.unwatch" -> onFsWatch(obj, on = false)
                "fs.cancel" -> (obj["id"] as? Number)?.toLong()?.let {
                    fsReader?.cancel(it)
                    fsWriter?.cancel(it)
                    fsThumbnailer?.cancel(it)
                }
                "clip.image.start" -> onClipImageStart(obj)
                "clip.image.end" -> onClipImageEnd(obj)
                "clip.image.abort" -> onClipImageAbort(obj)
                "clip.pull" -> onClipPull(obj)
                "audio.start" -> onAudioStart(obj)
                "audio.stop" -> onAudioStop()
                "notify.enable" -> onNotifyEnable(obj)
                "notify.open" -> onNotifyOpen(obj, frame)
                "notify.action" -> onNotifyAction(obj)
                "notify.dismiss" -> onNotifyDismiss(obj)
                "notify.snooze" -> onNotifySnooze(obj)
                "media.command" -> onMediaCommand(obj)
                "media.choose" -> onMediaChoose(obj)
                "phone.ring" -> onPhoneRing(obj)
                "phone.ring.stop" -> onPhoneRingStop()
                "phone.dnd" -> onPhoneDnd(obj)
                "phone.ringer" -> onPhoneRinger(obj)
                "phone.hotspot" -> onPhoneHotspot(obj)
                "phone.volume" -> onPhoneVolume(obj)
                "phone.wake" -> onPhoneWake()
                "phone.panel" -> onPhonePanel(obj)
                else -> {
                    // An fs.* message this build does not know answers
                    // `fs_unknown` so the Mac can compare by listing instead
                    // (FILES-33); anything else stays the logged no-reply.
                    val unknown = fsId(obj)
                    if (t.startsWith("fs.") && unknown != null) {
                        log("fs: id=$unknown fs_unknown")
                        sendJson(mapOf("t" to "error", "code" to "fs_unknown",
                            "message" to "this phone does not know that request",
                            "id" to unknown))
                    } else {
                        logOnce("unknown message '$t'")
                    }
                }
            }
        } catch (e: Throwable) {
            // A broken VM is not a message failure; let run() end the session.
            if (e is VirtualMachineError) throw e
            // Type and exception only: payloads (clipboard text, URLs,
            // notification text) never reach the log.
            log("handler $t failed: ${e.javaClass.simpleName}: ${e.message}")
            sendError("internal", "$t failed", streamOf(obj, frame))
        }
    }

    private fun onAppsList() {
        sendApps(catalog.list())
    }

    /** One `apps` (a reply or a DECK-35 push); the push compares against it. */
    private fun sendApps(list: List<AppEntry>) {
        appsSent = list
        val apps = list.map {
            val entry = linkedMapOf<String, Any?>(
                "pkg" to it.pkg, "label" to it.label, "activity" to it.activity, "multi" to it.multi,
            )
            // #367: present only for a browser; every other app omits it.
            if (it.browser) entry["browser"] = true
            entry
        }
        sendJson(mapOf("t" to "apps", "apps" to apps))
    }

    // ------------------------------------------------------------------
    // apps push (DECK-35)
    // ------------------------------------------------------------------

    private val appsPush = AppsPush(appsPushTiming)
    /** Guarded by [appsPushLock]. */
    private var appsPushState: AppsPush.State = AppsPush.State.Off
    private val appsPushLock = Any()
    /** The list this session last sent (a reply or a push); a push equal to it sends nothing. */
    @Volatile private var appsSent: List<AppEntry>? = null
    /** The push's wakes; its thread starts with the first one. */
    private val appsPushScheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "contigua-apps-push").apply { isDaemon = true }
    }

    private fun appsPushOn(event: AppsPush.Event) {
        val actions = synchronized(appsPushLock) {
            val (next, actions) = appsPush.step(appsPushState, event)
            appsPushState = next
            actions
        }
        for (action in actions) performAppsPush(action)
    }

    private fun performAppsPush(action: AppsPush.Action) {
        when (action) {
            AppsPush.Action.Register -> {
                val source = packageEvents
                val ok = source != null &&
                    runCatching { source.start { appsPushOn(AppsPush.Event.Changed(now())) } }.getOrDefault(false)
                log(
                    when {
                        ok -> "apps push: watching"
                        source == null -> "apps push: off (no package source)"
                        else -> "apps push: refused (no push)"
                    },
                )
                appsPushOn(AppsPush.Event.Registered(ok))
            }
            AppsPush.Action.Unregister -> {
                runCatching { packageEvents?.stop() }
                log("apps push: stopped")
            }
            is AppsPush.Action.WakeAt -> {
                val delay = (action.atMs - now()).coerceAtLeast(0)
                // The wake is for its own time: the scheduler never fires early.
                runCatching {
                    appsPushScheduler.schedule({ appsPushOn(AppsPush.Event.Tick(action.atMs)) }, delay, TimeUnit.MILLISECONDS)
                }
            }
            is AppsPush.Action.Push -> pushApps(action.changes)
        }
    }

    /** One fresh list to the Mac, unless it equals the last one this session sent. */
    private fun pushApps(changes: Int) {
        val list = runCatching { catalog.list() }.getOrNull() ?: run {
            log("apps push: list failed changes=$changes")
            return
        }
        if (list == appsSent) {
            log("apps push: unchanged apps=${list.size} changes=$changes")
            return
        }
        if (teardown.get() != SessionTeardown.State.LIVE) return
        sendApps(list)
        log("apps push: sent apps=${list.size} changes=$changes")
    }

    private fun onAppsIcon(obj: Map<String, Any?>) {
        val pkg = Json.str(obj["pkg"]) ?: return
        // `px` is optional (docs/PROTOCOL.md): the Mac asks for the size it will
        // draw; an old Mac asks for none and gets the historical 96/216 px.
        val px = Json.int(obj["px"])
        // The layers ride along as optional fields; a non-adaptive icon sends
        // none and an old Mac just ignores them.
        val fields = LinkedHashMap<String, Any?>()
        fields["t"] = "icon"
        fields["pkg"] = pkg
        fields["png"] = catalog.iconPng(pkg, px) ?: ""
        catalog.iconLayers(pkg, px)?.let { layers ->
            fields["fg"] = layers.fg
            fields["bg"] = layers.bg
            layers.mono?.let { fields["mono"] = it }
        }
        sendJson(fields)
    }

    private fun onWindowOpen(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val content: WindowContent = if (Json.str(obj["mode"]) == "phone") {
            WindowContent.Phone
        } else {
            val pkg = Json.str(obj["pkg"]) ?: run {
                sendError("bad_request", "window.open needs pkg or mode=phone", stream)
                return
            }
            WindowContent.App(pkg, Json.str(obj["activity"]))
        }
        openStream(obj, stream, content, newInstance = Json.bool(obj["newInstance"]) ?: false)
    }

    /**
     * WIN-46: a window for a task the app started itself. The display exists
     * first (as for `window.open`), then the task is moved onto it with Recents
     * and a launch display. A refusal closes that display and answers
     * `cannot_adopt`; the task is never relaunched.
     */
    private fun onWindowAdopt(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val taskId = Json.int(obj["taskId"]) ?: 0
        val pkg = Json.str(obj["pkg"]) ?: run {
            sendError("cannot_adopt", "window.adopt needs pkg", stream)
            return
        }
        val w = Json.int(obj["w"]) ?: 0
        val h = Json.int(obj["h"]) ?: 0
        val dpi = Json.int(obj["dpi"]) ?: 160
        if (taskId <= 0 || w <= 0 || h <= 0) {
            sendError("cannot_adopt", "window.adopt needs taskId and w,h", stream)
            return
        }
        val mover = taskMove ?: run {
            sendError("cannot_adopt", "this phone can't move tasks", stream)
            return
        }
        if (!(macs?.fits(this, stream) ?: WindowCap.allows(openAppStreams(excluding = stream)))) {
            sendError("cannot_adopt", "the phone runs at most ${WindowCap.MAX_WINDOWS} app windows", stream)
            return
        }
        if (synchronized(streams) { streams.containsKey(stream) }) {
            display.close(stream)
            gate.forget(stream)
        }
        gate.expect(stream)
        val displayId = openAppDisplay(stream, w, h, dpi) ?: return
        val state = StreamState(stream, displayId, IntSize(w, h), openedAtMs = now()).also {
            it.content = WindowContent.App(pkg, null)
        }
        synchronized(streams) { streams[stream] = state }
        updatePower()
        arrival.on(TaskArrivalEvent.OwnMove(taskId, displayId))
        val moved = runCatching { mover.adopt(taskId, displayId) }.getOrDefault(false)
        if (!moved) {
            synchronized(streams) { streams.remove(stream) }
            display.close(stream)
            gate.forget(stream)
            forgetStreamMeters(stream)
            updatePower()
            sendError("cannot_adopt", "the task could not be moved", stream)
            log("adopt: refused stream=$stream task=$taskId")
            return
        }
        state.taskId = taskId
        gate.announce(stream) {
            val fields = openedFields(stream, displayId, w, h, taskId)
            fields["started"] = "moved"
            sendJson(fields)
        }
        openArrival(state)
        updatePower()
        windowsChanged()
        startStreamWatch()
        notifyAudioWindowsChanged()
        log("adopt: stream=$stream task=$taskId display=$displayId")
        refreshStall(stream)
    }

    private fun onLinkOpen(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val url = LinkPolicy.validate(Json.str(obj["url"])) ?: run {
            sendError("bad_url", "link.open needs an http, https, geo, tel or mailto URL", stream)
            return
        }
        openStream(obj, stream, WindowContent.Link(url), newInstance = false)
    }

    /**
     * `link.navigate` (docs/PROTOCOL.md "Links", MCP-114): start a link on the
     * display an open stream already has, so an agent's deep link lands in
     * that window. No display is created and the encoder is not touched: the
     * window's existing picture shows whatever the link opens. Answered in its
     * own reply, `ok` or `code` `bad_url`, `no_window`, `launch_failed` or
     * `failed`. The log names the stream and the outcome, never the URL
     * (R-PRIV-1).
     */
    private fun onLinkNavigate(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val stream = Json.int(obj["stream"]) ?: 0
        val url = LinkPolicy.validate(Json.str(obj["url"])) ?: run {
            sendLinkNavigate(stream, seq, LinkNavigate.BAD_URL, "link.navigate needs an http, https, geo, tel or mailto URL.")
            return
        }
        val displayId = synchronized(streams) { streams[stream]?.displayId }
        if (displayId == null || displayId < 0) {
            sendLinkNavigate(stream, seq, LinkNavigate.NO_WINDOW, "There is no window $stream.")
            return
        }
        val launched = runCatching { launcher.view(displayId, url) }
        when {
            launched.isFailure -> sendLinkNavigate(stream, seq, LinkNavigate.FAILED, "The phone could not start the link.")
            launched.getOrDefault(false) -> sendLinkNavigate(stream, seq, null, null)
            else -> sendLinkNavigate(stream, seq, LinkNavigate.LAUNCH_FAILED, "No app on the phone opens this link.")
        }
    }

    private fun sendLinkNavigate(stream: Int, seq: Int?, code: String?, message: String?) {
        log("link.navigate stream=$stream " + (code?.let { "failed=$it" } ?: "ok"))
        val reply = linkedMapOf<String, Any?>("t" to "link.navigate", "stream" to stream)
        if (seq != null) reply["seq"] = seq
        reply["ok"] = code == null
        if (code != null) {
            reply["code"] = code
            reply["message"] = message
        }
        sendJson(reply)
    }

    /**
     * `task.continue` (docs/ROADMAP.md #9): the Mac wants a window for the app
     * now in the foreground on the phone's own screen. The phone picks the top
     * task (ForegroundTaskPicker), opens the stream's virtual display, moves
     * the task onto it and reports how it went in the `window.opened` reply:
     * `started: "moved"` keeps the task's state, `started: "fresh"` says the
     * move was refused and the package was relaunched (its state is lost).
     * Nothing continuable is on the screen -> `nothing_to_continue`.
     */
    private fun onTaskContinue(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val mover = taskMove ?: run {
            sendError("not_available", "this phone can't report its foreground app", stream)
            return
        }
        val tasks = runCatching { mover.tasks() }.getOrNull() ?: run {
            sendError("not_available", "this phone can't report its foreground app", stream)
            return
        }
        val task = ForegroundTaskPicker.pick(tasks, OWN_PACKAGE) ?: run {
            sendError("nothing_to_continue", "the phone's screen has nothing to continue", stream)
            return
        }
        val w = Json.int(obj["w"]) ?: 0
        val h = Json.int(obj["h"]) ?: 0
        val dpi = Json.int(obj["dpi"]) ?: 160
        if (w <= 0 || h <= 0) {
            sendError("bad_size", "task.continue needs w,h", stream)
            return
        }
        if (synchronized(streams) { streams.containsKey(stream) }) {
            display.close(stream)
            gate.forget(stream)
        }
        gate.expect(stream)
        val displayId = openAppDisplay(stream, w, h, dpi) ?: return
        val state = StreamState(stream, displayId, IntSize(w, h), openedAtMs = now()).also { it.content = WindowContent.App(task.pkg, task.activity) }
        synchronized(streams) { streams[stream] = state }
        // The episode first: the move waits for the window display's group to
        // be awake (WIN-23), so the wake cannot wait for it.
        updatePower()
        // Moving before the reply: `started` must match what actually happened.
        val moved = runCatching { mover.move(task.taskId, displayId) }.getOrDefault(false)
        if (moved) {
            goHome()
            state.taskId = task.taskId
            arrival.on(TaskArrivalEvent.OwnMove(task.taskId, displayId))
        } else {
            arrival.on(TaskArrivalEvent.OwnLaunchStarted(task.pkg))
            launchOn(displayId, task.pkg, task.activity, newInstance = false)
            state.taskId = awaitTaskId(stream, displayId)
            arrival.on(TaskArrivalEvent.OwnLaunchFinished(task.pkg, state.taskId))
        }
        openArrival(state)
        gate.announce(stream) {
            val fields = openedFields(stream, displayId, w, h, state.taskId)
            fields["started"] = if (moved) "moved" else "fresh"
            sendJson(fields)
        }
        updatePower()
        windowsChanged()
        startStreamWatch()
    }

    /**
     * `task.release` — "Continue on Phone" (WIN-83, docs/PROTOCOL.md "Continue
     * on Phone"): the inverse of `task.continue`. The stream's task moves back
     * to the phone's own display 0 (`TaskMove.move`, verified against the task
     * list); a verified move closes the stream as `moved_to_phone` (WIN-49),
     * through the same close the arrival machine uses, so the Mac's window
     * ends on its existing path. A refusal answers `cannot_return` (or
     * `no_stream` for a stream the phone does not know) and changes nothing.
     *
     * The phone stays locked: no HOME key, no wake, no keyguard call and no
     * panel change — a locked phone keeps the task behind its lock screen.
     * The log names the stream, the task id and a closed token only.
     */
    private fun onTaskRelease(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val state = synchronized(streams) { streams[stream] }
        val mover = taskMove
        val plan = TaskRelease.plan(
            TaskRelease.Facts(
                streamKnown = state != null,
                content = state?.content,
                taskId = state?.taskId ?: 0,
                canMove = mover != null,
            ),
        )
        val taskId = when (plan) {
            is TaskRelease.Plan.Move -> plan.taskId
            is TaskRelease.Plan.Refused -> {
                refuseRelease(stream, state?.taskId ?: 0, plan.refusal)
                return
            }
        }
        val moved = mover != null &&
            runCatching { mover.move(taskId, TaskRelease.PHONE_DISPLAY) }.getOrDefault(false)
        when (val outcome = TaskRelease.afterMove(moved)) {
            is TaskRelease.Outcome.Close -> {
                log("release: stream=$stream task=$taskId outcome=${outcome.reason}")
                // The arrival machine may have closed it already from the
                // task's display change; the close runs once either way.
                closePhoneClosed(stream, outcome.reason)
            }
            is TaskRelease.Outcome.Refused -> refuseRelease(stream, taskId, outcome.refusal)
        }
    }

    private fun refuseRelease(stream: Int, taskId: Int, refusal: TaskRelease.Refuse) {
        log("release: stream=$stream task=$taskId refused=${refusal.why.token} code=${refusal.code}")
        val message = when (refusal.code) {
            TaskRelease.NO_STREAM -> "unknown stream $stream"
            else -> "the task could not be moved to the phone's screen"
        }
        sendError(refusal.code, message, stream)
    }

    /**
     * SHARE-27/28: which screens of one app, or of every app, take a file, and
     * their chats when the Mac asks for them. Counts are logged, never an app or a chat.
     */
    private fun onShareWays(obj: Map<String, Any?>) {
        val pkg = DropPolicy.packageName(obj["pkg"] as? String)
        val mime = obj["mime"] as? String
        if ((pkg == null && obj["pkg"] != null) || mime == null) {
            return sendError("bad_request", "share.ways needs a mime, and a package name or none")
        }
        val many = obj["many"] == true
        val wantsChats = obj["chats"] == true
        val seq = Json.int(obj["seq"])
        offReader { sendShareWays(seq, pkg, mime, many, wantsChats) }
    }

    private fun sendShareWays(seq: Int?, pkg: String?, mime: String, many: Boolean, wantsChats: Boolean) {
        val started = System.nanoTime()
        val ways = runCatching { shareWays?.of(pkg, mime, many) }.getOrNull().orEmpty()
        val reply = linkedMapOf<String, Any?>("t" to "share.ways", "seq" to seq,
            "ways" to ways.map { linkedMapOf("id" to it.id, "label" to it.label, "pkg" to it.pkg) })
        // Personal: not even read unless the Mac's own switch is on.
        val chats = if (!wantsChats) null else {
            val screens = ways.mapTo(HashSet()) { it.id }
            runCatching { shareChats?.of(pkg, mime) }.getOrNull().orEmpty()
                .filter { it.way in screens }.distinctBy { it.id }
        }
        if (chats != null) {
            reply["chats"] = chats.map { linkedMapOf("id" to it.id, "label" to it.label, "pkg" to it.pkg, "way" to it.way) }
        }
        log("share: ways=${ways.size} chats=${chats?.size ?: "off"} ms=${(System.nanoTime() - started) / 1_000_000}")
        sendJson(reply)
    }

    /** Runs a share-list answer in order, off the reader thread; a session that ended drops it. */
    private fun offReader(answer: () -> Unit) {
        runCatching { shareListExecutor.execute(answer) }
    }

    /** SHARE-28: one chat's picture, apart from the list so that is never held up; empty when it has none. */
    private fun onChatIcon(obj: Map<String, Any?>) {
        val pkg = DropPolicy.packageName(obj["pkg"] as? String)
        val id = ChatId.parse(obj["id"])
        if (pkg == null || id == null) return sendError("bad_request", "chat.icon needs a pkg and an id")
        val px = Json.int(obj["px"])
        offReader {
            val png = runCatching { shareChats?.picture(pkg, id, px) }.getOrNull()
            sendJson(linkedMapOf("t" to "chat.icon", "pkg" to pkg, "id" to id, "png" to (png ?: "")))
        }
    }

    /**
     * `task.front` (docs/PROTOCOL.md "Foreground app"): one read of the app in
     * front on the phone's own screen, for the Mac panel's "Open <App> on Mac"
     * row. The same one-shot task-list read and picker as `task.continue`; it
     * opens nothing, presses no key and keeps no watch. The package is the only
     * payload; the log names presence only, never the app.
     */
    private fun onTaskFront(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val tasks = taskMove?.let { mover -> runCatching { mover.tasks() }.getOrNull() }
        if (tasks == null) {
            log("front: none")
            sendError("not_available", "this phone can't report its foreground app")
            return
        }
        val task = ForegroundTaskPicker.pick(tasks, OWN_PACKAGE)
        log(if (task == null) "front: none" else "front: present")
        // `pkg: null` is the answer for home, our app or SystemUI; an older
        // Mac ignores the message, so no version bump.
        val reply = linkedMapOf<String, Any?>("t" to "task.front", "pkg" to task?.pkg)
        if (seq != null) reply["seq"] = seq
        // #443 (PANEL-30): a browser's Custom Tab on a non-browser app's task
        // is a browser in front, though `pkg` stays the task's app.
        if (task != null && isBrowserTask(task.pkg, task.topPkg)) reply["browser"] = true
        sendJson(reply)
    }

    /**
     * The task's app or its top activity is a browser (#443): a browser's own
     * task, or a Custom Tab on another app's task. Either check failing counts
     * as not a browser.
     */
    private fun isBrowserTask(pkg: String, topPkg: String?): Boolean {
        fun browser(p: String?) = !p.isNullOrEmpty() && runCatching { isBrowserPackage(p) }.getOrDefault(false)
        return browser(pkg) || (topPkg != pkg && browser(topPkg))
    }

    /**
     * `ui.tree` (docs/PROTOCOL.md "UI tree", WIN-79): the accessibility tree of
     * the display the named stream's window lives on — a display no ordinary
     * accessibility service or `uiautomator dump` can read (ISS-143).
     *
     * The read runs off the reader thread (a UiAutomation read takes tens of
     * milliseconds and can wait on the platform); one read at a time. The log
     * line counts nodes and windows only: never text, never a label.
     */
    private fun onUiTree(obj: Map<String, Any?>) {
        // WIN-79 F8: a `ui.tree` without a stream answers `no_window`, never a
        // silence that makes the Mac wait out its deadline.
        val stream = Json.int(obj["stream"]) ?: run {
            sendUiTree(0, Json.int(obj["seq"]), UiTree.failure(UiCodes.NO_WINDOW, "There is no window to read."))
            return
        }
        val seq = Json.int(obj["seq"])
        // MCP-106: off-screen rows are left out unless the Mac asks for them.
        val offscreen = obj["offscreen"] == true
        val state = synchronized(streams) { streams[stream] }
        if (state == null) {
            sendUiTree(stream, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window $stream."))
            return
        }
        val displayId = state.displayId
        val source = uiTree
        if (source == null) {
            sendUiTree(stream, seq, UiTree.failure(
                UiCodes.NOT_AVAILABLE, "This phone cannot read an accessibility tree.",
            ))
            return
        }
        if (!uiBusy.compareAndSet(false, true)) {
            sendUiTree(stream, seq, UiTree.failure(UiCodes.BUSY, "The last accessibility read is still running."))
            return
        }
        // F2: `box` is in the display's pixels, so `at` is normalized by the
        // input space TOUCH maps over, not by the stream's video size.
        val size = display.size(stream)
        val started = now()
        Thread({
            val answer = try {
                // Item 12: a locked mirror or a secure display is never read.
                val refusal = uiRefusal(state)
                if (refusal != null) UiTree.Answer.Failure(refusal.code, refusal.sentence)
                else source.dump(displayId, size)
            } catch (t: Throwable) {
                UiTree.Answer.Failure(UiCodes.FAILED, "The accessibility tree could not be read.")
            } finally {
                uiBusy.set(false)
            }
            when (answer) {
                is UiTree.Answer.Tree -> {
                    val layers = answer.layers
                    log(
                        "ui.tree stream=$stream display=$displayId layers=${layers.size} " +
                            "nodes=${layers.sumOf { it.nodes.size }} took_ms=${now() - started}",
                    )
                    sendUiTree(stream, seq, UiTree.reply(displayId, size, layers, answer.keys, offscreen))
                }
                is UiTree.Answer.Failure -> {
                    log("ui.tree stream=$stream display=$displayId failed=${answer.code}")
                    sendUiTree(stream, seq, UiTree.failure(answer.code, answer.sentence))
                }
            }
        }, "ui-tree-$stream").start()
    }

    /**
     * `page.front` (docs/PROTOCOL.md "Current webpage", SHARE-23, SHARE-25): the
     * address of the page a streamed window shows, or — with no `stream`, or the
     * Phone Mirror's — the page in front on the phone's own screen while its
     * switch is on. [PageFrontGuard] decides whether to read; the read runs off
     * the reader thread, one at a time, and its answer is checked by [PageUrl]
     * before it is sent. Never the clipboard, never a key or a screenshot. The
     * log line carries codes, lengths and times only.
     */
    private fun onPageFront(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val stream = Json.int(obj["stream"])
        val state = stream?.let { synchronized(streams) { streams[it] } }
        val probe = pageProbe
        val mirror = state?.content is WindowContent.Phone
        // Display 0 also needs the task list: it reads only a browser's task.
        val wantsDisplay0 = stream == null || mirror || state?.displayId == PHONE_DISPLAY
        val known = stateTracker.current
        val decision = PageFrontGuard.decide(
            stream = stream,
            displayId = state?.displayId,
            isMirrorDisplay = mirror,
            probeAvailable = probe != null && (!wantsDisplay0 || taskMove != null),
            busy = pageBusy.get(),
            display0Allowed = pageReading.isOn,
            // Memory only: no binder call before the phone is known unlocked and lit.
            locked = known?.locked,
            screenOn = known?.screen?.let { it == ScreenState.ON },
        )
        val target = when (decision) {
            is PageDecision.Refuse -> {
                logPageFront(seq, stream, decision.code, null, 0, 0)
                sendPageFront(seq, null, false, decision.code)
                return
            }
            is PageDecision.Proceed -> decision.displayId
        }
        if (probe == null || !pageBusy.compareAndSet(false, true)) {
            val code = if (probe == null) PageCodes.NOT_AVAILABLE else PageCodes.BUSY
            logPageFront(seq, stream, code, null, 0, 0)
            sendPageFront(seq, null, false, code)
            return
        }
        val started = now()
        if (target == PHONE_DISPLAY) {
            Thread({ readDisplay0Page(seq, stream, probe, started) }, "page-front").start()
            return
        }
        val taskId = state?.taskId?.takeIf { it > 0 }
        Thread({
            val result = try {
                probe.readPage(target, taskId)
            } catch (t: Throwable) {
                if (t is VirtualMachineError) throw t
                PageProbeResult.Missing(PageCodes.NOT_AVAILABLE)
            } finally {
                pageBusy.set(false)
            }
            val took = now() - started
            when (result) {
                is PageProbeResult.Found -> {
                    val url = PageUrl.accept(result.url, result.exact)
                    val source = PageCodes.source(result.source)
                    if (url == null) {
                        logPageFront(seq, stream, PageCodes.NO_PAGE, source, took, 0)
                        sendPageFront(seq, null, false, PageCodes.NO_PAGE)
                    } else {
                        logPageFront(seq, stream, null, source, took, url.length)
                        sendPageFront(seq, url, result.exact, null)
                    }
                }
                is PageProbeResult.Missing -> {
                    val code = result.code.takeIf { it in PageCodes.PROBE } ?: PageCodes.NO_PAGE
                    logPageFront(seq, stream, code, null, took, 0)
                    sendPageFront(seq, null, false, code)
                }
            }
        }, "page-front").start()
    }

    /**
     * SHARE-25: `page.front`'s answer for the phone's own screen, from
     * [readPhoneScreen]. The optional `title` is never logged.
     */
    private fun readDisplay0Page(seq: Int?, stream: Int?, probe: PageProbe, started: Long) {
        val read = try {
            readPhoneScreen(probe)
        } finally {
            pageBusy.set(false)
        }
        val took = now() - started
        val sent = read.url
        if (sent == null) {
            val failure = read.code ?: PageCodes.NO_PAGE
            logPageFront(seq, stream, failure, read.source, took, 0)
            sendPageFront(seq, null, false, failure)
        } else {
            logPageFront(seq, stream, null, read.source, took, sent.length)
            sendPageFront(seq, sent, read.exact, null, read.title)
        }
    }

    /** One read of the phone's own screen: a checked [url], or the failure [code]. */
    private class PhoneScreenRead(
        val url: String?,
        val code: String?,
        val exact: Boolean = false,
        val source: String? = null,
        val title: String? = null,
    )

    /**
     * The read behind `page.front` on display 0 (SHARE-25) and the passive
     * watch's (SHARE-26), once the guard let it through: the front task must
     * be a browser before any assist read, and the lock and screen are read
     * again (from memory) after it, so a phone that locked or went dark
     * mid-read sends nothing. The title is the task's own description.
     */
    private fun readPhoneScreen(probe: PageProbe): PhoneScreenRead {
        var code: String?
        var url: String? = null
        var exact = false
        var source: String? = null
        var title: String? = null
        try {
            val tasks = taskMove?.let { mover -> runCatching { mover.tasks() }.getOrNull() }
            val task = tasks?.let { ForegroundTaskPicker.pick(it, OWN_PACKAGE) }
            code = when {
                tasks == null -> PageCodes.NOT_AVAILABLE
                task == null -> PageCodes.NO_PAGE
                !isBrowserTask(task.pkg, task.topPkg) -> PageCodes.NO_PAGE
                else -> null
            }
            if (code == null && task != null) {
                val result = try {
                    probe.readPage(PHONE_DISPLAY, task.taskId)
                } catch (t: Throwable) {
                    if (t is VirtualMachineError) throw t
                    PageProbeResult.Missing(PageCodes.NOT_AVAILABLE)
                }
                when (result) {
                    is PageProbeResult.Found -> {
                        source = PageCodes.source(result.source)
                        url = PageUrl.accept(result.url, result.exact)
                        exact = result.exact
                        if (url == null) code = PageCodes.NO_PAGE
                    }
                    is PageProbeResult.Missing ->
                        code = result.code.takeIf { it in PageCodes.PROBE } ?: PageCodes.NO_PAGE
                }
                // The phone may have locked or gone dark while the read ran: what
                // was read is dropped, never sent.
                val after = stateTracker.current
                val raced = when {
                    after == null || after.locked -> PageCodes.LOCKED
                    after.screen != ScreenState.ON -> PageCodes.SCREEN_OFF
                    else -> null
                }
                if (raced != null) {
                    url = null
                    code = raced
                }
                if (url != null) {
                    val raw = runCatching { taskPresence?.taskLabel(task.taskId) }.getOrNull()
                    val appLabel = runCatching { titleObserver?.topTask(PHONE_DISPLAY) }.getOrNull()
                        ?.takeIf { it.pkg == task.pkg }?.label
                    title = PageTitle.normalize(raw, appLabel)
                }
            }
        } catch (t: Throwable) {
            if (t is VirtualMachineError) throw t
            return PhoneScreenRead(null, PageCodes.NOT_AVAILABLE, source = source)
        }
        return PhoneScreenRead(url, if (url == null) code ?: PageCodes.NO_PAGE else null, exact, source, title)
    }

    /**
     * `page.enable` (SHARE-25): the Mac's Settings ▸ Browser switch. The value
     * becomes the phone's, the app is told when it changed, and the answer is
     * always `page.state`.
     */
    private fun onPageEnable(obj: Map<String, Any?>) {
        val on = Json.bool(obj["on"]) ?: run {
            sendError("bad_request", "page.enable needs a boolean on", 0)
            return
        }
        val before = pageReading.state
        val actions = pageReading.apply(PageGateEvent.MacSaid(on))
        val after = pageReading.state
        if (after != before) log("page gate: ${before.name.lowercase()} -> ${after.name.lowercase()} (mac)")
        performPageGate(actions)
        pageWatch(PageWatchEvent.GateChanged(after.isOn))
    }

    /** The phone's switch changed in the app: the live Mac hears `page.state` (SHARE-25). */
    override fun pageReadingChanged(on: Boolean) {
        if (isReady) sendPageState(on)
        pageWatch(PageWatchEvent.GateChanged(on))
    }

    private fun performPageGate(actions: List<PageGateAction>) {
        for (action in actions) {
            when (action) {
                is PageGateAction.SendState -> sendPageState(action.on)
                is PageGateAction.NotifyApp -> runCatching { onPageEnableFromMac(action.on) }
            }
        }
    }

    private fun sendPageState(on: Boolean) {
        sendJson(mapOf("t" to "page.state", "on" to on))
    }

    /** One `page.front` reply: `ok` with `url`/`exact` (+ `title`), or `ok:false` with `code`. */
    private fun sendPageFront(seq: Int?, url: String?, exact: Boolean, code: String?, title: String? = null) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "page.front"
        if (seq != null) reply["seq"] = seq
        if (url != null) {
            reply["ok"] = true
            reply["url"] = url
            reply["exact"] = exact
            if (title != null) reply["title"] = title
        } else {
            reply["ok"] = false
            reply["code"] = code ?: PageCodes.NO_PAGE
        }
        sendJson(reply)
    }

    /** SHARE-23's only log line: ids, the code, a closed source token, the time and a length. */
    private fun logPageFront(seq: Int?, stream: Int?, code: String?, source: String?, ms: Long, len: Int) {
        log(
            "page.front seq=${seq ?: -1} stream=${stream ?: -1} ok=${code == null} " +
                "code=${code ?: "none"} source=${source ?: "none"} ms=$ms len=$len",
        )
    }

    /**
     * docs/PROTOCOL.md "UI tree" item 12 (MCP-119, MCP-120): the refusal for a
     * `ui.tree`, `ui.press`, `ui.type` or `ui.scroll` on [state]'s stream, or null. Runs on
     * the request's own thread: the lock is read fresh and the window list is
     * a shell dump.
     */
    private fun uiRefusal(state: StreamState): UiGuard.Refusal? = UiGuard.check(
        phoneMirror = state.content == WindowContent.Phone,
        locked = { device.state().locked },
        secure = displaySecure?.let { probe -> { probe.secure(state.displayId) } },
    )

    /** One `ui.tree` reply: the body, then what every reply carries. */
    private fun sendUiTree(stream: Int, seq: Int?, body: Map<String, Any?>) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "ui.tree"
        reply["stream"] = stream
        if (seq != null) reply["seq"] = seq
        reply.putAll(body)
        sendJson(reply)
    }

    /**
     * `ui.settle` (docs/PROTOCOL.md "UI tree" §7, MCP-81/MCP-107): watch the
     * display the named stream's window lives on until its content stops
     * changing for `quietMs` with nothing loading, or `timeoutMs` passes. One
     * settle per display at a time (item 6, MCP-115), beside settles on other
     * displays and the instantaneous requests; the watch runs off the reader
     * thread.
     */
    private fun onUiSettle(obj: Map<String, Any?>) {
        // MCP-81: `waitedMs` and the deadline count from here, the request's
        // arrival, not from when the watch got going.
        val arrivedAt = now()
        val stream = Json.int(obj["stream"]) ?: run {
            sendUiSettle(0, Json.int(obj["seq"]), UiTree.failure(UiCodes.NO_WINDOW, "There is no window to settle."))
            return
        }
        val seq = Json.int(obj["seq"])
        val displayId = synchronized(streams) { streams[stream]?.displayId }
        if (displayId == null) {
            sendUiSettle(stream, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window $stream."))
            return
        }
        val source = uiTree
        if (source == null) {
            sendUiSettle(stream, seq, UiTree.failure(
                UiCodes.NOT_AVAILABLE, "This phone cannot watch the display.",
            ))
            return
        }
        if (!synchronized(settling) { settling.add(displayId) }) {
            sendUiSettle(stream, seq, UiTree.failure(UiCodes.BUSY, "A settle on this display is still running."))
            return
        }
        // Item 7: quietMs 100–2000, timeoutMs 200–10000; a value outside is clamped.
        val timeoutMs = clamp(obj["timeoutMs"], MIN_TIMEOUT_MS, MAX_TIMEOUT_MS, DEFAULT_TIMEOUT_MS)
        // A quiet period longer than the watch could never end it: quietMs is
        // at most timeoutMs (MCP-81).
        val quietMs = clamp(obj["quietMs"], MIN_QUIET_MS, MAX_QUIET_MS, DEFAULT_QUIET_MS).coerceAtMost(timeoutMs)
        val started = arrivedAt
        Thread({
            val answer = try {
                source.settle(displayId, quietMs, timeoutMs, arrivedAt, this)
            } catch (t: Throwable) {
                SettleAnswer.Failure(UiCodes.FAILED, "The display could not be watched.")
            } finally {
                synchronized(settling) { settling.remove(displayId) }
            }
            when (answer) {
                is SettleAnswer.Settled -> {
                    log("ui.settle stream=$stream display=$displayId settled waited_ms=${answer.waitedMs} events=${answer.events} took_ms=${now() - started}")
                    sendUiSettle(stream, seq, linkedMapOf(
                        "ok" to true, "settled" to true, "waitedMs" to answer.waitedMs, "events" to answer.events,
                    ))
                }
                is SettleAnswer.StillChanging -> {
                    log("ui.settle stream=$stream display=$displayId reason=${answer.reason} waited_ms=${answer.waitedMs} events=${answer.events} took_ms=${now() - started}")
                    sendUiSettle(stream, seq, linkedMapOf(
                        "ok" to true, "settled" to false, "waitedMs" to answer.waitedMs,
                        "events" to answer.events, "reason" to answer.reason,
                    ))
                }
                is SettleAnswer.Failure -> {
                    log("ui.settle stream=$stream display=$displayId failed=${answer.code}")
                    sendUiSettle(stream, seq, UiTree.failure(answer.code, answer.sentence))
                }
                // The session ended during the watch: there is no one to answer.
                SettleAnswer.Cancelled -> log("ui.settle stream=$stream display=$displayId cancelled")
            }
        }, "ui-settle-$stream").start()
    }

    /**
     * `ui.press` (docs/PROTOCOL.md "UI tree" item 8, MCP-86/MCP-89/MCP-108):
     * press the node the key `k` names in the latest read of the stream's
     * display, at its bounds now. The source decides off the reader thread;
     * the press goes through the same injector and timestamps as a TOUCH frame
     * from the Mac, and the reply follows the up. The log line carries the
     * stream, the outcome and the duration, never the node's text.
     */
    private fun onUiPress(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val stream = Json.int(obj["stream"]) ?: run {
            sendUiPress(0, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window to press in."))
            return
        }
        val state = synchronized(streams) { streams[stream] }
        if (state == null) {
            sendUiPress(stream, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window $stream."))
            return
        }
        // A key the phone never issued is `gone` (item 8), and so is a request without one.
        val k = Json.int(obj["k"]) ?: -1
        val expect = obj["expect"] as? String
        // Whether the Mac sent a label to compare, never the label (logs carry no text).
        val sent = if (expect != null) "yes" else "no"
        val holdMs = (obj["holdMs"] as? Number)?.toLong()?.coerceIn(0L, UiPress.MAX_HOLD_MS) ?: 0L
        val source = uiTree as? UiPressSource
        if (source == null) {
            sendUiPress(stream, seq, UiTree.failure(UiCodes.FAILED, "This phone cannot press by element."))
            return
        }
        if (!uiBusy.compareAndSet(false, true)) {
            sendUiPress(stream, seq, UiTree.failure(UiCodes.BUSY, "The last accessibility request is still running."))
            return
        }
        val size = display.size(stream)
        val started = now()
        Thread({
            val reply = try {
                val decision = try {
                    // Item 12: nothing is pressed on a locked mirror or a secure display.
                    val refusal = uiRefusal(state)
                    if (refusal != null) {
                        UiPress.Decision.Refuse(refusal.code, UiTree.failure(refusal.code, refusal.sentence))
                    } else {
                        source.press(state.displayId, size, k, expect)
                    }
                } catch (t: Throwable) {
                    UiPress.Decision.Refuse(UiCodes.FAILED, UiTree.failure(UiCodes.FAILED, "The element could not be pressed."))
                }
                when (decision) {
                    is UiPress.Decision.Press -> {
                        injectPress(state, decision.x, decision.y, size, holdMs)
                        log("ui.press stream=$stream pressed expect=$sent hold_ms=$holdMs took_ms=${now() - started}")
                        decision.reply
                    }
                    is UiPress.Decision.Refuse -> {
                        log("ui.press stream=$stream failed=${decision.code} expect=$sent took_ms=${now() - started}")
                        decision.reply
                    }
                }
            } finally {
                uiBusy.set(false)
            }
            sendUiPress(stream, seq, reply)
        }, "ui-press-$stream").start()
    }

    /**
     * `ui.scroll` (docs/PROTOCOL.md "UI tree" item 11, MCP-118): scroll the
     * node the key `k` names in the latest read of the stream's display one
     * page forward or backward, or bring it on screen, as an accessibility
     * action: no touch is injected, so nothing flings and nothing is tapped.
     * The source decides off the reader thread under the one-`ui.*` rule. The
     * log line carries the stream, the action, the outcome and the duration,
     * never the node's text.
     */
    private fun onUiScroll(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val stream = Json.int(obj["stream"]) ?: run {
            sendUiScroll(0, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window to scroll in."))
            return
        }
        val state = synchronized(streams) { streams[stream] }
        if (state == null) {
            sendUiScroll(stream, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window $stream."))
            return
        }
        // A key the phone never issued is `gone` (item 11), and so is a request without one.
        val k = Json.int(obj["k"]) ?: -1
        val action = obj["action"] as? String
        // The action word is one of three, or logged as other: never free text.
        val logged = if (action in UiScroll.ACTIONS) action else "other"
        val source = uiTree as? UiScrollSource
        if (source == null) {
            sendUiScroll(stream, seq, UiTree.failure(UiCodes.FAILED, "This phone cannot scroll by element."))
            return
        }
        if (!uiBusy.compareAndSet(false, true)) {
            sendUiScroll(stream, seq, UiTree.failure(UiCodes.BUSY, "The last accessibility request is still running."))
            return
        }
        val started = now()
        Thread({
            val reply = try {
                val outcome = try {
                    // Item 12: nothing is scrolled on a locked mirror or a secure display.
                    val refusal = uiRefusal(state)
                    if (refusal != null) UiScroll.Outcome.Refused(refusal.code, refusal.sentence)
                    else source.scroll(state.displayId, k, action)
                } catch (t: Throwable) {
                    UiScroll.Outcome.Refused(UiCodes.FAILED, "The element could not be scrolled.")
                }
                when (outcome) {
                    is UiScroll.Outcome.Done -> {
                        if (outcome.performed && state.content != WindowContent.Phone) power.onInput(state.displayId)
                        log("ui.scroll stream=$stream action=$logged moved=${outcome.moved} took_ms=${now() - started}")
                    }
                    is UiScroll.Outcome.Refused ->
                        log("ui.scroll stream=$stream action=$logged failed=${outcome.code} took_ms=${now() - started}")
                }
                UiScroll.reply(outcome)
            } finally {
                uiBusy.set(false)
            }
            sendUiScroll(stream, seq, reply)
        }, "ui-scroll-$stream").start()
    }

    /**
     * TOUCH down at ([x], [y]) display pixels and up after [holdMs], stamped as
     * [handleInput] stamps the Mac's TOUCH frames: one gesture's down time,
     * event times that never go backwards.
     */
    private fun injectPress(state: StreamState, x: Int, y: Int, size: IntSize, holdMs: Long) {
        val nx = if (size.w > 0) x.toFloat() / size.w else 0f
        val ny = if (size.h > 0) y.toFloat() / size.h else 0f
        val down = bumpTime(state)
        state.gestureDownTime = down
        injector.touch(state.displayId, Frames.TOUCH_DOWN, 0, nx, ny, size, down, down)
        if (holdMs > 0) {
            try {
                Thread.sleep(holdMs)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
        val up = maxOf(bumpTime(state), down + maxOf(holdMs, 1L))
        state.lastEventTime = up
        injector.touch(state.displayId, Frames.TOUCH_UP, 0, nx, ny, size, down, up)
        if (state.content != WindowContent.Phone) power.onInput(state.displayId)
    }

    /**
     * `ui.type` (docs/PROTOCOL.md "UI tree" item 10, MCP-109/MCP-110): type
     * into the focused field of the stream's display as KEY events or by
     * setting its text, never through the clipboard. The source finds the
     * field and performs the accessibility actions off the reader thread;
     * keys go through the same injector and timestamps as the Mac's KEY
     * frames, and the reply follows the last key or action. The log line
     * carries the stream, the outcome, `via`, the character count and the
     * duration, never the text.
     */
    private fun onUiType(obj: Map<String, Any?>) {
        val seq = Json.int(obj["seq"])
        val stream = Json.int(obj["stream"]) ?: run {
            sendUiType(0, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window to type in."))
            return
        }
        val state = synchronized(streams) { streams[stream] }
        if (state == null) {
            sendUiType(stream, seq, UiTree.failure(UiCodes.NO_WINDOW, "There is no window $stream."))
            return
        }
        val text = obj["text"] as? String ?: ""
        val characters = text.codePointCount(0, text.length)
        if (characters == 0 || characters > TextEntry.MAX_CHARACTERS) {
            log("ui.type stream=$stream failed=${UiCodes.FAILED} characters=$characters")
            sendUiType(stream, seq, UiTree.failure(
                UiCodes.FAILED, "ui.type takes 1 to ${TextEntry.MAX_CHARACTERS} characters.",
            ))
            return
        }
        val clear = obj["clear"] == true
        val submit = obj["submit"] == true
        val source = uiTree as? UiTypeSource
        if (source == null) {
            sendUiType(stream, seq, UiTree.failure(UiCodes.FAILED, "This phone cannot type into a field."))
            return
        }
        if (!uiBusy.compareAndSet(false, true)) {
            sendUiType(stream, seq, UiTree.failure(UiCodes.BUSY, "The last accessibility request is still running."))
            return
        }
        val keys = object : TextEntry.Keys {
            override fun strokes(text: String): List<KeyStroke>? = injector.keyStrokes(text)
            override fun press(strokes: List<KeyStroke>) = injectStrokes(state, strokes)
        }
        val started = now()
        Thread({
            val reply = try {
                val outcome = try {
                    // Item 12: nothing is typed on a locked mirror or a secure display.
                    val refusal = uiRefusal(state)
                    if (refusal != null) TextEntry.Outcome.Refused(refusal.code, refusal.sentence)
                    else source.type(state.displayId, stream, text, clear, submit, keys)
                } catch (t: Throwable) {
                    TextEntry.Outcome.Refused(UiCodes.FAILED, TextEntry.sentence(UiCodes.FAILED, stream))
                }
                when (outcome) {
                    is TextEntry.Outcome.Typed -> {
                        log("ui.type stream=$stream typed via=${outcome.via} entry=${outcome.entry} characters=$characters took_ms=${now() - started}")
                        linkedMapOf(
                            "ok" to true, "entry" to outcome.entry, "via" to outcome.via, "characters" to characters,
                        )
                    }
                    is TextEntry.Outcome.Refused -> {
                        log("ui.type stream=$stream failed=${outcome.code} characters=$characters took_ms=${now() - started}")
                        UiTree.failure(outcome.code, outcome.sentence)
                    }
                }
            } finally {
                uiBusy.set(false)
            }
            sendUiType(stream, seq, reply)
        }, "ui-type-$stream").start()
    }

    /**
     * `ui.type`'s keys, stamped as [handleInput] stamps the Mac's KEY frames:
     * each down starts its key's down time, event times never go backwards.
     */
    private fun injectStrokes(state: StreamState, strokes: List<KeyStroke>) {
        // The agent's own down times, per key (the key map nests SHIFT around a
        // letter): the stream's keyDownTime belongs to the person's KEY frames
        // on the reader thread, so this thread never writes it.
        val downs = HashMap<Int, Long>()
        for (stroke in strokes) {
            val t = bumpTime(state)
            val downTime = if (stroke.action == Frames.ACTION_DOWN) t.also { downs[stroke.keycode] = t }
                else downs.remove(stroke.keycode) ?: t
            injector.key(state.displayId, stroke.action, stroke.keycode, stroke.metaState, downTime, t)
        }
        if (strokes.isNotEmpty() && state.content != WindowContent.Phone) power.onInput(state.displayId)
    }

    /** One `ui.type` reply: the body, then what every reply carries. */
    private fun sendUiType(stream: Int, seq: Int?, body: Map<String, Any?>) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "ui.type"
        reply["stream"] = stream
        if (seq != null) reply["seq"] = seq
        reply.putAll(body)
        sendJson(reply)
    }

    /** One `ui.scroll` reply: the body, then what every reply carries. */
    private fun sendUiScroll(stream: Int, seq: Int?, body: Map<String, Any?>) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "ui.scroll"
        reply["stream"] = stream
        if (seq != null) reply["seq"] = seq
        reply.putAll(body)
        sendJson(reply)
    }

    /** One `ui.press` reply: the body, then what every reply carries. */
    private fun sendUiPress(stream: Int, seq: Int?, body: Map<String, Any?>) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "ui.press"
        reply["stream"] = stream
        if (seq != null) reply["seq"] = seq
        reply.putAll(body)
        sendJson(reply)
    }

    /** One `ui.settle` reply: the body, then what every reply carries. */
    private fun sendUiSettle(stream: Int, seq: Int?, body: Map<String, Any?>) {
        val reply = LinkedHashMap<String, Any?>()
        reply["t"] = "ui.settle"
        reply["stream"] = stream
        if (seq != null) reply["seq"] = seq
        reply.putAll(body)
        sendJson(reply)
    }

    /** Clamps a JSON number to [min]..[max]; a missing or non-number value is [default]. */
    private fun clamp(value: Any?, min: Long, max: Long, default: Long): Long {
        val n = (value as? Number)?.toLong() ?: return default
        return n.coerceIn(min, max)
    }

    /** After a successful move the phone's own screen shows nothing: go home. */
    private fun goHome() {
        val t = now()
        runCatching {
            injector.key(PHONE_DISPLAY_ID, Frames.ACTION_DOWN, KEYCODE_HOME, 0, t, t)
            injector.key(PHONE_DISPLAY_ID, Frames.ACTION_UP, KEYCODE_HOME, 0, t, t + 1)
        }
    }

    /** A `window.open` / `link.open`: which window it becomes, among every Mac's, then the window. */
    private fun openStream(obj: Map<String, Any?>, stream: Int, content: WindowContent, newInstance: Boolean) {
        val w = Json.int(obj["w"]) ?: 0
        val h = Json.int(obj["h"]) ?: 0
        val dpi = Json.int(obj["dpi"]) ?: 160
        if (w <= 0 || h <= 0) {
            sendError("bad_size", "${obj["t"]} needs w,h", stream)
            return
        }
        if (!WindowCap.counted(content)) {
            createStream(stream, w, h, dpi, content, OpenPlan.Open(newInstance))
            return
        }
        val pkg = when (content) {
            is WindowContent.App -> content.pkg
            is WindowContent.Link -> runCatching { launcher.viewTarget(content.url) }.getOrNull()
            WindowContent.Phone -> null
        }
        val ask = OpenAsk<MacMember>(
            mac = this,
            stream = stream,
            pkg = pkg,
            // Only another Mac's window of the same app asks for a second instance.
            multi = pkg != null && macs != null && launchableApps().any { it.pkg == pkg && it.multi },
            newInstance = newInstance,
            take = Json.bool(obj["take"]) ?: true,
        )
        val macs = macs
        if (macs == null) {
            open(ask, WindowOwners.plan(appWindows(), ask), w, h, dpi, content)
        } else {
            macs.whileOpening(pkg) {
                try {
                    open(ask, macs.plan(ask), w, h, dpi, content)
                } finally {
                    macs.opened(this, stream)
                }
            }
        }
    }

    /** Carries out what the phone decided for an app or link window (WIN-32, WIN-92, WIN-94). */
    private fun open(ask: OpenAsk<MacMember>, plan: OpenPlan<MacMember>, w: Int, h: Int, dpi: Int, content: WindowContent) {
        val stream = ask.stream
        when (plan) {
            // Before a display exists, so a refusal costs the phone nothing.
            OpenPlan.TooMany ->
                sendError("too_many_windows", "the phone runs at most ${WindowCap.MAX_WINDOWS} app windows", stream)
            is OpenPlan.InUse -> {
                log("open: stream=$stream refused, another Mac has the app")
                sendJson(mapOf("t" to "error", "code" to "in_use", "message" to "another Mac has this app",
                    "stream" to stream, "name" to macs?.nameOf(plan.by.mac).orEmpty()))
            }
            is OpenPlan.Open, is OpenPlan.Take -> createStream(stream, w, h, dpi, content, plan)
        }
    }

    /**
     * WIN-92: [from]'s app comes to [displayId]. Its one task is moved as it is;
     * a phone that refuses starts the app there, which moves the task too. True when
     * the task was moved and nothing is left to start.
     */
    private fun takeTask(from: MacWindow<MacMember>, displayId: Int, content: WindowContent): Boolean {
        // A link has to be opened in the app; that brings the app with it.
        if (content !is WindowContent.App || from.taskId <= 0) return false
        val mover = taskMove ?: return false
        arrival.on(TaskArrivalEvent.OwnMove(from.taskId, displayId))
        return runCatching { mover.adopt(from.taskId, displayId) }.getOrDefault(false) ||
            runCatching { mover.move(from.taskId, displayId) }.getOrDefault(false)
    }

    /** The other Mac's window says where its app went, unless the app is in it still. */
    private fun settleTaken(from: MacWindow<MacMember>, moved: Boolean) {
        val gone = moved || runCatching { taskPresence?.hasTask(from.displayId) }.getOrNull() == false
        log("open: app taken from another Mac moved=$moved gone=$gone")
        if (gone) from.mac.movedToMac(from.stream, macName()) else from.mac.leaving(from.stream, false)
    }

    /** Creates the stream's display and starts [content] on it, or takes its app from another Mac. */
    private fun createStream(stream: Int, w: Int, h: Int, dpi: Int, content: WindowContent, plan: OpenPlan<MacMember>) {
        val newInstance = (plan as? OpenPlan.Open)?.newInstance ?: false
        val from = (plan as? OpenPlan.Take)?.from
        if (synchronized(streams) { streams.containsKey(stream) }) {
            display.close(stream)
            gate.forget(stream)
        }
        gate.expect(stream)
        if (content == WindowContent.Phone) {
            val size = runCatching { display.openMirror(stream, w, h, this) }.getOrElse {
                log("phone mirror failed: ${it.message}")
                gate.forget(stream)
                sendError("mirror_unavailable", "this phone can't mirror its screen", stream)
                return
            }
            val state = StreamState(stream, PHONE_DISPLAY, size).also { it.content = content }
            synchronized(streams) { streams[stream] = state }
            gate.announce(stream) {
                sendJson(openedFields(stream, PHONE_DISPLAY, size.w, size.h, taskId = 0))
            }
        } else {
            val displayId = openAppDisplay(stream, w, h, dpi) ?: return
            val state = StreamState(stream, displayId, IntSize(w, h), openedAtMs = now()).also { it.content = content }
            synchronized(streams) { streams[stream] = state }
            // The episode's take-over first: a VD created while the panel's
            // group sleeps starts OFF, and the launch waits for the wake (the
            // 10-30 open: 11 s in the launch, 23 s to the first frame). The
            // keep-alive's own step runs after this returns, beside the launch.
            updatePower()
            // The launch next: `window.opened` names the task it made (WIN-32),
            // and video that arrived before this point waits in the gate.
            // The launch creates a task of the phone's own making: its listener
            // callback must never become a `window.task` (WIN-48).
            val ownPkg = (content as? WindowContent.App)?.pkg
            from?.mac?.leaving(from.stream, true)
            val moved = from != null && takeTask(from, displayId, content)
            if (ownPkg != null) arrival.on(TaskArrivalEvent.OwnLaunchStarted(ownPkg))
            val launched = moved || when (content) {
                is WindowContent.App -> launchOn(displayId, content.pkg, content.activity, newInstance)
                is WindowContent.Link -> viewOn(displayId, content.url, newInstance)
                WindowContent.Phone -> true
            }
            val taskId = if (moved && from != null) from.taskId else awaitTaskId(stream, displayId)
            state.taskId = taskId
            if (ownPkg != null) arrival.on(TaskArrivalEvent.OwnLaunchFinished(ownPkg, taskId))
            openArrival(state)
            gate.announce(stream) { sendJson(openedFields(stream, displayId, w, h, taskId)) }
            if (from != null) settleTaken(from, moved)
            if (!launched) {
                when (content) {
                    is WindowContent.App -> sendError("launch_failed", "could not launch ${content.pkg}", stream)
                    is WindowContent.Link -> sendError("launch_failed", "no app opens this link", stream)
                    WindowContent.Phone -> Unit
                }
            }
        }
        // An app or link stream already told the power policy before its
        // launch; only the mirror decides after its reply (it never wakes).
        if (content == WindowContent.Phone) updatePower()
        refreshStall(stream)
        windowsChanged()
        startStreamWatch()
        used()
        notifyAudioWindowsChanged()
    }

    /**
     * An app window's display (WIN-74). The display layer refuses one that
     * landed in the panel's display group, before anything launches on it:
     * that stream answers `windows_unsupported` and the session goes on.
     */
    private fun openAppDisplay(stream: Int, w: Int, h: Int, dpi: Int): Int? = try {
        display.open(stream, w, h, dpi, this)
    } catch (e: WindowDisplayRefused) {
        log("stream $stream refused: ${WindowDisplayRefused.CODE} route=${e.route.wire} group=${e.groupId}")
        gate.forget(stream)
        sendError(WindowDisplayRefused.CODE, WindowDisplayRefused.MESSAGE, stream)
        null
    }

    /**
     * The debug stall is read at the stream's configure, like the other
     * switches; it is off unless the property is set. The session's writer
     * serves one link, so the last configured gate is the one it follows.
     */
    private fun refreshStall(stream: Int) {
        stall = StreamStrategy.read().stallGate(stream, monoUs() / 1000) { line -> log(line) }
    }

    private fun openedFields(stream: Int, displayId: Int, w: Int, h: Int, taskId: Int): LinkedHashMap<String, Any?> =
        linkedMapOf(
            "t" to "window.opened", "stream" to stream, "displayId" to displayId,
            "w" to w, "h" to h, "taskId" to taskId,
        )

    /** App streams open now, the one being reopened excluded: the cap's count (WIN-32). */
    private fun openAppStreams(excluding: Int): Int = synchronized(streams) {
        streams.values.count { it.stream != excluding && WindowCap.counted(it.content) }
    }

    /**
     * The task the display shows, waited for at most [TASK_WAIT_MS]: the platform
     * creates it inside the launch call, so this normally answers at once. 0 when
     * the phone cannot read its task list. The wait is measured per open: the
     * reader thread pays it and answers no other window meanwhile.
     */
    private fun awaitTaskId(stream: Int, displayId: Int): Int {
        val presence = taskPresence ?: return 0
        val startedMs = System.currentTimeMillis()
        val deadline = startedMs + TASK_WAIT_MS
        var taskId = 0
        while (true) {
            val found = runCatching { presence.taskId(displayId) }.getOrNull()
            if (found != null) {
                taskId = found
                break
            }
            if (System.currentTimeMillis() >= deadline) break
            Thread.sleep(TASK_POLL_MS)
        }
        log("opened stream=$stream task_wait_ms=${System.currentTimeMillis() - startedMs}")
        return taskId
    }

    private fun onWindowResize(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val askedW = Json.int(obj["w"]) ?: 0
        val askedH = Json.int(obj["h"]) ?: 0
        val dpi = Json.int(obj["dpi"]) ?: 160
        // Every resize the phone reads is answered, the ones it cannot apply
        // included: the Mac keeps one request in flight and only sends the value
        // that waited behind it when this arrives. Silence here would swallow
        // every later press and drag of that window.
        val state = requireState(stream)
        if (state == null) {
            sendResizeAck(stream, askedW, askedH, dpi, ResizeOutcome.REFUSED)
            return
        }
        // The Mac's exact size: the stream fits it to the codec's own alignment
        // (ISS-39). A 16 px floor here left the frame up to 15 px short of the
        // window, which the Mac then letterboxed.
        val w = askedW
        val h = askedH
        if (w <= 0 || h <= 0) {
            sendResizeAck(stream, askedW, askedH, dpi, ResizeOutcome.REFUSED)
            return
        }
        state.size = IntSize(w, h)
        val outcome = display.resize(stream, w, h, dpi)
        // A resize rebuilds the encoder and re-reads its switches, the stall included.
        refreshStall(stream)
        // The echo is the request as the Mac sent it, not the size the encoder
        // fitted it to: the Mac matches it against the resize it has in flight.
        sendResizeAck(stream, askedW, askedH, dpi, outcome)
        // The new size means a redraw: make sure the group is awake for it.
        updatePower()
    }

    private fun sendResizeAck(stream: Int, w: Int, h: Int, dpi: Int, outcome: ResizeOutcome) {
        sendJson(mapOf("t" to "window.resize.ack", "stream" to stream,
                       "w" to w, "h" to h, "dpi" to dpi, "outcome" to outcome.wire))
    }

    private fun onWindowClose(obj: Map<String, Any?>, frame: Frame) {
        val stream = streamOf(obj, frame)
        val state = synchronized(streams) { streams.remove(stream) }
        if (state == null) {
            sendError("no_stream", "unknown stream $stream", stream)
            return
        }
        forgetShareTrigger(stream)
        pageWatch(PageWatchEvent.StreamClosed(stream))
        // ISS-40 round 2: one final line for the stream's whole life, before the
        // display forgets its counters (the CBR freeze is diagnosed from it).
        display.totalsLine(stream)?.let { log(it) }
        display.close(stream)
        flushNoFrame(stream)
        streamCodecs.remove(stream)
        queue.takeDeltaStats(stream)
        queue.forget(stream)
        forgetStreamMeters(stream)
        synchronized(suspendApplies) { suspendApplies.remove(stream) }
        val sentAtClose = synchronized(statsLock) {
            sendStats.remove(stream)
            statsSent.remove(stream)
        }
        if (sentAtClose != null && sentAtClose % STATS_SENT_LOG_EVERY != 0) {
            log("stream $stream stats sent=$sentAtClose")
        }
        gate.forget(stream)
        if (windowCount() == 0) stall = null
        arrival.on(TaskArrivalEvent.StreamClosed(stream))
        // The panel follows the session's windows, so it is settled before the
        // reply: a closed window never leaves the Mac on a held panel.
        updatePower()
        sendJson(mapOf("t" to "window.closed", "stream" to stream, "reason" to "requested"))
        stopAudioIfIdle()
        notifyAudioWindowsChanged()
        windowsChanged()
        // WIN-31: the display is gone; a task that outlived it is ended off this
        // thread, after the Mac has the close (never the app: the other windows
        // and the session keep running).
        closeTasks.execute { endClosedTask(state) }
        log("closed stream $stream (display ${state.displayId})")
    }

    /**
     * WIN-31: the closed display's task, when the platform left it behind.
     * `FLAG_DESTROY_CONTENT_ON_REMOVAL` takes the activity with the display but
     * not the task's Recents card, so the decision asks both lists whether the
     * task still exists and removes only one that no other window shows.
     */
    private fun endClosedTask(state: StreamState) {
        val mover = taskMove ?: run {
            // No task manager (a build without the shell service): nothing can
            // be read or removed, and the line says so instead of claiming one.
            logCloseDecision(state, CloseTask.Decision(CloseTask.Action.NONE, CloseTask.Reason.UNREAD))
            return
        }
        val running = runCatching { mover.tasks() }.getOrNull()?.map { it.taskId }?.toSet()
        val recents = runCatching { mover.recentTaskIds() }.getOrNull()
        // Every Mac's windows: closing this one never ends an app another shows (WIN-95).
        val otherTasks = synchronized(streams) {
            streams.values.mapNotNull { it.taskId.takeIf { id -> id > 0 } }.toSet()
        } + macs?.openTasks().orEmpty()
        val decision = CloseTask.judge(
            CloseTask.Facts(
                counted = WindowCap.counted(state.content),
                taskId = state.taskId,
                otherTasks = otherTasks,
                runningNow = running,
                recentsNow = recents,
            ),
        )
        if (decision.action == CloseTask.Action.REMOVE_TASK) {
            runCatching { mover.remove(state.taskId) }
        }
        logCloseDecision(state, decision)
    }

    /** One line per close decision, ids and states only: R-PRIV-1. */
    private fun logCloseDecision(state: StreamState, decision: CloseTask.Decision) {
        val closeState = decision.action
        val closeCode = decision.reason
        log("close: stream=${state.stream} task=${state.taskId} action=$closeState reason=$closeCode")
    }

    private fun onWindowPause(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        if (!state.paused) {
            state.paused = true
            display.pause(state.stream)
            updatePower()
        }
    }

    private fun onWindowResume(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        if (state.paused) {
            state.paused = false
            display.resume(state.stream)
            if (statsOn) {
                statsNextAtMs = now()
                wakeTicker()
            }
            updatePower()
        }
    }

    private fun onWindowKeyframe(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        display.requestKeyframe(state.stream)
    }

    /** Optional runtime quality request; a phone without the knob ignores it. */
    private fun onWindowQuality(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        val bitrate = Json.int(obj["bitrate"])?.takeIf { it > 0 }
        val maxFps = Json.int(obj["maxFps"])?.takeIf { it > 0 }
        if (bitrate == null && maxFps == null) return
        display.setQuality(state.stream, bitrate, maxFps)
    }

    private fun onWindowLaunch(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        val pkg = Json.str(obj["pkg"]) ?: return
        arrival.on(TaskArrivalEvent.OwnLaunchStarted(pkg))
        val launched = launchOn(state.displayId, pkg, Json.str(obj["activity"]), newInstance = false)
        // The id this launch made is the phone's own task, never a report.
        val taskId = awaitTaskId(state.stream, state.displayId)
        arrival.on(TaskArrivalEvent.OwnLaunchFinished(pkg, taskId))
        if (!launched) {
            sendError("launch_failed", "could not launch $pkg", state.stream)
        }
        // The shown app changes: the audio follow decision refreshes once the
        // top-app poll reports the new one (streamWatchLoop notifies).
    }

    private fun onNav(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        when (Json.str(obj["action"])) {
            "back" -> {
                val t = bumpTime(state)
                injector.key(state.displayId, Frames.ACTION_DOWN, KEYCODE_BACK, 0, t, t)
                injector.key(state.displayId, Frames.ACTION_UP, KEYCODE_BACK, 0, t, t + 1)
            }
            "home" -> tapKey(state, KEYCODE_HOME)
            "recents" -> tapKey(state, KEYCODE_APP_SWITCH)
            else -> logOnce("unknown nav action")
        }
    }

    /** Home and Recents only mean something on the phone's own screen. */
    private fun tapKey(state: StreamState, keycode: Int) {
        if (state.content != WindowContent.Phone) return
        val t = bumpTime(state)
        injector.key(state.displayId, Frames.ACTION_DOWN, keycode, 0, t, t)
        injector.key(state.displayId, Frames.ACTION_UP, keycode, 0, t, t + 1)
    }

    // ------------------------------------------------------------------
    // clipboard sync
    // ------------------------------------------------------------------

    /** Local changes after welcome go out as `clip.set`; the text present at welcome does not. */
    private fun startClipboardSync() {
        val port = clipboard ?: return
        clipRegistration = port.listen {
            // A dropped session's teardown can still be on its way here.
            if (isClosed) return@listen
            // The signal is not the clip: read only while the Mac's gate is on,
            // so sharing off never touches the primary clip (ISS-27, SHARE-19).
            if (clipGateState == ClipGate.OFF) return@listen
            // SHARE-36: the person's earlier clip, back after a paste of ours,
            // is no new copy; it may date from when sharing was off (#240).
            if (port.primaryWasPutBack()) return@listen
            val clip = port.getText() ?: return@listen
            if (clip.sensitive) {
                // A password manager's item: the count only, never its text.
                sensitiveClipsSkipped += 1
                log("clipboard: skipped a sensitive clip (${sensitiveClipsSkipped} so far)")
            } else if (clipSync.shouldSend(clip.text)) {
                sendJson(mapOf("t" to "clip.set", "text" to clip.text))
            }
        }
    }

    /**
     * `clip.enable`: the Mac's own "Share clipboard with your phone" setting,
     * the only switch (SHARE-13). Off stops the phone's sends and its applies at
     * once; on starts them again. One-way: the Mac needs no answer.
     */
    private fun onClipEnable(obj: Map<String, Any?>) {
        val on = Json.bool(obj["on"]) ?: run {
            sendError("bad_request", "clip.enable needs a boolean on", 0)
            return
        }
        val next = clipGate(clipGateState, ClipGateEvent.MacSaid(on))
        if (next != clipGateState) log("clip gate: ${clipGateState.name.lowercase()} -> ${next.name.lowercase()}")
        clipGateState = next
    }

    private fun stopClipboardSync() {
        val registration = clipRegistration ?: return
        clipRegistration = null
        runCatching { clipboard?.stop(registration) }
    }

    // ------------------------------------------------------------------
    // notifications + media controls (docs/design/notify.md)
    // ------------------------------------------------------------------

    /**
     * `notify.enable`: the Mac's per-session opt-in, the only person-facing
     * switch (docs/design/notify.md). A missing listener grant is tried once at
     * shell UID; when that fails the phone answers `no_access` and shows the
     * person where to allow it.
     *
     * Every `on:true` is also announced to the app, even a repeat: after a
     * same-session rejoin the Mac asks again and the phone answers with its
     * active set (NOTIFY-1/PATH-6, ISS-5).
     */
    private fun onNotifyEnable(obj: Map<String, Any?>) {
        val on = Json.bool(obj["on"]) ?: run {
            sendError("bad_request", "notify.enable needs a boolean on", 0)
            return
        }
        notifyWanted = on
        if (on && !notifyGranted) {
            notifyGranted = notifyAccess() || notifyGrant()
            if (notifyGranted) log("notify: listener access granted")
        }
        reconcileNotify(announce = on)
    }

    /** Re-evaluates the forwarding gate (also runs when the app reports a grant). */
    fun reconcileNotify(announce: Boolean = false) {
        // A session that has not authenticated gets nothing but the machine; the
        // Mac's `notify.enable` after welcome asks again.
        if (phase != Phase.READY) return
        val gate = notifyGate(notifyWanted && !isClosed, notifyGranted)
        val gateChanged = gate != notifyGateState
        if (gateChanged) {
            log("notify gate: ${notifyGateState.name.lowercase()} -> ${gate.name.lowercase()}")
            notifyGateState = gate
        }
        // A gate change always reaches the app, even when forwarding was false
        // both before and after (no access -> off): the attention item is the
        // app's own state. NO_ACCESS repeats, so a late-attached app still learns.
        // [announce] is the Mac's own enable: it reaches the app even when the
        // gate did not move, so the listener can resend its active set.
        val forward = gate == NotifyGate.FORWARDING
        notifyForwarding = forward
        if (gateChanged || needsNotificationAccessAttention(gate) || (announce && forward)) {
            runCatching { notifyState?.invoke(this, gate, clientId.takeIf { forward && it.isNotEmpty() }) }
        }
        sendJson(notifyStateMessage(gate))
    }

    /**
     * The app's notification listener connected or went away: a later grant
     * turns forwarding on without another Mac toggle.
     */
    override fun listenerAccessChanged(granted: Boolean) {
        if (notifyGranted == granted) return
        notifyGranted = granted
        reconcileNotify()
    }

    /**
     * `notify.open`: a Mac banner click (docs/design/notify.md). The Mac names
     * only the forwarded id and the target; the action itself never crosses the
     * wire. With mirroring off (or a session that is not ready) the message is
     * ignored, like every other notification message.
     */
    private fun onNotifyOpen(obj: Map<String, Any?>, frame: Frame) {
        if (!notifyForwarding) {
            logOnce("notify.open dropped (not forwarding)")
            return
        }
        val id = Json.str(obj["id"])
        if (id == null || id.isEmpty() || id.length > 64 || id.any { !it.isLetterOrDigit() && it !in "-._" }) {
            log("notify.open dropped: id")
            return
        }
        val displayId = when (Json.str(obj["target"])) {
            "phone" -> PHONE_DISPLAY
            "window" -> {
                val state = requireState(streamOf(obj, frame)) ?: return
                state.displayId
            }
            else -> {
                log("notify.open dropped: target")
                return
            }
        }
        val open = notifyOpen ?: run {
            logOnce("notify.open dropped (no consumer)")
            return
        }
        open(id, displayId)
    }

    /**
     * `notify.action`: press one of the actions the phone advertised in
     * `notify.post`. The shell validates the id, the index and the text cap; the
     * app process is the one that knows whether the index is a reply action and
     * logs `notify.action unknown` without the text (docs/design/notify.md).
     */
    private fun onNotifyAction(obj: Map<String, Any?>) {
        if (!notifyForwarding) {
            logOnce("notify.action dropped (not forwarding)")
            return
        }
        val id = validToken(Json.str(obj["id"]), 64) ?: run {
            log("notify.action dropped: id")
            return
        }
        val index = Json.long(obj["i"])?.toInt() ?: run {
            log("notify.action dropped: i")
            return
        }
        if (index < 0 || index > MAX_ACTION_INDEX) {
            log("notify.action dropped: i")
            return
        }
        val text = Json.str(obj["text"])?.takeIf { it.isNotEmpty() }
        if (text != null && text.length > NotifyEvents.MAX_REPLY_CHARS) {
            log("notify.action refused: text cap")
            return
        }
        val action = notifyAction ?: run {
            logOnce("notify.action dropped (no consumer)")
            return
        }
        action(id, index, text)
        log("notify.action id=$id i=$index textLen=${text?.length ?: 0}")
    }

    /** `notify.dismiss`: clear the forwarded notification on the phone. */
    private fun onNotifyDismiss(obj: Map<String, Any?>) {
        if (!notifyForwarding) {
            logOnce("notify.dismiss dropped (not forwarding)")
            return
        }
        val id = validToken(Json.str(obj["id"]), 64) ?: run {
            log("notify.dismiss dropped: id")
            return
        }
        val dismiss = notifyDismiss ?: run {
            logOnce("notify.dismiss dropped (no consumer)")
            return
        }
        dismiss(id)
        log("notify.dismiss id=$id")
    }

    /** `notify.snooze` (NOTIFY-34): the phone takes it away and brings it back itself. */
    private fun onNotifySnooze(obj: Map<String, Any?>) {
        if (!notifyForwarding) {
            logOnce("notify.snooze dropped (not forwarding)")
            return
        }
        val id = validToken(Json.str(obj["id"]), 64) ?: run {
            log("notify.snooze dropped: id")
            return
        }
        val ms = Json.long(obj["ms"])?.takeIf { it in NotifyEvents.MIN_SNOOZE_MS..NotifyEvents.MAX_SNOOZE_MS } ?: run {
            log("notify.snooze dropped: ms")
            return
        }
        val snooze = notifySnooze ?: run {
            logOnce("notify.snooze dropped (no consumer)")
            return
        }
        snooze(id, ms)
        log("notify.snooze id=$id ms=$ms")
    }

    /**
     * `media.command` (docs/design/notify.md, "Media part 2"): a transport
     * control, a seek or a volume level, optionally for one session key. The
     * shell validates what the wire can carry; the app process clamps the
     * position to the track and the level to the session's own maximum and
     * logs the value it used. A command without a key acts on the chosen
     * session, exactly as an older Mac's does.
     */
    private fun onMediaCommand(obj: Map<String, Any?>) {
        val action = Json.str(obj["action"])
        if (action == null || NotifyEvents.validMediaCommand(action) == null) {
            logOnce("media.command dropped (unknown action)")
            return
        }
        val command = LinkedHashMap<String, Any?>()
        command["action"] = action
        validToken(Json.str(obj["key"]), MediaControl.MAX_KEY)?.let { command["key"] = it }
        when (action) {
            "seek" -> {
                val position = Json.long(obj["positionMs"])?.takeIf { it in 0..MediaControl.MAX_POSITION_MS }
                    ?: run {
                        log("media.command dropped: positionMs")
                        return
                    }
                command["positionMs"] = position
            }
            "volume" -> {
                val level = (obj["level"] as? Number)?.toInt()?.takeIf { it in 0..MediaControl.MAX_LEVEL }
                    ?: run {
                        log("media.command dropped: level")
                        return
                    }
                command["level"] = level
            }
        }
        val driver = mediaCommand ?: run {
            logOnce("media.command dropped (no consumer)")
            return
        }
        driver(Json.encode(command))
        log("media.command ${command["action"]} key=${command["key"] ?: "-"}")
    }

    /** `media.choose`: pick the session Now Playing follows; the phone confirms. */
    private fun onMediaChoose(obj: Map<String, Any?>) {
        val key = validToken(Json.str(obj["key"]), MediaControl.MAX_KEY) ?: run {
            log("media.choose dropped: key")
            return
        }
        val choose = mediaChoose ?: run {
            logOnce("media.choose dropped (no consumer)")
            return
        }
        choose(key)
        log("media.choose key=$key")
    }

    /**
     * `phone.ring` (docs/PROTOCOL.md "Ring"): the app process rings for `seconds`
     * (1..30, default 30). The shell never rings itself — it has no UI or audio.
     */
    private fun onPhoneRing(obj: Map<String, Any?>) {
        val ringer = ringer ?: run {
            sendError("unsupported", "phone.ring needs the app process", 0)
            return
        }
        val seconds = ((Json.long(obj["seconds"]) ?: 30L).toInt()).coerceIn(1, 30)
        ringer.start(seconds, macName())
        sendJson(mapOf("t" to "ring.state", "ringing" to true))
    }

    private fun onPhoneRingStop() {
        ringer?.stop() ?: run {
            sendError("unsupported", "phone.ring needs the app process", 0)
            return
        }
        sendJson(mapOf("t" to "ring.state", "ringing" to false))
    }

    /**
     * `phone.dnd` (docs/PROTOCOL.md "Focus and Do Not Disturb"): the one write
     * path is the shell's `cmd notification set_dnd`. The session answers with
     * a fresh `state`, which carries the mode the phone actually reports.
     */
    private fun onPhoneDnd(obj: Map<String, Any?>) {
        val control = zen ?: run {
            sendError("unsupported", "phone.dnd needs the shell service", 0)
            return
        }
        val mode = DndMode.fromWire(Json.str(obj["mode"])) ?: run {
            sendError("bad_request", "phone.dnd needs mode priority, alarms, none or off", 0)
            return
        }
        control.apply(mode)
        // The design's answer is a new `state` even when the mode did not move
        // (the person's own DND is left alone but the Mac still gets the truth).
        val state = (stateTracker.current ?: device.state()).copy(dnd = control.current())
        if (!stateTracker.update(state)) sendState(state)
    }

    /**
     * `phone.ringer` (docs/design/controls.md): one ringer mode, written with
     * the shell's `cmd audio set-ringer-mode`. The answer is a fresh `state`
     * carrying the mode the phone actually reports; nothing else is touched.
     */
    private fun onPhoneRinger(obj: Map<String, Any?>) {
        val control = ringerMode ?: run {
            sendError("unsupported", "phone.ringer needs the shell service", 0)
            return
        }
        val mode = RingerMode.fromWire(Json.str(obj["mode"])) ?: run {
            sendError("bad_request", "phone.ringer needs mode normal, vibrate or silent", 0)
            return
        }
        when (control.apply(mode)) {
            RingerControl.Result.SET, RingerControl.Result.SAME -> {
                val state = (stateTracker.current ?: device.state()).copy(ringer = control.current())
                if (!stateTracker.update(state)) sendState(state)
            }
            RingerControl.Result.REFUSED_DND ->
                sendError("dnd_on", "phone.ringer needs Do Not Disturb off", 0)
            RingerControl.Result.REFUSED ->
                sendError("unavailable", "the phone refused the ringer mode", 0)
            RingerControl.Result.UNREADABLE ->
                sendError("unsupported", "phone.ringer cannot read the ringer mode", 0)
        }
    }

    /**
     * `phone.hotspot` (docs/PROTOCOL.md "Personal Hotspot"): start or stop the
     * phone's own saved hotspot. `hotspot.join` answers a start before the
     * radio moves; the change itself arrives as the next `state`.
     */
    private fun onPhoneHotspot(obj: Map<String, Any?>) {
        val control = hotspot?.takeIf { it.status() != null } ?: run {
            sendError("unsupported", "phone.hotspot is not available on this phone", 0)
            return
        }
        val on = obj["on"] as? Boolean ?: run {
            sendError("bad_request", "phone.hotspot needs on true or false", 0)
            return
        }
        val share = HotspotShare.fromWire(Json.str(obj["share"]))
        if (on && share == null) {
            sendError("bad_request", "phone.hotspot needs share wifi or mobile", 0)
            return
        }
        control.request(on, share, object : HotspotControl.Reply {
            override fun network(network: HotspotNetwork) {
                val message = linkedMapOf<String, Any?>("t" to "hotspot.join", "ssid" to network.ssidHex)
                network.passphrase?.let { message["passphrase"] = it }
                sendJson(message)
            }

            override fun refused() = sendError("hotspot_failed", "the phone did not start its hotspot", 0)

            override fun noInternet() = sendError("hotspot_no_internet", "mobile data does not reach the internet", 0)
        })
    }

    /**
     * `phone.volume` (docs/PROTOCOL.md "Volume"): clamp the level to the
     * stream's maximum, write STREAM_MUSIC with no UI flag, and answer with the
     * state the phone reports afterwards.
     */
    private fun onPhoneVolume(obj: Map<String, Any?>) {
        val control = volume ?: run {
            sendError("unsupported", "phone.volume needs the shell service", 0)
            return
        }
        val level = Json.int(obj["level"]) ?: run {
            sendError("bad_request", "phone.volume needs level", 0)
            return
        }
        if (!control.apply(level)) {
            sendError("unavailable", "the phone refused the volume level", 0)
            return
        }
        val state = (stateTracker.current ?: device.state())
            .copy(volume = control.current(), volumeMax = control.max())
        if (!stateTracker.update(state)) sendState(state)
    }

    /**
     * `phone.wake` (docs/PROTOCOL.md "Phone screen"): wake display 0 once, never
     * unlocking it. The outcome is logged by name; the answer is the state the
     * phone reports afterwards, which carries the `screen` the panel is in.
     */
    private fun onPhoneWake() {
        val result = power.wakeScreen()
        log("phone.wake ${result.wire}")
        // The display changes a moment after the wake; the listener sends the
        // real transition. This answer is the state as it is now.
        val fresh = device.state()
        val state = (stateTracker.current ?: fresh).copy(screen = fresh.screen)
        if (!stateTracker.update(state)) sendState(state)
    }

    /**
     * `phone.panel` (docs/PROTOCOL.md "Phone screen"): the person's Mac asked
     * for the mirrored panel to stay off while the phone window keeps
     * rendering, or for it to come back. It only means something with a phone
     * window open, and the person's power button on the phone always wins.
     */
    private fun onPhonePanel(obj: Map<String, Any?>) {
        val off = obj["off"] as? Boolean ?: run {
            sendError("bad_request", "phone.panel needs off: true|false")
            return
        }
        val ignorePower = obj["ignorePower"] as? Boolean ?: false
        if (!hasPhoneWindow()) {
            sendError("bad_request", "phone.panel needs an open phone window")
            return
        }
        if (!power.setMirrorPanelOff(off, ignorePower)) {
            sendError("unavailable", "this phone can't control its panel")
            return
        }
        log(if (off) "phone.panel off" else "phone.panel on")
        // The hold reports `state.panel` itself, here and whenever it changes
        // on its own; a request that changes nothing sends nothing.
    }

    /** True while a phone window stream is open (paused or not). */
    private fun hasPhoneWindow(): Boolean =
        synchronized(streams) { streams.values.any { it.content == WindowContent.Phone } }

    /**
     * An event pushed by the app-process listener after both gates. Everything is
     * re-validated here: the phone side is not trusted either, and the wire must
     * never carry oversized or malformed values.
     */
    override fun onDeviceEvent(t: String, obj: Map<String, Any?>) {
        if (phase != Phase.READY || !notifyForwarding) return
        when (t) {
            "notify.post" -> deviceNotifyPost(obj)
            "notify.image" -> deviceNotifyImage(obj)
            "notify.remove" -> deviceNotifyRemove(obj)
            "notify.snapshot" -> deviceNotifySnapshot(obj)
            "media.state" -> deviceMedia(obj)
            "media.sessions" -> deviceMediaSessions(obj)
            "media.art" -> deviceMediaArt(obj)
            else -> logOnce("device event '$t' ignored")
        }
    }

    private fun deviceNotifyPost(obj: Map<String, Any?>) {
        val id = validToken(Json.str(obj["id"]), 64) ?: return dropNotifyPost("id")
        // The system package (com.android.shell) or another system package
        // holding this notification is not the person's app; only real
        // application packages are forwarded.
        val pkg = validToken(Json.str(obj["pkg"]), 255) ?: return dropNotifyPost("pkg")
        // The Mac shows a post only when it knows whether Android would alert
        // (NOTIFY-19), so the decision is required, never defaulted.
        val alert = obj["alert"] as? Boolean ?: return dropNotifyPost("alert")
        val title = Json.str(obj["title"])?.takeIf { it.isNotEmpty() && it.length <= NotifyEvents.MAX_CHARS }
        val text = Json.str(obj["text"])?.takeIf { it.isNotEmpty() && it.length <= NotifyEvents.MAX_CHARS }
        if (title == null && text == null) return dropNotifyPost("empty content")
        val whenMs = Json.long(obj["when"])?.takeIf { it > 0 }
        val ongoing = Json.bool(obj["ongoing"]) == true
        val group = validGroup(Json.str(obj["group"]))
        val live = validLive(obj["live"])
        val actions = validActions(obj["actions"])
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "notify.post"
        message["id"] = id
        message["pkg"] = pkg
        // NOTIFY-31: the shell names the app; the app process cannot see one
        // without a launcher icon. Never logged.
        catalog.label(pkg)?.let(NotifyEvents::appName)?.takeIf { it != pkg }?.let { message["app"] = it }
        if (title != null) message["title"] = title
        if (text != null) message["text"] = text
        if (whenMs != null) message["when"] = whenMs
        message["alert"] = alert
        if (ongoing) message["ongoing"] = true
        if (live != null) message["live"] = live
        if (group != null) message["group"] = group
        Json.str(obj["kind"])?.takeIf { it in NotifyEvents.KINDS }?.let { message["kind"] = it }
        if (Json.bool(obj["quiet"]) == true) message["quiet"] = true
        ChatId.parse(obj["chat"])?.let { message["chat"] = it }
        // NOTIFY-33: the id and its name go together or not at all. Never logged.
        val channel = Json.str(obj["channel"])?.takeIf(::isHash)
        val channelName = Json.str(obj["channelName"])?.let(NotifyEvents::appName)
        if (channel != null && channelName != null) {
            message["channel"] = channel
            message["channelName"] = channelName
        }
        if (Json.bool(obj["priority"]) == true) message["priority"] = true
        if (actions.isNotEmpty()) message["actions"] = actions
        sendJson(message)
    }

    /**
     * `group` is the phone's own hash (NOTIFY-20): 8 bytes of SHA-256 printed
     * as lowercase hex, nothing else. Any other shape is dropped — the post
     * itself is still the person's, so only the field goes.
     */
    private fun validGroup(raw: String?): String? {
        if (raw == null) return null
        if (!isHash(raw)) {
            log("notify.post group dropped")
            return null
        }
        return raw
    }

    private fun isHash(raw: String): Boolean =
        raw.length == GROUP_HASH_CHARS && raw.all { it in '0'..'9' || it in 'a'..'f' }

    /**
     * `live` (docs/design/notify.md "Part 2b"): the shape the listener's
     * `liveFor` builds and the Mac's `NotifyLive(json:)` reads. A key the Mac
     * never reads is dropped; a known key with the wrong type or outside its
     * range drops the whole object, because the Mac would otherwise trust a
     * value the phone promised. The log names the key, never its value.
     */
    private fun validLive(raw: Any?): Map<String, Any?>? {
        if (raw == null) return null
        val source = raw as? Map<*, *> ?: return dropLive("shape")
        val live = LinkedHashMap<String, Any?>()
        for ((key, value) in source) {
            when (key) {
                "progress" -> {
                    val progress = (value as? Number)?.toDouble()?.takeIf { it.isFinite() }
                        ?: return dropLive("progress")
                    if (progress !in 0.0..1.0) return dropLive("progress")
                    live["progress"] = progress
                }
                "chip" -> {
                    val chip = (value as? String)?.trim() ?: return dropLive("chip")
                    if (chip.isEmpty() || chip.length > NotifyEvents.MAX_CHIP) return dropLive("chip")
                    live["chip"] = chip
                }
                "chrono" -> {
                    val chrono = (value as? Number)?.toLong() ?: return dropLive("chrono")
                    if (chrono <= 0L) return dropLive("chrono")
                    live["chrono"] = chrono
                }
                "countDown" -> {
                    val countDown = value as? Boolean ?: return dropLive("countDown")
                    if (countDown) live["countDown"] = true
                }
                // The Mac reads no other key; an unknown one is dropped.
                else -> Unit
            }
        }
        // An empty object is still the marker a promoted notification sends.
        return live
    }

    private fun dropLive(key: String): Map<String, Any?>? {
        log("notify.post live dropped: $key")
        return null
    }

    /**
     * `notify.image` (docs/design/notify.md): the picture that follows a post
     * for the same id. Re-checked so the Mac never holds more than the phone
     * promised: the id token, the mime allowlist, the side bounds, the encoded
     * cap and a body that decodes. A refusal names the field, never the bytes.
     */
    private fun deviceNotifyImage(obj: Map<String, Any?>) {
        val id = validToken(Json.str(obj["id"]), 64) ?: return dropNotifyImage("id")
        val mime = Json.str(obj["mime"])?.lowercase()
        if (mime == null || mime !in NOTIFY_IMAGE_MIMES) return dropNotifyImage("mime")
        val width = (obj["w"] as? Number)?.toInt() ?: return dropNotifyImage("w")
        val height = (obj["h"] as? Number)?.toInt() ?: return dropNotifyImage("h")
        if (width !in 1..NotifyImageRules.MAX_SIDE) return dropNotifyImage("w")
        if (height !in 1..NotifyImageRules.MAX_SIDE) return dropNotifyImage("h")
        val data = Json.str(obj["data"]) ?: return dropNotifyImage("data")
        val bytes = runCatching { Base64.getDecoder().decode(data) }.getOrNull()
            ?: return dropNotifyImage("data")
        if (bytes.isEmpty() || bytes.size > NotifyImageRules.MAX_BYTES) return dropNotifyImage("bytes")
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "notify.image"
        message["id"] = id
        message["mime"] = mime
        message["w"] = width
        message["h"] = height
        // Canonical base64, so the Mac's decoder never sees padding or wrapping
        // this side tolerated.
        message["data"] = Base64.getEncoder().encodeToString(bytes)
        sendJson(message)
        log("notify.image id=$id mime=$mime w=$width h=$height size=${bytes.size}")
    }

    private fun dropNotifyImage(why: String) {
        log("notify.image dropped: $why")
    }

    /**
     * Re-validates the `actions` the app process built: an index in the phone's
     * array, a non-empty capped title, at most three, and `reply` only when true.
     * A malformed entry is dropped; the rest still go out.
     */
    private fun validActions(raw: Any?): List<Map<String, Any?>> {
        val list = raw as? List<*> ?: return emptyList()
        val kept = ArrayList<Map<String, Any?>>(NotifyEvents.MAX_ACTIONS)
        for (entry in list) {
            if (kept.size == NotifyEvents.MAX_ACTIONS) break
            val map = entry as? Map<*, *> ?: continue
            val index = (map["i"] as? Number)?.toInt() ?: continue
            if (index < 0 || index > MAX_ACTION_INDEX) continue
            val title = Json.str(map["title"])?.trim()?.take(NotifyEvents.MAX_ACTION_TITLE) ?: continue
            if (title.isEmpty()) continue
            val action = LinkedHashMap<String, Any?>()
            action["i"] = index
            action["title"] = title
            if (Json.bool(map["reply"]) == true) action["reply"] = true
            kept += action
        }
        return kept
    }

    /** Drops a notification event; the reason names a field, never the content. */
    private fun dropNotifyPost(why: String) {
        log("notify.post dropped: $why")
    }

    private fun deviceNotifyRemove(obj: Map<String, Any?>) {
        val id = validToken(Json.str(obj["id"]), 64) ?: run {
            log("notify.remove dropped: id")
            return
        }
        sendJson(mapOf("t" to "notify.remove", "id" to id))
    }

    /**
     * `notify.snapshot` (NOTIFY-1/PATH-6): the ids the phone's active set still
     * holds, after a quiet post for each. Re-validated like every device event:
     * at most [NotifyEvents.MAX_SNAPSHOT_IDS] opaque ids; a malformed one is
     * dropped, the rest still go out.
     */
    private fun deviceNotifySnapshot(obj: Map<String, Any?>) {
        val raw = obj["ids"] as? List<*> ?: run {
            log("notify.snapshot dropped: ids")
            return
        }
        val ids = ArrayList<String>(minOf(raw.size, NotifyEvents.MAX_SNAPSHOT_IDS))
        for (entry in raw) {
            if (ids.size == NotifyEvents.MAX_SNAPSHOT_IDS) break
            val id = validToken(entry as? String, 64) ?: continue
            if (id !in ids) ids += id
        }
        sendJson(mapOf("t" to "notify.snapshot", "ids" to ids))
        log("notify.snapshot ids=${ids.size}")
    }

    private fun deviceMedia(obj: Map<String, Any?>) {
        val playing = Json.bool(obj["playing"]) ?: run {
            log("media.state dropped: playing")
            return
        }
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "media.state"
        message["playing"] = playing
        Json.str(obj["pkg"])?.let { validToken(it, 255) }?.let { message["pkg"] = it }
        validToken(Json.str(obj["key"]), MediaControl.MAX_KEY)?.let { message["key"] = it }
        for (key in listOf("title", "artist", "album")) {
            Json.str(obj[key])?.takeIf { it.isNotEmpty() && it.length <= NotifyEvents.MAX_CHARS }?.let { message[key] = it }
        }
        Json.long(obj["durationMs"])?.takeIf { it in 1..(36L * 24 * 3600 * 1000) }?.let { message["durationMs"] = it }
        Json.long(obj["positionMs"])?.takeIf { it >= 0 }?.let { message["positionMs"] = it }
        if (playing) {
            val rate = (obj["rate"] as? Number)?.toDouble()
                ?: run { log("media.state dropped: rate"); return }
            if (rate !in 0.05..8.0) { log("media.state dropped: rate range"); return }
            message["rate"] = rate
        }
        // "Media part 2" fields: an older Mac ignores them, an older phone
        // never sends them.
        if (Json.bool(obj["canSeek"]) == true) message["canSeek"] = true
        val volumeMax = (obj["volumeMax"] as? Number)?.toInt()?.takeIf { it in 1..MediaControl.MAX_LEVEL }
        if (volumeMax != null) {
            message["volumeMax"] = volumeMax
            (obj["volume"] as? Number)?.toInt()?.coerceIn(0, volumeMax)?.let { message["volume"] = it }
        }
        sendJson(message)
    }

    /**
     * `media.sessions`: the active sessions in the system's order and the chosen
     * key. Keys, packages, app labels and playing flags only — never a title.
     */
    private fun deviceMediaSessions(obj: Map<String, Any?>) {
        val raw = obj["list"] as? List<*> ?: run {
            log("media.sessions dropped: list")
            return
        }
        val list = ArrayList<Map<String, Any?>>(minOf(raw.size, MediaControl.MAX_SESSIONS))
        for (entry in raw) {
            if (list.size == MediaControl.MAX_SESSIONS) break
            val map = entry as? Map<*, *> ?: continue
            val key = validToken(Json.str(map["key"]), MediaControl.MAX_KEY) ?: continue
            val pkg = validToken(Json.str(map["pkg"]), 255) ?: continue
            val app = Json.str(map["app"])?.trim()?.take(MediaControl.MAX_APP)?.takeIf { it.isNotEmpty() } ?: pkg
            val item = LinkedHashMap<String, Any?>()
            item["key"] = key
            item["pkg"] = pkg
            item["app"] = app
            item["playing"] = Json.bool(map["playing"]) == true
            list += item
        }
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "media.sessions"
        message["list"] = list
        validToken(Json.str(obj["chosen"]), MediaControl.MAX_KEY)?.let { message["chosen"] = it }
        sendJson(message)
        log("media.sessions n=${list.size} chosen=${message["chosen"] ?: "-"}")
    }

    /**
     * `media.art`: the chosen session's picture for one key. The Mac takes JPEG
     * up to 512 px and 256 KiB and shows nothing else. No data clears it.
     */
    private fun deviceMediaArt(obj: Map<String, Any?>) {
        val key = validToken(Json.str(obj["key"]), MediaControl.MAX_KEY) ?: run {
            log("media.art dropped: key")
            return
        }
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "media.art"
        message["key"] = key
        val data = Json.str(obj["data"])
        if (!data.isNullOrEmpty()) {
            if (Json.str(obj["mime"]) != "image/jpeg") return dropMediaArt("mime")
            val width = (obj["w"] as? Number)?.toInt() ?: return dropMediaArt("w")
            val height = (obj["h"] as? Number)?.toInt() ?: return dropMediaArt("h")
            if (width !in 1..MediaArtRules.MAX_SIDE || height !in 1..MediaArtRules.MAX_SIDE) {
                return dropMediaArt("size")
            }
            // The MIME decoder skips characters outside the alphabet, as the
            // platform's Base64.DEFAULT did (MediaArtBase64Test pins the parity).
            val bytes = runCatching { Base64.getMimeDecoder().decode(data) }
                .getOrNull() ?: return dropMediaArt("data")
            if (bytes.isEmpty() || bytes.size > MediaArtRules.MAX_BYTES) return dropMediaArt("bytes")
            message["mime"] = "image/jpeg"
            message["w"] = width
            message["h"] = height
            message["data"] = data
        }
        sendJson(message)
        log("media.art key=$key bytes=${data?.length ?: 0}")
    }

    private fun dropMediaArt(why: String) {
        log("media.art dropped: $why")
    }

    private fun validToken(v: String?, maxLength: Int): String? {
        if (v == null || v.isEmpty() || v.length > maxLength) return null
        return if (v.all { it.isLetterOrDigit() || it in "._-" }) v else null
    }

    private fun onClipSet(obj: Map<String, Any?>) {
        val port = clipboard ?: return
        val text = Json.str(obj["text"]) ?: return
        // Off is off in both directions: the Mac's own setting says so, and its
        // text does not land here either (SHARE-13).
        if (clipGateState == ClipGate.OFF) {
            log("clip.set ignored (clipboard sync is off)")
            return
        }
        if (!clipSync.accept(text)) {
            log("clip.set ignored (empty or over ${ClipSync.MAX_BYTES} bytes)")
            return
        }
        port.setText(text)
    }

    private fun onApkInstall(obj: Map<String, Any?>) {
        val installer = apk ?: run {
            sendJson(mapOf("t" to "apk.result", "id" to obj["id"], "ok" to false, "code" to "failed",
                "message" to "this phone can't install apps"))
            return
        }
        installer.begin(obj)
    }

    // ------------------------------------------------------------------
    // file drops (docs/design/dragdrop.md)
    // ------------------------------------------------------------------

    private fun onDropStart(obj: Map<String, Any?>) {
        val receiver = drop ?: run {
            sendJson(mapOf("t" to "drop.result", "id" to obj["id"], "ok" to false,
                "code" to "failed", "message" to "this phone can't receive files"))
            return
        }
        receiver.begin(obj)
    }

    // ------------------------------------------------------------------
    // read-only phone files (docs/design/files.md)
    // ------------------------------------------------------------------

    /** A request id: u32, never 0; anything else is ignored (no reply to match). */
    private fun fsId(obj: Map<String, Any?>): Long? {
        val id = (obj["id"] as? Number)?.toLong() ?: return null
        return if (id in 1..0xFFFF_FFFFL) id else null
    }

    /** An fs failure: the ordinary `error` frame, carrying the request id. */
    private fun fsError(id: Long, failure: FsFailure) {
        log("fs: id=$id ${failure.code}")
        sendJson(mapOf("t" to "error", "code" to failure.code,
            "message" to (failure.message ?: ""), "id" to id))
    }

    private fun onFsList(obj: Map<String, Any?>) {
        val id = fsId(obj) ?: return
        val view = files ?: return fsError(id, FsPaths.denied("files are not served"))
        try {
            val page = view.list(Json.str(obj["path"]), Json.str(obj["page"]))
            val reply = mutableMapOf<String, Any?>(
                "t" to "fs.items",
                "id" to id,
                "page" to page.next,
                "items" to page.items.map { it.toJson() },
            )
            // The last page carries the folder's digest, so a complete listing
            // refreshes the Mac's record (FILES-35).
            page.digest?.let { reply["digest"] = it }
            sendJson(reply)
            log("fs: list id=$id ${page.items.size} items, next=${page.next != null}")
        } catch (e: FsFailure) {
            fsError(id, e)
        } catch (e: Exception) {
            // A reply always carries its id, even when the filesystem throws
            // something the path rules do not name.
            log("fs: list id=$id failed: ${e.javaClass.simpleName}")
            fsError(id, FsFailure("internal", "the listing failed"))
        }
    }

    /**
     * `fs.digest` (FILES-35): one reply for at most 64 folders. A path that is
     * not a folder answers `not_found`; a path the shape rules refuse fails the
     * whole request, so the Mac never mistakes a refusal for a deleted folder.
     */
    private fun onFsDigest(obj: Map<String, Any?>) {
        val id = fsId(obj) ?: return
        val view = files ?: return fsError(id, FsPaths.denied("files are not served"))
        val requested = obj["paths"] as? List<*>
            ?: return fsError(id, FsPaths.denied("bad paths"))
        if (requested.size > FsView.MAX_DIGEST_PATHS || requested.any { it !is String }) {
            return fsError(id, FsPaths.denied("bad paths"))
        }
        val digests = LinkedHashMap<String, Any?>()
        try {
            for (path in requested) {
                val key = path as String
                digests[key] = try {
                    view.digest(key)
                } catch (e: FsFailure) {
                    if (e.code == "fs_not_found" || e.code == "fs_not_a_dir") "not_found" else throw e
                }
            }
        } catch (e: FsFailure) {
            return fsError(id, e)
        } catch (e: Exception) {
            log("fs: digest id=$id failed: ${e.javaClass.simpleName}")
            return fsError(id, FsFailure("internal", "the digest failed"))
        }
        sendJson(mapOf("t" to "fs.digest", "id" to id, "digests" to digests))
        log("fs: digest id=$id ${digests.size} folders")
    }

    private fun onFsRead(obj: Map<String, Any?>) {
        val reader = fsReader
        if (reader == null) {
            fsId(obj)?.let { fsError(it, FsPaths.denied("files are not served")) }
            return
        }
        reader.begin(obj)
    }

    private fun onFsThumb(obj: Map<String, Any?>) {
        val thumbs = fsThumbnailer
        if (thumbs == null) {
            fsId(obj)?.let { fsError(it, FsPaths.denied("files are not served")) }
            return
        }
        thumbs.begin(obj)
    }

    private fun onFsStat(obj: Map<String, Any?>) {
        val id = fsId(obj) ?: return
        val view = files ?: return fsError(id, FsPaths.denied("files are not served"))
        try {
            sendJson(mapOf("t" to "fs.item", "id" to id, "item" to view.stat(Json.str(obj["path"])).toJson()))
            log("fs: stat id=$id")
        } catch (e: FsFailure) {
            fsError(id, e)
        } catch (e: Exception) {
            log("fs: stat id=$id failed: ${e.javaClass.simpleName}")
            fsError(id, FsFailure("internal", "the stat failed"))
        }
    }

    /** A write-op refusal or result: `fs.result`, always carrying its id. */
    private fun fsResult(id: Long, item: FsItem?, failure: FsFailure? = null) {
        if (failure != null) {
            log("fs: id=$id ${failure.code}")
            sendJson(mapOf("t" to "fs.result", "id" to id, "ok" to false,
                "code" to failure.code, "message" to (failure.message ?: "")))
            return
        }
        sendJson(mapOf("t" to "fs.result", "id" to id, "ok" to true,
            "item" to item?.toJson(), "etag" to item?.etag))
    }

    /** The common shape of move/delete/mkdir/setAttrs: one op, one result. */
    private fun fsMutation(obj: Map<String, Any?>, op: (FsMutations) -> FsItem?) {
        val id = FsMutations.id(obj) ?: return
        val ops = fsOps ?: return fsResult(id, null, FsPaths.denied("files are not served"))
        try {
            fsResult(id, op(ops))
        } catch (e: FsFailure) {
            fsResult(id, null, e)
        } catch (e: Exception) {
            log("fs: mutation $id failed: ${e.javaClass.simpleName}")
            fsResult(id, null, FsFailure("internal", "the operation failed"))
        }
    }

    /**
     * SHARE-37: a file of the phone goes to an app or a chat from where it is,
     * as a drop from the Mac would. The copy and the start are slow: off the reader.
     */
    private fun onFsShare(obj: Map<String, Any?>) {
        val id = fsId(obj) ?: return
        val view = files ?: return fsResult(id, null, FsPaths.denied("files are not served"))
        val landing = dropLanding ?: return fsResult(id, null, FsPaths.denied("this phone can't share files"))
        offReader {
            try {
                val share = FsShare.parse(obj)
                val file = share.find(view.paths)
                val shortcut = share.chat?.let {
                    // Refused, not sent to the app's own list: the person named one chat.
                    runCatching { shortcutOf(share.target, share.way, it) }.getOrNull()
                        ?: throw FsFailure("chat_gone", "that chat is no longer on the phone")
                }
                val display = dropDisplay(dropWindows(), share.target)
                    ?: throw FsFailure("no_window", "the app has no window")
                // Before the start: the target's task can be listed first (ISS-51).
                noteShareTrigger(share.target)
                if (!landing.offer(file, share.mime, share.target, share.way, shortcut, display)) {
                    throw FsFailure("failed", "the share did not start")
                }
                log("fs: share id=$id chat=${shortcut != null}")
                fsResult(id, null)
            } catch (e: FsFailure) {
                fsResult(id, null, e)
            } catch (e: Exception) {
                log("fs: share id=$id failed: ${e.javaClass.simpleName}")
                fsResult(id, null, FsFailure("internal", "the share failed"))
            }
        }
    }

    /** The app's own id of a chat, read afresh: one that left the list must be refused. */
    private fun shortcutOf(pkg: String?, way: String?, chat: String?): String? =
        shareChats?.of(pkg, "*/*")?.firstOrNull { it.id == chat && it.way == way }?.shortcut

    private fun onFsMove(obj: Map<String, Any?>) = fsMutation(obj) { ops ->
        ops.move(Json.str(obj["from"]), Json.str(obj["to"]), Json.str(obj["etag"]))
    }

    private fun onFsDelete(obj: Map<String, Any?>) = fsMutation(obj) { ops ->
        ops.delete(Json.str(obj["path"]), Json.bool(obj["recursive"]) ?: false,
            Json.str(obj["etag"]))
        null
    }

    private fun onFsMkdir(obj: Map<String, Any?>) = fsMutation(obj) { ops ->
        ops.mkdir(Json.str(obj["path"]))
    }

    private fun onFsSetAttrs(obj: Map<String, Any?>) = fsMutation(obj) { ops ->
        ops.setAttrs(Json.str(obj["path"]), FsMutations.mtime(obj))
    }

    /**
     * `fs.watch` / `fs.unwatch` (docs/design/files.md §5): the Mac's open
     * folders, nothing more. The reply is the usual `fs.result`; the paths are
     * never logged.
     */
    private fun onFsWatch(obj: Map<String, Any?>, on: Boolean) {
        val id = fsId(obj) ?: return
        val watcher = fsWatcher
            ?: return fsResult(id, null, FsPaths.denied("files are not served"))
        val list = obj["paths"] as? List<*>
            ?: return fsResult(id, null, FsPaths.denied("bad paths"))
        val requested = list.map { it as? String }
        try {
            if (on) watcher.watch(requested) else watcher.unwatch(requested)
            log("fs: watch ${if (on) "on" else "off"} ${list.size} folders")
            fsResult(id, null)
        } catch (e: FsFailure) {
            fsResult(id, null, e)
        } catch (e: Exception) {
            log("fs: watch failed: ${e.javaClass.simpleName}")
            fsResult(id, null, FsFailure("internal", "the watch failed"))
        }
    }

    // ------------------------------------------------------------------
    // clipboard images (docs/design/dragdrop.md)
    // ------------------------------------------------------------------

    private fun onClipImageStart(obj: Map<String, Any?>) {
        // A person's own ⌘V is explicit, like a drop: it bypasses the sync
        // switch (SHARE-16). The switch governs only the background sync.
        val paste = obj["paste"] == true
        if (clipGateState == ClipGate.OFF && !paste) return
        val id = (obj["id"] as? Number)?.toInt() ?: return
        pastedImage = id.takeIf { paste }
        val size = (obj["size"] as? Number)?.toLong() ?: -1L
        clipImageReceiver.begin(id, Json.str(obj["mime"]), size)
    }

    private fun onClipImageEnd(obj: Map<String, Any?>) {
        val id = (obj["id"] as? Number)?.toInt() ?: return
        val size = (obj["size"] as? Number)?.toLong() ?: -1L
        clipImageReceiver.end(id, size, Json.str(obj["sha256"]))
    }

    private fun onClipImageAbort(obj: Map<String, Any?>) {
        ((obj["id"] as? Number)?.toInt())?.let(clipImageReceiver::abort)
    }

    /** The last image that is on the clipboard only to be pasted here (SHARE-16): nobody copied it. */
    @Volatile private var pastedImage: Int? = null

    /** A copy from this Mac is a new copy for the others (SHARE-38). */
    private fun imageLanded(id: Int, image: ClipImage) {
        if (id != pastedImage) macs?.imageCopied(this, image)
    }

    /**
     * Paste from Phone (SHARE-21, docs/PROTOCOL.md "Paste from Phone"): one read
     * on the person's own command, answered once with `clip.pull.result`. It
     * never asks or changes the gate, so a person who keeps the background sync
     * off still pulls one item; the read runs off the reader thread (an image
     * is up to 8 MiB through a content URI), one at a time. The log names the
     * seq, the kind and a size: never the text, never the bytes (SHARE-12).
     */
    private fun onClipPull(obj: Map<String, Any?>) {
        val request = ClipPullRequest.parse(obj) ?: run {
            sendError("bad_request", "clip.pull needs a positive seq")
            return
        }
        if (!clipPullBusy.compareAndSet(false, true)) {
            log("clip pull ${request.seq}: unavailable (a pull is running)")
            sendJson(mapOf("t" to "clip.pull.result", "seq" to request.seq, "kind" to ClipPullKinds.UNAVAILABLE))
            return
        }
        Thread({
            try {
                answerClipPull(request)
            } finally {
                clipPullBusy.set(false)
            }
        }, "contigua-clippull").apply { isDaemon = true }.start()
    }

    private fun answerClipPull(request: ClipPullRequest) {
        val answer = runCatching { clipPullRead(request, clipboard, clipImages) }
            .getOrElse {
                log("clip pull ${request.seq}: read failed: ${failureClasses(it)}")
                ClipPullAnswer.Refused(ClipPullKinds.UNAVAILABLE)
            }
        when (answer) {
            is ClipPullAnswer.Text -> {
                log("clip pull ${request.seq}: text (${answer.text.toByteArray(Charsets.UTF_8).size} bytes)")
                sendJson(mapOf("t" to "clip.pull.result", "seq" to request.seq, "kind" to ClipPullKinds.TEXT,
                    "text" to answer.text))
            }
            is ClipPullAnswer.Image -> {
                log("clip pull ${request.seq}: image (${answer.image.bytes.size} bytes)")
                if (!clipImageSender.sendPulled(request.seq, answer.image)) {
                    log("clip pull ${request.seq}: the image did not go out")
                }
            }
            is ClipPullAnswer.Refused -> {
                if (answer.kind == ClipPullKinds.SENSITIVE) sensitiveClipsSkipped++
                log("clip pull ${request.seq}: ${answer.kind}")
                sendJson(mapOf("t" to "clip.pull.result", "seq" to request.seq, "kind" to answer.kind))
            }
        }
    }

    /**
     * A one-second poll of the clipboard for images: the text listener pushes text
     * changes, but an image item gives no callback at shell UID, and the phone's
     * clipboard needs no sub-second latency anyway.
     */
    private fun startClipImagePoll() {
        if (clipImagePoll != null) return
        val thread = Thread({ clipImageLoop() }, "contigua-clippoll").also {
            it.isDaemon = true
            it.start()
        }
        clipImagePoll = thread
    }

    private fun stopClipImagePoll() {
        val thread = clipImagePoll ?: return
        clipImagePoll = null
        runCatching { thread.interrupt() }
    }

    private fun clipImageLoop() {
        while (!isClosed && clipImagePoll === Thread.currentThread()) {
            val port = clipImages
            if (port != null && clipGateState == ClipGate.ON) {
                val image = runCatching { port.readImage() }.getOrNull()
                if (image != null && clipImageSync.shouldSend(image) &&
                    !clipImageSender.send(image)) {
                    // The session died under the image; the poll ends with the thread.
                    return
                }
            }
            try {
                Thread.sleep(CLIP_IMAGE_POLL_MS)
            } catch (e: InterruptedException) {
                return
            }
        }
    }

    private fun onText(obj: Map<String, Any?>, frame: Frame) {
        val state = requireState(streamOf(obj, frame)) ?: return
        val text = Json.str(obj["text"]) ?: return
        injector.text(state.displayId, text)
    }

    private fun handleInput(frame: Frame) {
        when (frame.type) {
            Frames.TYPE_TOUCH -> {
                val p = Frames.decodeTouch(frame.payload)
                val state = requireState(frame.stream) ?: return
                val size = display.size(state.stream)
                val t = bumpTime(state)
                val downTime = if (p.action == Frames.TOUCH_DOWN) t else state.gestureDownTime
                if (p.action == Frames.TOUCH_DOWN) {
                    state.gestureDownTime = t
                    used()
                }
                injector.touch(state.displayId, p.action, p.pointerId, p.nx, p.ny, size, downTime, t)
                if (state.content != WindowContent.Phone) power.onInput(state.displayId)
            }
            Frames.TYPE_SCROLL -> {
                val p = Frames.decodeScroll(frame.payload)
                val state = requireState(frame.stream) ?: return
                used()
                injector.scroll(state.displayId, p.nx, p.ny, p.hscroll, p.vscroll, display.size(state.stream))
                if (state.content != WindowContent.Phone) power.onInput(state.displayId)
            }
            Frames.TYPE_HOVER -> {
                val p = Frames.decodeHover(frame.payload)
                val state = requireState(frame.stream) ?: return
                val size = display.size(state.stream)
                if (p.action == Frames.HOVER_MOVE) {
                    queueHoverMove(PendingHover(state.displayId, p.nx, p.ny, size))
                } else {
                    // Enter/exit run on the same thread as the moves, and the
                    // reader waits for them: an exit is injected before the
                    // TOUCH DOWN that follows it.
                    injectHoverNow(state.displayId, p.action, p.nx, p.ny, size)
                }
            }
            Frames.TYPE_APK_DATA -> apk?.data(frame.stream.toLong() and 0xFFFF_FFFFL, frame.payload)
            Frames.TYPE_DROP_DATA -> drop?.data(frame.stream.toLong() and 0xFFFF_FFFFL, frame.payload)
            Frames.TYPE_FS_DATA -> fsWriter?.data(frame.stream.toLong() and 0xFFFF_FFFFL, frame.payload)
            Frames.TYPE_CLIP_DATA -> clipImageReceiver.data(frame.stream, frame.payload)
            Frames.TYPE_KEY -> {
                val p = Frames.decodeKey(frame.payload)
                val state = requireState(frame.stream) ?: return
                val t = bumpTime(state)
                val downTime = if (p.action == Frames.ACTION_DOWN) t else state.keyDownTime
                if (p.action == Frames.ACTION_DOWN) {
                    state.keyDownTime = t
                    used()
                }
                // ISS-51: the Mac's paste key is what makes an app start its
                // share screen; the arrival it causes is this window's.
                if (p.action == Frames.ACTION_DOWN && p.keycode == KEYCODE_PASTE) {
                    noteShareTrigger(frame.stream)
                }
                injector.key(state.displayId, p.action, p.keycode, p.metaState, downTime, t)
                if (state.content != WindowContent.Phone) power.onInput(state.displayId)
            }
            else -> logOnce("unknown frame type 0x${frame.type.toString(16)}")
        }
    }

    /**
     * Keeps only the newest hover move: while one is being injected, a later
     * one replaces the pending point instead of queueing behind it.
     */
    private fun queueHoverMove(move: PendingHover) {
        synchronized(hoverLock) {
            hoverPending = move
            if (hoverDraining) return
            hoverDraining = true
        }
        hoverExecutor.execute {
            while (true) {
                val next = synchronized(hoverLock) {
                    val pending = hoverPending
                    hoverPending = null
                    if (pending == null) hoverDraining = false
                    pending
                } ?: return@execute
                injector.hover(next.displayId, Frames.HOVER_MOVE, next.nx, next.ny, next.size)
            }
        }
    }

    /**
     * Enter/exit go through the hover thread too, and the reader waits for
     * them, so they cannot be overtaken by a move or by the touch that follows
     * an exit. A stale pending move is dropped first.
     */
    private fun injectHoverNow(displayId: Int, action: Int, nx: Float, ny: Float, size: IntSize) {
        synchronized(hoverLock) { hoverPending = null }
        val task = hoverExecutor.submit {
            injector.hover(displayId, action, nx, ny, size)
        }
        runCatching { task.get(100, TimeUnit.MILLISECONDS) }
    }

    /** Monotonic, strictly increasing event time; keeps a fresh downTime per gesture. */
    /** The reader and the ui-type thread both stamp events: one at a time. */
    private fun bumpTime(state: StreamState): Long = synchronized(state) {
        val t = maxOf(now(), state.lastEventTime + 1)
        state.lastEventTime = t
        t
    }

    // ------------------------------------------------------------------
    // video sink
    // ------------------------------------------------------------------

    override fun onConfig(stream: Int, codec: Int, w: Int, h: Int, csd: ByteArray, content: IntRect) {
        // The picture's rect goes ahead of the config on the same lane: the Mac
        // crops each frame of this config to it.
        streamCodecs[stream] = VideoCodec.values().firstOrNull { it.wire == codec } ?: VideoCodec.Avc
        val rect = """{"t":"window.content","stream":$stream,"x":${content.x},"y":${content.y},"w":${content.w},"h":${content.h}}"""
        val payload = Frames.encodeVideoConfig(VideoConfigPayload(codec, w, h, csd))
        gate.config(stream, rect, Frames.encode(Frames.TYPE_VIDEO_CONFIG, stream, payload))
    }

    override fun onFrame(stream: Int, ptsUs: Long, key: Boolean, data: ByteArray) {
        val payload = Frames.encodeVideoFrame(VideoFramePayload(ptsUs, key, data))
        gate.frame(stream, ptsUs, key, Frames.encode(Frames.TYPE_VIDEO_FRAME, stream, payload))
    }

    /**
     * `window.still` (PHONE-21): the stream is live but its encoder has produced
     * nothing for a second. The Mac counts it as a picture heartbeat, never as a
     * first frame.
     */
    override fun onStill(stream: Int) {
        sendJson(mapOf("t" to "window.still", "stream" to stream))
    }

    /**
     * WIN-66: the phone-side record. The app keeps the newest 20 in its private
     * storage (one line per episode, updated when it ends), and the next stats
     * message for the stream carries the episode once.
     */
    override fun onNoFrame(stream: Int, episode: NoFrameEpisode) {
        callback.onNoFrameEpisode(episode.episode, Json.encode(episode.wire()))
        synchronized(statsLock) {
            noFramePending.getOrPut(stream) { ArrayDeque() }.addLast(episode)
        }
    }

    /** WIN-66: a task on the stream's display, or `unknown` when it cannot be read. */
    override fun noFrameTask(stream: Int): NoFrameTask {
        if (taskPresence == null) return NoFrameTask.Unknown
        val taskId = synchronized(streams) { streams[stream]?.taskId } ?: return NoFrameTask.Unknown
        return if (taskId > 0) NoFrameTask.Launched else NoFrameTask.None
    }

    // ------------------------------------------------------------------
    // audio sink (device-wide, stream 0)
    // ------------------------------------------------------------------

    override fun onAudioConfig(codec: Int, sampleRate: Int, channels: Int, frameMs: Int, setup: ByteArray) {
        val payload = Frames.encodeAudioConfig(AudioConfigPayload(codec, sampleRate, channels, frameMs, setup))
        val bytes = Frames.encode(Frames.TYPE_AUDIO_CONFIG, 0, payload)
        lastAudioConfig = bytes
        queue.enqueueControl(0, bytes)
        sendJson(mapOf("t" to "audio.state", "on" to true, "codec" to codec))
    }

    override fun onAudioFrame(ptsUs: Long, data: ByteArray) {
        val payload = Frames.encodeAudioFrame(AudioFramePayload(ptsUs, data))
        queue.enqueueAudio(Frames.encode(Frames.TYPE_AUDIO_FRAME, 0, payload), monoUs())
        if (audioStatsNextAtMs == 0L) {
            audioStatsNextAtMs = now() + AUDIO_STATS_INTERVAL_MS
            wakeTicker()
        }
    }

    /**
     * MEDIA-21: the Mac's audio wish, from `audio.start` until `audio.stop`
     * (its codecs), or null. Two states on the phone's side: not wanted, and
     * wanted. While wanted, the capture runs whenever a window is open; the
     * power rule stops it with the last window and the next window starts it
     * again. The Mac may send `audio.start` a moment before its `window.open`.
     */
    private var audioWanted: List<Int>? = null
    private val audioLock = Any()

    private fun onAudioStart(obj: Map<String, Any?>) {
        val codecs = (obj["codecs"] as? List<*>)?.mapNotNull {
            when (it) {
                is Number -> it.toInt()
                is String -> it.toIntOrNull()
                else -> null
            }
        }?.filter { it == Frames.CODEC_OPUS || it == Frames.CODEC_AAC } ?: emptyList()
        synchronized(audioLock) {
            if (audioWanted == null) log("audio: off --start--> wanted")
            audioWanted = codecs.ifEmpty { listOf(Frames.CODEC_OPUS, Frames.CODEC_AAC) }
        }
        startWantedAudio()
    }

    /** Starts the capture when the Mac wants audio, a window is open and it is not running. */
    private fun startWantedAudio() {
        val capture = audioCapture ?: return
        synchronized(audioLock) {
            val codecs = audioWanted ?: return
            if (capture.isRunning) return
            if (windowCount() == 0) {
                log("audio: wanted, waiting for a window")
                return
            }
            runCatching {
                capture.start(sink = this, preferredCodecs = codecs, windows = ::captureWindows)
            }.onFailure { log("audio start failed: ${it.message}") }
        }
    }

    private fun onAudioStop() {
        synchronized(audioLock) {
            if (audioWanted != null) log("audio: wanted --stop--> off")
            audioWanted = null
        }
        runCatching { audioCapture?.stop() }
        lastAudioConfig = null
        queue.clearAudio()
        tickAudioStats(now(), final = true)
        sendJson(mapOf("t" to "audio.state", "on" to false, "codec" to 0))
    }

    /**
     * R4's field log: one line every 5 s while audio runs, from the existing
     * ticker. p50/p95/max are enqueue → last byte at the socket; dropped is the
     * realtime budget's own count.
     */
    private fun tickAudioStats(at: Long, final: Boolean = false) {
        if (audioStatsNextAtMs == 0L && !final) return
        if (!final && at < audioStatsNextAtMs) return
        audioWait.dropped(queue.takeAudioDropped())
        log(audioWait.snapshot().line())
        audioStatsNextAtMs = if (final) 0L else at + AUDIO_STATS_INTERVAL_MS
        if (!final) wakeTicker()
    }

    /** Power rule: no windows left means no audio capture. */
    private fun stopAudioIfIdle() {
        if (windowCount() == 0 && (audioCapture?.isRunning == true)) {
            runCatching { audioCapture?.stop() }
            queue.clearAudio()
        }
    }

    // ------------------------------------------------------------------
    // audio follows the windows (docs/design/audio.md)
    // ------------------------------------------------------------------

    /**
     * One [CaptureWindow] per open window, the input to the follow decision:
     * phone-mode windows mean all audio, links fall back until Android picked
     * their app, our own launcher on top of a window is [CaptureWindow.Silent].
     */
    internal fun captureWindows(): List<CaptureWindow> = synchronized(streams) {
        streams.values.map { s ->
            when (val content = s.content) {
                WindowContent.Phone -> CaptureWindow.Phone
                is WindowContent.App -> attribute(s, content.pkg)
                is WindowContent.Link -> attribute(s, s.lastTitle?.pkg ?: "")
                else -> CaptureWindow.Silent
            }
        }
    }

    private fun attribute(s: StreamState, contentPkg: String): CaptureWindow {
        // A window the user re-launched (window.launch) shows the top app once
        // the polygon arrives; the content package is the launch default.
        val pkg = when {
            contentPkg.isNotEmpty() && s.lastTitle?.pkg == null -> contentPkg
            s.lastTitle?.pkg?.isNotEmpty() == true -> s.lastTitle!!.pkg
            else -> contentPkg
        }
        if (pkg == OWN_PACKAGE || pkg.isEmpty()) {
            return if (s.content is WindowContent.Link && pkg.isEmpty()) {
                CaptureWindow.Unresolved("link app not selected yet")
            } else {
                CaptureWindow.Silent
            }
        }
        return CaptureWindow.App(pkg)
    }

    /** Notifies the capture that the open windows changed (uid set / mode). */
    private fun notifyAudioWindowsChanged() {
        audioCapture?.let { runCatching { it.onWindowsChanged(this) } }
        // A window the Mac's audio wish was waiting for (MEDIA-21).
        startWantedAudio()
    }

    private fun onDeltaDrop(stream: Int) {
        val measured = goodput.rateBps(stream, monoUs())
        val encoded = queue.encoderBps(stream)
        log("stream $stream backpressure: dropping deltas, requesting keyframe" +
            (measured?.let { " (measured ${"%.1f".format(it / 1_000_000.0)} Mbps)" } ?: "") +
            (encoded?.let { " (encoder ${"%.1f".format(it / 1_000_000.0)} Mbps)" } ?: ""))
        runCatching { display.requestKeyframeAfterDrop(stream) }
        runCatching { display.onBackpressure(stream, measured, encoded) }
    }

    /**
     * Q1: apply the queue's current state, never an edge. Callbacks arrive on
     * the encoder, writer and session threads; the per-stream lock serialises
     * them and the state is read under the queue lock inside it, so whichever
     * apply runs last applies the latest state.
     */
    private fun applyEncoderSuspend(stream: Int) {
        if (stream <= 0) return
        val applyLock = synchronized(suspendApplies) { suspendApplies.getOrPut(stream) { Any() } }
        val suspended = synchronized(applyLock) {
            val nowSuspended = queue.isSuspended(stream)
            runCatching { display.setEncoderSuspend(stream, nowSuspended) }
            nowSuspended
        }
        // The ticker owns the timeout; an idle keepalive must not be the next wake.
        if (suspended) wakeTicker()
    }

    /** Q1: the suspend policy passed its budget; lower the bitrate, no keyframe. */
    private fun onQueueOverflow(stream: Int) {
        log("stream $stream backpressure: queue over budget, lowering bitrate")
        runCatching {
            display.onBackpressure(stream, goodput.rateBps(stream, monoUs()), queue.encoderBps(stream))
        }
    }

    /**
     * `stream.stats {on}` (session-wide): while on, each unpaused streaming
     * window sends one message every 2 s. Off (or a new session) sends none.
     */
    private fun onStreamStats(obj: Map<String, Any?>) {
        val on = Json.bool(obj["on"]) ?: return
        if (on == statsOn) return
        statsOn = on
        display.setStatsEnabled(on)
        if (on) {
            // X0: the resend deltas start from this window, not the last one.
            tcpCounters.restart()
            statsNextAtMs = now()
            wakeTicker()
        } else {
            val finals = synchronized(statsLock) {
                val out = statsSent.filterValues { it % STATS_SENT_LOG_EVERY != 0 }
                sendStats.clear()
                statsSent.clear()
                out
            }
            for ((stream, sent) in finals) log("stream $stream stats sent=$sent")
        }
        log("stream stats ${if (on) "on" else "off"}")
    }

    /** The 2 s tick behind `stream.stats`; the path ticker carries the deadline. */
    private fun tickStats() {
        if (!statsOn) return
        val at = now()
        if (at < statsNextAtMs) return
        statsNextAtMs = at + STATS_INTERVAL_MS
        val states = synchronized(streams) { streams.values.toList() }
        var tcp: TCPCounterSample? = null
        var tcpRead = false
        for (state in states) {
            // A paused window sends nothing (the Mac has no picture to count).
            if (state.paused) continue
            // One system-wide reading per tick; several streams of one session
            // share it (the counters are not per socket).
            if (!tcpRead) {
                tcp = tcpCounters.note(ProcNetCounters.sample())
                tcpRead = true
            }
            val encoder = display.statsSnapshot(state.stream, monoUs(), reset = true) ?: continue
            val deltas = queue.takeDeltaStats(state.stream)
            val send = synchronized(statsLock) {
                sendStats.getOrPut(state.stream) { SendStats() }
                    .snapshot(deltas.dropped, deltas.episodes, deltas.gapMs)
            }
            val message = StreamStatsWire.message(
                state.stream, STATS_INTERVAL_MS, encoder, send, tcp,
                noFrame = takeNoFrame(state.stream),
            )
            sendJson(message, state.stream)
            // One closed-token line per tenth message (and the final count at
            // off or close): the field log that says how many the phone sent.
            val sent = synchronized(statsLock) {
                val n = (statsSent[state.stream] ?: 0) + 1
                statsSent[state.stream] = n
                n
            }
            if (sent % STATS_SENT_LOG_EVERY == 0) log("stream ${state.stream} stats sent=$sent")
        }
    }

    /** WIN-66: the next episode state for a stream's stats message, if it has one. */
    private fun takeNoFrame(stream: Int): NoFrameEpisode? = synchronized(statsLock) {
        val queue = noFramePending[stream] ?: return null
        val next = queue.pollFirst()
        if (queue.isEmpty()) noFramePending.remove(stream)
        next
    }

    /**
     * WIN-66: a stream that closes before its next 2 s message gets one final
     * stats message carrying the ended episode; with stats off the ring and
     * the field log are the record.
     */
    private fun flushNoFrame(stream: Int) {
        if (!statsOn) {
            synchronized(statsLock) { noFramePending.remove(stream) }
            return
        }
        while (true) {
            val episode = takeNoFrame(stream) ?: return
            val codec = streamCodecs[stream] ?: VideoCodec.Avc
            sendJson(StreamStatsWire.episodeMessage(stream, codec, STATS_INTERVAL_MS, episode), stream)
        }
    }

    // ------------------------------------------------------------------
    // outbound helpers
    // ------------------------------------------------------------------

    private fun sendJson(obj: Map<String, Any?>, stream: Int = 0) {
        // One choke point: before `welcome` a session may say only what the
        // handshake and pairing machine own. Post-welcome state (a notify
        // toggle, the panel, the device state) reached a half-open session and
        // the rig read `notify.state` where it expected `pair.reveal`; a peer
        // that has not authenticated must see nothing else. The type only in
        // the log, never a payload.
        val t = obj["t"] as? String ?: ""
        val bytes = Frames.encodeJson(stream, Json.encode(obj))
        if (phase != Phase.READY) {
            if (t !in PRE_READY_TYPES) {
                logOnce("dropped before ready: $t")
                return
            }
            // The handshake and pairing frames are bare: no session seq space
            // exists before `welcome` (PATH-2).
            hub.sendOn(firstPathId, bytes)
            return
        }
        queue.enqueueJson(bytes)
    }

    private fun sendError(code: String, message: String, stream: Int = 0) {
        sendJson(mapOf("t" to "error", "code" to code, "message" to message, "stream" to stream))
    }

    private fun rejectProtocol(why: String) {
        log("protocol error: $why")
        sendError("protocol", why)
        apply(SessionTeardown.Event.Stop)
    }

    // ------------------------------------------------------------------
    // state watch
    // ------------------------------------------------------------------

    private fun startStateWatch() {
        if (stateHandle != null) return
        val handle = runCatching { device.subscribeState { stateTracker.update(it) } }.getOrNull()
        if (handle == null) {
            // No push source on this platform: the protocol still wants one
            // state right after welcome, but there are no updates to poll for.
            runCatching { device.state() }.getOrNull()?.let(stateTracker::update)
            return
        }
        stateHandle = handle
        // A mode the person changes on the phone reaches the Mac through the
        // same state stream. The observer (or poll) lives while the session is up.
        dndHandle = runCatching {
            zen?.start { mode ->
                val current = stateTracker.current
                if (current != null) stateTracker.update(current.copy(dnd = mode))
            }
        }.getOrNull()
        ringerHandle = runCatching {
            ringerMode?.start { mode ->
                val current = stateTracker.current
                if (current != null) stateTracker.update(current.copy(ringer = mode))
            }
        }.getOrNull()
        volumeHandle = runCatching {
            volume?.start { level, max ->
                val current = stateTracker.current
                if (current != null) {
                    stateTracker.update(current.copy(volume = level, volumeMax = max))
                }
            }
        }.getOrNull()
        hotspotHandle = runCatching {
            hotspot?.takeIf { it.status() != null }?.start { status ->
                val current = stateTracker.current
                if (current != null) stateTracker.update(current.copy(hotspot = status))
            }
        }.getOrNull()
    }

    private fun stopStateWatch() {
        dndHandle?.let { runCatching { it.close() } }
        dndHandle = null
        ringerHandle?.let { runCatching { it.close() } }
        ringerHandle = null
        volumeHandle?.let { runCatching { it.close() } }
        volumeHandle = null
        hotspotHandle?.let { runCatching { it.close() } }
        hotspotHandle = null
        val handle = stateHandle ?: return
        stateHandle = null
        runCatching { handle.close() }
    }

    // ------------------------------------------------------------------
    // titles + app-exit watch
    // ------------------------------------------------------------------

    private fun startStreamWatch() {
        if (titleObserver == null && taskPresence == null && secureProbe == null) return
        if (watchThread != null) return
        watchThread = Thread({ streamWatchLoop() }, "contigua-watch").also { it.start() }
    }

    /**
     * Polls the top task on each display (phone-mode `window.title`, an app
     * stream's task label) and, at most every [exitPollIntervalMs], whether an
     * app window's display still has a task. It performs no query at all while
     * there are no streams (the task list is only polled while ≥1 stream is open
     * and unpaused).
     */
    private fun streamWatchLoop() {
        var lastExitCheck = 0L
        var lastSecureCheck = 0L
        while (!isClosed) {
            val snapshot = synchronized(streams) { streams.values.toList() }
            // A held label's due time: the loop comes back for it instead of
            // waiting its whole second (WIN-28's "the last value always goes out").
            var wakeAtMs = 0L
            // The mirror's secure surface is only worth reading while a phone
            // window can show it, and at most once a second (the protocol says
            // state is sent on change, not on a poll tick).
            if (secureProbe != null && snapshot.none { it.content == WindowContent.Phone }) {
                if (stateTracker.current?.secure == true) stateTracker.onSecureChanged(false)
            }
            if (snapshot.isNotEmpty()) {
                val unpaused = snapshot.filter { !it.paused }
                if (secureProbe != null && snapshot.any { it.content == WindowContent.Phone }) {
                    val nowMs = System.currentTimeMillis()
                    if (nowMs - lastSecureCheck >= SECURE_POLL_MS) {
                        lastSecureCheck = nowMs
                        pollSecure()
                    }
                }

                titleObserver?.let { observer ->
                    var titlesChanged = false
                    val nowMs = System.currentTimeMillis()
                    for (s in unpaused) {
                        val top = runCatching { observer.topTask(s.displayId) }.getOrNull() ?: continue
                        // WIN-89: another app's task on top of an app window is
                        // not the window's app: it never takes the stream's task
                        // or its title; it leaves for a window of its own.
                        if (foreignOnTop(s, top)) continue
                        val previous = s.lastTitle
                        val changed = top != previous
                        // #443 (WIN-84): a Custom Tab on top of the app's task.
                        // The browser check asks the package manager, so it runs
                        // only when a package changed.
                        val browser = if (previous != null && previous.pkg == top.pkg && previous.topPkg == top.topPkg) {
                            s.browser
                        } else {
                            isBrowserTask(top.pkg, top.topPkg)
                        }
                        val browserChanged = browser != s.browser
                        s.browser = browser
                        // WIN-91: another app's screen inside this app's own task.
                        val over = if (previous != null && previous.pkg == top.pkg && previous.topPkg == top.topPkg) {
                            s.over
                        } else {
                            appOnTop(top)
                        }
                        val overChanged = over != s.over
                        s.over = over
                        // SHARE-26: a browser came on top of a streamed app or link window.
                        if (browserChanged && browser == true && s.content !is WindowContent.Phone && s.content != null) {
                            pageWatch(PageWatchEvent.Poke(PageTarget.Stream(s.stream)))
                        }
                        // The app on top, not its label: a browser's tab title is
                        // the throttled case, its package is not (WIN-3, WIN-28),
                        // and nor is a browser coming on top or leaving (WIN-84).
                        val appChanged = previous == null || previous.pkg != top.pkg || previous.label != top.label ||
                            browserChanged || overChanged
                        if (changed) {
                            s.lastTitle = top
                            titlesChanged = true
                        }
                        if (top.taskId > 0 && s.taskId != top.taskId) {
                            s.taskId = top.taskId
                            arrival.on(TaskArrivalEvent.StreamTask(s.stream, top.taskId))
                        }
                        when (s.content) {
                            is WindowContent.App, is WindowContent.Link -> {
                                val due = tickAppTitle(s, top, appChanged, nowMs)
                                if (due > 0 && (wakeAtMs == 0L || due < wakeAtMs)) wakeAtMs = due
                            }
                            else -> if (changed) {
                                // The phone's own screen: today's message, at once.
                                sendJson(mapOf("t" to "window.title", "stream" to s.stream, "label" to top.label, "pkg" to top.pkg))
                            }
                        }
                    }
                    // A window's top app changed: the audio follow plan does
                    // too (e.g. a link's app just resolved, or window.launch
                    // switched the shown app).
                    if (titlesChanged) notifyAudioWindowsChanged()
                }

                if (taskPresence != null && unpaused.isNotEmpty()) {
                    val nowMs = System.currentTimeMillis()
                    if (nowMs - lastExitCheck >= exitPollIntervalMs) {
                        lastExitCheck = nowMs
                        checkAppExit(unpaused)
                    }
                }
            }

            val wakeMs = if (wakeAtMs == 0L) 1_000L else (wakeAtMs - System.currentTimeMillis()).coerceIn(20L, 1_000L)
            synchronized(pairLock) { if (!isClosed) runCatching { pairLock.wait(wakeMs) } }
        }
    }

    /**
     * One tick of an app or link stream's `window.title` (WIN-3, WIN-28). Every
     * message carries the display's `label` and `pkg`; `title` is the task's own
     * label, the app's while the phone describes none.
     *
     * A new app on top goes out at once (the Mac's link and handoff windows take
     * their package from it) and its title counts as the second's send; a change
     * to the title alone waits the machine's second. Returns the time a held
     * label is due, or 0 when nothing waits.
     */
    private fun tickAppTitle(s: StreamState, top: TopTask, appChanged: Boolean, nowMs: Long): Long {
        val title = top.taskLabel ?: top.label
        var state = s.title
        val events = if (appChanged) {
            listOf(TaskLabelThrottle.Event.Immediate(title, nowMs))
        } else {
            listOf(TaskLabelThrottle.Event.Label(title, nowMs), TaskLabelThrottle.Event.Wake(nowMs))
        }
        val actions = ArrayList<TaskLabelThrottle.Action>(2)
        for (event in events) {
            val step = TaskLabelThrottle.transition(state, event)
            state = step.state
            actions.addAll(step.actions)
        }
        s.title = state
        var due = 0L
        for (action in actions) {
            when (action) {
                is TaskLabelThrottle.Action.Send -> {
                    sendJson(
                        buildMap<String, Any?> {
                            put("t", "window.title")
                            put("stream", s.stream)
                            put("label", top.label)
                            put("pkg", top.pkg)
                            put("title", action.label)
                            put("browser", s.browser)
                            s.over?.let { put("over", it) }
                        },
                    )
                    // R-PRIV-1: a label is phone content — its length, never it.
                    log("window.title stream=${s.stream} task=${s.taskId} len=${action.label.length}")
                }
                is TaskLabelThrottle.Action.Wake -> due = action.atMs
            }
        }
        return due
    }

    /**
     * The name of the app whose screen is on top of [top]'s own task: a file
     * picker, a payment, a browser tab. It has to give its answer back to the
     * app below, so it can't have a window of its own (WIN-91). The system's
     * dialogs are nobody's, by the rule that keeps them where they are (WIN-89).
     */
    private fun appOnTop(top: TopTask): String? {
        val pkg = top.topPkg ?: return null
        if (!splitEligible(top.pkg, pkg)) return null
        return launchableApps().firstOrNull { it.pkg == pkg }?.label
    }

    private fun checkAppExit(candidates: List<StreamState>) {
        val presence = taskPresence ?: return
        val previous = HashMap<Int, Boolean>()
        val current = HashMap<Int, Boolean>()
        for (s in candidates) {
            // The phone mirror shows display 0 and never auto-closes.
            if (s.content == null || s.content == WindowContent.Phone || s.leaving) continue
            val hasTask = runCatching { presence.hasTask(s.displayId) }.getOrNull() ?: continue
            previous[s.stream] = s.hadTask
            current[s.stream] = hasTask
            s.hadTask = hasTask
        }
        for (stream in AppExit.exited(previous, current)) {
            dispatchArrival(arrival.on(TaskArrivalEvent.DisplayEmpty(stream, now())))
        }
    }

    /** The window's app is gone, or on another Mac's window by some way of its own (WIN-92). */
    private fun closeAppExited(stream: Int) {
        val mac = synchronized(streams) { streams[stream] }?.let(::otherMacOf)
        if (mac != null) movedToMac(stream, mac) else closePhoneClosed(stream, "app_exited")
    }

    /** The other Mac whose window [state]'s task is in now, by name. */
    private fun otherMacOf(state: StreamState): String? {
        val macs = macs ?: return null
        if (state.taskId <= 0) return null
        val task = runCatching { taskMove?.tasks() }.getOrNull()?.firstOrNull { it.taskId == state.taskId }
        val displayId = task?.displayId?.takeIf { it > PHONE_DISPLAY } ?: return null
        return macs.macOnDisplay(displayId, except = this)
    }

    private fun closeMovedToPhone(stream: Int) = closePhoneClosed(stream, "moved_to_phone")

    /**
     * The phone ended a stream by itself: `app_exited` for a task that is gone,
     * `moved_to_phone` for the person opening it on the phone's screen (WIN-49).
     * The task is never removed here: the person's phone task must survive.
     */
    private fun closePhoneClosed(stream: Int, reason: String, mac: String? = null) {
        val state = synchronized(streams) { streams.remove(stream) } ?: return
        forgetShareTrigger(stream)
        pageWatch(PageWatchEvent.StreamClosed(stream))
        display.close(stream)
        streamCodecs.remove(stream)
        gate.forget(stream)
        forgetStreamMeters(stream)
        arrival.on(TaskArrivalEvent.StreamClosed(stream))
        val message = linkedMapOf<String, Any?>("t" to "window.closed", "stream" to stream, "reason" to reason)
        if (mac != null) message["name"] = mac
        sendJson(message)
        updatePower()
        stopAudioIfIdle()
        notifyAudioWindowsChanged()
        windowsChanged()
        log("closed stream $stream: $reason (display ${state.displayId})")
    }

    // ------------------------------------------------------------------
    // task arrival (WIN-44, WIN-48, WIN-49)
    // ------------------------------------------------------------------

    private fun openArrival(state: StreamState) {
        val content = state.content ?: return
        val pkg = when (content) {
            is WindowContent.App -> content.pkg
            is WindowContent.Link -> ""
            WindowContent.Phone -> return
        }
        dispatchArrival(arrival.on(
            TaskArrivalEvent.StreamOpened(state.stream, state.displayId, pkg, state.taskId),
        ))
    }

    private fun onTaskStackEvent(event: TaskStackEvent) {
        if (event is TaskStackEvent.Created) scheduleShareArrivalCheck(event.taskId)
        val mapped = when (event) {
            is TaskStackEvent.Created -> TaskArrivalEvent.Created(event.taskId, event.pkg, now())
            is TaskStackEvent.DisplayChanged -> TaskArrivalEvent.DisplayChanged(event.taskId, event.displayId, now())
            is TaskStackEvent.Removed -> TaskArrivalEvent.Removed(event.taskId)
            // SHARE-26 & WIN-89: page watch hears every move to front; cross-app
            // arrival hears moves onto a streamed app display.
            is TaskStackEvent.MovedToFront -> {
                pokePageWatch(event.taskId, event.displayId)
                TaskArrivalEvent.MovedToFront(event.taskId, event.displayId, event.pkg, now())
            }
            // SHARE-26: the page watch's own callbacks; the arrival rules never see them.
            is TaskStackEvent.DescriptionChanged -> return pokePageWatch(event.taskId, event.displayId)
            TaskStackEvent.StackChanged -> return pageWatch(PageWatchEvent.Poke(PageTarget.Phone))
        }
        dispatchArrival(arrival.on(mapped))
    }

    // ------------------------------------------------------------------
    // passive page watch (SHARE-26)
    // ------------------------------------------------------------------

    /**
     * A task callback's target: the streamed window whose display or task it
     * names, else the phone's own screen when it names display 0 or no
     * display at all (the read then checks what is in front). A task on some
     * other display is none of ours.
     */
    private fun pokePageWatch(taskId: Int, displayId: Int) {
        if (!pageWatchOn) return
        val stream = synchronized(streams) {
            streams.values.firstOrNull { state ->
                (displayId > PHONE_DISPLAY && state.displayId == displayId) ||
                    (displayId < 0 && taskId > 0 && state.taskId == taskId)
            }
        }
        val target = when {
            stream != null && stream.content != WindowContent.Phone && stream.displayId != PHONE_DISPLAY ->
                PageTarget.Stream(stream.stream)
            stream != null || displayId <= PHONE_DISPLAY -> PageTarget.Phone
            else -> return
        }
        pageWatch(PageWatchEvent.Poke(target))
    }

    private fun pageWatchDevice(state: DeviceState) {
        pageWatch(PageWatchEvent.DeviceChanged(unlocked = !state.locked, screenOn = state.screen == ScreenState.ON))
    }

    /** Hands [event] to the watch's thread; nothing once the session ended. */
    private fun pageWatch(event: PageWatchEvent) {
        if (!pageWatchOn) return
        runCatching { pageWatchExecutor.execute { stepPageWatch(event) } }
    }

    /** The watch's thread only. */
    private fun stepPageWatch(event: PageWatchEvent) {
        if (!pageWatchOn) return
        val step = PageWatch.transition(pageWatchState, event, pageWatchDebounceMs)
        pageWatchState = step.state
        for (action in step.actions) {
            when (action) {
                is PageWatchAction.Arm -> runCatching {
                    pageWatchExecutor.schedule(
                        { stepPageWatch(PageWatchEvent.TimerFired(action.target, action.timer)) },
                        action.delayMs, TimeUnit.MILLISECONDS,
                    )
                }
                is PageWatchAction.Read -> {
                    val outcome = readPassivePage(action.target)
                    // Enqueue behind events that arrived during the read (switch off,
                    // lock, stream close, another poke) so PageWatch can drop or queue.
                    pageWatch(PageWatchEvent.ReadDone(action.target, outcome))
                }
                is PageWatchAction.Push -> sendPageSeen(action)
            }
        }
    }

    /**
     * One passive read. The same guard, task choice, browser test, assist
     * read and URL check as `page.front` (SHARE-23, SHARE-25), and the same
     * reader: an explicit `page.front` still running answers [PageReadOutcome.Busy]
     * and this read waits; this read never holds [pageBusy], so it never makes
     * the person's own read `busy`.
     */
    private fun readPassivePage(target: PageTarget): PageReadOutcome {
        val probe = pageProbe ?: return PageReadOutcome.Nothing
        val started = now()
        val outcome = try {
            when (target) {
                PageTarget.Phone -> readPassivePhone(probe)
                is PageTarget.Stream -> readPassiveStream(target.stream, probe)
            }
        } catch (t: Throwable) {
            if (t is VirtualMachineError) throw t
            PageReadOutcome.Nothing
        }
        if (outcome is PageReadOutcome.Seen) {
            val stream = (target as? PageTarget.Stream)?.stream ?: -1
            log("page.watch stream=$stream ok=true ms=${now() - started} len=${outcome.url.length}")
        }
        return outcome
    }

    private fun readPassivePhone(probe: PageProbe): PageReadOutcome {
        val known = stateTracker.current
        val decision = PageFrontGuard.decide(
            stream = null,
            displayId = null,
            isMirrorDisplay = false,
            probeAvailable = taskMove != null,
            busy = pageBusy.get(),
            display0Allowed = pageReading.isOn,
            locked = known?.locked,
            screenOn = known?.screen?.let { it == ScreenState.ON },
        )
        if (decision is PageDecision.Refuse) {
            return if (decision.code == PageCodes.BUSY) PageReadOutcome.Busy else PageReadOutcome.Nothing
        }
        val read = readPhoneScreen(probe)
        val url = read.url ?: return PageReadOutcome.Nothing
        return PageReadOutcome.Seen(url, read.title)
    }

    private fun readPassiveStream(stream: Int, probe: PageProbe): PageReadOutcome {
        val state = synchronized(streams) { streams[stream] } ?: return PageReadOutcome.Nothing
        if (state.content == WindowContent.Phone || state.displayId == PHONE_DISPLAY) return PageReadOutcome.Nothing
        val decision = PageFrontGuard.decide(
            stream = stream,
            displayId = state.displayId,
            isMirrorDisplay = false,
            probeAvailable = true,
            busy = pageBusy.get(),
        )
        if (decision is PageDecision.Refuse) {
            return if (decision.code == PageCodes.BUSY) PageReadOutcome.Busy else PageReadOutcome.Nothing
        }
        // Only a browser's page, or a browser's Custom Tab on the app's task (#443).
        val top = runCatching { titleObserver?.topTask(state.displayId) }.getOrNull()
        val browser = if (top != null) isBrowserTask(top.pkg, top.topPkg) else state.browser == true
        if (!browser) return PageReadOutcome.Nothing
        val taskId = state.taskId.takeIf { it > 0 } ?: top?.taskId?.takeIf { it > 0 }
        val found = probe.readPage(state.displayId, taskId) as? PageProbeResult.Found ?: return PageReadOutcome.Nothing
        val url = PageUrl.accept(found.url, found.exact) ?: return PageReadOutcome.Nothing
        val raw = taskId?.let { id -> runCatching { taskPresence?.taskLabel(id) }.getOrNull() } ?: top?.taskLabel
        return PageReadOutcome.Seen(url, PageTitle.normalize(raw, top?.label))
    }

    /** `{"t":"page.seen","url":…,"title"?,"stream"?}`; a stream closed meanwhile sends nothing. */
    private fun sendPageSeen(push: PageWatchAction.Push) {
        if (!isReady) return
        val message = LinkedHashMap<String, Any?>()
        message["t"] = "page.seen"
        message["url"] = push.url
        if (push.title != null) message["title"] = push.title
        val target = push.target
        if (target is PageTarget.Stream) {
            if (synchronized(streams) { streams[target.stream] } == null) return
            message["stream"] = target.stream
        }
        sendJson(message)
    }

    // ------------------------------------------------------------------
    // cross-app windows (WIN-89)
    // ------------------------------------------------------------------

    /** The phone's launchable apps, read once when no `apps` went out yet; a push replaces it. */
    @Volatile private var launchableFallback: List<AppEntry>? = null

    private fun launchableApps(): List<AppEntry> {
        appsSent?.let { return it }
        launchableFallback?.let { return it }
        val list = runCatching { catalog.list() }.getOrNull() ?: return emptyList()
        launchableFallback = list
        return list
    }

    private fun splitEligible(hostPkg: String, pkg: String?, home: Boolean = false, systemUi: Boolean = false): Boolean =
        CrossAppSplit.eligible(
            pkg = pkg,
            hostPkg = hostPkg,
            launchable = launchableApps().mapTo(HashSet()) { it.pkg },
            ownPkg = OWN_PACKAGE,
            home = home,
            systemUi = systemUi,
        )

    private fun hostPkgOf(s: StreamState): String? = when (val c = s.content) {
        is WindowContent.App -> c.pkg
        is WindowContent.Link -> s.resolvedLinkPkg
        else -> null
    }

    /**
     * The title poll's half of WIN-89. True while the display's top task is
     * another launchable app's and still inside the adoption grace: the
     * machine hears of it, and the stream keeps its own task and title. Past
     * [TaskArrivalMachine.ADOPT_GRACE_MS] (at the cap, offline, or refused),
     * returns false so the window's title, audio follow and Continue on Phone
     * match what it is actually showing. A link window settles on its resolved
     * app once [LINK_SETTLE_MS] passes after open so initial URL redirects stay
     * intact while later cross-app taps split like an app window.
     */
    private fun foreignOnTop(s: StreamState, top: TopTask): Boolean {
        if (top.taskId <= 0 || s.displayId <= PHONE_DISPLAY) return false
        val nowMs = now()
        if (s.content is WindowContent.Link && s.resolvedLinkPkg == null) {
            if (nowMs - s.openedAtMs >= LINK_SETTLE_MS &&
                top.pkg.isNotEmpty() &&
                top.pkg != OWN_PACKAGE &&
                launchableApps().any { it.pkg == top.pkg }
            ) {
                s.resolvedLinkPkg = top.pkg
                arrival.on(TaskArrivalEvent.StreamResolved(s.stream, top.pkg, top.taskId))
            }
            return false
        }
        val hostPkg = hostPkgOf(s) ?: return false
        if (top.taskId == s.taskId) {
            arrival.on(TaskArrivalEvent.StreamOnTop(s.displayId, nowMs))
            return false
        }
        if (top.pkg.isEmpty() || top.pkg == hostPkg) return false
        if (!splitEligible(hostPkg, top.pkg)) return false
        dispatchArrival(arrival.on(TaskArrivalEvent.ForeignTask(s.displayId, top.taskId, top.pkg, true, nowMs)))
        return arrival.holdsForeignTop(s.displayId, top.taskId, nowMs)
    }

    /**
     * WIN-89: where task [taskId] is and which app it is. A task the list
     * does not show yet is read again every [CrossAppSplit.RETRY_MS], a few
     * times; a task on a streamed app display is judged and handed to the
     * machine, and any other location resolves a deferred same-app report.
     */
    private fun probeTask(taskId: Int, reads: Int = 0, startMs: Long = now()) {
        val mover = taskMove
        if (mover == null) {
            dispatchArrival(arrival.on(TaskArrivalEvent.TaskLocation(taskId, PHONE_DISPLAY, null, now())))
            return
        }
        val task = runCatching { mover.tasks() }.getOrNull()?.firstOrNull { it.taskId == taskId }
        when (val step = CrossAppSplit.afterRead(reads + 1, task != null)) {
            is CrossAppSplit.Step.Retry -> runCatching {
                shareArrivalScheduler.schedule({ probeTask(taskId, reads + 1, startMs) }, step.ms, TimeUnit.MILLISECONDS)
            }
            CrossAppSplit.Step.GiveUp -> {
                log("cross-app: task=$taskId not listed reads=${reads + 1} after_ms=${now() - startMs}")
                dispatchArrival(arrival.on(TaskArrivalEvent.TaskLocation(taskId, PHONE_DISPLAY, null, now())))
            }
            CrossAppSplit.Step.Judge -> {
                val listed = task ?: return
                val pkg = listed.appPkg
                if (listed.displayId <= PHONE_DISPLAY) {
                    dispatchArrival(arrival.on(TaskArrivalEvent.TaskLocation(taskId, listed.displayId, pkg.ifEmpty { null }, now())))
                    return
                }
                val host = synchronized(streams) {
                    streams.values.firstOrNull { it.displayId == listed.displayId && hostPkgOf(it) != null }
                }
                val hostPkg = host?.let(::hostPkgOf)
                if (hostPkg == null || pkg.isEmpty() || pkg == hostPkg) {
                    dispatchArrival(arrival.on(TaskArrivalEvent.TaskLocation(taskId, listed.displayId, pkg.ifEmpty { null }, now())))
                    return
                }
                val eligible = splitEligible(hostPkg, pkg, home = listed.isHome, systemUi = listed.isSystemUi)
                dispatchArrival(arrival.on(TaskArrivalEvent.ForeignTask(listed.displayId, taskId, pkg, eligible, now())))
            }
        }
    }

    /**
     * WIN-89: the app [pkg] already has a window: its task goes back to that
     * window's display and the Mac raises it. Recents with a launch display
     * first (WIN-46), the direct move when that is refused.
     */
    private fun redirectTask(action: TaskArrivalAction.RedirectTask) {
        val target = synchronized(streams) { streams[action.targetStream] }
        val mover = taskMove
        var moved = false
        if (target != null && mover != null && target.displayId == action.targetDisplayId) {
            moved = runCatching { mover.adopt(action.taskId, action.targetDisplayId) }.getOrDefault(false)
            if (!moved) moved = runCatching { mover.move(action.taskId, action.targetDisplayId) }.getOrDefault(false)
        }
        if (moved && target != null) {
            target.taskId = action.taskId
            target.hadTask = true
        }
        dispatchArrival(arrival.on(TaskArrivalEvent.RedirectDone(action.targetStream, action.taskId, moved, now())))
        log("cross-app: redirect task=${action.taskId} stream=${action.sourceStream} -> ${action.targetStream} moved=$moved")
        if (!moved) return
        val label = runCatching { taskPresence?.taskLabel(action.taskId) }.getOrNull()
            ?: appLabel(action.pkg)
            ?: action.pkg
        sendJson(
            mapOf(
                "t" to "window.task", "stream" to action.sourceStream,
                "taskId" to action.taskId, "pkg" to action.pkg, "label" to label,
                "targetStream" to action.targetStream,
            ),
        )
        log("window.task stream=${action.sourceStream} task=${action.taskId} target=${action.targetStream} len=${label.length}")
    }

    private fun appLabel(pkg: String): String? = launchableApps().firstOrNull { it.pkg == pkg }?.label

    // ------------------------------------------------------------------
    // share arrivals (ISS-51)
    // ------------------------------------------------------------------

    /** The app window that pasted or offered a drop's SEND for this stream. */
    private fun noteShareTrigger(stream: Int) {
        val state = synchronized(streams) { streams[stream] } ?: return
        if (state.content !is WindowContent.App) return
        synchronized(shareLock) { shareAt[stream] = now() }
    }

    /**
     * A finished drop names the window's package, not its stream: every app
     * window of that package shares the trigger, and the policy picks the one
     * whose display the task should return to.
     */
    private fun noteShareTrigger(target: String?) {
        target ?: return
        val at = now()
        val matching = synchronized(streams) {
            streams.values.filter { state ->
                (state.content as? WindowContent.App)?.pkg == target &&
                    state.displayId > ShareArrivalPolicy.PHONE_DISPLAY
            }
        }
        if (matching.isEmpty()) return
        synchronized(shareLock) { matching.forEach { shareAt[it.stream] = at } }
    }

    private fun dropWindows(): List<DropWindow> = synchronized(streams) {
        streams.values.mapNotNull { state ->
            val app = state.content as? WindowContent.App ?: return@mapNotNull null
            DropWindow(state.stream, app.pkg, state.displayId, state.lastEventTime)
        }
    }

    private fun forgetShareTrigger(stream: Int) {
        synchronized(shareLock) { shareAt.remove(stream) }
    }

    /**
     * ISS-51: a share target can start its picker with `FLAG_ACTIVITY_NEW_TASK`
     * from an application context; with no calling activity the system gives
     * the new task the phone's display, so the picker opens on the phone
     * instead of in the window. Act on the task-created event itself: read the
     * list here, re-read it every [ShareArrivalWatch.RETRY_MS] until the task is
     * listed, and move it back when the policy says so (WIN-50: the window
     * keeps the app either way). No fixed settle delay: the landing is visible
     * only for as long as the list takes.
     */
    private fun scheduleShareArrivalCheck(taskId: Int) {
        val nowMs = now()
        val triggers = synchronized(shareLock) { HashMap(shareAt) }
        if (triggers.isEmpty()) return
        val windows = synchronized(streams) {
            streams.values.mapNotNull { state ->
                val content = state.content as? WindowContent.App ?: return@mapNotNull null
                val at = triggers[state.stream] ?: return@mapNotNull null
                val age = nowMs - at
                if (state.displayId <= ShareArrivalPolicy.PHONE_DISPLAY ||
                    age !in 0..ShareArrivalPolicy.WINDOW_MS) return@mapNotNull null
                ShareArrivalPolicy.Window(state.stream, content.pkg, state.displayId, at)
            }
        }
        if (windows.isEmpty()) return
        val mover = taskMove ?: return
        val watch = ShareArrivalWatch(windows)
        var state = watch.start(nowMs)

        fun step() {
            // The task's package is known here even when the Created callback
            // had none yet, and the list's display is where it really landed.
            val task = runCatching { mover.tasks() }.getOrNull()
                ?.firstOrNull { it.taskId == taskId }
            val (next, actions) = watch.onRead(
                state,
                task?.let { ShareArrivalWatch.ListedTask(it.pkg, it.displayId) },
                now(),
            )
            state = next
            for (action in actions) {
                when (action) {
                    is ShareArrivalWatch.Action.RetryAfter ->
                        shareArrivalScheduler.schedule({ step() }, action.ms, TimeUnit.MILLISECONDS)
                    is ShareArrivalWatch.Action.Move -> {
                        val landed = task?.displayId ?: ShareArrivalPolicy.PHONE_DISPLAY
                        // moveRootTaskToDisplay is the direct route; a task the
                        // system will not move is adopted through Recents with a
                        // launch display, the same fallback WIN-46 uses for an
                        // app-started task.
                        var moved = runCatching { mover.move(taskId, action.displayId) }.getOrDefault(false)
                        if (!moved) moved = runCatching { mover.adopt(taskId, action.displayId) }.getOrDefault(false)
                        state = watch.onMoved(state, moved)
                        log("share arrival: task=$taskId display=$landed -> ${action.displayId} " +
                            "stream=${action.stream} moved=$moved after_ms=${now() - nowMs}")
                    }
                    ShareArrivalWatch.Action.LogGaveUp ->
                        log("share arrival: task=$taskId not listed after_ms=${now() - nowMs}")
                }
            }
        }
        // Act on the event itself: the first look is here, not on a timer.
        step()
    }

    private fun startTaskListener() {
        val events = taskEvents ?: return
        val started = runCatching { events.start(::onTaskStackEvent) }.getOrDefault(false)
        // A refusal leaves the phone with no report path and nothing else changed.
        if (!started) {
            log("task listener: refused (no task reports)")
            return
        }
        // SHARE-26: the passive page watch rides the same callbacks; without
        // them there is nothing to watch with and no page.seen goes out.
        pageWatchOn = true
        runCatching {
            pageWatchExecutor.execute {
                val known = stateTracker.current
                stepPageWatch(PageWatchEvent.Start(
                    gate = pageReading.isOn,
                    unlocked = known?.locked == false,
                    screenOn = known?.screen == ScreenState.ON,
                ))
            }
        }
    }

    private fun dispatchArrival(actions: List<TaskArrivalAction>) {
        for (action in actions) performArrival(action)
    }

    private fun performArrival(action: TaskArrivalAction) {
        when (action) {
            is TaskArrivalAction.Report -> {
                val state = synchronized(streams) { streams[action.stream] } ?: return
                // WIN-92: the phone made it for another Mac's window; a Mac
                // that heard of it would adopt it.
                if (macs != null) {
                    val displayId = runCatching { taskMove?.tasks() }.getOrNull()
                        ?.firstOrNull { it.taskId == action.taskId }?.displayId
                    if (macs.isAnothers(this, action.taskId, displayId, action.pkg)) {
                        return log("window.task stream=${action.stream} task=${action.taskId} not sent: another Mac's")
                    }
                }
                // WIN-89: a cross-app report names the arriving app, never the
                // window's own (whose label the window's last title carries).
                val sameApp = hostPkgOf(state) == action.pkg
                val label = runCatching { taskPresence?.taskLabel(action.taskId) }.getOrNull()
                    ?: (if (sameApp) state.lastTitle?.label else appLabel(action.pkg))
                    ?: action.pkg
                sendJson(
                    mapOf(
                        "t" to "window.task", "stream" to action.stream,
                        "taskId" to action.taskId, "pkg" to action.pkg, "label" to label,
                    ),
                )
                // R-PRIV-1: a label can be a page title — its length, never it.
                log("window.task stream=${action.stream} task=${action.taskId} len=${label.length}")
            }
            is TaskArrivalAction.ProbeDisplay -> {
                val presence = taskPresence
                if (synchronized(streams) { streams[action.stream] }?.leaving == true) return
                val still = runCatching { presence?.hasTask(action.displayId) }.getOrNull()
                if (still == false) {
                    // The only task is gone: an exit, or a move when the
                    // display change put the stream's task on the phone.
                    dispatchArrival(arrival.on(TaskArrivalEvent.DisplayEmpty(action.stream, now())))
                    return
                }
                val top = if (still == true) {
                    runCatching { presence?.taskId(action.displayId) }.getOrNull()
                } else {
                    null
                }
                if (top != null && top > 0 && foreignTop(action.stream, action.displayId, top)) {
                    // WIN-89: another app's task is on top, not the window's:
                    // it was handed to the machine, and the stream stays.
                    dispatchArrival(arrival.on(TaskArrivalEvent.MoveCheck(action.stream, true)))
                } else if (top != null && top > 0) {
                    // A sheet closed over the app's task: follow the display's
                    // top task again (ISS-33).
                    dispatchArrival(arrival.on(TaskArrivalEvent.StreamTask(action.stream, top)))
                } else {
                    // A failed query is not an empty display, and neither is a
                    // display whose top id this phone cannot read.
                    dispatchArrival(arrival.on(TaskArrivalEvent.MoveCheck(action.stream, true)))
                }
            }
            is TaskArrivalAction.CloseMovedToPhone -> closeMovedToPhone(action.stream)
            is TaskArrivalAction.CloseAppExited -> closeAppExited(action.stream)
            is TaskArrivalAction.ProbeTask -> probeTask(action.taskId)
            is TaskArrivalAction.RedirectTask -> redirectTask(action)
        }
    }

    /**
     * WIN-89, for the re-point after a removed task (WIN-50): whether [taskId],
     * now on top of [displayId], is another launchable app's task. When it is,
     * the machine hears of it here and the stream does not follow it.
     */
    private fun foreignTop(stream: Int, displayId: Int, taskId: Int): Boolean {
        val state = synchronized(streams) { streams[stream] } ?: return false
        val hostPkg = hostPkgOf(state) ?: return false
        if (displayId <= PHONE_DISPLAY) return false
        val task = taskMove?.let { mover -> runCatching { mover.tasks() }.getOrNull() }
            ?.firstOrNull { it.taskId == taskId } ?: return false
        val pkg = task.appPkg
        if (pkg.isEmpty() || pkg == hostPkg) return false
        val eligible = splitEligible(hostPkg, pkg, home = task.isHome, systemUi = task.isSystemUi)
        if (!eligible) return false
        dispatchArrival(arrival.on(TaskArrivalEvent.ForeignTask(displayId, taskId, pkg, true, now())))
        return true
    }

    /** One `state.secure` probe; a read failure leaves the last value alone. */
    private fun pollSecure() {
        val probe = secureProbe ?: return
        val secure = runCatching { probe.read() }.getOrNull() ?: return
        val state = (stateTracker.current ?: device.state()).copy(secure = secure)
        stateTracker.update(state)
    }

    private fun stopStreamWatch() {
        synchronized(pairLock) { pairLock.notifyAll() }
        runCatching { watchThread?.interrupt() }
        watchThread = null
    }

    // ------------------------------------------------------------------
    // small helpers
    // ------------------------------------------------------------------

    /** Reports `no_stream` (without closing) when the stream id is unknown. */
    private fun requireState(stream: Int): StreamState? {
        val s = synchronized(streams) { streams[stream] }
        if (s == null) sendError("no_stream", "unknown stream $stream", stream)
        return s
    }

    private fun windowCount(): Int = synchronized(streams) { streams.size }

    /**
     * Tells the power policy what the session holds now. [ids] is every open app
     * stream's display, covered windows included: a pause is not a close, and a
     * window the Mac covers must not take its display (or the episode) with it.
     * [allPaused] says every one of them is covered, which starts the grace.
     */
    private fun updatePower() {
        val ids: List<Int>
        val allPaused: Boolean
        val mirroring: Boolean
        var phoneOpen = false
        synchronized(streams) {
            val open = streams.values.toList()
            val apps = open.filter { it.content != WindowContent.Phone }
            ids = apps.map { it.displayId }
            allPaused = apps.isNotEmpty() && apps.all { it.paused }
            mirroring = open.any { it.content == WindowContent.Phone && !it.paused }
            phoneOpen = open.any { it.content == WindowContent.Phone }
        }
        // The hold owns `state.panel` (paused, resumed, closed) and reports a
        // change through `onPanelChanged`; the session only says what it sees.
        power.setActiveStreams(ids, allPaused = allPaused, mirroring = mirroring, phoneWindowOpen = phoneOpen)
    }

    private fun streamOf(obj: Map<String, Any?>, frame: Frame): Int =
        Json.int(obj["stream"]) ?: frame.stream

    private fun launchOn(displayId: Int, pkg: String, activity: String?, newInstance: Boolean): Boolean {
        if (displayId < 0) return false
        val ok = runCatching { launcher.launch(displayId, pkg, activity, newInstance) }.getOrDefault(false)
        if (!ok) log("launch failed on display $displayId")
        return ok
    }

    private fun viewOn(displayId: Int, url: String, newInstance: Boolean): Boolean {
        if (displayId < 0) return false
        val ok = runCatching {
            if (newInstance) launcher.viewAnew(displayId, url) else launcher.view(displayId, url)
        }.getOrDefault(false)
        if (!ok) log("view link failed on display $displayId")
        return ok
    }

    private fun logOnce(message: String) {
        if (loggedUnknown.add(message)) log(message)
    }

    companion object {
        const val PROTOCOL_VERSION = 4
        const val OWN_PACKAGE = "app.contigua"
        const val PHONE_DISPLAY = 0
        const val KEYCODE_BACK = 4
        const val KEYCODE_HOME = 3
        const val KEYCODE_PASTE = 279
        const val KEYCODE_APP_SWITCH = 187

        // `ui.settle` clamps (docs/PROTOCOL.md "UI tree" §7): quietMs 100–2000
        // and at most timeoutMs, timeoutMs 200–10000. The MCP tools send 300 and 2000.
        const val MIN_QUIET_MS = 100L
        const val MAX_QUIET_MS = 2_000L
        const val DEFAULT_QUIET_MS = 300L
        const val MIN_TIMEOUT_MS = 200L
        const val MAX_TIMEOUT_MS = 10_000L
        const val DEFAULT_TIMEOUT_MS = 2_000L

        /**
         * The only types a session may send before `welcome` (docs/PROTOCOL.md
         * "Session handshake" and "Pairing"): the handshake, the §4 pairing
         * machine, and the fail-closed `error`. Everything else is post-welcome
         * state.
         */
        val PRE_READY_TYPES = setOf("welcome", "pair.commit", "pair.reveal", "pair.ok", "error")

        /** The phone's own screen: where "Continue on Mac" looks. */
        const val PHONE_DISPLAY_ID = 0

        /**
         * R-1/PATH-15: the session's inbound hand-off is bounded by bytes, not
         * by a frame count: a 256-slot queue could hold 2 GiB of 8 MiB frames.
         * The reorder window's own budget covers it because a delivered frame
         * has left the window; a single frame larger than the budget is still
         * admitted when the queue is empty.
         */
        const val INBOX_MAX_BYTES = 4 shl 20
        const val PATH_FRAME_OVERHEAD = 9

        /** How long `window.opened` waits for the task id the launch made. */
        const val TASK_WAIT_MS = 2_000L
        const val TASK_POLL_MS = 50L

        /** D-1: the ticker's floor and its idle keepalive wake. */
        const val TICK_MIN_MS = 5L
        const val TICK_KEEPALIVE_MS = 60_000L

        /** `stream.stats` cadence per streaming window (docs/PROTOCOL.md). */
        const val STATS_INTERVAL_MS = 2_000L
        /** PATH-47: how often the early signal reads its two-second delay window. */
        const val DELAY_EVAL_US = 1_000_000L
        /** A written delta at this wait evaluates the early signal at once. */
        const val EARLY_DELAY_US = 150_000L
        /** R4: the audio wait line's cadence. */
        const val AUDIO_STATS_INTERVAL_MS = 5_000L
        /** Log the running send count every this many `stream.stats` messages. */
        const val STATS_SENT_LOG_EVERY = 10

        /** A sanity bound on `notify.action`'s index (the app checks the real set). */
        const val MAX_ACTION_INDEX = 64

        /** `NotifyEvents.groupHash`: 8 bytes of SHA-256 printed as lowercase hex. */
        const val GROUP_HASH_CHARS = 16

        /** The two formats the phone's `NotifyImageRules` can produce. */
        private val NOTIFY_IMAGE_MIMES = setOf(
            NotifyImageRules.mime(hasAlpha = false),
            NotifyImageRules.mime(hasAlpha = true),
        )

        /** The clipboard-image poll: images are user-paced, not sub-second. */
        const val CLIP_IMAGE_POLL_MS = 1_000L

        /** `state.secure` is polled at most this often, and only for a phone window. */
        const val SECURE_POLL_MS = 1_000L

        /** WIN-89: how long a link window settles before its resolved app hosts cross-app splits. */
        const val LINK_SETTLE_MS = 2_000L

        /** Bounds the kernel's video backlog so the delta-drop rule can fire. */
        const val SEND_BUFFER_BYTES = 128 * 1024

        /** The pairing phase's read poll: a decision may land on another thread. */
        const val PAIR_POLL_MS = 250

        /** Virtual displays and encoders need dimensions that are multiples of 16. */

        /**
         * One daemon for every session's TLS close: the platform close waits for
         * a reader stuck in `SSL_read` and can take as long as the peer, so it
         * must never hold a reader, a writer or a binder thread (PAIR-20).
         */
        internal val tlsCloser: java.util.concurrent.Executor =
            Executors.newSingleThreadExecutor { r ->
                Thread(r, "contigua-tls-close").apply { isDaemon = true }
            }
    }
}
