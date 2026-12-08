// Export Diagnostics… (SET-WIN-11, MENU-1): the export Help's one item calls.
// It gathers the snapshot
// (Diagnostics.swift says what may be in it), reads this process's own recent
// log, and saves the report where the person chooses. Nothing is sent anywhere.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import Foundation
import OSLog
import UniformTypeIdentifiers

enum DiagnosticsLogReader {
    /// The last `DiagnosticsReport.logWindow` of this process's own entries in
    /// the app's subsystem, each line redacted. A refusal is reported by code.
    static func read(now: Date = Date()) -> DiagnosticsLogSlice {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = store.position(date: now.addingTimeInterval(-DiagnosticsReport.logWindow))
            let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
            var lines: [String] = []
            for case let entry as OSLogEntryLog in try store.getEntries(at: position, matching: predicate) {
                lines.append(DiagnosticsReport.logLine(secondsBefore: now.timeIntervalSince(entry.date),
                                                       category: entry.category,
                                                       level: levelToken(entry.level),
                                                       message: entry.composedMessage))
                if lines.count > DiagnosticsReport.maxLogEntries { lines.removeFirst() }
            }
            return .lines(lines)
        } catch {
            return .unavailable(code: (error as NSError).code)
        }
    }

    static func levelToken(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        case .undefined: return "undefined"
        @unknown default: return "other"
        }
    }
}

@MainActor
extension ConnectionController {
    /// Records one link step in the diagnostics ring: closed tokens only.
    func recordDiagnostics(_ step: LinkTransition, current: Bool) {
        let elapsed = Int64((ProcessInfo.processInfo.systemUptime - diagnosticsEpoch) * 1000)
        diagnosticsRing.record(DiagnosticsEntry(elapsedMs: elapsed, machine: current ? "link" : "link.other",
                                                from: step.from.token, event: step.event.token,
                                                to: step.to.token))
    }

    /// What this Mac reports about itself right now (SET-WIN-11).
    func diagnosticsSnapshot(codeSigning: BundleSigningKind) -> MacDiagnosticsSnapshot {
        let info = Bundle.main.infoDictionary
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "other"
        #endif
        let appex = Bundle.main.bundleURL.appendingPathComponent(FilesBundleSupport.extensionPath)
        return MacDiagnosticsSnapshot(
            appVersion: MCPProtocol.appVersion(info),
            buildNumber: (info?["CFBundleVersion"] as? String) ?? "unknown",
            osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            arch: arch,
            wireProtocol: PathVersion.current,
            mcpProtocol: MCPProtocol.version,
            codeSigning: codeSigning,
            filesExtension: FileManager.default.fileExists(atPath: appex.path),
            appGroup: FilesBundleSupport.group(info) != nil,
            localNetworkDenied: browseDenied,
            discoveredPhones: discovered.count,
            mcpEnabled: mcp.enabled,
            mcpClients: mcp.clientCount,
            pairedPhones: rememberedPhones.count,
            link: link.token,
            openWindows: windows.openWindowCount,
            namedProfile: !profile.isDefault)
    }

    /// The report text, read off the main thread where it can be (the log).
    func diagnosticsReport(at date: Date = Date()) async -> String {
        let snapshot = diagnosticsSnapshot(codeSigning: signingCapabilities.signing)
        let linkStats = diagnosticsLink()
        let ring = diagnosticsRing
        let log = await Task.detached(priority: .userInitiated) { DiagnosticsLogReader.read(now: date) }.value
        return DiagnosticsReport.render(snapshot: snapshot, link: linkStats, ring: ring, log: log, at: date)
    }

    /// The front window's content-free numbers for the report's `[link]` line
    /// (SET-WIN-11): counts, timings and rates only. Nil with no window open.
    func diagnosticsLink() -> LinkDiagnostics? {
        guard let window = windows.frontController() else { return nil }
        let stats = window.stats.snapshot(now: ProcessInfo.processInfo.systemUptime,
                                          tcpInfo: windows.session.currentTCPInfo())
        return LinkDiagnostics(paths: windows.session.livePathCount,
                               rttMs: stats.tcpSrttMs,
                               rttvarMs: stats.tcpRttvar,
                               e2eP95Ms: stats.e2eP95Ms,
                               rxFps: stats.rxFps,
                               kbps: stats.bytesPerSecond * 8 / 1000,
                               targetKbps: stats.phone.map { Double($0.targetBps) / 1000 },
                               freezeCount: stats.freezeCount,
                               dropEpisodes: stats.phone?.dropEpisodes ?? 0)
    }

    /// Export Diagnostics…: Help's one item calls this (SET-WIN-11, MENU-1).
    /// The save panel shows the caption; the person picks where the file goes.
    func exportDiagnostics() {
        let now = Date()
        Task { @MainActor in
            let text = await diagnosticsReport(at: now)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = DiagnosticsReport.fileName(at: now)
            panel.allowedContentTypes = [.plainText]
            panel.canCreateDirectories = true
            panel.message = DiagnosticsReport.caption
            BackgroundMode.activateApp()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let data = Data(text.utf8)
                try data.write(to: url, options: .atomic)
                Log.app.notice("diagnostics: exported bytes=\(data.count, privacy: .public)")
            } catch {
                let code = (error as NSError).code
                Log.app.error("diagnostics: export failed code=\(code, privacy: .public)")
            }
        }
    }
}
