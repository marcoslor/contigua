// The window host's server and the manager's remote path, end to end over a
// real socket (docs/PROTOCOL.md §"Local: window host", docs/design/window-host.md
// §Rollout PR 3): the phone's `window.open` for a shim's window, the GOP drained
// once at `window.openedAck` ahead of every live frame, one `window.detach` per
// end with nothing left in the server, a relaunch after the shim went, the
// in-process fallback without a second open, a reconnect's reopen, an agent's
// window kept in process, and `host.shutdown` flushed before the close.

import AppKit
import Darwin
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// A shim's socket end driven by the test: it records every frame it reads.
private final class FakeShim {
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

    func hello(deviceId: String, pkg: String, token: String, pid: Int32 = getpid()) {
        connection.send(
            .hello(WindowHostHello(deviceId: deviceId, pkg: pkg, pid: pid, token: token, automatic: true, agent: false)))
    }

    var controls: [WindowHostControl] {
        frames.value.compactMap { frame in
            guard case .control(let data) = frame else { return nil }
            return try? WindowHostControl.decode(data)
        }
    }

    var video: [WindowHostFrame] {
        frames.value.filter {
            switch $0 {
            case .videoConfig, .videoData, .videoChunkIncomplete: return true
            case .control, .inputEvent: return false
            }
        }
    }

    var seqs: [UInt64] {
        video.compactMap { if case .videoData(_, let seq, _, _) = $0 { return seq } else { return nil } }
    }

    func attaches() -> [WindowHostAttach] {
        controls.compactMap { if case .attach(let value) = $0 { return value } else { return nil } }
    }

    func detaches() -> [UInt32] {
        controls.compactMap { if case .detach(let value) = $0 { return value.stream } else { return nil } }
    }
}

@MainActor
final class WindowHostServerTests: XCTestCase {
    static let notes = AppInfo(json: ["pkg": "com.example.notes", "label": "Notes", "multi": true])!

