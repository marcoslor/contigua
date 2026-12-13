// PR 4A's person-facing parity for a shim's windows (docs/design/window-host.md
// §Rollout 4A, docs/PROTOCOL.md §"Local: window host"), end to end: the host
// over a real socket (`menu.state` and `menu.pick`, ⌘V's `window.pasteIntent`,
// the drops and their pills, Open Page on Mac's and Continue on Phone's
// replies, A4's live icon and its idle rebuild, the stream rule for every
// shim message that names a window), and the shim's driver (the link's covers,
// `settings.sync`, the paste flow, the page reply, the live icon). The flag
// stays off by default; the live spec rows change in PR 5.

import AppKit
import Darwin
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// A shim's socket end driven by the test: it records every frame it reads.
private final class ParityShim {
    let connection: WindowHostSocketConnection
    let frames = LockedBox<[WindowHostFrame]>([])
    let closed = LockedBox(false)

    init?(path: String) {
        let frames = self.frames
        let closed = self.closed
        guard let connection = WindowHostSocketClient.connect(
            path: path, onFrame: { _, frame in frames.update { $0.append(frame) } },
            onClosed: { _ in closed.update { $0 = true } }, onRequestKeyframe: { _ in })
        else { return nil }
        self.connection = connection
    }

    func hello(deviceId: String, pkg: String, token: String) {
        connection.send(
            .hello(WindowHostHello(deviceId: deviceId, pkg: pkg, pid: getpid(), token: token, automatic: true,
                                   agent: false)))
    }

    var controls: [WindowHostControl] {
        frames.value.compactMap { frame in
            guard case .control(let data) = frame else { return nil }
            return try? WindowHostControl.decode(data)
        }
    }

    var attaches: [UInt32] {
        controls.compactMap { if case .attach(let value) = $0 { return value.stream } else { return nil } }
    }

    var menuStates: [WindowHostMenuState] {
        controls.compactMap { if case .menuState(let value) = $0 { return value } else { return nil } }
    }

    var clipImages: [WindowHostClipImageDone] {
        controls.compactMap { if case .clipImageDone(let value) = $0 { return value } else { return nil } }
    }

    var pills: [WindowHostDropPill] {
        controls.compactMap { if case .dropPill(let value) = $0 { return value } else { return nil } }
    }

    var failures: [WindowHostDropFailure] {
        controls.compactMap { if case .dropFailure(let value) = $0 { return value } else { return nil } }
    }

    var pageReplies: [WindowHostPageFrontReply] {
        controls.compactMap { if case .pageFrontReply(let value) = $0 { return value } else { return nil } }
    }

    var refusals: [WindowHostContinueOnPhoneRefused] {
        controls.compactMap { if case .continueOnPhoneRefused(let value) = $0 { return value } else { return nil } }
    }

    var icons: [WindowHostIconUpdate] {
        controls.compactMap { if case .iconUpdate(let value) = $0 { return value } else { return nil } }
    }
}

/// ⌘V's board, without the person's real pasteboard.
private final class StubBoard: PasteboardReader {
    var value: String?
    var fileCopy = false
    var files: [URL] = []
    var picture: (data: Data, mime: String)?
    var reads = 0
    func text() -> String? {
        reads += 1
        return value
    }
    func isFileCopy() -> Bool { fileCopy }
    func fileURLs() -> [URL] { files }
    func image() -> (data: Data, mime: String)? { picture }
}

@MainActor
final class WindowHostParityTests: XCTestCase {
    static let notes = AppInfo(json: ["pkg": "com.example.notes", "label": "Notes", "multi": true])!

