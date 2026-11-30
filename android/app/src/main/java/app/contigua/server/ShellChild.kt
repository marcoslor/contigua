package app.contigua.server

import android.content.Context
import android.os.SystemClock
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Root Shizuku (issue #287): the user service runs as UID 0, which owns no
 * package, so the platform refuses its virtual device (`com.android.shell does
 * not belong to calling uid 0`) and its clipboard reads. The root service
 * therefore serves nothing itself: it starts one UID-2000 child through `su`
 * and only routes the app to it (docs/ARCHITECTURE.md "The phone side").
 *
 * The child's lifecycle is one explicit machine: Off → Spawning → Ready →
 * Failed(reason), with a bounded restart on a death. [ShellChildState.Spawning]
 * is the first start, which tries each `su` form until one answers ready;
 * [ShellChildState.Restarting] is a bounded retry of the form that worked. The
 * transition is pure; [ShellChild] runs the actions it returns.
 *
 * A form counts across the `su` binaries found on the phone: forms 1..4 ask
 * the first binary in [shellChildSpawnForms]'s four ways, 5..8 the second, and
 * so on ([shellChildSuIndex], [shellChildSuForm]). The machine only needs how
 * many there are (`totalForms`).
 */
internal sealed interface ShellChildState {
    data object Off : ShellChildState
    data class Spawning(val attempt: Int, val form: Int) : ShellChildState
    data class Restarting(val attempt: Int, val form: Int) : ShellChildState
    data class Ready(val attempt: Int, val form: Int, val childPid: Int) : ShellChildState
    data class Failed(val reason: String) : ShellChildState
}

internal sealed interface ShellChildEvent {
    /** A route needs the child: start it unless it runs or is starting. */
    data object Ensure : ShellChildEvent

    /** The child answered ready as shell; a stale attempt or form is ignored. */
    data class ChildReady(val attempt: Int, val form: Int, val childPid: Int) : ShellChildEvent

    /**
     * The child died or could not start; [reason] is a [ShellChildReason]
     * token and [readyMs] how long it was ready, 0 if it never was.
     */
    data class ChildDied(val attempt: Int, val form: Int, val reason: String, val readyMs: Long) :
        ShellChildEvent

    /** The root service is going away. */
    data object Stop : ShellChildEvent
}

internal sealed interface ShellChildAction {
    data class Spawn(val attempt: Int, val form: Int) : ShellChildAction
    data class SpawnAfter(val attempt: Int, val form: Int, val delayMs: Long) : ShellChildAction
    data object Kill : ShellChildAction
}

internal data class ShellChildStep(val state: ShellChildState, val actions: List<ShellChildAction>)

/** The closed reasons a child dies or the machine fails with. */
internal object ShellChildReason {
    /** No `su` binary could be started at all. */
    const val NO_SU = "no_su"

    /**
     * The child ran as shell but could not build its service (no system or
     * package context, no app UID, a throw): the same for every form.
     */
    const val START_FAILED = "start_failed"

    /** No APK to start the child from. */
    const val NO_APK = "no_apk"

    /** The child ran as some other user, or `su` ignored the user it was asked for. */
    const val WRONG_UID = "wrong_uid"

    /** The child did not report ready in time and was killed. */
    const val READY_TIMEOUT = "ready_timeout"

    /** The child's ready frame could not be read. */
    const val BAD_FRAME = "bad_frame"

    /** The child exited. */
    const val EXIT = "exit"

    /** Every form died before ready. */
    const val SU_REFUSED = "su_refused"

    /** A child that had run kept dying and spent its restarts. */
    const val CRASHED = "crashed"
}

/** The first start plus at most three restarts. */
internal const val SHELL_CHILD_MAX_ATTEMPTS = 4

/** A death after this long ready refills the restart budget. */
internal const val SHELL_CHILD_HEALTHY_MS = 60_000L

/** Debug builds may shorten the healthy window through this property. */
internal const val SHELL_CHILD_HEALTHY_PROP = "debug.contigua.shell_healthy_ms"

/** The child's exit code when it finds it is not the shell user. */
internal const val SHELL_CHILD_WRONG_UID_EXIT = 2

/** The child's exit code when it is the shell user but could not build its service. */
internal const val SHELL_CHILD_START_FAILED_EXIT = 3

/** The reason a child's own exit code names; a kill this side made is its own reason. */
internal fun shellChildExitReason(code: Int): String = when (code) {
    SHELL_CHILD_WRONG_UID_EXIT -> ShellChildReason.WRONG_UID
    SHELL_CHILD_START_FAILED_EXIT -> ShellChildReason.START_FAILED
    else -> ShellChildReason.EXIT
}

/** The groups the shell user needs most: `inet` (3003) and `sdcard_rw` (1015). */
internal val SHELL_CHILD_CRITICAL_GROUPS = listOf(3003, 1015)

/**
 * Why a READY frame is refused, or null: the child must be the shell user and
 * group, and must not carry root's group, or `su` did not drop it.
 */
internal fun shellChildReadyRefusal(ready: ShellChildReady?): String? = when {
    ready == null -> ShellChildReason.BAD_FRAME
    ready.uid != SHELL_UID || ready.gid != SHELL_UID || 0 in ready.groups -> ShellChildReason.WRONG_UID
    else -> null
}

/** How many of [SHELL_CHILD_CRITICAL_GROUPS] the child lacks: a count for the log. */
internal fun shellChildMissingGroups(groups: List<Int>): Int = SHELL_CHILD_CRITICAL_GROUPS.count { it !in groups }

/** The live window: the constant, or a debug build's shorter positive value. */
internal fun shellChildHealthyMs(debug: Boolean, property: String?): Long {
    if (!debug) return SHELL_CHILD_HEALTHY_MS
    val ms = property?.trim()?.toLongOrNull() ?: return SHELL_CHILD_HEALTHY_MS
    return if (ms in 1..SHELL_CHILD_HEALTHY_MS) ms else SHELL_CHILD_HEALTHY_MS
}

/**
 * The shell user's supplementary groups the child asks `su` for, so it can
 * reach what the adb shell can (input, graphics, sdcard, net, log, ...).
 */
private val SHELL_GROUPS_MAGISK = listOf(
    "1004", "1007", "1011", "1015", "1028", "1078", "1079", "3001", "3002", "3003", "3006", "3009", "3011",
    "3012",
)

/** AOSP's `su` takes at most ten supplementary groups (MAX_GROUPS). */
private const val SHELL_GROUPS_AOSP = "2000,2000,1004,1007,1011,1015,1028,1078,1079,3003,3006,3009"

/** The ways to ask `su` for the shell user, in order; the first that answers ready is kept. */
internal const val SHELL_CHILD_SPAWN_FORMS = 4

/** Which found `su` binary a machine form uses, from 0. */
internal fun shellChildSuIndex(form: Int): Int = (form - 1) / SHELL_CHILD_SPAWN_FORMS

/** Which of [shellChildSpawnForms]'s four ways a machine form uses, from 1. */
internal fun shellChildSuForm(form: Int): Int = (form - 1) % SHELL_CHILD_SPAWN_FORMS + 1

internal fun shellChildSpawnForms(suBin: String, cmd: String): List<List<String>> = listOf(
    // A root manager's `su` with the shell user's groups named.
    buildList {
        add(suBin)
        add("-g")
        add("2000")
        for (group in SHELL_GROUPS_MAGISK) {
            add("-G")
            add(group)
        }
        add("2000")
        add("-c")
        add(cmd)
    },
    // The plain root-manager form.
    listOf(suBin, "2000", "-c", cmd),
    // AOSP's userdebug `su`: `uid,gid,groups...`, and no `-c` of its own.
    listOf(suBin, SHELL_GROUPS_AOSP, "sh", "-c", cmd),
    listOf(suBin, "2000", "sh", "-c", cmd),
)

/** `su` on the PATH first, then where root managers put it. */
internal val SHELL_CHILD_SU_CANDIDATES = listOf(
    "su",
    "/system/bin/su",
    "/system/xbin/su",
    "/sbin/su",
    "/debug_ramdisk/su",
    "/data/adb/ksu/bin/su",
    "/data/adb/ap/bin/su",
    "/data/adb/magisk/su",
)

/**
 * The candidates that exist and may run, in order, one per binary: `su` is
 * looked up on [path], and two names for the same file (a root manager links
 * several) count once. The name, not the resolved file, is kept, because a
 * root manager's `su` is a link whose name picks what it does. When nothing
 * resolves (a stat the policy refuses) every candidate is tried as before.
 */
internal fun resolveSuCandidates(
    candidates: List<String>,
    path: String? = System.getenv("PATH"),
    executable: (File) -> Boolean = { it.isFile && it.canExecute() },
    canonical: (File) -> String = { runCatching { it.canonicalPath }.getOrDefault(it.absolutePath) },
): List<String> {
    val seen = HashSet<String>()
    val found = ArrayList<String>()
    for (candidate in candidates) {
        val file = if (candidate.contains('/')) {
            File(candidate).takeIf { runCatching { executable(it) }.getOrDefault(false) }
        } else {
            path.orEmpty().split(':').filter { it.isNotEmpty() }.map { File(it, candidate) }
                .firstOrNull { runCatching { executable(it) }.getOrDefault(false) }
        } ?: continue
        if (seen.add(canonical(file))) found.add(candidate)
    }
    return found.ifEmpty { candidates }
}

/** One single-quoted shell word. */
internal fun shellQuote(value: String): String = "'" + value.replace("'", "'\\''") + "'"

/** The one child command line; the form only decides how `su` is asked. */
internal fun shellChildCommand(apk: String, appPkg: String): String =
    "CLASSPATH=${shellQuote(apk)} exec app_process /system/bin " +
        "${shellQuote("--nice-name=$appPkg:shell")} ${ShellServiceMain::class.java.name} ${shellQuote(appPkg)}"

/**
 * One machine step; every state/event pair is exhaustive here. [totalForms] is
 * four per `su` binary found ([resolveSuCandidates]).
 */
internal fun shellChildStep(
    state: ShellChildState,
    event: ShellChildEvent,
    healthyMs: Long = SHELL_CHILD_HEALTHY_MS,
    totalForms: Int = SHELL_CHILD_SPAWN_FORMS,
): ShellChildStep = when (state) {
    ShellChildState.Off -> when (event) {
        ShellChildEvent.Ensure -> ShellChildStep(
            ShellChildState.Spawning(1, 1),
            listOf(ShellChildAction.Spawn(1, 1)),
        )
        ShellChildEvent.Stop -> ShellChildStep(state, emptyList())
        is ShellChildEvent.ChildReady, is ShellChildEvent.ChildDied -> ShellChildStep(state, emptyList())
    }
    is ShellChildState.Spawning -> when (event) {
        is ShellChildEvent.ChildReady ->
            if (event.attempt == state.attempt && event.form == state.form) {
                ShellChildStep(ShellChildState.Ready(state.attempt, state.form, event.childPid), emptyList())
            } else {
                ShellChildStep(state, emptyList())
            }
        is ShellChildEvent.ChildDied ->
            if (event.attempt == state.attempt && event.form == state.form) {
                shellChildFormDied(state, event.reason, totalForms)
            } else {
                ShellChildStep(state, emptyList())
            }
        ShellChildEvent.Ensure -> ShellChildStep(state, emptyList())
        ShellChildEvent.Stop -> ShellChildStep(ShellChildState.Off, listOf(ShellChildAction.Kill))
    }
    is ShellChildState.Restarting -> when (event) {
        is ShellChildEvent.ChildReady ->
            if (event.attempt == state.attempt && event.form == state.form) {
                ShellChildStep(ShellChildState.Ready(state.attempt, state.form, event.childPid), emptyList())
            } else {
                ShellChildStep(state, emptyList())
            }
        is ShellChildEvent.ChildDied ->
            if (event.attempt == state.attempt && event.form == state.form) {
                shellChildRestart(state.attempt, state.form)
            } else {
                ShellChildStep(state, emptyList())
            }
        ShellChildEvent.Ensure -> ShellChildStep(state, emptyList())
        ShellChildEvent.Stop -> ShellChildStep(ShellChildState.Off, listOf(ShellChildAction.Kill))
    }
    is ShellChildState.Ready -> when (event) {
        is ShellChildEvent.ChildDied ->
            if (event.attempt == state.attempt && event.form == state.form) {
                // A run that lasted the healthy window starts the count again.
                shellChildRestart(if (event.readyMs >= healthyMs) 1 else state.attempt, state.form)
            } else {
                ShellChildStep(state, emptyList())
            }
        is ShellChildEvent.ChildReady -> ShellChildStep(state, emptyList())
        ShellChildEvent.Ensure -> ShellChildStep(state, emptyList())
        ShellChildEvent.Stop -> ShellChildStep(ShellChildState.Off, listOf(ShellChildAction.Kill))
    }
    is ShellChildState.Failed -> when (event) {
        // A failed start is retried only when a route asks again (the app's
        // slow ladder), never by itself.
        ShellChildEvent.Ensure -> ShellChildStep(
            ShellChildState.Spawning(1, 1),
            listOf(ShellChildAction.Spawn(1, 1)),
        )
        ShellChildEvent.Stop -> ShellChildStep(ShellChildState.Off, emptyList())
        is ShellChildEvent.ChildReady, is ShellChildEvent.ChildDied -> ShellChildStep(state, emptyList())
    }
}

/**
 * A death before ready moves to the next form. No APK, or a child that ran as
 * shell and could not build its service, is the same for every form, so it
 * fails at once. A `su` that cannot be started skips its binary's other forms
 * and fails `no_su` when it was the last binary. The last form fails with
 * `wrong_uid` when `su` kept the wrong user, else `su_refused`.
 */
private fun shellChildFormDied(state: ShellChildState.Spawning, reason: String, totalForms: Int): ShellChildStep = when {
    reason == ShellChildReason.NO_APK -> ShellChildStep(ShellChildState.Failed(ShellChildReason.NO_APK), emptyList())
    reason == ShellChildReason.START_FAILED ->
        ShellChildStep(ShellChildState.Failed(ShellChildReason.START_FAILED), emptyList())
    reason == ShellChildReason.NO_SU -> {
        val next = (shellChildSuIndex(state.form) + 1) * SHELL_CHILD_SPAWN_FORMS + 1
        if (next <= totalForms) {
            ShellChildStep(ShellChildState.Spawning(state.attempt, next), listOf(ShellChildAction.Spawn(state.attempt, next)))
        } else {
            ShellChildStep(ShellChildState.Failed(ShellChildReason.NO_SU), emptyList())
        }
    }
    state.form < totalForms -> {
        val form = state.form + 1
        ShellChildStep(
            ShellChildState.Spawning(state.attempt, form),
            listOf(ShellChildAction.Spawn(state.attempt, form)),
        )
    }
    reason == ShellChildReason.WRONG_UID ->
        ShellChildStep(ShellChildState.Failed(ShellChildReason.WRONG_UID), emptyList())
    else -> ShellChildStep(ShellChildState.Failed(ShellChildReason.SU_REFUSED), emptyList())
}

/** A death at [attempt] spends one of the three restarts; the form is kept. */
private fun shellChildRestart(attempt: Int, form: Int): ShellChildStep =
    if (attempt < SHELL_CHILD_MAX_ATTEMPTS) {
        val next = attempt + 1
        ShellChildStep(
            ShellChildState.Restarting(next, form),
            listOf(ShellChildAction.SpawnAfter(next, form, shellChildBackoffMs(next))),
        )
    } else {
        ShellChildStep(ShellChildState.Failed(ShellChildReason.CRASHED), emptyList())
    }

/** 500 ms, 1 s, 2 s: a short backoff, capped so a crash loop stays cheap. */
internal fun shellChildBackoffMs(attempt: Int): Long =
    (500L shl (attempt - 2).coerceAtLeast(0)).coerceAtMost(2_000L)

/** The route answer a failed machine gives. */
internal fun shellChildRouteResult(reason: String): Int = when (reason) {
    ShellChildReason.NO_SU -> RouteResult.NO_SU
    ShellChildReason.SU_REFUSED -> RouteResult.SU_REFUSED
    ShellChildReason.WRONG_UID -> RouteResult.WRONG_UID
    ShellChildReason.NO_APK -> RouteResult.NO_APK
    // A child that ran and then crash-looped, or ran as shell and could not
    // build its service, is worth another round later.
    else -> RouteResult.NOT_ADOPTED
}

internal fun ShellChildState.label(): String = when (this) {
    ShellChildState.Off -> "off"
    is ShellChildState.Spawning -> "spawning($attempt, form $form)"
    is ShellChildState.Restarting -> "restarting($attempt, form $form)"
    is ShellChildState.Ready -> "ready($attempt, form $form)"
    is ShellChildState.Failed -> "failed($reason)"
}

internal fun ShellChildEvent.label(): String = when (this) {
    ShellChildEvent.Ensure -> "ensure"
    is ShellChildEvent.ChildReady -> "ready($attempt, form $form)"
    is ShellChildEvent.ChildDied -> "died($reason, form $form)"
    ShellChildEvent.Stop -> "stop"
}

/** The child's stdin/stdout frames: a length, a type, a request id, bytes. */
internal data class ShellChildFrame(val type: Int, val id: Int, val payload: ByteArray)

/** What the child's ready frame says about itself: numbers only. */
internal data class ShellChildReady(val pid: Int, val uid: Int, val gid: Int, val groups: List<Int>)

/**
 * The adoption failures that may be logged; anything else the pipe carries is
 * `rejected`, so a log never repeats an arbitrary string.
 */
internal val SHELL_ADOPT_REASONS = setOf(
    "bad_method", "wrong_uid", "no_pending", "bad_nonce", "no_binder",
    "no_am", "no_provider", "call_failed", "bad_frame", "rejected",
)

internal fun closedAdoptReason(raw: String?): String = if (raw != null && raw in SHELL_ADOPT_REASONS) raw else "rejected"

internal object ShellChildFrames {
    /** child → root service: the child runs; payload is [ShellChildReady]. */
    const val READY = 1

    /** root service → child: deliver the binder; payload is the nonce (stdin only, never argv, env or a log). */
    const val ADOPT = 2

    /** child → root service: the app accepted the binder. */
    const val ADOPT_OK = 3

    /** child → root service: it did not; payload is a closed reason token. */
    const val ADOPT_FAIL = 4

    const val HEADER_BYTES = 5
    const val MAX_FRAME_BYTES = 4 * 1024
    const val MAX_GROUPS = 64
    const val MAX_NONCE_BYTES = 128
    private val EMPTY = ByteArray(0)

    fun write(out: OutputStream, type: Int, id: Int, payload: ByteArray = EMPTY) {
        require(payload.size + HEADER_BYTES <= MAX_FRAME_BYTES) { "frame too large" }
        val data = DataOutputStream(out)
        synchronized(out) {
            data.writeInt(payload.size + HEADER_BYTES)
            data.writeByte(type)
            data.writeInt(id)
            data.write(payload)
            data.flush()
        }
    }

    /** Null on EOF or a broken, corrupt or oversized frame: the peer is gone. */
    fun read(input: InputStream): ShellChildFrame? {
        val data = DataInputStream(input)
        val length = try {
            data.readInt()
        } catch (_: EOFException) {
            return null
        } catch (_: IOException) {
            return null
        }
        if (length < HEADER_BYTES || length > MAX_FRAME_BYTES) return null
        return try {
            val type = data.readUnsignedByte()
            val id = data.readInt()
            val payload = ByteArray(length - HEADER_BYTES)
            data.readFully(payload)
            ShellChildFrame(type, id, payload)
        } catch (_: IOException) {
            null
        }
    }

    fun readyPayload(ready: ShellChildReady): ByteArray {
        val groups = ready.groups.take(MAX_GROUPS)
        val out = java.io.ByteArrayOutputStream()
        DataOutputStream(out).apply {
            writeInt(ready.pid)
            writeInt(ready.uid)
            writeInt(ready.gid)
            writeInt(groups.size)
            groups.forEach { writeInt(it) }
            flush()
        }
        return out.toByteArray()
    }

    fun parseReady(payload: ByteArray): ShellChildReady? {
        if (payload.size < 16) return null
        val data = DataInputStream(payload.inputStream())
        return try {
            val pid = data.readInt()
            val uid = data.readInt()
            val gid = data.readInt()
            val count = data.readInt()
            if (count < 0 || count > MAX_GROUPS || payload.size != 16 + 4 * count) return null
            ShellChildReady(pid, uid, gid, List(count) { data.readInt() })
        } catch (_: IOException) {
            null
        }
    }

    fun adoptPayload(nonce: String): ByteArray = nonce.toByteArray(Charsets.UTF_8)

    fun parseAdopt(payload: ByteArray): String? {
        if (payload.isEmpty() || payload.size > MAX_NONCE_BYTES) return null
        return String(payload, Charsets.UTF_8)
    }

    fun failPayload(reason: String): ByteArray = closedAdoptReason(reason).toByteArray(Charsets.UTF_8)

    fun parseFail(payload: ByteArray): String = closedAdoptReason(String(payload, Charsets.UTF_8))
}

/** The root service's view of its UID-2000 child; a fake in K1. */
internal interface ShellChildPort {
    /**
     * Start the child if needed, ask it to hand its binder to the app under
     * [nonce], and answer a [RouteResult] code. Serialized: concurrent routes
     * share one child and never start two.
     */
    fun route(nonce: String, timeoutMs: Long = SHELL_ROUTE_TIMEOUT_MS): Int

    /** Close the child's stdin, wait a bounded time, then kill it. */
    fun stopSync(timeoutMs: Long = SHELL_STOP_TIMEOUT_MS)

    /** The machine's state, for `status()`. */
    fun stateLabel(): String
}

/** A cold `app_process` start took 4.1 s on the API 36 emulator; this holds two of them and the hand-over. */
internal const val SHELL_ROUTE_TIMEOUT_MS = 16_000L
internal const val SHELL_STOP_TIMEOUT_MS = 2_000L

/**
 * The UID-2000 child supervisor, run by the root user service. The child is
 * `app_process` from the same APK through `su`, with [shellChildSpawnForms]
 * naming the ways to ask; frames go over its stdin and stdout, it exits when
 * its stdin reaches EOF (so it dies with this process), and its stderr is
 * reduced to counts, never copied to a log. The nonce only ever crosses the
 * stdin pipe.
 */
internal class ShellChild(
    private val ctx: Context?,
    private val log: (String) -> Unit,
    private val appPkg: String = ctx?.packageName ?: APP_PACKAGE,
    /** Monotonic, so a wall-clock change cannot make a short death look healthy. */
    private val nowMs: () -> Long = { SystemClock.elapsedRealtime() },
    private val healthyMs: Long = shellChildHealthyMs(
        app.contigua.BuildConfig.DEBUG,
        Hidden.systemProperty(SHELL_CHILD_HEALTHY_PROP),
    ),
    private val readyTimeoutMs: Long = READY_TIMEOUT_MS,
    private val apkPath: () -> String? = { appApkPath(ctx) },
    /** The `su` binaries to try, resolved again for every fresh discovery. */
    private val suCandidates: () -> List<String> = { resolveSuCandidates(SHELL_CHILD_SU_CANDIDATES) },
    /** Starts one `su` command line; null when it cannot be started. */
    private val spawnProcess: (List<String>) -> Process? = ::startShellProcess,
) : ShellChildPort {

    /** One started process and why this side killed it, if it did. */
    private class Child(val process: Process) {
        @Volatile var killReason: String? = null
    }

    private val lock = ReentrantLock()
    private val settled = lock.newCondition()
    private var state: ShellChildState = ShellChildState.Off
    private var epoch = 0L
    private var readyAtMs = 0L
    private var child: Child? = null

    /** This discovery's `su` binaries; forms 1..4 use the first. Set under [lock]. */
    private var candidates: List<String> = emptyList()

    /** The `su` that answered ready; set only on an accepted READY, cleared on Failed. */
    @Volatile private var verifiedSuBin: String? = null

    private val routeLock = Any()
    private val nextId = AtomicInteger(1)
    @Volatile private var pending: Pending? = null

    private val scheduler = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "contigua-shellchild").apply { isDaemon = true }
    }

    override fun stateLabel(): String = lock.withLock { state.label() }

    /** The `su` binary that answered ready, for tests. */
    internal fun verifiedSu(): String? = verifiedSuBin

    override fun route(nonce: String, timeoutMs: Long): Int = synchronized(routeLock) {
        val deadline = nowMs() + timeoutMs
        onEvent(ShellChildEvent.Ensure)
        when (val reached = awaitSettled(deadline)) {
            is ShellChildState.Ready -> adopt(nonce, deadline)
            is ShellChildState.Failed -> shellChildRouteResult(reached.reason)
            ShellChildState.Off -> RouteResult.NOT_ADOPTED
            is ShellChildState.Spawning, is ShellChildState.Restarting -> RouteResult.TIMEOUT
        }
    }

    override fun stopSync(timeoutMs: Long) {
        val running = lock.withLock { child }
        onEvent(ShellChildEvent.Stop)
        running?.let { terminate(it.process, timeoutMs) }
    }

    /** Wait for Ready, Failed or Off, or the deadline. */
    private fun awaitSettled(deadline: Long): ShellChildState = lock.withLock {
        var current = state
        var left = deadline - nowMs()
        while (!current.isSettled() && left > 0) {
            settled.await(left, TimeUnit.MILLISECONDS)
            current = state
            left = deadline - nowMs()
        }
        current
    }

    private fun ShellChildState.isSettled(): Boolean = when (this) {
        is ShellChildState.Ready, is ShellChildState.Failed, ShellChildState.Off -> true
        is ShellChildState.Spawning, is ShellChildState.Restarting -> false
    }

    private fun adopt(nonce: String, deadline: Long): Int {
        val out = lock.withLock { child?.process?.outputStream } ?: return RouteResult.NOT_ADOPTED
        val id = nextId.getAndIncrement()
        val waiter = Pending(id)
        pending = waiter
        try {
            ShellChildFrames.write(out, ShellChildFrames.ADOPT, id, ShellChildFrames.adoptPayload(nonce))
        } catch (_: IOException) {
            pending = null
            return RouteResult.NOT_ADOPTED
        }
        // The provider call is one binder round trip; give it a floor even
        // when the start used most of the route's time.
        val left = (deadline - nowMs()).coerceAtLeast(ADOPT_FLOOR_MS)
        val reply = try {
            waiter.reply.poll(left, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            null
        }
        pending = null
        val result = when (reply?.type) {
            null -> RouteResult.TIMEOUT
            ShellChildFrames.ADOPT_OK -> RouteResult.ADOPTED
            ShellChildFrames.ADOPT_FAIL -> {
                log("shell child: adopt failed reason=${ShellChildFrames.parseFail(reply.payload)}")
                RouteResult.NOT_ADOPTED
            }
            else -> RouteResult.NOT_ADOPTED
        }
        log("shell child: route id=$id result=${RouteResult.describe(result)}")
        return result
    }

    private fun onEvent(event: ShellChildEvent) {
        val (previous, step, eventEpoch) = lock.withLock {
            val before = state
            if (event == ShellChildEvent.Ensure && (before == ShellChildState.Off || before is ShellChildState.Failed)) {
                // A fresh discovery: find the binaries again, trust none yet.
                candidates = suCandidates()
                verifiedSuBin = null
            }
            val totalForms = candidates.size.coerceAtLeast(1) * SHELL_CHILD_SPAWN_FORMS
            val next = shellChildStep(before, event, healthyMs, totalForms)
            when (val reached = next.state) {
                is ShellChildState.Ready ->
                    if (before !is ShellChildState.Ready) {
                        verifiedSuBin = verifiedSuBin ?: candidates.getOrNull(shellChildSuIndex(reached.form))
                    }
                is ShellChildState.Failed, ShellChildState.Off -> verifiedSuBin = null
                is ShellChildState.Spawning, is ShellChildState.Restarting -> Unit
            }
            state = next.state
            if (before != next.state) epoch += 1
            readyAtMs = when (next.state) {
                is ShellChildState.Ready -> if (before is ShellChildState.Ready) readyAtMs else nowMs()
                else -> 0L
            }
            settled.signalAll()
            Triple(before, next, epoch)
        }
        if (previous != step.state || step.actions.isNotEmpty()) {
            log("shell child: ${previous.label()} --${event.label()}--> ${step.state.label()}")
        }
        for (action in step.actions) when (action) {
            is ShellChildAction.Spawn -> spawnLater(action.attempt, action.form, 0, eventEpoch)
            is ShellChildAction.SpawnAfter -> spawnLater(action.attempt, action.form, action.delayMs, eventEpoch)
            ShellChildAction.Kill -> kill()
        }
    }

    private fun spawnLater(attempt: Int, form: Int, delayMs: Long, eventEpoch: Long) {
        scheduler.schedule({ spawn(attempt, form, eventEpoch) }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun spawn(attempt: Int, form: Int, eventEpoch: Long) {
        // A restart runs the `su` that answered; a discovery the form's own.
        val bin = lock.withLock {
            if (!currentSpawn(attempt, form, eventEpoch)) return
            verifiedSuBin ?: candidates.getOrNull(shellChildSuIndex(form))
        }
        val apk = apkPath() ?: run {
            onEvent(ShellChildEvent.ChildDied(attempt, form, ShellChildReason.NO_APK, 0))
            return
        }
        val argv = bin?.let { shellChildSpawnForms(it, shellChildCommand(apk, appPkg))[shellChildSuForm(form) - 1] }
        val started = argv?.let { runCatching { spawnProcess(it) }.getOrNull() } ?: run {
            onEvent(ShellChildEvent.ChildDied(attempt, form, ShellChildReason.NO_SU, 0))
            return
        }
        val owned = Child(started)
        val current = lock.withLock {
            if (currentSpawn(attempt, form, eventEpoch)) {
                child = owned
                true
            } else {
                false
            }
        }
        if (!current) {
            runCatching { started.outputStream.close() }
            runCatching { started.destroyForcibly() }
            return
        }
        val reader = readFrames(owned, attempt, form)
        drainErrors(started)
        watchExit(owned, reader, attempt, form)
        scheduler.schedule({ readyTimedOut(owned) }, readyTimeoutMs, TimeUnit.MILLISECONDS)
    }

    /** The transition that asked for this process is still the current one. Call under [lock]. */
    private fun currentSpawn(attempt: Int, form: Int, eventEpoch: Long): Boolean {
        if (epoch != eventEpoch) return false
        return when (val current = state) {
            is ShellChildState.Spawning -> current.attempt == attempt && current.form == form
            is ShellChildState.Restarting -> current.attempt == attempt && current.form == form
            ShellChildState.Off, is ShellChildState.Ready, is ShellChildState.Failed -> false
        }
    }

    /** A child still starting after [readyTimeoutMs] is a `su` that will not answer: kill it. */
    private fun readyTimedOut(owned: Child) {
        val stuck = lock.withLock {
            child === owned && (state is ShellChildState.Spawning || state is ShellChildState.Restarting)
        }
        if (!stuck) return
        owned.killReason = ShellChildReason.READY_TIMEOUT
        runCatching { owned.process.outputStream.close() }
        runCatching { owned.process.destroyForcibly() }
    }

    private fun readFrames(owned: Child, attempt: Int, form: Int): Thread =
        Thread({
            runCatching {
                while (true) {
                    val frame = ShellChildFrames.read(owned.process.inputStream) ?: break
                    when (frame.type) {
                        ShellChildFrames.READY -> onReady(owned, attempt, form, frame.payload)
                        ShellChildFrames.ADOPT_OK, ShellChildFrames.ADOPT_FAIL -> {
                            val waiter = pending
                            if (waiter != null && waiter.id == frame.id) waiter.reply.offer(frame)
                        }
                        else -> Unit
                    }
                }
            }
            streamEnded(owned)
        }, "contigua-shellchild-reader").apply {
            isDaemon = true
            start()
        }

    /**
     * The frame stream ended. EOF is the child's own exit, which the watcher
     * reports; a corrupt or oversized frame from a child that still runs is
     * not, so it is stopped instead of sitting Ready until a route times out.
     */
    private fun streamEnded(owned: Child) {
        val live = lock.withLock { child === owned } && owned.killReason == null
        if (!live) return
        runCatching { owned.process.outputStream.close() }
        val exited = runCatching { owned.process.waitFor(STREAM_END_GRACE_MS, TimeUnit.MILLISECONDS) }
            .getOrDefault(false)
        if (exited) return
        owned.killReason = ShellChildReason.BAD_FRAME
        log("shell child: frame stream broken, killed")
        runCatching { owned.process.destroyForcibly() }
    }

    /** The child says who it is; a child that is not the shell user is killed, never used. */
    private fun onReady(owned: Child, attempt: Int, form: Int, payload: ByteArray) {
        val ready = ShellChildFrames.parseReady(payload)
        val refusal = shellChildReadyRefusal(ready)
        if (ready == null || refusal != null) {
            log("shell child: ready refused reason=$refusal form=$form")
            owned.killReason = refusal
            runCatching { owned.process.outputStream.close() }
            runCatching { owned.process.destroyForcibly() }
            return
        }
        log(
            "shell child: ready pid=${ready.pid} uid=${ready.uid} gid=${ready.gid} " +
                "groups=${ready.groups.size} groups_missing=${shellChildMissingGroups(ready.groups)} form=$form",
        )
        onEvent(ShellChildEvent.ChildReady(attempt, form, ready.pid))
    }

    private fun watchExit(owned: Child, reader: Thread, attempt: Int, form: Int) {
        Thread({
            val code = runCatching { owned.process.waitFor() }.getOrDefault(-1)
            // Let the reader take the last frames before the state changes.
            runCatching { reader.join(READER_JOIN_MS) }
            val readyMs = readyDurationMs()
            val mine = lock.withLock {
                if (child === owned) {
                    child = null
                    true
                } else {
                    false
                }
            }
            if (!mine) return@Thread
            // A route waiting on this child hears now, not at its timeout.
            pending?.reply?.offer(ShellChildFrame(DIED, 0, ByteArray(0)))
            val reason = owned.killReason ?: shellChildExitReason(code)
            log("shell child: exit code=$code form=$form")
            onEvent(ShellChildEvent.ChildDied(attempt, form, reason, readyMs))
        }, "contigua-shellchild-watcher").apply {
            isDaemon = true
            start()
        }
    }

    private fun readyDurationMs(): Long = lock.withLock {
        if (readyAtMs == 0L) 0L else (nowMs() - readyAtMs).coerceAtLeast(0L)
    }

    /** The child's stderr could carry a path or a line; keep counts only. */
    private fun drainErrors(started: Process) {
        Thread({
            var lines = 0
            var fatal = 0
            var exceptions = 0
            var errors = 0
            runCatching {
                started.errorStream.bufferedReader().useLines { sequence ->
                    for (line in sequence) {
                        lines += 1
                        when {
                            line.contains("FATAL EXCEPTION") -> fatal += 1
                            line.contains("Exception") -> exceptions += 1
                            line.contains("Error") -> errors += 1
                        }
                    }
                }
            }
            if (lines > 0) {
                log("shell child: stderr lines=$lines fatal=$fatal exceptions=$exceptions errors=$errors")
            }
        }, "contigua-shellchild-stderr").apply {
            isDaemon = true
            start()
        }
    }

    private fun kill() {
        val current = lock.withLock {
            val running = child
            child = null
            running
        } ?: return
        pending?.reply?.offer(ShellChildFrame(DIED, 0, ByteArray(0)))
        // EOF on stdin is the child's own exit path; destroy is only the guard.
        runCatching { current.process.outputStream.close() }
        Thread({ terminate(current.process, SHELL_STOP_TIMEOUT_MS) }, "contigua-shellchild-kill").apply {
            isDaemon = true
            start()
        }
    }

    private fun terminate(process: Process, timeoutMs: Long) {
        runCatching { process.outputStream.close() }
        val half = (timeoutMs / 2).coerceAtLeast(1L)
        if (runCatching { process.waitFor(half, TimeUnit.MILLISECONDS) }.getOrDefault(false)) return
        runCatching { process.destroyForcibly() }
        runCatching { process.waitFor(half, TimeUnit.MILLISECONDS) }
    }

    private class Pending(val id: Int) {
        val reply = LinkedBlockingQueue<ShellChildFrame>(1)
    }

    private companion object {
        /**
         * `app_process` plus a DeckService constructor: 4.1 s cold and 0.37 s
         * warm on the API 36 emulator; a `su` that waits longer will not answer.
         */
        const val READY_TIMEOUT_MS = 8_000L
        const val ADOPT_FLOOR_MS = 2_000L
        const val READER_JOIN_MS = 200L

        /** How long a child whose frames broke may take to exit on its stdin's EOF before it is killed. */
        const val STREAM_END_GRACE_MS = 500L

        /** The watcher's own marker for a route waiting on a child that died. */
        const val DIED = -1
    }
}

/** One `su` command line started, or null when it cannot be. */
internal fun startShellProcess(argv: List<String>): Process? = try {
    ProcessBuilder(argv).start()
} catch (_: IOException) {
    null
} catch (_: SecurityException) {
    null
}