    private var fixture: MultiWindowFixture!
    private var server: WindowHostServer!
    private var dockFolder: URL!
    private var socketFolder: URL!
    private var launches: [(key: WindowHostServer.Key, launched: (Int?) -> Void)] = []
    private var keyframes: [UInt32] = []
    private var shims: [FakeShim] = []
    private let token = DockToken.make()
    private var manager: WindowManager { fixture.manager }
    private var deviceId: String { MultiWindowFixture.deviceId }
    private var pkg: String { Self.notes.pkg }

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = MultiWindowFixture(apps: [Self.notes, MultiWindowFixture.settings])
        let profile = try makeIsolatedProfile(prefix: "whsrv")
        dockFolder = FileManager.default.temporaryDirectory.appendingPathComponent("whsrv-\(UUID().uuidString)")
        socketFolder = URL(fileURLWithPath: "/tmp/whsrv-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        let dockApps = DockApps(folder: dockFolder, profile: profile)
        server = WindowHostServer(
            manager: manager, dockApps: dockApps, profile: profile, hostPath: "/Applications/Contigua.app",
            profileSupportDir: socketFolder.path)
        server.authorize = { _ in true }
        let token = self.token
        let executable = Self.ownExecutable()
        server.bundle = { _ in WindowHostHelloCheck.Bundle(token: token, executablePath: executable) }
        server.launch = { [weak self] key, launched in self?.launches.append((key, launched)) }
        server.requestKeyframe = { [weak self] stream in self?.keyframes.append(stream) }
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

    /// Runs the main loop until `condition` holds (the server's control path
    /// hops to main), failing after `timeout`.
    private func waitUntil(
        _ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool,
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

    /// Lets queued hops run without waiting for anything in particular.
    private func settle(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func connectShim() throws -> FakeShim {
        let shim = try XCTUnwrap(FakeShim(path: server.path))
        shims.append(shim)
        return shim
    }

    /// A remote window with its shim bound, attached and acknowledged.
    private func liveRemoteWindow() throws -> (stream: UInt32, shim: FakeShim) {
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let stream = try XCTUnwrap(manager.openStreams.last)
        let shim = try connectShim()
        shim.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("attach") { shim.attaches().map(\.stream) == [stream] }
        shim.connection.send(.openedAck(WindowHostOpenedAck(stream: stream)))
        waitUntil("live") { server.isLive(stream: stream) }
        return (stream, shim)
    }

    private func feed(_ stream: UInt32, key: Bool) {
        let frame = VideoFrameData(ptsUs: 1, flags: key ? 1 : 0, annexB: [0, 0, 1, key ? 0x65 : 0x41])
        manager.handleVideo(.frame(stream: stream, frame: frame, path: "test"), from: fixture.session)
    }

    private func feedConfig(_ stream: UInt32) {
        manager.handleVideo(
            .config(stream: stream, config: VideoConfig(width: 16, height: 16, parameterSets: [0x67]),
                    picture: PictureRect(x: 0, y: 0, w: 16, h: 16)),
            from: fixture.session)
    }

    // MARK: Opening (B2, B10)

    /// A person's open of a remote window sends the phone exactly one
    /// `window.open` at once, launches its shim, makes no controller here and
    /// starts no legacy Dock follow; an additional window carries `newInstance`
    /// and attaches to the same launch.
    func testARemoteOpenAsksThePhoneOnceAndLaunchesTheShim() throws {
        var followed: [UInt32] = []
        manager.onAppWindowOpened = { _, stream in followed.append(stream) }
        XCTAssertNil(manager.openOrRaise(pkg: pkg, activity: "com.example.notes/.Main"))
        let stream = try XCTUnwrap(manager.openStreams.first)
        XCTAssertTrue(manager.isRemoteWindow(stream))
        XCTAssertNil(manager.controller(for: stream), "no hidden placeholder window")
        XCTAssertEqual(fixture.openRequests.count, 1)
        XCTAssertEqual(fixture.openRequests.first?["stream"] as? Int, Int(stream))
        XCTAssertEqual(fixture.openRequests.first?["activity"] as? String, "com.example.notes/.Main")
        XCTAssertNil(fixture.openRequests.first?["newInstance"])
        XCTAssertEqual(launches.map(\.key), [WindowHostServer.Key(deviceId: deviceId, pkg: pkg)])
        XCTAssertEqual(followed, [], "a shim's window starts no legacy Dock follow")

        // The same app again: a raise in the shim, nothing to the phone.
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        XCTAssertEqual(fixture.openRequests.count, 1)

        // WIN-27: New Window stays disabled while the remote open has no first frame yet.
        XCTAssertFalse(manager.newWindowItem(for: pkg).enabled)
        feed(stream, key: true)
        XCTAssertTrue(manager.newWindowItem(for: pkg).enabled)

        // WIN-25: one more window, one more `window.open` with `newInstance`.
        XCTAssertNil(manager.openAdditional(pkg: pkg))
        XCTAssertEqual(fixture.openRequests.count, 2)
        XCTAssertEqual(fixture.openRequests.last?["newInstance"] as? Bool, true)
        XCTAssertEqual(manager.openStreams.count, 2)
        XCTAssertEqual(launches.count, 1, "the second window waits for the same shim")
        XCTAssertEqual(followed, [])

        // The shim's attach carries the activity.
        let shim = try connectShim()
        shim.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("both attached") { shim.attaches().count == 2 }
        XCTAssertEqual(shim.attaches().first?.activity, "com.example.notes/.Main")
        XCTAssertEqual(
            shim.controls.first.map { if case .welcome = $0 { return true } else { return false } }, true)
    }

    /// An agent's window stays in Contigua.app for PR 3: it keeps MCP-124's
    /// close-on-disconnect and its marker, and launches no shim.
    func testAnAgentsWindowStaysInProcess_MCP124() throws {
        let window = manager.opening(by: .client(MCPClientID(1))) { manager.openOrRaise(pkg: pkg) }
        let controller = try XCTUnwrap(window, "an agent's open makes an in-process window")
        XCTAssertFalse(manager.isRemoteWindow(controller.stream))
        XCTAssertEqual(launches.count, 0)
    }

    // MARK: Video (B6, B8)

    /// The phone's first GOP waits in the server while the shim launches and
    /// attaches, and goes out once, at `window.openedAck`, ahead of every live
    /// frame; the manager stamps each frame's `seq`.
    func testTheGopDrainsOnceAtOpenedAckBeforeLiveFrames() throws {
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let stream = try XCTUnwrap(manager.openStreams.first)
        feedConfig(stream)
        feed(stream, key: true)
        feed(stream, key: false)

        let shim = try connectShim()
        shim.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("attach") { shim.attaches().count == 1 }
        // Attached but not acknowledged: still buffered.
        feed(stream, key: false)
        settle()
        XCTAssertEqual(shim.video, [], "nothing before the shim's openedAck")
        XCTAssertFalse(server.isLive(stream: stream))

        shim.connection.send(.openedAck(WindowHostOpenedAck(stream: stream)))
        waitUntil("live") { server.isLive(stream: stream) }
        feed(stream, key: false)
        waitUntil("four frames") { shim.seqs.count == 4 }
        settle()
        XCTAssertEqual(shim.seqs, [1, 2, 3, 4], "the GOP in order, then the live frame")
        guard case .videoConfig? = shim.video.first else { return XCTFail("the config first") }
        XCTAssertEqual(shim.video.filter { if case .videoConfig = $0 { return true } else { return false } }.count, 1)
        XCTAssertEqual(keyframes, [], "a buffer with a keyframe needs no IDR")

        // A second openedAck drains nothing again.
        shim.connection.send(.openedAck(WindowHostOpenedAck(stream: stream)))
        settle()
        XCTAssertEqual(shim.seqs, [1, 2, 3, 4])
    }

    /// A shim acknowledged before any keyframe arrived gets one IDR asked for.
    func testAnEmptyBufferAsksForOneKeyframeAtOpenedAck() throws {
        let (stream, _) = try liveRemoteWindow()
        XCTAssertEqual(keyframes, [stream])
    }

    // MARK: Ends (B1, B12)

    /// The phone's `window.closed`: the shim hears one `window.detach`, the
    /// server keeps nothing of the stream, and a late frame cannot bring it
    /// back.
    func testThePhonesCloseDetachesOnceAndLeavesNothingBehind() throws {
        let (stream, shim) = try liveRemoteWindow()
        var closed: [UInt32] = []
        manager.onStreamClosed = { closed.append($0) }
        manager.handle(.windowClosed(stream: stream, reason: "closed"))
        waitUntil("detach") { shim.detaches() == [stream] }
        settle()
        XCTAssertEqual(shim.detaches(), [stream], "one detach, never two")
        XCTAssertFalse(server.holds(stream: stream))
        XCTAssertFalse(manager.isRemoteWindow(stream))
        XCTAssertEqual(closed, [stream])
        XCTAssertEqual(fixture.closeRequests.count, 0, "the phone closed it: no echo")

        server.videoFrame(
            stream: stream, frame: VideoFrameData(ptsUs: 1, flags: 1, annexB: [0, 0, 1, 0x65]), seq: 9,
            receivedAtUs: 9)
        server.videoChunkIncomplete(stream: stream)
        XCTAssertFalse(server.holds(stream: stream), "a late frame recreates nothing")
    }

    /// Ending a remote window never re-enters the manager's lock (B1): the
    /// calls return, and the window is gone.
    func testEndingARemoteWindowReturnsAndForgetsIt() throws {
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let stream = try XCTUnwrap(manager.openStreams.first)
        manager.remove(stream: stream)
        manager.endRemoteWindow(stream: stream, notifyShim: true)
        XCTAssertEqual(manager.openStreams, [])
        XCTAssertFalse(server.holds(stream: stream))
        XCTAssertEqual(manager.openWindowCount, 0)
    }

    /// Close All (a disconnect) detaches each shim window once and says
    /// nothing to the phone; the reset between checks closes it on the phone
    /// too. Neither leaves anything in the server.
    func testCloseAllAndTheResetCleanTheServer() throws {
        let (stream, shim) = try liveRemoteWindow()
        manager.closeAll(cause: .phone("disconnect"))
        waitUntil("detach") { shim.detaches() == [stream] }
        XCTAssertFalse(server.holds(stream: stream))
        XCTAssertEqual(fixture.closeRequests.count, 0)

        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let second = try XCTUnwrap(manager.openStreams.first)
        waitUntil("attach") { shim.attaches().map(\.stream).contains(second) }
        manager.resetForNextCheck(forgetPrefs: false)
        waitUntil("detach") { shim.detaches() == [stream, second] }
        XCTAssertFalse(server.holds(stream: second))
        XCTAssertEqual(fixture.closeRequests.map { $0["stream"] as? Int }, [Int(second)])
    }

    /// The person closed the window in the shim: the phone hears one
    /// `window.close` and the shim no detach back.
    func testTheShimsCloseClosesThePhoneStreamOnce() throws {
        let (stream, shim) = try liveRemoteWindow()
        shim.connection.send(.windowClosed(WindowHostWindowClosed(stream: stream, cause: .person)))
        waitUntil("phone close") { fixture.closeRequests.count == 1 }
        settle()
        XCTAssertEqual(fixture.closeRequests.count, 1)
        XCTAssertEqual(shim.detaches(), [])
        XCTAssertFalse(manager.isRemoteWindow(stream))
        XCTAssertFalse(server.holds(stream: stream))
    }

    // MARK: The shim's lifecycle (B5)

    /// A shim that exits (A2's quit, a crash, Dock ▸ Quit) closes its streams
    /// on the phone and is forgotten, so the next open launches a new one.
    func testAShimThatExitedIsRelaunchedByTheNextOpen() throws {
        let (stream, shim) = try liveRemoteWindow()
        shim.connection.send(.appControl(WindowHostAppControl(.appQuit)))
        shim.connection.flushAndClose()
        waitUntil("forgotten") { server.machineState(deviceId: deviceId, pkg: pkg) == nil }
        XCTAssertEqual(fixture.closeRequests.map { $0["stream"] as? Int }, [Int(stream)], "one close per stream")
        XCTAssertFalse(server.holds(stream: stream))

        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        XCTAssertEqual(launches.count, 2, "a fresh launch, not a dead machine")
        guard case .launching? = server.machineState(deviceId: deviceId, pkg: pkg) else {
            return XCTFail("the new machine is launching")
        }
    }

    // MARK: The fallback (B2)

    /// A launch that fails opens the window in Contigua.app at once, from its
    /// buffered GOP, with no second `window.open`.
    func testAFailedLaunchHostsInProcessWithoutASecondOpen() throws {
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let stream = try XCTUnwrap(manager.openStreams.first)
        feedConfig(stream)
        feed(stream, key: true)
        let launch = try XCTUnwrap(launches.first)
        launch.launched(nil)
        let controller = try XCTUnwrap(manager.controller(for: stream), "the window now lives here")
        XCTAssertFalse(manager.isRemoteWindow(stream))
        XCTAssertFalse(server.holds(stream: stream))
        XCTAssertEqual(fixture.openRequests.count, 1, "the phone already has the stream")
        XCTAssertEqual(controller.frameClock.newest, 1, "the GOP replayed into the window")
        XCTAssertEqual(keyframes, [], "a buffer with a keyframe needs no IDR")
        XCTAssertEqual(server.machineState(deviceId: deviceId, pkg: pkg), .idle)
    }

    /// A launch callback that arrives after the host gave the launch up is
    /// stale and changes nothing.
    func testAStaleLaunchCallbackIsIgnoredAfterShutdown() throws {
        XCTAssertNil(manager.openOrRaise(pkg: pkg))
        let launch = try XCTUnwrap(launches.first)
        server.shutdown()
        launch.launched(4242)
        XCTAssertNil(server.machineState(deviceId: deviceId, pkg: pkg))
    }

    // MARK: Reconnect (B9)

    /// After a phone reconnect a shim's window asks the phone to open its
    /// stream again (the first of its app without `newInstance`).
    func testAReconnectReopensTheShimsWindows() throws {
        let (stream, _) = try liveRemoteWindow()
        feed(stream, key: true)
        XCTAssertNil(manager.openAdditional(pkg: pkg))
        fixture.session.clearSent()
        manager.reopenAll()
        let opens = fixture.openRequests
        XCTAssertEqual(opens.count, 2)
        XCTAssertEqual(Set(opens.compactMap { $0["stream"] as? Int }).count, 2)
        XCTAssertTrue(opens.contains { $0["stream"] as? Int == Int(stream) })
        XCTAssertEqual(opens.filter { $0["newInstance"] as? Bool == true }.count, 1)
    }

    // MARK: Layer 3 and shutdown (B14)

    /// A hello with a bad token is answered `reject` and closed; a second
    /// shim for a bound key is refused the same way.
    func testABadHelloIsRejectedAndClosed() throws {
        let bad = try connectShim()
        bad.hello(deviceId: deviceId, pkg: pkg, token: DockToken.make())
        waitUntil("closed") { bad.closed.value }
        XCTAssertEqual(bad.controls, [.reject(WindowHostReject(reason: .badToken))])

        let good = try connectShim()
        good.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("welcome") { !good.controls.isEmpty }
        let duplicate = try connectShim()
        duplicate.hello(deviceId: deviceId, pkg: pkg, token: token)
        waitUntil("duplicate closed") { duplicate.closed.value }
        XCTAssertEqual(duplicate.controls, [.reject(WindowHostReject(reason: .badToken))])
        XCTAssertFalse(good.closed.value, "the bound shim keeps its connection")
    }

    /// The host's quit writes `host.shutdown` to every shim before it closes
    /// the connection.
    func testShutdownReachesTheShimBeforeTheClose() throws {
        let (_, shim) = try liveRemoteWindow()
        server.shutdown()
        waitUntil("closed") { shim.closed.value }
        XCTAssertEqual(shim.controls.last, .shutdown(WindowHostShutdown()))
    }

    // MARK: Session state

    /// The link's phase follows a running shim, not only its welcome.
    func testTheLinkPhaseIsPushedToABoundShim() throws {
        let (_, shim) = try liveRemoteWindow()
        let before = shim.controls.filter { if case .sessionState = $0 { return true } else { return false } }.count
        manager.linkLost()
        waitUntil("session.state") {
            shim.controls.filter { if case .sessionState = $0 { return true } else { return false } }.count > before
        }
        guard case .sessionState(let state)? = shim.controls.last(where: {
            if case .sessionState = $0 { return true } else { return false }
        }) else { return XCTFail("a session.state") }
        XCTAssertEqual(state.linkPhase, "reconnecting")
    }

    // MARK: Phone open refusals (WIN-11, WIN-32)

    /// A `too_many_windows` refusal for a remote open ends the remote stream,
    /// detaches it on the shim, records `open_failed`, and names the app in
    /// the cap sentence.
    func testPhoneTooManyWindowsRefusalEndsRemoteStreamAndNamesApp_WIN32() throws {
        let (stream, shim) = try liveRemoteWindow()
        var sentences: [String] = []
        manager.onTooManyWindows = { sentences.append($0) }
        manager.handle(.phoneError(code: "too_many_windows", message: "", stream: stream))

        XCTAssertFalse(manager.isRemoteWindow(stream))
        XCTAssertFalse(manager.openStreams.contains(stream))
        XCTAssertEqual(sentences, ["Close a Notes window to open another."])
        XCTAssertEqual(
            manager.ledger.closeRecord(stream, asker: nil, now: ProcessInfo.processInfo.systemUptime)?.reason,
            "open_failed")
        waitUntil("detach") { shim.detaches() == [stream] }
    }

    /// Any other phone open refusal (for example `internal`) ends a remote
    /// stream cleanly instead of leaving a phantom cover in the shim.
    func testPhoneOpenRefusalEndsRemoteStream_WIN11() throws {
        let (stream, shim) = try liveRemoteWindow()
        manager.handle(.phoneError(code: "internal", message: "", stream: stream))

        XCTAssertFalse(manager.isRemoteWindow(stream))
        XCTAssertFalse(manager.openStreams.contains(stream))
        XCTAssertEqual(
            manager.ledger.closeRecord(stream, asker: nil, now: ProcessInfo.processInfo.systemUptime)?.reason,
            "open_failed")
        waitUntil("detach") { shim.detaches() == [stream] }
    }
}
