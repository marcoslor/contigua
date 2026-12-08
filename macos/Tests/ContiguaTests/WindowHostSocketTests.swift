// WindowHostWire v1's transport over a real `AF_UNIX` socket
// (docs/PROTOCOL.md §"Local: window host"): the accept-time policy, the
// direction rule on each end (video host → shim only, input shim → host only),
// the stream rule, the bounded writer against a peer that stops reading, the
// flush before a close, the descriptor's one close, and the stale-socket probe
// a shim uses to pick its mode.

import XCTest
import Darwin
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// A value written on a socket queue and read by the test.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func update(_ change: (inout Value) -> Void) {
        lock.lock()
        change(&stored)
        lock.unlock()
    }
}

final class WindowHostSocketTests: XCTestCase {
    private var directory: URL!
    private var listener: WindowHostSocketListener?
    private var clients: [WindowHostSocketConnection] = []
    private var peers: [Int32] = []

    override func setUpWithError() throws {
        // `sun_path` holds 104 bytes: the system temp folder is too deep for a
        // socket, so this check uses one short, unique folder under /tmp and
        // removes it in tearDown.
        directory = URL(fileURLWithPath: "/tmp/whs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for client in clients { client.close() }
        clients = []
        for peer in peers { Darwin.close(peer) }
        peers = []
        listener?.stop()
        listener = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var path: String { directory.appendingPathComponent("windowhost.sock").path }

    @discardableResult
    private func makeListener(
        authorize: @escaping @Sendable (WindowHostPeerIdentity) -> Bool = { _ in true },
        onConnection: @escaping @Sendable (WindowHostSocketConnection) -> Void = { _ in },
        onFrame: @escaping @Sendable (WindowHostSocketConnection, WindowHostFrame) -> Void = { _, _ in },
        onClosed: @escaping @Sendable (WindowHostSocketConnection) -> Void = { _ in }
    ) -> WindowHostSocketListener {
        let listener = WindowHostSocketListener(
            path: path, authorize: authorize, onConnection: onConnection, onFrame: onFrame,
            onClosed: onClosed, onRequestKeyframe: { _ in })
        self.listener = listener
        return listener
    }

    private func connect(
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void = { _, _ in },
        onClosed: @escaping (WindowHostSocketConnection) -> Void = { _ in }
    ) -> WindowHostSocketConnection? {
        let client = WindowHostSocketClient.connect(
            path: path, onFrame: onFrame, onClosed: onClosed, onRequestKeyframe: { _ in })
        if let client { clients.append(client) }
        return client
    }

    /// One end of a socket pair wrapped as a connection, the other a raw
    /// descriptor the test reads (or never reads: a stalled peer).
    private func pair(
        role: WindowHostConnectionRole,
        writer: WindowHostWriteQueue = WindowHostWriteQueue(),
        sendBuffer: Int32? = nil,
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void = { _, _ in },
        onClosed: @escaping (WindowHostSocketConnection) -> Void = { _ in },
        onRequestKeyframe: @escaping (UInt32) -> Void = { _ in }
    ) throws -> (connection: WindowHostSocketConnection, peer: Int32) {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        if var size = sendBuffer {
            setsockopt(fds[0], SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fds[1], SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        }
        _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
        let queue = DispatchQueue(label: "test.windowhost.pair")
        let key = DispatchSpecificKey<UInt8>()
        queue.setSpecific(key: key, value: 1)
        let connection = WindowHostSocketConnection(
            fd: fds[0], peer: WindowHostPeerIdentity(uid: geteuid(), pid: getpid(), executablePath: ""),
            role: role, queue: queue, queueKey: key, writer: writer, onFrame: onFrame,
            onClosed: onClosed, onRequestKeyframe: onRequestKeyframe)
        clients.append(connection)
        peers.append(fds[1])
        return (connection, fds[1])
    }

    /// Everything the peer can read until EOF or `timeout`, decoded.
    private func readFrames(_ fd: Int32, timeout: TimeInterval = 2) throws -> (frames: [WindowHostFrame], eof: Bool) {
        var decoder = WindowHostFrameDecoder()
        var frames: [WindowHostFrame] = []
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 65536)
        while deadline.timeIntervalSinceNow > 0 {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 50) > 0 else { continue }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { return (frames, true) }
            if count < 0 { continue }
            frames += try decoder.append([UInt8](buffer[0..<count]))
        }
        return (frames, false)
    }

    private func control(_ frame: WindowHostFrame) -> WindowHostControl? {
        guard case .control(let data) = frame else { return nil }
        return try? WindowHostControl.decode(data)
    }

    // MARK: Accept-time policy

    /// Layers 1 and 2 refuse before a byte is read: the policy says no, so the
    /// listener never hands the connection to the owner.
    func testThePolicyRefusesAPeerBeforeAnyByteIsRead() throws {
        let accepted = expectation(description: "accepted")
        accepted.isInverted = true
        let listener = makeListener(
            authorize: { _ in false },
            onConnection: { _ in accepted.fulfill() })
        try listener.start()
        let client = connect()
        XCTAssertNotNil(client, "the kernel may accept the connect before the refusal")
        wait(for: [accepted], timeout: 0.4)
        XCTAssertEqual(listener.connectionCount(), 0)
    }

    func testTheShimExecutablePolicyCanonicalizesTheBundlePath() {
        let folder = "/Users/person/Applications/Contigua Apps"
        XCTAssertTrue(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua Apps/Notes.app/Contents/MacOS/ContiguaShim",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua Apps/../Elsewhere/Notes.app/Contents/MacOS/ContiguaShim",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua Apps/Notes.app/Contents/MacOS/Other",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/tmp/Notes.app/Contents/MacOS/ContiguaShim", in: folder))
    }

