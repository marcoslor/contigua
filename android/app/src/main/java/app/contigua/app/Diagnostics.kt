package app.contigua.app

import app.contigua.ui.DeckUiState
import app.contigua.ui.KeepRunningState
import app.contigua.ui.ShizukuUiState

/**
 * Export diagnostics (docs/specs/phone-app.md PHONE-25): the pure half, with
 * no Android imports so every rule is a JVM test.
 *
 * A report is a UTF-8 text file the person can read before they share it. It
 * carries versions, health states, counts, the last state-machine transitions
 * and nothing else — never text, names, paths, Wi-Fi names, pairing codes or
 * key material (AGENTS.md "Never trade away", CONV-PD-05).
 *
 * Privacy holds by construction and then by a filter: the snapshot has no
 * field that can hold a person's value, and every string that reaches the
 * file passes [DiagnosticsToken.clean] or [DiagnosticsRedactor.redact].
 */

/**
 * What a single value may be: a closed token such as `Failed(bind_failed/RemoteException)`,
 * a version or a count — no spaces or quotes, and nothing the redactor would
 * scrub. Callers pass closed tokens; this is the net under them, not the guarantee.
 */
object DiagnosticsToken {
    private val allowed = Regex("^[A-Za-z0-9_.:()+,/-]{1,64}$")

    /** The value when it is token-shaped and carries nothing the redactor scrubs, else `<redacted>`. */
    fun clean(value: String): String =
        if (allowed.matches(value) && DiagnosticsRedactor.redact(value) == value) value else REDACTED

    const val REDACTED = "<redacted>"
}

/** A `describe()` string as one token: `WaitingRetry(2, bind_timeout)` → `WaitingRetry(2,bind_timeout)`. */
fun String.diagnosticsToken(): String = replace(" ", "")

/** One state-machine step: closed tokens only. */
data class DiagnosticsEntry(
    /** Milliseconds since this process started recording. */
    val elapsedMs: Long,
    val machine: String,
    val from: String,
    val event: String,
    val to: String,
    val token: String? = null,
) {
    /** One line, the same for the same entry: `+1234ms shell NoBinder --Started--> NoBinder`. */
    fun line(): String {
        val base = "+${elapsedMs}ms ${DiagnosticsToken.clean(machine)} ${DiagnosticsToken.clean(from)}" +
            " --${DiagnosticsToken.clean(event)}--> ${DiagnosticsToken.clean(to)}"
        return token?.let { "$base [${DiagnosticsToken.clean(it)}]" } ?: base
    }
}

/** The last [capacity] transitions, oldest first; a full ring drops its oldest. Not thread-safe. */
class DiagnosticsRingBuffer(capacity: Int = DEFAULT_CAPACITY) {
    val capacity: Int = maxOf(1, capacity)
    private val storage = ArrayDeque<DiagnosticsEntry>(this.capacity)

    /** Every entry ever recorded, so the report can say how many fell out. */
    var recorded: Int = 0
        private set

    fun record(entry: DiagnosticsEntry) {
        recorded++
        if (storage.size == capacity) storage.removeFirst()
        storage.addLast(entry)
    }

    /** Oldest first. */
    fun entries(): List<DiagnosticsEntry> = storage.toList()

    val size: Int get() = storage.size
    val dropped: Int get() = recorded - storage.size

    companion object {
        const val DEFAULT_CAPACITY = 200
    }
}

/**
 * Scrubs a free-text line of everything that could name or locate a person.
 * The rules run in order; each placeholder is something no later rule matches.
 * The same rules as the Mac's `DiagnosticsRedactor`.
 */
