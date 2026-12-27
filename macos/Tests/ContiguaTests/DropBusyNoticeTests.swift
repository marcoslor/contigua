// A refusal the person can see (FILES-14, FILES-15): a second drop or install
// while one runs is logged today but reached nobody's eyes. The running
// transfer must keep going untouched — an agent's send_file hears only its own
// drop's end (MCP-44) — while the refusal rides the same pill and the Deck's
// install card for 5 s.

import AppKit
import CryptoKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// A drop channel that counts what the sender asks of it and never answers on
/// its own, so a transfer stays in `.sending` while the test refuses a second.
private final class HoldingDropChannel: @unchecked Sendable, DropChannel {
    private let lock = NSLock()
    private(set) var starts: [UInt32] = []
    private(set) var cancels: [UInt32] = []

    func dropStart(id: UInt32, name: String, mime: String, size: Int, sha256: String,
                   resume: Int, target: String?, pick: SharePick, index: Int, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        starts.append(id)
    }

    func cancelDrop(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        cancels.append(id)
    }

    func sendDropData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void) {
        sent(true)
    }
}

/// Holds a 5 s hold until the test lets it go, so no test waits wall time.
private final class NoticeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    private(set) var durations: [Duration] = []

    func wait(_ duration: Duration) async {
        lock.lock()
        durations.append(duration)
        let alreadyOpen = opened
        lock.unlock()
        if alreadyOpen { return }
        await withCheckedContinuation { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
                return
            }
            waiting.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiting
        waiting = []
        lock.unlock()
        for continuation in pending { continuation.resume() }
    }
}

@MainActor
final class DropBusyNoticeTests: XCTestCase {
    private var dir: URL!
    private var channel = HoldingDropChannel()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-busy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4, 5, 6]).write(to: dir.appendingPathComponent("report.pdf"))
        channel = HoldingDropChannel()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Lets the sender's tasks run (they hop back to the main actor).
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)  // real-time: a task hop back to the main actor
        for _ in 0..<40 { await Task.yield() }
    }

    /// [FILES-14] A second drop while one runs says so in the pill and leaves
    /// the running transfer alone: the phase stays `.sending`, no `onEnded`,
    /// no `drop.cancel`.
    func testASecondDropSaysSoAndLeavesTheFirstAlone() async throws {
        let gate = NoticeGate()
        let sender = FileDropSender(noticeHold: .seconds(5), sleep: { await gate.wait($0) })
        var ended = 0
        var phases: [FileDropSender.Phase] = []
        sender.onEnded = { _, _ in ended += 1 }
        sender.onPhase = { phases.append($0) }

        sender.send([dir.appendingPathComponent("report.pdf")], session: channel)
        await settle()
        let start = try XCTUnwrap(channel.starts.first)
        sender.progress(id: start, bytes: 0)
        await settle()
        guard case .sending = sender.phase else { return XCTFail("phase \(sender.phase)") }
        let before = phases.count

        sender.busy()
        XCTAssertEqual("The phone is still taking a file.", sender.busyNotice)
        XCTAssertTrue(sender.isBusy, "the refusal ended the running transfer")
        XCTAssertEqual(0, ended, "the refusal fired onEnded (MCP-44)")
        XCTAssertTrue(channel.cancels.isEmpty, "the refusal cancelled the running drop")
        XCTAssertGreaterThan(phases.count, before, "the pill heard nothing")
        guard case .sending = sender.phase else { return XCTFail("phase \(sender.phase)") }

        // The notice's 5 s pass: it goes, and the pill hears that too.
        let afterNotice = phases.count
        gate.open()
        await settle()
        XCTAssertNil(sender.busyNotice, "the notice outlived its 5 s")
        XCTAssertEqual(0, ended)
        guard case .sending = sender.phase else { return XCTFail("phase \(sender.phase)") }
        XCTAssertGreaterThan(phases.count, afterNotice, "the pill was not told the notice went")
    }

    /// [FILES-14] A source that never became a file (SHARE-18) while a transfer
    /// runs takes the same road: the words, no end, no cancel.
    func testASourceRefusalIsVisibleAndLeavesTheFirstAlone() async throws {
        let gate = NoticeGate()
        let sender = FileDropSender(noticeHold: .seconds(5), sleep: { await gate.wait($0) })
        var ended = 0
        sender.onEnded = { _, _ in ended += 1 }
        sender.send([dir.appendingPathComponent("report.pdf")], session: channel)
        await settle()
        let start = try XCTUnwrap(channel.starts.first)
        sender.progress(id: start, bytes: 0)
        await settle()

        sender.refuse("Couldn't read that image.", outcome: .phone("source_unreadable"))
        XCTAssertEqual("Couldn't read that image.", sender.busyNotice)
        XCTAssertEqual(0, ended)
        XCTAssertTrue(channel.cancels.isEmpty)
        guard case .sending = sender.phase else { return XCTFail("phase \(sender.phase)") }
        gate.open()
        await settle()
        XCTAssertNil(sender.busyNotice)
    }

    /// [FILES-14] The transfer finishing takes the notice with it: no stale
    /// second line over the next transfer's pill.
    func testTheNoticeGoesWithTheTransfer() async throws {
        let gate = NoticeGate()
        let sender = FileDropSender(noticeHold: .seconds(5), sleep: { await gate.wait($0) })
        sender.send([dir.appendingPathComponent("report.pdf")], session: channel)
        await settle()
        let start = try XCTUnwrap(channel.starts.first)
        sender.progress(id: start, bytes: 0)
        await settle()
        sender.busy()
        XCTAssertNotNil(sender.busyNotice)

        sender.result(DropResult(id: start, ok: true, code: nil, message: nil,
                                 path: "/sdcard/Download/Contigua/report.pdf"))
        XCTAssertNil(sender.busyNotice, "the outcome kept the refusal's words")
        guard case .finished = sender.phase else { return XCTFail("phase \(sender.phase)") }
        gate.open()
        await settle()
    }

    /// [FILES-14] The pill's line carries the refusal, and drops it again when
    /// the notice expires.
    func testThePillLineCarriesTheNotice() {
        XCTAssertEqual(DropPillText.line(name: "report.pdf", fraction: 0.43, notice: nil),
                       "Sending report.pdf… 43 %")
        XCTAssertEqual(DropPillText.line(name: "report.pdf", fraction: 0.43,
                                         notice: "The phone is still taking a file."),
                       "Sending report.pdf… 43 % — The phone is still taking a file.")
        XCTAssertEqual(DropPillText.line(name: "", fraction: 0, notice: "The phone is still taking a file."),
                       "Sending… — The phone is still taking a file.")
        XCTAssertEqual(DropPillText.line(name: "", fraction: 0, notice: nil), "Sending…")
    }
}