    private var fixture: MultiWindowFixture!
    private var server: WindowHostServer!
    private var dockFolder: URL!
    private var socketFolder: URL!
    private var shims: [ParityShim] = []
    private var picks: [WindowHostMenuPick] = []
    private var rebuilt: [WindowHostServer.Key] = []
    private var dockIcon = false
    private var bundleDockIcon: Bool?
    private var rebuildOutcome = true
    private let board = StubBoard()
    private let token = DockToken.make()
    private var manager: WindowManager { fixture.manager }
    private var deviceId: String { MultiWindowFixture.deviceId }
    private var pkg: String { Self.notes.pkg }

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = MultiWindowFixture(apps: [Self.notes, MultiWindowFixture.settings])
        let profile = try makeIsolatedProfile(prefix: "whpar")
        dockFolder = FileManager.default.temporaryDirectory.appendingPathComponent("whpar-\(UUID().uuidString)")
        socketFolder = URL(fileURLWithPath: "/tmp/whpar-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        server = WindowHostServer(
            manager: manager, dockApps: DockApps(folder: dockFolder, profile: profile), profile: profile,
            hostPath: "/Applications/Contigua.app", profileSupportDir: socketFolder.path)
        server.authorize = { _ in true }
        let token = self.token
        let executable = Self.ownExecutable()
        server.bundle = { _ in WindowHostHelloCheck.Bundle(token: token, executablePath: executable) }
        server.launch = { _, _ in }
        server.requestKeyframe = { _ in }
        server.pasteboard = board
        server.onMenuPick = { [weak self] pick, _ in self?.picks.append(pick) }
        server.hasDockIcon = { [weak self] _ in self?.dockIcon ?? false }
        server.bundleHasDockIcon = { [weak self] _ in self?.bundleDockIcon ?? self?.dockIcon ?? false }
        server.dockIconPNG = { _ in Data([1, 2, 3]) }
        server.rebuildIcon = { [weak self] key, done in
            self?.rebuilt.append(key)
            done(self?.rebuildOutcome ?? true)
        }
        try server.start()
        manager.remoteHost = server
    }

    override func tearDownWithError() throws {
        for shim in shims { shim.connection.close() }
        shims = []
        server.shutdown()
        manager.remoteHost = nil
        fixture.closeAll()
        fixture = nil
        server = nil
        try? FileManager.default.removeItem(at: socketFolder)
        try? FileManager.default.removeItem(at: dockFolder)
        try super.tearDownWithError()
    }

    private static func ownExecutable() -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        _ = buffer.withUnsafeMutableBytes { proc_pidpath(getpid(), $0.baseAddress, UInt32($0.count)) }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func waitUntil(
        _ what: String, timeout: TimeInterval = 2, _ condition: () -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out: \(what)", file: file, line: line)
                return
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func settle(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A remote window of `app` with its shim bound, attached and acknowledged.
    private func liveRemoteWindow(_ app: AppInfo = notes) throws -> (stream: UInt32, shim: ParityShim) {
        XCTAssertNil(manager.openOrRaise(pkg: app.pkg))
        let stream = try XCTUnwrap(manager.openStreams.last)
        let shim = try XCTUnwrap(ParityShim(path: server.path))
        shims.append(shim)
        shim.hello(deviceId: deviceId, pkg: app.pkg, token: token)
        waitUntil("attach") { shim.attaches == [stream] }
        shim.connection.send(.openedAck(WindowHostOpenedAck(stream: stream)))
        waitUntil("live") { server.isLive(stream: stream) }
        return (stream, shim)
    }

    // MARK: Menus (MENU-5, MENU-17)

    /// `menu.state` follows the welcome and goes again only when it differs.
    func testMenuStateIsPushedWithTheWelcomeAndOnChange_MENU17() throws {
        let (_, shim) = try liveRemoteWindow()
        waitUntil("first menu.state") { shim.menuStates.count == 1 }
        XCTAssertEqual(shim.menuStates.first?.newWindowTitle, "New Notes Window")
        server.syncMenuState()
        settle()
        XCTAssertEqual(shim.menuStates.count, 1, "an unchanged value is never resent")
        server.menuState = { _ in WindowHostMenuState(mirrorEnabled: true, ringing: true, ringTitle: "Stop Ringing") }
        server.syncMenuState()
        waitUntil("second menu.state") { shim.menuStates.count == 2 }
        XCTAssertEqual(shim.menuStates.last?.ringTitle, "Stop Ringing")
    }

    /// A forwarded item reaches the host's action once; a pick naming one of
    /// the shim's windows is fine, a page item without its URL is not run.
    func testAMenuPickRunsTheHostsAction_MENU5() throws {
        let (stream, shim) = try liveRemoteWindow()
        shim.connection.send(.menuPick(WindowHostMenuPick(item: .ringPhone)))
        shim.connection.send(.menuPick(WindowHostMenuPick(item: .openPage, stream: stream, url: "https://example.com/")))
        shim.connection.send(.menuPick(WindowHostMenuPick(item: .recentPage)))
        waitUntil("two picks") { picks.count == 2 }
        settle()
        XCTAssertEqual(picks.map(\.item), [.ringPhone, .openPage])
        XCTAssertEqual(picks.last?.url, "https://example.com/")
        XCTAssertFalse(shim.closed.value)
    }

    // MARK: Paste (SHARE-2, SHARE-16, SHARE-17)

    /// ⌘V in a shim's window reads the host's pasteboard: text goes to the
    /// phone as typed text, a file copy to the drop path for the shim's app.
    func testAPasteIntentReadsTheHostsPasteboard_SHARE2() throws {
        let (stream, shim) = try liveRemoteWindow()
        board.value = "hello"
        shim.connection.send(.pasteIntent(WindowHostPasteIntent(stream: stream)))
        waitUntil("text") { fixture.session.sent("text").last?["text"] as? String == "hello" }
        XCTAssertEqual(fixture.session.sent("text").last?["stream"] as? Int, Int(stream))

        var dropped: [([URL], String?)] = []
        manager.onFilesDropped = { dropped.append(($0, $1)) }
        board.fileCopy = true
        board.files = [URL(fileURLWithPath: "/tmp/report.pdf")]
        let typed = fixture.session.sent("text").count
        shim.connection.send(.pasteIntent(WindowHostPasteIntent(stream: stream)))
        waitUntil("drop") { dropped.count == 1 }
        XCTAssertEqual(dropped.first?.0.map(\.path), ["/tmp/report.pdf"])
        XCTAssertEqual(dropped.first?.1, pkg)
        XCTAssertEqual(fixture.session.sent("text").count, typed, "a file copy is never typed (SHARE-2)")
    }

    /// ⌘V's image goes from the host; the shim hears started, sent and the
    /// phone's done for its window, and only its own id reaches it.
    func testAPastedImageIsReportedToTheShim_SHARE16() throws {
        let (stream, shim) = try liveRemoteWindow()
        board.picture = (Data([0x89, 0x50, 0x4E, 0x47]), "image/png")
        shim.connection.send(.pasteIntent(WindowHostPasteIntent(stream: stream)))
        waitUntil("sent") { shim.clipImages.map(\.phase) == [.started, .sent] }
        let start = try XCTUnwrap(fixture.session.sent("clip.image.start").last)
        XCTAssertEqual(start["paste"] as? Bool, true)
        let id = try XCTUnwrap(shim.clipImages.first?.id)
        XCTAssertEqual(start["id"] as? Int, Int(id))
        manager.clipImageDone(id: id + 1000, ok: true)
        manager.clipImageDone(id: id, ok: true)
        waitUntil("done") { shim.clipImages.count == 3 }
        XCTAssertEqual(shim.clipImages.last, WindowHostClipImageDone(stream: stream, id: id, phase: .done, ok: true))
    }

    // MARK: Drops (SHARE-11, SHARE-17, SHARE-18)

    func testDropsReachTheHostsDropPathAndThePillComesBack_SHARE11() throws {
        let (stream, shim) = try liveRemoteWindow()
        var files: [([URL], String?)] = []
        var drags: [(DropDrag, String?)] = []
        manager.onFilesDropped = { files.append(($0, $1)) }
        manager.onDropDrag = { drags.append(($0, $1)) }
        shim.connection.send(.dropFiles(WindowHostDropFiles(stream: stream, urls: ["file:///tmp/a.pdf"], x: 4, y: 5)))
        shim.connection.send(.dropDrag(WindowHostDropDrag(stream: stream, phase: .enter)))
        shim.connection.send(
            .dropDrag(WindowHostDropDrag(stream: stream, phase: .drop, remote: "https://example.com/cat.png")))
        waitUntil("both drops") { files.count == 1 && drags.count == 1 }
        settle()
        XCTAssertEqual(files.first?.0.map(\.path), ["/tmp/a.pdf"])
        XCTAssertEqual(files.first?.1, pkg)
        XCTAssertEqual(drags.count, 1, "enter is the shim's to draw")
        XCTAssertEqual(drags.first?.0.remote?.absoluteString, "https://example.com/cat.png")
        XCTAssertEqual(drags.first?.1, pkg)

        manager.setDropPill(.sending("Sending a.pdf… 40 %") {})
        manager.setDropFailure("not_image")
        manager.setDropPill(nil)
        waitUntil("pills") { shim.pills.count == 2 && shim.failures.count == 1 }
        XCTAssertEqual(shim.pills.map(\.phase), [.sending, .hidden])
        XCTAssertEqual(shim.pills.first?.text, "Sending a.pdf… 40 %")
        XCTAssertEqual(shim.pills.first?.stream, stream)
        XCTAssertEqual(shim.failures.first?.code, "not_image")
    }

    // MARK: Replies (WIN-83, WIN-84)

    func testOpenPageOnMacsReplyReachesTheShimsWindow_WIN84() throws {
        let (stream, shim) = try liveRemoteWindow()
        shim.connection.send(.oneStream(.windowPageFront, stream: stream))
        waitUntil("page.front") { !fixture.session.sent("page.front").isEmpty }
        let seq = try XCTUnwrap(fixture.session.sent("page.front").last?["seq"] as? Int)
        manager.handle(.pageFront(PageFrontReply(seq: seq + 50, stream: stream, ok: true, url: "https://x/")))
        manager.handle(.pageFront(PageFrontReply(seq: seq, stream: stream, ok: true, url: "https://example.com/")))
        waitUntil("reply") { shim.pageReplies.count == 1 }
        settle()
        XCTAssertEqual(shim.pageReplies, [WindowHostPageFrontReply(stream: stream, ok: true, url: "https://example.com/")])
    }

    func testContinueOnPhonesRefusalReachesTheShimsWindow_WIN83() throws {
        let (stream, shim) = try liveRemoteWindow()
        shim.connection.send(.oneStream(.windowContinueOnPhone, stream: stream))
        waitUntil("release") { !fixture.session.sent("task.release").isEmpty }
        manager.handle(.phoneError(code: "cannot_return", message: nil, stream: stream))
        waitUntil("refused") { shim.refusals.count == 1 }
        XCTAssertEqual(shim.refusals.first?.stream, stream)
    }

    // MARK: The stream rule: a shim names only its own windows

    /// A shim that names another shim's window in a paste, a drop or a pick is
    /// cut off, and nothing reaches the phone or the host's drop path.
    func testAShimCannotActOnAnotherShimsWindow() throws {
        let messages: [(UInt32) -> WindowHostControl] = [
            { .pasteIntent(WindowHostPasteIntent(stream: $0)) },
            { .dropFiles(WindowHostDropFiles(stream: $0, urls: ["file:///tmp/a.pdf"])) },
            { .dropDrag(WindowHostDropDrag(stream: $0, phase: .drop, remote: "https://example.com/a.png")) },
            { .menuPick(WindowHostMenuPick(item: .ringPhone, stream: $0)) },
        ]
        var dropped = 0
        manager.onFilesDropped = { _, _ in dropped += 1 }
        manager.onDropDrag = { _, _ in dropped += 1 }
        board.value = "secret"
        let (other, _) = try liveRemoteWindow(MultiWindowFixture.settings)
        for make in messages {
            let (_, shim) = try liveRemoteWindow()
            shim.connection.send(make(other))
            waitUntil("cut off") { shim.closed.value }
            // The cut-off shim's window ended; the next round opens another.
            waitUntil("ended") { manager.openStreams.count == 1 }
        }
        settle()
        XCTAssertEqual(dropped, 0)
        XCTAssertEqual(picks, [])
        XCTAssertEqual(fixture.session.sent("text").count, 0)
        XCTAssertEqual(board.reads, 0, "the pasteboard is never read for another shim's window")
        XCTAssertTrue(server.isLive(stream: other))
    }

    // MARK: A4's live icon (DOCK-11)

    /// A shim launched without the Dock icon shows it live when it arrives,
    /// and its bundle is rebuilt only once the shim is gone.
    func testTheLiveIconWaitsForTheShimToExitBeforeTheRebuild_DOCK11() throws {
        let (_, shim) = try liveRemoteWindow()
        let key = WindowHostServer.Key(deviceId: deviceId, pkg: pkg)
        XCTAssertEqual(server.pendingIconRebuild[key], false)
        dockIcon = true
        server.dockIconArrived(deviceId: deviceId, pkg: pkg)
        waitUntil("icon.update") { shim.icons.count == 1 }
        XCTAssertEqual(shim.icons.first?.pngData, Data([1, 2, 3]))
        XCTAssertEqual(rebuilt, [], "a running shim's bundle is never rebuilt")
        shim.connection.close()
        waitUntil("rebuilt") { rebuilt == [key] }
        XCTAssertNil(server.pendingIconRebuild[key])
    }

    /// A shim that launched with the Dock icon needs no upgrade; an icon for
    /// an app with no pending shim changes nothing.
    func testAShimBuiltWithTheDockIconNeedsNoUpgrade_DOCK11() throws {
        dockIcon = true
        let (_, shim) = try liveRemoteWindow()
        server.dockIconArrived(deviceId: deviceId, pkg: pkg)
        settle()
        XCTAssertEqual(shim.icons, [])
        XCTAssertNil(server.pendingIconRebuild[WindowHostServer.Key(deviceId: deviceId, pkg: pkg)])
    }

    /// A skipped rebuild (e.g. a fast reopen raced it) keeps `pendingIconRebuild`
    /// armed until a later exit completes the rebuild cleanly (DOCK-11).
    func testASkippedIconRebuildStaysPendingUntilTheNextExit_DOCK11() throws {
        let (_, shim) = try liveRemoteWindow()
        let key = WindowHostServer.Key(deviceId: deviceId, pkg: pkg)
        dockIcon = true
        bundleDockIcon = false
        rebuildOutcome = false
        server.dockIconArrived(deviceId: deviceId, pkg: pkg)
        waitUntil("icon.update 1") { shim.icons.count == 1 }
        shim.connection.close()
        waitUntil("rebuilt 1") { rebuilt == [key] }
        XCTAssertEqual(server.pendingIconRebuild[key], true, "skipped rebuild stays armed")

        let (_, shim2) = try liveRemoteWindow()
        waitUntil("icon.update 2") { shim2.icons.count == 1 }
        XCTAssertEqual(server.pendingIconRebuild[key], true)
        rebuildOutcome = true
        shim2.connection.close()
        waitUntil("rebuilt 2") { rebuilt == [key, key] }
        XCTAssertNil(server.pendingIconRebuild[key])
    }

    /// A manually launched shim whose bundle on disk lacks the Dock icon still
    /// upgrades live when connected from `.idle` and rebuilds on exit (DOCK-11).
    func testAManuallyLaunchedStaleShimUpgradesItsIcon_DOCK11() throws {
        dockIcon = true
        bundleDockIcon = false
        let key = WindowHostServer.Key(deviceId: deviceId, pkg: pkg)
        let shim = try XCTUnwrap(ParityShim(path: server.path))
        shims.append(shim)
        shim.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("icon.update") { shim.icons.count == 1 }
        XCTAssertEqual(shim.icons.first?.pngData, Data([1, 2, 3]))
        XCTAssertEqual(server.pendingIconRebuild[key], true)
        shim.connection.close()
        waitUntil("rebuilt") { rebuilt == [key] }
        XCTAssertNil(server.pendingIconRebuild[key])
    }

    /// Closing one stream while another remains on the same shim purges only
    /// that stream's pending paste and page-front state.
    func testClosingAStreamPurgesPendingPasteAndPageFrontState() throws {
        let (stream1, shim) = try liveRemoteWindow()
        let frame = VideoFrameData(ptsUs: 1, flags: 1, annexB: [0, 0, 1, 0x65])
        manager.handleVideo(.frame(stream: stream1, frame: frame, path: "test"), from: fixture.session)
        XCTAssertNil(manager.openAdditional(pkg: pkg))
        let stream2 = try XCTUnwrap(manager.openStreams.last)
        waitUntil("attach 2") { shim.attaches == [stream1, stream2] }
        shim.connection.send(.openedAck(WindowHostOpenedAck(stream: stream2)))
        waitUntil("live 2") { server.isLive(stream: stream2) }

        board.picture = (Data([0x89, 0x50, 0x4E, 0x47]), "image/png")
        shim.connection.send(.pasteIntent(WindowHostPasteIntent(stream: stream1)))
        shim.connection.send(.oneStream(.windowPageFront, stream: stream1))
        waitUntil("requests out") {
            !fixture.session.sent("clip.image.start").isEmpty && !fixture.session.sent("page.front").isEmpty
        }
        let clipId = try XCTUnwrap(shim.clipImages.first?.id)
        let seq = try XCTUnwrap(fixture.session.sent("page.front").last?["seq"] as? Int)

        server.end(stream: stream1, notifyShim: true)
        waitUntil("stream1 ended") { !server.holds(stream: stream1) }
        XCTAssertTrue(server.isLive(stream: stream2))
        XCTAssertFalse(server.clipImageDone(id: clipId, ok: true))
        XCTAssertFalse(
            server.pageFrontReplied(PageFrontReply(seq: seq, stream: stream1, ok: true, url: "https://example.com/")))
    }

    // MARK: The shim's driver

    private func driver() -> WindowHostShimDriver {
        let driver = WindowHostShimDriver(
            deviceId: deviceId, pkg: pkg, label: "Notes", token: "t", profileName: "default", hostURL: nil,
            automatic: true, socketPath: "/tmp/none.sock", defaults: makeIsolatedDefaults("whpar-shim"))
        driver.appliesIcon = false
        return driver
    }

    private func attach(_ stream: UInt32) -> WindowHostAttach {
        WindowHostAttach(stream: stream, kind: .app, pkg: pkg, deviceId: deviceId, title: "", label: "Notes",
                         style: "", density: 1, onTop: false, key: false, agent: false)
    }

    private func state(_ phase: String) -> WindowHostSessionState {
        WindowHostSessionState(linkPhase: phase, phoneName: "Pixel", maxWindows: 4, online: phase == "up")
    }

    /// WIN-16/WIN-34: the host's link phase reaches every open window (the
    /// "Reconnecting…" then "Phone offline" covers, never "Not responding"),
    /// and a window opened mid-outage counts from the drop.
    func testALinkOutageReachesTheShimsWindows_WIN16() {
        let shim = driver()
        shim.openWindowForTesting(attach(31))
        defer { shim.controller(for: 31)?.window?.close() }
        XCTAssertEqual(shim.controller(for: 31)?.isLinkDown, false)
        shim.receiveControl(.sessionState(state("reconnecting")))
        XCTAssertEqual(shim.controller(for: 31)?.isLinkDown, true)
        shim.receiveControl(.sessionState(state("offline")))
        shim.openWindowForTesting(attach(32))
        defer { shim.controller(for: 32)?.window?.close() }
        XCTAssertEqual(shim.controller(for: 32)?.isLinkDown, true, "opened mid-outage")
        shim.receiveControl(.sessionState(state("up")))
        XCTAssertEqual(shim.controller(for: 31)?.isLinkDown, false)
        XCTAssertEqual(shim.controller(for: 32)?.isLinkDown, false)
    }

    /// `settings.sync` reaches open windows at once: Show Touches and this
    /// app's density override.
    func testSettingsSyncReachesOpenWindows_WIN34() {
        let shim = driver()
        shim.openWindowForTesting(attach(41))
        defer { shim.controller(for: 41)?.window?.close() }
        shim.receiveControl(
            .settingsSync(
                WindowHostSettingsSync(
                    defaultDensity: 1, pkgDensity: 1.5, showTouches: false, revealDelay: "long", hover: false,
                    secondaryClick: "longPress", streamStrategy: MacStreamStrategy().wireValue)))
        XCTAssertEqual(shim.controller(for: 41)?.videoView.showsTouches, false)
        XCTAssertEqual(shim.controller(for: 41)?.densityOverride, 1.5)
        XCTAssertEqual(shim.controller(for: 41)?.host.hoverEnabled, false, "hover is read live")
    }

    /// SHARE-2: a shim's window answers Edit ▸ Paste with `window.pasteIntent`
    /// and never reads the pasteboard; an in-process window does not answer
    /// it, so its ⌘V keeps today's key path. The flow then follows the host.
    func testAShimWindowPastesThroughTheHost_SHARE2() throws {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        shim.openWindowForTesting(attach(51))
        defer { shim.controller(for: 51)?.window?.close() }
        let controller = try XCTUnwrap(shim.controller(for: 51))
        XCTAssertTrue(controller.responds(to: #selector(StreamWindowController.paste(_:))))
        controller.paste(nil)
        XCTAssertTrue(sent.value.contains(.pasteIntent(WindowHostPasteIntent(stream: 51))))
        // An in-process window: the flag off for this one open.
        manager.remoteHost = nil
        let local = fixture.open(Self.notes)
        manager.remoteHost = server
        XCTAssertFalse(local.responds(to: #selector(StreamWindowController.paste(_:))))

        shim.receiveControl(.clipImageDone(WindowHostClipImageDone(stream: 51, id: 7, phase: .started)))
        XCTAssertEqual(controller.pasteFlow?.phase, .sending(7))
        shim.receiveControl(.clipImageDone(WindowHostClipImageDone(stream: 51, id: 7, phase: .sent)))
        XCTAssertEqual(controller.pasteFlow?.phase, .awaitingConfirmation(7))
        shim.receiveControl(.clipImageDone(WindowHostClipImageDone(stream: 51, id: 7, phase: .done, ok: true)))
        XCTAssertEqual(controller.pasteFlow?.phase, .pasted)

        shim.receiveControl(.clipImageDone(WindowHostClipImageDone(stream: 51, id: 8, phase: .started)))
        shim.receiveControl(.clipImageDone(WindowHostClipImageDone(stream: 51, id: 8, phase: .failed, ok: false)))
        XCTAssertEqual(controller.pasteFlow?.phase, .failed)
    }

    /// WIN-84 in the shim: the host's reply meets the window's own request,
    /// and the page opens through the host.
    func testAPageReplyMeetsTheWindowsOwnRequest_WIN84() throws {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        shim.openWindowForTesting(attach(61))
        defer { shim.controller(for: 61)?.window?.close() }
        let controller = try XCTUnwrap(shim.controller(for: 61))
        controller.stepPage(.trigger(seq: 3))
        XCTAssertTrue(sent.value.contains(.oneStream(.windowPageFront, stream: 61)))
        shim.receiveControl(.pageFrontReply(WindowHostPageFrontReply(stream: 61, ok: true, url: "https://example.com/")))
        XCTAssertTrue(sent.value.contains(
            .menuPick(WindowHostMenuPick(item: .openPage, stream: 61, url: "https://example.com/"))))
        XCTAssertFalse(controller.pageFront.isRequesting)
    }

    /// The chrome the profile stores reports the window's real full screen.
    func testTheChromeStateReportsTheWindowsFullScreen() throws {
        let shim = driver()
        shim.openWindowForTesting(attach(71))
        defer { shim.controller(for: 71)?.window?.close() }
        let controller = try XCTUnwrap(shim.controller(for: 71))
        let host = try XCTUnwrap(controller.host as? RemoteWindowHost)
        XCTAssertFalse(host.chromeState().fullScreen)
        controller.simulateFullScreenForTesting(true)
        XCTAssertTrue(host.chromeState().fullScreen)
        controller.simulateFullScreenForTesting(false)
    }

    /// A4 in the shim: the icon shows at once as the app's icon.
    func testAnIconUpdateIsTheAppsIconAtOnce_DOCK11() throws {
        let shim = driver()
        let original = NSApp.applicationIconImage
        shim.appliesIcon = true
        defer { NSApp.applicationIconImage = original }
        let rep = try XCTUnwrap(
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                             bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        shim.receiveControl(.iconUpdate(try XCTUnwrap(WindowHostIconUpdate(pngData: png))))
        let icon = try XCTUnwrap(shim.liveIcon)
        XCTAssertEqual(NSApp.applicationIconImage?.size, icon.size)
        shim.receiveControl(.iconUpdate(WindowHostIconUpdate(png: "not base64")))
        XCTAssertTrue(shim.liveIcon === icon, "a bad PNG changes nothing")

        let oversizedRep = try XCTUnwrap(
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: WindowHostShimDriver.maxIconDimension + 1, pixelsHigh: 1,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let oversizedPNG = try XCTUnwrap(oversizedRep.representation(using: .png, properties: [:]))
        shim.receiveControl(.iconUpdate(try XCTUnwrap(WindowHostIconUpdate(pngData: oversizedPNG))))
        XCTAssertTrue(shim.liveIcon === icon, "a PNG over the dimension bound changes nothing")
    }

    func testClosingAWindowRemovesItsObservers() throws {
        let shim = driver()
        shim.openWindowForTesting(attach(81))
        XCTAssertGreaterThan(shim.windowObserverCount, 0)
        shim.controller(for: 81)?.window?.close()
        XCTAssertEqual(shim.windowObserverCount, 0)
    }

    func testDropPillCancelSendsCancelDropPick_FILES14() throws {
        let shim = driver()
        let sent = LockedBox<[WindowHostControl]>([])
        shim.channel.setTap { control in sent.update { $0.append(control) } }
        let pill = try XCTUnwrap(shim.dropPillState(WindowHostDropPill(stream: 62, phase: .sending, text: "Sending…")))
        pill.button?.action()
        XCTAssertEqual(sent.value, [.menuPick(WindowHostMenuPick(item: .cancelDrop, stream: 62))])
    }
}