object DiagnosticsRedactor {
    private val rules: List<Pair<Regex, String>> = listOf(
        // Links before paths and emails: a URL carries both.
        Regex("""\b[A-Za-z][A-Za-z0-9+.-]*://[^\s"'<>]+""") to "<url>",
        Regex("""[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+""") to "<email>",
        // Key material, fingerprints and nonces: any long hex run (64-hex keys included).
        Regex("""(?i)\b[0-9a-f]{32,}\b""") to "<hex>",
        // Shared storage, app data, home and temp folders.
        Regex(
            """~/[^\s"'<>]*|/(?:storage|sdcard|data|mnt|Users|home|var|private|tmp|Volumes|Library)""" +
                """(?:/[^\s"'<>]*)?(?!\w)""",
        ) to "<path>",
        // A hardware address before IPv6, which it resembles.
        Regex("""(?i)\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b""") to "<mac>",
        // IPv6: a "::" or at least four groups, so a time such as 12:34:56 stays.
        Regex("""(?i)(?<![\w:.])(?=[0-9a-f:]*::|(?:[0-9a-f]{1,4}:){4})[0-9a-f:]{3,}(?:%[\w.]+)?(?![\w:])""") to "<ip>",
        Regex("""\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b""") to "<ip>",
        // Pairing codes: "123 456", "123-456" or "123456".
        Regex("""\b\d{3}[ -]\d{3}\b|\b\d{6}\b""") to "<code>",
        // Wi-Fi names written as key=value.
        Regex("""(?i)\b(?:ssid|wifi|wi-fi)\s*[:=]\s*\S+""") to "ssid=<ssid>",
        // Quoted text: a name, a title or a message body.
        Regex(""""[^"\n]*[^"\n\s][^"\n]*"""") to "\"<text>\"",
        Regex("""'[^'\n]*[^'\n\s][^'\n]*'""") to "'<text>'",
        Regex("""“[^”\n]*”""") to "“<text>”",
    )

    /** The longest a redacted line may be: a log line, not a document. */
    const val MAX_LINE_LENGTH = 300

    fun redact(text: String): String {
        var out = text
        for ((regex, replacement) in rules) out = regex.replace(out, Regex.escapeReplacement(replacement))
        out = out.replace('\n', ' ')
        return if (out.length > MAX_LINE_LENGTH) out.take(MAX_LINE_LENGTH) + "…" else out
    }
}

/** Shizuku's state as the onboarding row reads it, as a report token. */
enum class ShizukuDiagnostics(val token: String) {
    NOT_INSTALLED("not_installed"),
    NOT_RUNNING("not_running"),
    NO_PERMISSION("no_permission"),
    GRANTED("granted"),
}

/**
 * Everything the phone reports about itself. No field can hold a Mac name, a
 * fingerprint, a Wi-Fi name or a code: each is a version, a token, a flag or a count.
 */
data class PhoneDiagnosticsSnapshot(
    val appVersion: String,
    val versionCode: Long,
    val androidRelease: String,
    val sdkInt: Int,
    val abi: String,
    val wireProtocol: Int,
    val shizuku: ShizukuDiagnostics,
    /** The shell binding's state token (`ShellState.describe`). */
    val shellState: String,
    /** The binding's last failure token, or null while it is not failed. */
    val shellFailure: String?,
    val rootDropFailed: Boolean,
    val serviceRunning: Boolean,
    val listening: Boolean,
    /** The port the server is bound to, or a value <= 0 while it is not bound. */
    val listeningPort: Int,
    val allowConnections: Boolean,
    val allowPairings: Boolean,
    val keepRunning: Boolean,
    val batteryExempt: Boolean,
    val notificationsGranted: Boolean,
    val listenerGranted: Boolean,
    val pairedMacs: Int,
    val sessionActive: Boolean,
    val openWindows: Int,
)

/** What only the platform knows: versions and the shell's own state, read by `DiagnosticsExport`. */
data class PhoneDiagnosticsPlatform(
    val appVersion: String,
    val versionCode: Long,
    val androidRelease: String,
    val sdkInt: Int,
    val abi: String,
    val wireProtocol: Int,
    val shellState: String,
    val shellFailure: ShellFailure?,
    val serviceRunning: Boolean,
    val batteryExempt: Boolean,
    val listenerGranted: Boolean,
)

/**
 * The snapshot from the home's own state. The UI state carries Mac names, the
 * Wi-Fi name and a pending pairing code; only their counts and flags cross here.
 */
fun diagnosticsSnapshot(ui: DeckUiState, platform: PhoneDiagnosticsPlatform): PhoneDiagnosticsSnapshot =
    PhoneDiagnosticsSnapshot(
        appVersion = platform.appVersion,
        versionCode = platform.versionCode,
        androidRelease = platform.androidRelease,
        sdkInt = platform.sdkInt,
        abi = platform.abi,
        wireProtocol = platform.wireProtocol,
        shizuku = when (ui.shizuku) {
            ShizukuUiState.NOT_INSTALLED -> ShizukuDiagnostics.NOT_INSTALLED
            ShizukuUiState.NOT_RUNNING -> ShizukuDiagnostics.NOT_RUNNING
            ShizukuUiState.PERMISSION_NEEDED -> ShizukuDiagnostics.NO_PERMISSION
            ShizukuUiState.READY -> ShizukuDiagnostics.GRANTED
        },
        shellState = platform.shellState,
        shellFailure = platform.shellFailure?.describe(),
        rootDropFailed = platform.shellFailure?.isRootDropFailure() == true,
        serviceRunning = platform.serviceRunning,
        listening = ui.port > 0,
        listeningPort = ui.port,
        allowConnections = ui.allowConnections,
        allowPairings = ui.allowPairings,
        keepRunning = ui.keepRunning != KeepRunningState.OFF,
        batteryExempt = platform.batteryExempt,
        notificationsGranted = ui.notificationsGranted,
        listenerGranted = platform.listenerGranted,
        pairedMacs = ui.paired.size,
        sessionActive = ui.connectedMac != null,
        openWindows = ui.windows,
    )

object DiagnosticsReport {
    const val FORMAT = 1
    const val FILE_NAME = "contigua-phone-diagnostics.txt"
    private val knownAbis = setOf("arm64-v8a", "armeabi-v7a", "x86_64", "x86", "riscv64", "unknown")

