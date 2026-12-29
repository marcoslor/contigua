// Export Diagnostics… (docs/specs/settings.md SET-WIN-11, menus.md MENU-1):
// the ring, the redactor and the report are pure, so the privacy promise is
// proved here by feeding them a person's values and reading the file back.

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class DiagnosticsTests: XCTestCase {
    // Synthetic personal values: none of these may reach a report.
    private let phoneName = "Alice's Pixel 9"
    private let notificationText = "Dinner at 8? Love, Bob"
    private let filePath = "/Users/alice/secret.pdf"
    private let link = "https://example.com/private?token=abc"
    private let email = "alice@example.com"
    private let ipv4 = "192.168.1.23"
    private let ipv6 = "fe80::1c2b:3a4d:5e6f:7081%en0"
    private let key = String(repeating: "a1b2c3d4", count: 8)
    private let pairingCode = "123 456"
    private let ssid = "ssid=AliceHome"

    private var personalValues: [String] {
        [phoneName, notificationText, filePath, link, email, ipv4, ipv6, key, pairingCode, ssid]
    }

    /// Pieces of the values above: none may survive as a remnant either.
    private let fragments = ["Alice", "alice", "Bob", "secret.pdf", "example.com", "AliceHome",
                             "a1b2c3d4a1b2c3d4", "192.168", "fe80"]

    private func entry(_ n: Int, token: String? = nil) -> DiagnosticsEntry {
        DiagnosticsEntry(elapsedMs: Int64(n), machine: "link", from: "connecting", event: "welcome",
                         to: "online", token: token)
    }

    private func snapshot() -> MacDiagnosticsSnapshot {
        MacDiagnosticsSnapshot(appVersion: "0.2.0", buildNumber: "7", osVersion: "26.1.0", arch: "arm64",
                               wireProtocol: 4, mcpProtocol: "2025-06-18", codeSigning: .adHoc,
                               filesExtension: false, appGroup: true, localNetworkDenied: false,
                               discoveredPhones: 1, mcpEnabled: true, mcpClients: 2, pairedPhones: 3,
                               link: "offline(busy)", openWindows: 4, namedProfile: true)
    }

    // MARK: - The ring

    func testTheRingKeepsTheLast200InOrderAndCountsWhatFellOut() {
        // [SET-WIN-11]
        var ring = DiagnosticsRingBuffer()
        XCTAssertEqual(ring.capacity, 200)
        for n in 0..<250 { ring.record(entry(n)) }
        XCTAssertEqual(ring.count, 200)
        XCTAssertEqual(ring.dropped, 50)
        XCTAssertEqual(ring.entries.first?.elapsedMs, 50, "FIFO: the oldest 50 are gone")
        XCTAssertEqual(ring.entries.last?.elapsedMs, 249)
        XCTAssertEqual(ring.entries.map(\.elapsedMs), (50..<250).map(Int64.init))
    }

    func testASmallRingEvictsOneAtATime() {
        // [SET-WIN-11]
        var ring = DiagnosticsRingBuffer(capacity: 3)
        for n in 1...3 { ring.record(entry(n)) }
        XCTAssertEqual(ring.entries.map(\.elapsedMs), [1, 2, 3])
        ring.record(entry(4))
        XCTAssertEqual(ring.entries.map(\.elapsedMs), [2, 3, 4])
        ring.record(entry(5))
        ring.record(entry(6))
        XCTAssertEqual(ring.entries.map(\.elapsedMs), [4, 5, 6])
        XCTAssertEqual(ring.dropped, 3)
    }

    func testAnEntryFormatsTheSameEveryTime() {
        // [SET-WIN-11]
        let line = entry(1234, token: "busy").line
        XCTAssertEqual(line, "+1234ms link connecting --welcome--> online [busy]")
        XCTAssertEqual(line, entry(1234, token: "busy").line)
        XCTAssertEqual(entry(7).line, "+7ms link connecting --welcome--> online")
    }

    func testTheLinkMachinesTokensSurviveTheTokenFilter() {
        // [SET-WIN-11]
        let phone = PhoneRef(id: "dev-1", name: phoneName, model: "Pixel")
        for link: Link in [.idle, .connecting(phone), .online(phone), .reconnecting(phone),
                           .offline(phone, .full(3)), .needsPairing(phone), .pairing(phone, .contacting)] {
            XCTAssertEqual(DiagnosticsToken.clean(link.token), link.token)
            XCTAssertFalse(link.token.contains("Alice"))
        }
    }

    // MARK: - The redactor

    func testTheRedactorScrubsEveryKindOfPersonalValue() {
        // [SET-WIN-11]
        let cases: [(String, String)] = [
            ("opened \(filePath) ok", "opened <path> ok"),
            ("fetch \(link) done", "fetch <url> done"),
            ("mail \(email)", "mail <email>"),
            ("dial \(ipv4):7000", "dial <ip>"),
            ("dial \(ipv6) now", "dial <ip> now"),
            ("key \(key)", "key <hex>"),
            ("code \(pairingCode)", "code <code>"),
            ("code 654321", "code <code>"),
            ("joined \(ssid)", "joined ssid=<ssid>"),
            ("name \"\(phoneName)\"", "name \"<text>\""),
            ("tmp /tmp/x and /var/folders/a/b", "tmp <path> and <path>"),
            ("home ~/Documents/a.txt", "home <path>"),
            ("hw 3c:22:fb:01:02:03", "hw <mac>"),
        ]
        for (input, want) in cases {
            XCTAssertEqual(DiagnosticsRedactor.redact(input), want, input)
        }
    }

    func testTheRedactorLeavesStatesCountsAndTimesAlone() {
        // [SET-WIN-11]
        for line in ["link: connecting --welcome--> online", "frames=42 bytes=1200 at 12:34:56",
                     "version 26.1.0", "protocol 2025-06-18", "/database is not a path"] {
            XCTAssertEqual(DiagnosticsRedactor.redact(line), line)
        }
    }

    func testTheTokenFilterRefusesAnythingThatIsNotAToken() {
        // [SET-WIN-11]
        for value in personalValues {
            XCTAssertEqual(DiagnosticsToken.clean(value), "<redacted>", value)
        }
        XCTAssertEqual(DiagnosticsToken.clean("offline(busy)"), "offline(busy)")
        XCTAssertEqual(DiagnosticsToken.clean("bind_failed/RemoteException"), "bind_failed/RemoteException")
        XCTAssertEqual(DiagnosticsToken.clean("26.1.0"), "26.1.0")
    }

    func testALongLineIsCut() {
        // [SET-WIN-11]
        let out = DiagnosticsRedactor.redact(String(repeating: "x ", count: 400))
        XCTAssertEqual(out.count, DiagnosticsRedactor.maxLineLength + 1)
    }

    // MARK: - The report

    func testTheReportCarriesNoPersonalValueFedIntoAnyPart() {
        // [SET-WIN-11] [MENU-1] Every way in: the ring's tokens, the log's
        // messages and categories, and a snapshot string that is not a token.
        var ring = DiagnosticsRingBuffer()
        for value in personalValues {
            ring.record(DiagnosticsEntry(elapsedMs: 1, machine: value, from: value, event: value,
                                         to: value, token: value))
        }
        // A log message shows a person's words quoted (or as <private>); the
        // rest of a value's kinds appear bare.
        let logLines = personalValues.map {
            DiagnosticsReport.logLine(secondsBefore: 3, category: $0, level: "notice",
                                      message: "phone \"\(phoneName)\" said \"\($0)\" at \(filePath) via \(ipv4)")
        } + ["raw line with \(key) and \(email) and \(link) from \(ipv6) code \(pairingCode) \(ssid)"]
        var snap = snapshot()
        snap.link = phoneName
        snap.appVersion = filePath
        snap.osVersion = email
        let text = DiagnosticsReport.render(snapshot: snap, ring: ring, log: .lines(logLines),
                                            at: Date(timeIntervalSince1970: 0))
        for value in personalValues + fragments {
            XCTAssertFalse(text.contains(value), "the report leaks \(value)")
        }
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertFalse(text.contains("@"))
    }

    func testTheReportIsDeterministicAndSaysWhatItHolds() {
        // [SET-WIN-11]
        var ring = DiagnosticsRingBuffer()
        ring.record(entry(10))
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        let text = DiagnosticsReport.render(snapshot: snapshot(), ring: ring, log: .lines(["-1.0s app notice: up"]),
                                            at: at)
        XCTAssertEqual(text, DiagnosticsReport.render(snapshot: snapshot(), ring: ring,
                                                      log: .lines(["-1.0s app notice: up"]), at: at))
        for line in ["Contigua diagnostics (Mac)", "app_version: 0.2.0", "wire_protocol: 4", "arch: arm64",
                     "code_signing: ad_hoc", "app_group: true", "files_extension: false",
                     "local_network: allowed", "mcp_enabled: true", "mcp_clients: 2", "paired_phones: 3",
                     "link: offline(busy)", "open_windows: 4", "profile: named",
                     "[transitions] 1 of max 200, 0 dropped", "+10ms link connecting --welcome--> online",
                     "-1.0s app notice: up"] {
            XCTAssertTrue(text.contains(line), "missing \(line)")
        }
    }

    func testAnUnreadableLogIsReportedByCode() {
        // [SET-WIN-11]
        let text = DiagnosticsReport.render(snapshot: snapshot(), ring: DiagnosticsRingBuffer(),
                                            log: .unavailable(code: 13), at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("os_log: unavailable (13)"))
    }

    func testTheLinkBlockCarriesOnlyNumbersAndRedactsNothing() {
        // [SET-WIN-11] The front window's numbers, appended at the end: no
        // address, name, SSID or path can be in them, so the redactor leaves
        // the whole line as it is.
        let link = LinkDiagnostics(paths: 2, rttMs: 12, rttvarMs: 3, e2eP95Ms: 45.25,
                                   rxFps: 59.94, kbps: 8123.4, targetKbps: 10000,
                                   freezeCount: 1, dropEpisodes: 2)
        let text = DiagnosticsReport.render(snapshot: snapshot(), link: link,
                                            ring: DiagnosticsRingBuffer(), log: .lines([]),
                                            at: Date(timeIntervalSince1970: 0))
        let line = "[link] paths=2 rtt_ms=12 rttvar_ms=3 e2e_p95_ms=45.2 rx_fps=59.9"
            + " kbps=8123 target_kbps=10000 freeze_n=1 drop_ep=2"
        XCTAssertTrue(text.contains(line), "missing \(line)")
        XCTAssertEqual(DiagnosticsRedactor.redact(line), line)
        for value in personalValues + fragments {
            XCTAssertFalse(line.contains(value), "the link line leaks \(value)")
        }
        XCTAssertFalse(line.contains("/"))
        XCTAssertFalse(line.contains("@"))
    }

    func testTheLinkBlockSaysWhenNoWindowIsOpen() {
        // [SET-WIN-11]
        let text = DiagnosticsReport.render(snapshot: snapshot(), ring: DiagnosticsRingBuffer(),
                                            log: .lines([]), at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("[link] no_window"))
        XCTAssertFalse(text.contains("paths="))
    }

    func testTheFileNameIsAUTCStamp() {
        // [SET-WIN-11]
        XCTAssertEqual(DiagnosticsReport.fileName(at: Date(timeIntervalSince1970: 0)),
                       "contigua-diagnostics-19700101T000000Z.txt")
    }

    func testTheSigningKindIsAToken() {
        // [SET-WIN-11] The report names the same signature Settings does
        // (BundleSigning, SET-WIN-10), as one distinct token per kind.
        let tokens = BundleSigningKind.allCases.map(\.diagnosticsToken)
        XCTAssertEqual(tokens, ["developer_id", "local_certificate", "ad_hoc", "unsigned"])
        for token in tokens { XCTAssertEqual(DiagnosticsToken.clean(token), token) }
        let text = DiagnosticsReport.render(snapshot: snapshot(), ring: DiagnosticsRingBuffer(),
                                            log: .lines([]), at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("code_signing: ad_hoc"))
    }

    func testTheLiveLogSliceIsRedactedOrSaysWhy() {
        // [SET-WIN-11] The test host may refuse OSLogStore; either way the
        // result is a slice or a code, never a crash.
        switch DiagnosticsLogReader.read() {
        case .lines(let lines):
            XCTAssertLessThanOrEqual(lines.count, DiagnosticsReport.maxLogEntries)
            for line in lines { XCTAssertFalse(line.contains("/Users/")) }
        case .unavailable:
            break
        }
    }

    // MARK: - The two entry points share one export

    private func source(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Contigua/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testOnlyHelpCallsTheExport() throws {
        // [SET-WIN-11] [MENU-1] Help's one item is the only way in; Settings
        // carries no copy, so General still fits (SET-WIN-07).
        let settings = try source("SettingsViews.swift")
        XCTAssertFalse(settings.contains("exportDiagnostics"))
        XCTAssertFalse(settings.contains("Section(\"Diagnostics\")"))
        let export = try source("DiagnosticsExport.swift")
        XCTAssertTrue(export.contains("panel.message = DiagnosticsReport.caption"))
        XCTAssertEqual(DiagnosticsReport.caption,
                       "Includes versions, health status, recent state transitions and redacted logs. "
                       + "Never includes text, names, paths or keys.")
        let menu = try source("MenuBar.swift")
        let help = try XCTUnwrap(menu.range(of: "CommandGroup(replacing: .help)"))
        let tail = menu[help.upperBound...]
        XCTAssertTrue(tail.contains("controller.exportDiagnostics()"))
        XCTAssertTrue(tail.contains("Label(\"Export Diagnostics…\", systemImage: \"doc.text.magnifyingglass\")"))
    }
}