/// An install channel that never answers: the install stays in `.sending`
/// while the test refuses a second one.
private final class HoldingApkChannel: @unchecked Sendable, ApkChannel {
    private let lock = NSLock()
    private(set) var installs: [UInt32] = []
    private(set) var cancels: [UInt32] = []

    func installApk(id: UInt32, files: [[String: Any]]) {
        lock.lock()
        defer { lock.unlock() }
        installs.append(id)
    }

    func cancelApk(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        cancels.append(id)
    }

    func sendApkData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void) {
        sent(true)
    }
}

@MainActor
final class ApkBusyNoticeTests: XCTestCase {
    private var dir: URL!
    private var channel = HoldingApkChannel()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("apk-busy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        channel = HoldingApkChannel()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)  // real-time: a task hop back to the main actor
        for _ in 0..<40 { await Task.yield() }
    }

    /// A tiny stored zip carrying `AndroidManifest.xml`: the one shape the
    /// installer accepts as an app (FILES-17).
    private func writableApk(name: String) throws -> URL {
        var bytes: [UInt8] = []
        func appendLE16(_ value: Int) {
            bytes.append(UInt8(value & 0xff))
            bytes.append(UInt8((value >> 8) & 0xff))
        }
        func appendLE32(_ value: UInt32) {
            bytes.append(UInt8(value & 0xff))
            bytes.append(UInt8((value >> 8) & 0xff))
            bytes.append(UInt8((value >> 16) & 0xff))
            bytes.append(UInt8((value >> 24) & 0xff))
        }
        let nameBytes = Array("AndroidManifest.xml".utf8)
        let body = [UInt8](repeating: 3, count: 32)
        appendLE32(0x0403_4b50)
        appendLE16(20)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE32(0)
        appendLE32(UInt32(body.count))
        appendLE32(UInt32(body.count))
        appendLE16(nameBytes.count)
        appendLE16(0)
        bytes.append(contentsOf: nameBytes)
        bytes.append(contentsOf: body)
        let cdStart = bytes.count
        appendLE32(0x0201_4b50)
        appendLE16(20)
        appendLE16(20)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE32(0)
        appendLE32(UInt32(body.count))
        appendLE32(UInt32(body.count))
        appendLE16(nameBytes.count)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE16(0)
        appendLE32(0)
        appendLE32(0)
        bytes.append(contentsOf: nameBytes)
        let cdSize = bytes.count - cdStart
        appendLE32(0x0605_4b50)
        appendLE16(0)
        appendLE16(0)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(cdSize))
        appendLE32(UInt32(cdStart))
        appendLE16(0)
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    /// [FILES-15] A second install says "Wait for the current install to
    /// finish." while the running one keeps its phase: no interruption, no
    /// second card.
    func testASecondInstallSaysWaitWithoutInterruptingTheFirst() async throws {
        let first = try writableApk(name: "first.apk")
        let second = try writableApk(name: "second.apk")
        let installer = ApkInstaller()
        installer.install(first, session: channel)
        await settle()
        guard case .sending = installer.phase else { return XCTFail("phase \(installer.phase)") }
        let installs = channel.installs.count

        installer.install(second, session: channel)
        XCTAssertEqual("Wait for the current install to finish.", installer.busyNotice)
        guard case .sending = installer.phase else {
            return XCTFail("the second install interrupted the first (\(installer.phase))")
        }
        XCTAssertEqual(installs, channel.installs.count, "the second install reached the phone")
        XCTAssertTrue(channel.cancels.isEmpty)
    }

    /// [FILES-15] The notice clears on its own after 5 s, and a cancel takes it
    /// too, so it never sits over a later install.
    func testTheNoticeClearsAfterItsHoldAndOnCancel() async throws {
        let gate = NoticeGate()
        let installer = ApkInstaller(noticeHold: .seconds(5), sleep: { await gate.wait($0) })
        let url = try writableApk(name: "first.apk")

        installer.install(url, session: channel)
        await settle()
        guard case .sending = installer.phase else { return XCTFail("phase \(installer.phase)") }
        installer.install(url, session: channel)
        XCTAssertNotNil(installer.busyNotice)
        gate.open()
        await settle()
        XCTAssertNil(installer.busyNotice, "the notice outlived its 5 s")
        guard case .sending = installer.phase else {
            return XCTFail("the first install did not keep going (\(installer.phase))")
        }

        installer.install(url, session: channel)
        XCTAssertNotNil(installer.busyNotice)
        installer.cancel()
        XCTAssertNil(installer.busyNotice, "the cancel left the refusal line up")
    }
}
