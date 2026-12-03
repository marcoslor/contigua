// APK install from the Mac (docs/design/apk.md): prepares a dropped file's parts,
// streams them to the phone in APK_DATA frames and turns the reply into a sentence.

import AppKit
import ContiguaCore
import CryptoKit
import Foundation

/// What the installer needs from a session — the wire is a detail here, so a
/// test drives the install's phases without a phone.
protocol ApkChannel: AnyObject {
    func installApk(id: UInt32, files: [[String: Any]])
    func cancelApk(id: UInt32)
    func sendApkData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void)
}

extension Session: ApkChannel {}

/// A part ready to stream: a plain name, the file holding it, its size and SHA-256.
struct PreparedApkPart: Sendable {
    var name: String
    var file: URL
    var size: Int
    var sha256: String
}

enum ApkPreparation {
    /// Parts of `url` in a fresh 0700 folder (only zip entries are copied there; a plain
    /// .apk streams from where it is). The caller deletes `folder` when done.
    static func prepare(_ url: URL) throws -> (parts: [PreparedApkPart], folder: URL) {
        let (bundle, archive) = try ApkBundle.open(url)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("contigua-apk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let parts = try bundle.parts.map { part -> PreparedApkPart in
                guard let name = part.entry, let entry = archive.entries.first(where: { $0.name == name }) else {
                    return PreparedApkPart(name: part.name, file: url, size: part.size, sha256: try sha256(of: url))
                }
                let file = folder.appendingPathComponent(part.name)
                let sha = try archive.extract(entry, to: file)
                return PreparedApkPart(name: part.name, file: file, size: entry.size, sha256: sha)
            }
            return (parts, folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func sha256(of file: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw ApkBundleError.unreadable }
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One install at a time; the Deck shows its phase.
@MainActor
@Observable
final class ApkInstaller {
    enum Phase: Equatable {
        case idle
        /// The phone is paired but away: the install waits for the link (up to
        /// 120 s), with Cancel available (FILES-16).
        case waiting(String)
        case preparing(String)
        /// Sending: `fraction` is what the phone has written into its install session.
        case sending(String, fraction: Double)
        case installing(String)
        case finished(String, ok: Bool)
    }

    private(set) var phase: Phase = .idle
    var isBusy: Bool {
        switch phase {
        case .waiting, .preparing, .sending, .installing: true
        case .idle, .finished: false
        }
    }

    /// A second install's refusal, shown on the running install's own card for
    /// a few seconds (FILES-15): "Wait for the current install to finish." The
    /// running install's phase is untouched, so a refused drag never interrupts
    /// it and never opens a second card.
    private(set) var busyNotice: String?
    private var noticeTask: Task<Void, Never>?
    private let noticeHold: Duration
    private let sleep: @Sendable (Duration) async -> Void

    init(noticeHold: Duration = .seconds(5),
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.noticeHold = noticeHold
        self.sleep = sleep
    }

    /// Frames are ≤ 1 MiB on the wire; smaller chunks keep input and video responsive.
    static let chunkSize = 256 * 1024
    private static let inFlightLimit = 4

    private weak var session: (any ApkChannel)?
    private var id: UInt32 = 0
    private var displayName = ""
    private var parts: [PreparedApkPart] = []
    private var folder: URL?
    private var total = 0
    private var partIndex = 0
    private var reader: FileHandle?
    private var inFlight = 0
    private var cancelled = false
    private var clearTask: Task<Void, Never>?
    /// Called after a successful install (the app list is refreshed so the icon shows).
    var onInstalled: (() -> Void)?
    /// The person cancelled while the install was waiting for the phone: the
    /// controller drops the pending file.
    var onWaitingCancelled: (() -> Void)?

    /// The phone is paired but away: show the waiting phase instead of a
    /// silent wait (FILES-16). `install` replaces it when the link returns.
    func wait(for url: URL) {
        clearTask?.cancel()
        displayName = url.lastPathComponent
        phase = .waiting(displayName)
        cancelled = false
        self.session = nil
        Log.app.notice("apk: waiting for the phone")
    }

    /// The 120 s wait ran out with no phone.
    func waitingExpired() {
        guard case .waiting = phase else { return }
        finish("Your phone didn't connect.", ok: false, code: "wait_timeout")
    }

    func install(_ url: URL, session: any ApkChannel) {
        // A waiting install is this file: the phone returning starts it. Any
        // other busy phase is a real second install: it is refused in words on
        // the running install's card, which keeps its phase (FILES-15).
        if isBusy, case .waiting = phase {
            // fall through
        } else if isBusy {
            showNotice("Wait for the current install to finish.", code: "busy")
            return
        }
        discardNotice()
        clearTask?.cancel()
        displayName = url.lastPathComponent
        phase = .preparing(displayName)
        Log.app.notice("apk: preparing \(url.lastPathComponent, privacy: .private)")
        self.session = session
        Task.detached(priority: .userInitiated) {
            let result = Result { try ApkPreparation.prepare(url) }
            await MainActor.run { self.start(result) }
        }
    }

    private func start(_ result: Result<(parts: [PreparedApkPart], folder: URL), Error>) {
        switch result {
        case .failure(let error):
            finish((error as? ApkBundleError)?.message ?? ApkBundleError.unreadable.message, ok: false)
        case .success(let prepared):
            guard let session else { return finish("Lost the connection to the phone.", ok: false) }
            parts = prepared.parts
            folder = prepared.folder
            total = parts.reduce(0) { $0 + $1.size }
            id = UInt32.random(in: 1...UInt32.max)
            partIndex = 0
            cancelled = false
            phase = .sending(displayName, fraction: 0)
            Log.app.notice("apk: sending \(self.parts.count, privacy: .public) part(s), \(self.total, privacy: .public) bytes")
            session.installApk(id: id, files: parts.map { ["name": $0.name, "size": $0.size, "sha256": $0.sha256] })
            pump()
        }
    }

    /// Keeps up to `inFlightLimit` chunks queued on the connection.
    private func pump() {
        guard case .sending = phase, !cancelled, let session else { return }
        while inFlight < Self.inFlightLimit {
            if reader == nil {
                guard partIndex < parts.count else { return }
                reader = try? FileHandle(forReadingFrom: parts[partIndex].file)
                if reader == nil { return fail("Couldn't read that file.") }
            }
            let chunk = (try? reader?.read(upToCount: Self.chunkSize)) ?? nil
            guard let chunk, !chunk.isEmpty else {
                try? reader?.close()
                reader = nil
                partIndex += 1
                continue
            }
            inFlight += 1
            let id = self.id
            session.sendApkData(id: id, bytes: [UInt8](chunk)) { ok in
                Task { @MainActor in self.sent(id: id, ok: ok) }
            }
        }
    }

    private func sent(id: UInt32, ok: Bool) {
        guard id == self.id else { return }
        inFlight -= 1
        if !ok { return fail("Lost the connection to the phone.") }
        pump()
    }

    func cancel() {
        guard isBusy else { return }
        discardNotice()
        cancelled = true
        if id != 0 { session?.cancelApk(id: id) }
        if case .waiting = phase {
            onWaitingCancelled?()
            finish("Install cancelled.", ok: false)
        }
        if case .preparing = phase { finish("Install cancelled.", ok: false) }
    }

    func progress(id: UInt32, bytes: Int) {
        guard id == self.id, total > 0 else { return }
        if bytes >= total {
            phase = .installing(displayName)
            Log.app.notice("apk: phone received all \(bytes, privacy: .public) bytes, installing")
        } else if case .sending = phase {
            phase = .sending(displayName, fraction: Double(bytes) / Double(total))
            Log.app.notice("apk: progress \(bytes, privacy: .public)/\(self.total, privacy: .public)")
        }
    }

    func result(_ result: ApkResult) {
        guard result.id == id else { return }
        if result.ok {
            finish(ApkInstallMessage.success(label: result.label, version: result.version), ok: true,
                   code: "installed")
            onInstalled?()
        } else {
            finish(ApkInstallMessage.failure(code: result.code ?? "failed", detail: result.message),
                   ok: false, code: result.code ?? "failed")
        }
    }

    /// The session went away mid-install. A waiting install stays waiting:
    /// the phone leaving is the reason it waits, and its file is queued.
    func connectionLost() {
        if case .waiting = phase { return }
        if isBusy { fail("Lost the connection to the phone.") }
    }

    /// A Mac-side failure: tell the phone to abandon, then report.
    private func fail(_ text: String) {
        if id != 0, !cancelled { session?.cancelApk(id: id) }
        cancelled = true
        finish(text, ok: false)
    }

    /// `code` is a closed token — our own step or the phone's install error code
    /// — and is what the log carries; the sentence names the app and stays
    /// private (CONV-PD-05).
    private func finish(_ text: String, ok: Bool, code: String = "local", keepState: Bool = false) {
        Log.app.notice("apk: result \(ok ? "ok" : "failed", privacy: .public): \(code, privacy: .public)")
        // A refusal riding the card never outlives the install it rode.
        discardNotice()
        if keepState { return }
        try? reader?.close()
        reader = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        parts = []
        id = 0
        inFlight = 0
        phase = .finished(text, ok: ok)
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.phase = .idle
        }
    }

    func dismiss() {
        clearTask?.cancel()
        discardNotice()
        if !isBusy { phase = .idle }
    }

    /// The refusal's line over the running card, for its few seconds (FILES-15).
    private func showNotice(_ text: String, code: String) {
        Log.app.notice("apk: result failed: \(code, privacy: .public)")  // log-ok: a closed step token
        noticeTask?.cancel()
        busyNotice = text
        noticeTask = Task { [weak self] in
            guard let self else { return }
            await self.sleep(self.noticeHold)
            guard !Task.isCancelled else { return }
            self.busyNotice = nil
        }
    }

    private func discardNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        busyNotice = nil
    }
}

/// The install's one line wherever it is shown — the Deck's card, the panel's
/// row and the menu bar's item (FILES-16, docs/UX.md "Installing an app"):
/// "Waiting for your phone…", "Sending x.apk… 40 %", "Installing x.apk…".
enum ApkInstallText {
    static func line(_ phase: ApkInstaller.Phase) -> String? {
        switch phase {
        case .idle: return nil
        case .waiting: return "Waiting for your phone…"
        case .preparing(let name): return "Preparing \(name)…"
        case .sending(let name, let fraction): return "Sending \(name)… \(percent(fraction)) %"
        case .installing(let name): return "Installing \(name)…"
        case .finished(let text, _): return text
        }
    }

    /// The percentage, clamped to 0…100 and rounded like the drop pill's.
    static func percent(_ fraction: Double) -> Int {
        Int((min(1, max(0, fraction)) * 100).rounded())
    }

    /// The panel's and menu bar's item: the phase while one runs, else the verb.
    static func menuTitle(_ phase: ApkInstaller.Phase) -> String {
        switch phase {
        case .idle, .finished: return "Install APK…"
        case .waiting, .preparing, .sending, .installing: return line(phase) ?? "Install APK…"
        }
    }
}