    private fun cleanAbi(value: String): String =
        if (value in knownAbis) value else DiagnosticsToken.REDACTED

    /** `contigua-phone-diagnostics-20261130T123456Z.txt`, in UTC. */
    fun fileName(epochMs: Long): String = "contigua-phone-diagnostics-${stamp(epochMs)}.txt"

    fun stamp(epochMs: Long): String {
        val format = java.text.SimpleDateFormat("yyyyMMdd'T'HHmmss'Z'", java.util.Locale.ROOT)
        format.timeZone = java.util.TimeZone.getTimeZone("UTC")
        return format.format(java.util.Date(epochMs))
    }

    fun render(snapshot: PhoneDiagnosticsSnapshot, ring: List<DiagnosticsEntry>, ringCapacity: Int,
               ringDropped: Int, epochMs: Long): String {
        val s = snapshot
        fun t(value: String) = DiagnosticsToken.clean(value)
        val lines = mutableListOf(
            "Contigua diagnostics (phone)",
            "format: $FORMAT",
            "generated_utc: ${stamp(epochMs)}",
            "privacy: versions, health states, counts and state transitions only; " +
                "never text, names, paths, Wi-Fi names, codes or keys",
            "",
            "[versions]",
            "app_version: ${t(s.appVersion)}",
            "version_code: ${s.versionCode}",
            "android: ${t(s.androidRelease)}",
            "sdk: ${s.sdkInt}",
            "abi: ${cleanAbi(s.abi)}",
            "wire_protocol: ${s.wireProtocol}",
            "",
            "[health]",
            "shizuku: ${s.shizuku.token}",
            "shell_binding: ${t(s.shellState)}",
            "shell_failure: ${s.shellFailure?.let(::t) ?: "none"}",
            "root_drop: ${if (s.rootDropFailed) "failed" else "ok"}",
            "service_running: ${s.serviceRunning}",
            "listening: ${s.listening}",
            "listening_port=${if (s.listeningPort > 0) s.listeningPort.toString() else "none"}",
            "allow_connections: ${s.allowConnections}",
            "allow_pairings: ${s.allowPairings}",
            "keep_running: ${s.keepRunning}",
            "battery_exempt: ${s.batteryExempt}",
            "notifications_permission: ${s.notificationsGranted}",
            "notification_listener: ${s.listenerGranted}",
            "paired_macs: ${s.pairedMacs}",
            "session_active: ${s.sessionActive}",
            "open_windows: ${s.openWindows}",
            "",
            "[transitions] ${ring.size} of max $ringCapacity, $ringDropped dropped",
        )
        // Every string above went through [DiagnosticsToken.clean]; the rest are numbers and flags.
        ring.mapTo(lines) { it.line() }
        lines.add("")
        return lines.joinToString("\n")
    }
}

/**
 * The process's one transition ring: the shell binding, Shizuku and the
 * foreground service record here, the export reads it.
 */
object DiagnosticsLog {
    private val ring = DiagnosticsRingBuffer()
    private val start = System.nanoTime()

    fun record(machine: String, from: String, event: String, to: String, token: String? = null) {
        val elapsed = (System.nanoTime() - start) / 1_000_000
        synchronized(ring) { ring.record(DiagnosticsEntry(elapsed, machine, from, event, to, token)) }
    }

    /** The ring's entries, capacity and dropped count, read at once. */
    fun snapshot(): Triple<List<DiagnosticsEntry>, Int, Int> =
        synchronized(ring) { Triple(ring.entries(), ring.capacity, ring.dropped) }
}
