package app.contigua.app

import app.contigua.ui.DeckUiState
import app.contigua.ui.KeepRunningState
import app.contigua.ui.PairedMacUi
import app.contigua.ui.PendingPairingUi
import app.contigua.ui.ShizukuUiState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Export diagnostics (docs/specs/phone-app.md PHONE-25): the ring, the
 * redactor and the report are pure, so the privacy promise is proved by
 * feeding them a person's values and reading the file back.
 */
class DiagnosticsReportTest {

    // Synthetic personal values: none of these may reach a report.
    private val macName = "Alice's MacBook Pro"
    private val otherMac = "Bob Studio"
    private val ssid = "AliceHome-5G"
    private val pairingCode = "123 456"
    private val key = "a1b2c3d4".repeat(8)
    private val path = "/storage/emulated/0/Download/secret.pdf"
    private val dataPath = "/data/user/0/app.contigua/files/identity.json"
    private val link = "https://example.com/private?token=abc"
    private val email = "alice@example.com"
    private val ip = "192.168.1.23"
    private val clientId = "c0ffee00-1111-2222-3333-444455556666"

    private val personal = listOf(macName, otherMac, "SSID=$ssid", pairingCode, key, path, dataPath, link, email, ip)
    private val fragments = listOf("Alice", "alice", "Bob", "AliceHome-5G", "secret.pdf", "example.com", "identity.json",
        "192.168", "a1b2c3d4a1b2c3d4", clientId)

    private fun entry(n: Long, token: String? = null) =
        DiagnosticsEntry(n, "shell", "NoBinder", "Started", "NoBinder", token)

    private fun ui() = DeckUiState(
        onboardingDone = true,
        enabled = true,
        keepRunning = KeepRunningState.ON_EXEMPT,
        allowConnections = true,
        allowPairings = false,
        shizukuInstalled = true,
        shizukuRunning = true,
        shizukuGranted = true,
        port = 4711,
        connectedMac = macName,
        windows = 3,
        paired = listOf(PairedMacUi(clientId, macName, 1L, connected = true), PairedMacUi("c2", otherMac, 2L)),
        pending = PendingPairingUi("r1", otherMac, pairingCode),
        versionSentence = "Update Contigua on $macName",
        notificationsGranted = true,
        wifiName = ssid,
        shizuku = ShizukuUiState.READY,
    )

    private fun platform(failure: ShellFailure? = null) = PhoneDiagnosticsPlatform(
        appVersion = "0.2.0",
        versionCode = 149,
        androidRelease = "15",
        sdkInt = 35,
        abi = "arm64-v8a",
        wireProtocol = 4,
        shellState = "Failed(bind_failed/RemoteException)",
        shellFailure = failure,
        serviceRunning = true,
        batteryExempt = true,
        listenerGranted = false,
    )

    // ---- the ring ------------------------------------------------------

    @Test
    fun `the ring keeps the last 200 in order and counts what fell out`() {
        // [PHONE-25]
        val ring = DiagnosticsRingBuffer()
        assertEquals(200, ring.capacity)
        for (n in 0L until 250L) ring.record(entry(n))
        assertEquals(200, ring.size)
        assertEquals(50, ring.dropped)
        assertEquals((50L until 250L).toList(), ring.entries().map { it.elapsedMs })
    }

    @Test
    fun `a small ring evicts one at a time`() {
        // [PHONE-25]
        val ring = DiagnosticsRingBuffer(capacity = 3)
        for (n in 1L..3L) ring.record(entry(n))
        ring.record(entry(4))
        assertEquals(listOf(2L, 3L, 4L), ring.entries().map { it.elapsedMs })
        ring.record(entry(5))
        ring.record(entry(6))
        assertEquals(listOf(4L, 5L, 6L), ring.entries().map { it.elapsedMs })
        assertEquals(3, ring.dropped)
    }

    @Test
    fun `an entry formats the same every time`() {
        // [PHONE-25]
        assertEquals("+12ms shell NoBinder --Started--> NoBinder [busy]", entry(12, "busy").line())
        assertEquals(entry(12, "busy").line(), entry(12, "busy").line())
        assertEquals("+7ms shell NoBinder --Started--> NoBinder", entry(7).line())
    }

    @Test
    fun `the shell machine's descriptions survive the token filter`() {
        // [PHONE-25]
        val states = listOf(
            ShellState.NoBinder(),
            ShellState.NeedsPermission(),
            ShellState.Binding(2),
            ShellState.Routing(1),
            ShellState.WaitingRetry(2, ShellFailure(ShellFailure.BIND_TIMEOUT)),
            ShellState.Ready,
            ShellState.Failed(ShellFailure(ShellFailure.BIND_FAILED, "RemoteException")),
        )
        for (state in states) {
            val token = state.describe().diagnosticsToken()
            assertEquals(token, DiagnosticsToken.clean(token))
        }
    }

    // ---- the redactor --------------------------------------------------

    @Test
    fun `the redactor scrubs every kind of personal value`() {
        // [PHONE-25]
        val cases = listOf(
            "opened $path ok" to "opened <path> ok",
            "read $dataPath" to "read <path>",
            "fetch $link done" to "fetch <url> done",
            "mail $email" to "mail <email>",
            "dial $ip:7000" to "dial <ip>",
            "dial fe80::1c2b:3a4d:5e6f:7081%wlan0 now" to "dial <ip> now",
            "key $key" to "key <hex>",
            "code $pairingCode" to "code <code>",
            "code 654321" to "code <code>",
            "joined SSID=$ssid" to "joined ssid=<ssid>",
            "mac \"$macName\"" to "mac \"<text>\"",
            "hw 3c:22:fb:01:02:03" to "hw <mac>",
        )
        for ((input, want) in cases) assertEquals(input, want, DiagnosticsRedactor.redact(input))
    }