    /// A sibling folder whose name only starts like the shims' folder is not
    /// inside it.
    func testASiblingFolderWithTheSamePrefixIsRefused() {
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua AppsEvil/Notes.app/Contents/MacOS/ContiguaShim",
                in: "/Users/person/Applications/Contigua Apps"))
    }

    /// A bundle inside the folder that is a symlink to a binary elsewhere is
    /// judged by where it resolves, not by its name.
    func testASymlinkEscapingTheFolderIsRefused() throws {
        let folder = directory.appendingPathComponent("Contigua Apps")
        let outside = directory.appendingPathComponent("Outside/Evil.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data().write(to: outside.appendingPathComponent("ContiguaShim"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("Link.app"),
            withDestinationURL: directory.appendingPathComponent("Outside/Evil.app"))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: folder.appendingPathComponent("Link.app/Contents/MacOS/ContiguaShim").path,
                in: folder.path))
    }

    func testTheSocketPathGuardRefusesAPathSunPathCannotHold() {
        let long = "/" + String(repeating: "a", count: 160)
        let listener = WindowHostSocketListener(
            path: long, authorize: { _ in true }, onConnection: { _ in },
            onFrame: { _, _ in }, onClosed: { _ in }, onRequestKeyframe: { _ in })
        XCTAssertThrowsError(try listener.start())
    }

    // MARK: Framed traffic and the stream rule

    /// An input frame reaches the host; a frame naming a stream the host never
    /// attached closes the connection at once.
    func testInputReachesTheHostAndAnUnattachedStreamClosesTheConnection() throws {
        let connected = expectation(description: "connected")
        let input = expectation(description: "input")
        let closed = expectation(description: "closed")
        let host = LockedBox<WindowHostSocketConnection?>(nil)
        let listener = makeListener(
            onConnection: { connection in
                connection.attach(stream: 5)
                host.update { $0 = connection }
                connected.fulfill()
            },
            onFrame: { _, frame in
                if case .inputEvent(let stream, .nav(let code)) = frame, stream == 5, code == 2 {
                    input.fulfill()
                }
            },
            onClosed: { _ in closed.fulfill() })
        try listener.start()
        let client = try XCTUnwrap(connect())
        wait(for: [connected], timeout: 1)

        client.send(.inputEvent(stream: 5, event: .nav(WindowHostNav.home)))
        wait(for: [input], timeout: 1)

        // A stream this shim never had: not trustworthy.
        client.send(.inputEvent(stream: 9, event: .nav(WindowHostNav.back)))
        wait(for: [closed], timeout: 1)
        XCTAssertTrue(host.value?.isClosed ?? false)
    }

    /// A stream-scoped control message naming a stream the host never
    /// attached closes the connection too.
    func testAnUnattachedStreamControlClosesTheConnection() throws {
        let closed = expectation(description: "closed")
        let delivered = LockedBox(0)
        let (connection, peer) = try pair(
            role: .host, onFrame: { _, _ in delivered.update { $0 += 1 } },
            onClosed: { _ in closed.fulfill() })
        connection.attach(stream: 2)
        let bytes = try WindowHostFrameCodec.encode(
            try WindowHostControl.openedAck(WindowHostOpenedAck(stream: 3)).frame())
        _ = bytes.withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
        wait(for: [closed], timeout: 1)
        XCTAssertEqual(delivered.value, 0)
    }

    /// A frame the shim sent before it heard its stream's detach is dropped,
    /// never fatal: the connection carries on with the other streams.
    func testALateFrameOfADetachedStreamIsDroppedNotFatal() throws {
        let delivered = expectation(description: "the attached stream's input")
        let streams = LockedBox<[UInt32]>([])
        let (connection, peer) = try pair(
            role: .host,
            onFrame: { _, frame in
                if case .inputEvent(let stream, _) = frame {
                    streams.update { $0.append(stream) }
                    if stream == 4 { delivered.fulfill() }
                }
            })
        connection.attach(stream: 3)
        connection.attach(stream: 4)
        connection.detach(stream: 3)
        var bytes = try WindowHostFrameCodec.encode(.inputEvent(stream: 3, event: .nav(1)))
        bytes += try WindowHostFrameCodec.encode(.inputEvent(stream: 4, event: .nav(2)))
        _ = bytes.withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
        wait(for: [delivered], timeout: 1)
        XCTAssertEqual(streams.value, [4])
        XCTAssertFalse(connection.isClosed)
    }

    /// `hello` travels as a `0x01` JSON frame and decodes to the typed value.
    func testHelloArrivesAsItsTypedControlMessage() throws {
        let hello = expectation(description: "hello")
        let received = LockedBox<WindowHostHello?>(nil)
        let listener = makeListener(onFrame: { _, frame in
            guard case .control(let data) = frame,
                let control = try? WindowHostControl.decode(data),
                case .hello(let value) = control
            else { return }
            received.update { $0 = value }
            hello.fulfill()
        })
        try listener.start()
        let client = try XCTUnwrap(connect())
        client.send(
            .hello(
                WindowHostHello(
                    deviceId: "dev", pkg: "pkg", pid: 7, token: "t",
                    automatic: true, agent: false)))
        wait(for: [hello], timeout: 1)
        XCTAssertEqual(received.value?.deviceId, "dev")
        XCTAssertEqual(received.value?.pid, 7)
        XCTAssertTrue(received.value?.automatic ?? false)
    }

    /// The host's `ping` reaches the shim as the typed message.
    func testTheHostWritesAPingTheShimReads() throws {
        let connected = expectation(description: "connected")
        let pinged = expectation(description: "ping")
        let host = LockedBox<WindowHostSocketConnection?>(nil)
        let ping = LockedBox<WindowHostPing?>(nil)
        let listener = makeListener(onConnection: { connection in
            host.update { $0 = connection }
            connected.fulfill()
        })
        try listener.start()
        let client = try XCTUnwrap(
            connect(onFrame: { _, frame in
                guard case .control(let data) = frame,
                    let control = try? WindowHostControl.decode(data),
                    case .ping(let value) = control
                else { return }
                ping.update { $0 = value }
                pinged.fulfill()
            }))
        wait(for: [connected], timeout: 1)
        host.value?.send(.ping(WindowHostPing(n: 42)))
        wait(for: [pinged], timeout: 1)
        XCTAssertEqual(ping.value?.n, 42)
        XCTAssertNotNil(client)
    }

    // MARK: Direction (B3)

    /// `0x02`, `0x03` and `0x04` flow host → shim: the shim's end reads them
    /// with no attach of its own, in order, with the wire's `seq` and
    /// `receivedAtUs` intact.
    func testTheShimReadsTheHostsVideoKinds() throws {
        let all = expectation(description: "config, data, incomplete")
        let picture = PictureRect(x: 0, y: 0, w: 100, h: 200)
        let videoConfig = VideoConfig(width: 100, height: 200, parameterSets: [0x67])
        let videoFrame = VideoFrameData(ptsUs: 9, flags: 1, annexB: [0, 0, 1, 0x65])
        let received = LockedBox<[WindowHostFrame]>([])
        let host = LockedBox<WindowHostSocketConnection?>(nil)
        let connected = expectation(description: "connected")
        let listener = makeListener(onConnection: { connection in
            host.update { $0 = connection }
            connected.fulfill()
        })
        try listener.start()
        let shim = try XCTUnwrap(
            connect(onFrame: { _, frame in
                received.update { $0.append(frame) }
                if received.value.count == 3 { all.fulfill() }
            }))
        wait(for: [connected], timeout: 1)
        let hostEnd = try XCTUnwrap(host.value)
        hostEnd.send(.videoConfig(stream: 3, picture: picture, config: videoConfig))
        hostEnd.send(.videoData(stream: 3, seq: 8, receivedAtUs: 9, frame: videoFrame))
        hostEnd.send(.videoChunkIncomplete(stream: 3))
        wait(for: [all], timeout: 1)
        XCTAssertEqual(
            received.value,
            [
                .videoConfig(stream: 3, picture: picture, config: videoConfig),
                .videoData(stream: 3, seq: 8, receivedAtUs: 9, frame: videoFrame),
                .videoChunkIncomplete(stream: 3),
            ])
        XCTAssertFalse(shim.isClosed)
    }

    /// A video kind from a shim is a protocol error at the host's end, even
    /// for a stream the host attached.
    func testTheHostRefusesVideoFromAShim() throws {
        let closed = expectation(description: "closed")
        let delivered = LockedBox(0)
        let (connection, peer) = try pair(
            role: .host, onFrame: { _, _ in delivered.update { $0 += 1 } },
            onClosed: { _ in closed.fulfill() })
        connection.attach(stream: 3)
        let frame = VideoFrameData(ptsUs: 1, flags: 1, annexB: [0, 0, 1, 0x65])
        let bytes = try WindowHostFrameCodec.encode(.videoData(stream: 3, seq: 1, receivedAtUs: 1, frame: frame))
        _ = bytes.withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
        wait(for: [closed], timeout: 1)
        XCTAssertEqual(delivered.value, 0)
    }

    /// An input frame from the host is a protocol error at the shim's end.
    func testTheShimRefusesInputFromTheHost() throws {
        let closed = expectation(description: "closed")
        let (_, peer) = try pair(role: .shim, onClosed: { _ in closed.fulfill() })
        let bytes = try WindowHostFrameCodec.encode(.inputEvent(stream: 1, event: .nav(1)))
        _ = bytes.withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
        wait(for: [closed], timeout: 1)
    }

    // MARK: The bounded writer on a real socket (B4)

    /// A peer that stops reading fills the kernel's buffer, then the writer's
    /// video lane: that stream's deltas go, one keyframe is asked for, and the
    /// connection stays open. What was written arrives whole once the peer
    /// reads again (partial writes resume where they stopped).
    func testAStalledPeerTurnsVideoIntoOneKeyframeRequest() throws {
        let asked = expectation(description: "keyframe asked")
        let requests = LockedBox<[UInt32]>([])
        let (connection, peer) = try pair(
            role: .shim, writer: WindowHostWriteQueue(maxVideoBytes: 64 * 1024, maxControlFrames: 64),
            sendBuffer: 8 * 1024,
            onRequestKeyframe: { stream in
                requests.update { $0.append(stream) }
                if requests.value.count == 1 { asked.fulfill() }
            })
        let picture = PictureRect(x: 0, y: 0, w: 16, h: 16)
        connection.send(
            .videoConfig(stream: 7, picture: picture, config: VideoConfig(width: 16, height: 16, parameterSets: [0x67])))
        connection.send(
            .videoData(
                stream: 7, seq: 1, receivedAtUs: 1,
                frame: VideoFrameData(ptsUs: 1, flags: 1, annexB: [UInt8](repeating: 0x65, count: 16 * 1024))))
        for seq in 2...400 {
            connection.send(
                .videoData(
                    stream: 7, seq: UInt64(seq), receivedAtUs: UInt64(seq),
                    frame: VideoFrameData(
                        ptsUs: UInt64(seq), flags: 0, annexB: [UInt8](repeating: 0x41, count: 16 * 1024))))
        }
        wait(for: [asked], timeout: 2)
        XCTAssertEqual(Set(requests.value), [7])
        XCTAssertFalse(connection.isClosed, "a video overflow never closes the connection")
        XCTAssertLessThanOrEqual(connection.queuedFrameCount, 8, "the writer holds its bound, not every frame")

        // The peer reads again: every byte that left decodes.
        let read = try readFrames(peer, timeout: 0.5)
        XCTAssertFalse(read.frames.isEmpty)
        guard case .videoConfig? = read.frames.first else { return XCTFail("the config was written first") }
    }

    /// A stalled peer that keeps being sent control messages closes at the
    /// control lane's bound: a control message is never dropped alone.
    func testAStalledPeerClosesAtTheControlBound() throws {
        let closed = expectation(description: "closed")
        let (connection, _) = try pair(
            role: .host, writer: WindowHostWriteQueue(maxVideoBytes: 1024 * 1024, maxControlFrames: 4),
            sendBuffer: 4 * 1024, onClosed: { _ in closed.fulfill() })
        // Fill the kernel with one large frame the peer never reads.
        let big = WindowHostControl.retitle(
            WindowHostRetitle(stream: 1, title: String(repeating: "x", count: 512 * 1024), label: ""))
        connection.send(big)
        let stalled = expectation(description: "the batch stalls")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { stalled.fulfill() }
        wait(for: [stalled], timeout: 1)
        for n in 1...8 { connection.send(.ping(WindowHostPing(n: UInt64(n)))) }
        wait(for: [closed], timeout: 1)
        XCTAssertTrue(connection.isClosed)
    }

    // MARK: Flush before close (B14)

    /// `host.shutdown` written right before the close reaches the shim, even
    /// when the peer is slow to read.
    func testFlushAndCloseDeliversTheLastControlMessages() throws {
        let (connection, peer) = try pair(role: .host, sendBuffer: 4 * 1024)
        // A backlog the peer has not read yet, then the last word.
        connection.send(.retitle(WindowHostRetitle(stream: 1, title: String(repeating: "y", count: 64 * 1024), label: "")))
        connection.send(.shutdown(WindowHostShutdown()))
        let flushed = expectation(description: "flushed")
        DispatchQueue.global().async {
            connection.flushAndClose(timeout: 2)
            flushed.fulfill()
        }
        let read = try readFrames(peer, timeout: 3)
        wait(for: [flushed], timeout: 3)
        XCTAssertTrue(read.eof, "the close follows the flush")
        XCTAssertEqual(read.frames.compactMap(control).last, .shutdown(WindowHostShutdown()))
    }

    /// The shim's `app.quit` and a last `window.closed` reach the host before
    /// its exit.
    func testTheShimsLastMessagesReachTheHostBeforeItCloses() throws {
        let (connection, peer) = try pair(role: .shim)
        connection.send(.windowClosed(WindowHostWindowClosed(stream: 4, cause: .person)))
        connection.send(.appControl(WindowHostAppControl(.appQuit)))
        connection.flushAndClose()
        let read = try readFrames(peer, timeout: 1)
        XCTAssertTrue(read.eof)
        XCTAssertEqual(
            read.frames.compactMap(control),
            [
                .windowClosed(WindowHostWindowClosed(stream: 4, cause: .person)),
                .appControl(WindowHostAppControl(.appQuit)),
            ])
    }

    // MARK: The descriptor

    /// A connection released without `close()` still closes its socket: the
    /// peer sees EOF.
    func testAReleasedConnectionClosesItsDescriptor() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        peers.append(fds[1])
        weak var released: WindowHostSocketConnection?
        do {
            let queue = DispatchQueue(label: "test.windowhost.release")
            let key = DispatchSpecificKey<UInt8>()
            queue.setSpecific(key: key, value: 1)
            let connection = WindowHostSocketConnection(
                fd: fds[0], peer: WindowHostPeerIdentity(uid: geteuid(), pid: getpid(), executablePath: ""),
                role: .host, queue: queue, queueKey: key, onFrame: { _, _ in }, onClosed: { _ in },
                onRequestKeyframe: { _ in })
            released = connection
        }
        XCTAssertNil(released)
        let read = try readFrames(fds[1], timeout: 1)
        XCTAssertTrue(read.eof)
    }

    /// The descriptor closes once, after every source on it is gone: a
    /// write source waiting on a stalled peer holds it open past the read
    /// source's cancel.
    func testTheDescriptorClosesOnlyAfterEverySourceIsCancelled() {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { Darwin.close(fds[1]) }
        let descriptor = WindowHostDescriptor(fds[0])
        descriptor.hold()
        descriptor.hold()
        descriptor.release()
        XCTAssertNotEqual(fcntl(fds[0], F_GETFD), -1, "one source still watches it")
        descriptor.release()
        XCTAssertEqual(fcntl(fds[0], F_GETFD), -1, "the last release closes it")
    }

    // MARK: The shim's mode

    /// A socket file nobody listens on (a crashed or flag-off host) refuses:
    /// the shim stays the legacy one. A listening host, the host's launch
    /// flag or the bundle's own key pick the remote host.
    func testAStaleSocketKeepsTheLegacyShim() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let name = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        Darwin.close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "the stale file stays")
        XCTAssertFalse(WindowHostSocketClient.hostIsListening(path: path))
        XCTAssertFalse(WindowHostShimDriver.wantsRemoteHost(arguments: [], socketPath: path, bundleFlag: false))
        XCTAssertTrue(
            WindowHostShimDriver.wantsRemoteHost(
                arguments: ["--remote-window-host"], socketPath: path, bundleFlag: false))
        XCTAssertTrue(WindowHostShimDriver.wantsRemoteHost(arguments: [], socketPath: path, bundleFlag: true))

        try makeListener().start()
        XCTAssertTrue(WindowHostSocketClient.hostIsListening(path: path))
        XCTAssertTrue(WindowHostShimDriver.wantsRemoteHost(arguments: [], socketPath: path, bundleFlag: false))
        XCTAssertFalse(
            WindowHostShimDriver.wantsRemoteHost(
                arguments: [], socketPath: path + ".missing", bundleFlag: false))
    }

    // MARK: Pure lanes

    /// A full control lane is fatal: the connection closes instead of dropping
    /// a control message, and the owner hears it.
    func testTheBoundedWriterNeverQueuesPastTheControlBound() {
        var writer = WindowHostWriteQueue(maxVideoBytes: 1024, maxControlFrames: 2)
        let control = WindowHostFrame.control(Data(#"{"t":"ping","n":1}"#.utf8))
        XCTAssertEqual(writer.enqueue(control), .enqueued)
        XCTAssertEqual(writer.enqueue(control), .enqueued)
        XCTAssertEqual(writer.enqueue(control), .fatalOverflow)
    }

    /// A video overflow drops that stream's deltas and asks for one IDR.
    func testTheBoundedWriterTurnsAVideoOverflowIntoAKeyframeRequest() {
        var writer = WindowHostWriteQueue(maxVideoBytes: 100, maxControlFrames: 8)
        let picture = PictureRect(x: 0, y: 0, w: 10, h: 10)
        let config = VideoConfig(width: 10, height: 10, parameterSets: [0x67])
        XCTAssertEqual(
            writer.enqueue(.videoConfig(stream: 4, picture: picture, config: config)),
            .enqueued)
        let key = VideoFrameData(ptsUs: 1, flags: 1, annexB: [UInt8](repeating: 0x42, count: 20))
        XCTAssertEqual(
            writer.enqueue(.videoData(stream: 4, seq: 1, receivedAtUs: 1, frame: key)),
            .enqueued)
        // The next frame no longer fits: its stream's queued frames go and the
        // host asks for one IDR.
        let delta = VideoFrameData(ptsUs: 2, flags: 0, annexB: [UInt8](repeating: 0x42, count: 20))
        XCTAssertEqual(
            writer.enqueue(.videoData(stream: 4, seq: 2, receivedAtUs: 2, frame: delta)),
            .requestKeyframe(stream: 4))
        XCTAssertTrue(writer.isAwaitingKeyframe(4))
        XCTAssertEqual(
            writer.enqueue(.videoData(stream: 4, seq: 3, receivedAtUs: 3, frame: delta)),
            .droppedAwaitingKeyframe(stream: 4))
    }

    /// A GOP buffer keeps the config and the frames from the latest IDR, and a
    /// shim attaches at a decodable point; an overflow asks for a new one.
    func testTheGopBufferReplaysFromTheLatestKeyframe() {
        var buffer = WindowHostGopBuffer(maxBytes: 200)
        let picture = PictureRect(x: 0, y: 0, w: 10, h: 10)
        let config = VideoConfig(width: 10, height: 10, parameterSets: [0x67])
        buffer.setConfig(config, picture: picture)
        let key = VideoFrameData(ptsUs: 1, flags: 1, annexB: [0x65, 1])
        let delta = VideoFrameData(ptsUs: 2, flags: 0, annexB: [0x41, 2])
        XCTAssertEqual(buffer.append(delta, seq: 1, receivedAtUs: 1), .ignored)
        XCTAssertEqual(buffer.append(key, seq: 2, receivedAtUs: 2), .keyframe)
        XCTAssertEqual(buffer.append(delta, seq: 3, receivedAtUs: 3), .stored)
        XCTAssertEqual(buffer.snapshot?.frames.map(\.seq), [2, 3])
    }
}