    @Test
    fun `the redactor leaves states, counts and times alone`() {
        // [PHONE-25]
        for (line in listOf("shell: Binding(1) --BindSucceeded--> Routing(1)", "frames=42 at 12:34:56",
            "android 15 sdk 35", "/database is not a path")) {
            assertEquals(line, DiagnosticsRedactor.redact(line))
        }
    }

    @Test
    fun `the token filter refuses anything that is not a token`() {
        // [PHONE-25]
        for (value in personal) assertEquals(value, DiagnosticsToken.REDACTED, DiagnosticsToken.clean(value))
        assertEquals("Failed(bind_failed/RemoteException)", DiagnosticsToken.clean("Failed(bind_failed/RemoteException)"))
    }

    // ---- the report ----------------------------------------------------

    @Test
    fun `a home full of names, a Wi-Fi name, a code and keys renders none of them`() {
        // [PHONE-25] Every way in: the home's state, a failure token, and the
        // ring's fields.
        val ring = DiagnosticsRingBuffer()
        for (value in personal) ring.record(DiagnosticsEntry(1, value, value, value, value, value))
        val snapshot = diagnosticsSnapshot(ui(), platform(ShellFailure(path, email)))
            .copy(appVersion = link, androidRelease = macName, abi = ssid, shellState = key)
        val text = DiagnosticsReport.render(snapshot, ring.entries(), ring.capacity, ring.dropped, 0L)
        for (value in personal + fragments) assertFalse("the report leaks $value", text.contains(value))
        assertFalse(text.contains("@"))
        assertFalse(text.contains("/storage"))
        assertFalse(text.contains("/data/"))
    }

    @Test
    fun `the report says what it holds, the same way every time`() {
        // [PHONE-25]
        val ring = DiagnosticsRingBuffer().apply { record(entry(10)) }
        val snapshot = diagnosticsSnapshot(ui(), platform(ShellFailure(ShellFailure.SHELL_NO_SU)))
        val text = DiagnosticsReport.render(snapshot, ring.entries(), ring.capacity, ring.dropped, 0L)
        assertEquals(text, DiagnosticsReport.render(snapshot, ring.entries(), ring.capacity, ring.dropped, 0L))
        for (line in listOf(
            "Contigua diagnostics (phone)", "generated_utc: 19700101T000000Z", "app_version: 0.2.0",
            "version_code: 149", "android: 15", "sdk: 35", "abi: arm64-v8a", "wire_protocol: 4",
            "shizuku: granted", "shell_binding: Failed(bind_failed/RemoteException)",
            "shell_failure: shell_no_su", "root_drop: failed", "service_running: true", "listening: true",
            "listening_port=4711",
            "allow_connections: true", "allow_pairings: false", "keep_running: true", "battery_exempt: true",
            "notifications_permission: true", "notification_listener: false", "paired_macs: 2",
            "session_active: true", "open_windows: 3", "[transitions] 1 of max 200, 0 dropped",
            "+10ms shell NoBinder --Started--> NoBinder",
        )) {
            assertTrue("missing $line", text.lines().contains(line))
        }
    }

    @Test
    fun `the report names the listening port or none, and nothing else about the network`() {
        // [PHONE-25] The port is the one network fact the report carries; it
        // is a number, never an address, an SSID or a path.
        val listening = DiagnosticsReport.render(
            diagnosticsSnapshot(ui(), platform()), emptyList(), 200, 0, 0L,
        )
        val closed = DiagnosticsReport.render(
            diagnosticsSnapshot(ui().copy(port = -1), platform()), emptyList(), 200, 0, 0L,
        )
        val openLine = listening.lines().first { it.startsWith("listening_port=") }
        val closedLine = closed.lines().first { it.startsWith("listening_port=") }
        assertEquals("listening_port=4711", openLine)
        assertEquals("listening_port=none", closedLine)
        for (line in listOf(openLine, closedLine)) {
            assertFalse("the port line leaks the fixture address", line.contains(ip))
            assertFalse("the port line leaks the fixture Wi-Fi name", line.contains(ssid))
            assertFalse("the port line leaks a path", line.contains("/"))
            assertEquals(line, DiagnosticsRedactor.redact(line))
        }
    }

    @Test
    fun `shizuku's four states are tokens`() {
        // [PHONE-25]
        val tokens = ShizukuUiState.values().map { diagnosticsSnapshot(ui().copy(shizuku = it), platform()).shizuku.token }
        assertEquals(listOf("not_installed", "not_running", "no_permission", "granted"), tokens)
    }

    @Test
    fun `the file name is a UTC stamp and a new report replaces the old one`() {
        // [PHONE-25]
        assertEquals("contigua-phone-diagnostics-19700101T000000Z.txt", DiagnosticsReport.fileName(0L))
        val dir = Files.createTempDirectory("diag").toFile()
        try {
            val keep = File(dir, "drop.png").apply { writeText("x") }
            DiagnosticsExport.write(dir, DiagnosticsReport.fileName(0L), "one")
            val second = DiagnosticsExport.write(dir, DiagnosticsReport.fileName(1000L), "two")
            val reports = dir.listFiles()!!.filter { it.name.startsWith("contigua-phone-diagnostics") }
            assertEquals(listOf(second.name), reports.map { it.name })
            assertEquals("two", second.readText())
            assertTrue("a shared drop copy is not touched", keep.exists())
        } finally {
            dir.deleteRecursively()
        }
    }
}
