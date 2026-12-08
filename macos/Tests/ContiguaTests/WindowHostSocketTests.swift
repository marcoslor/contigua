// WindowHostWire v1's transport over a real `AF_UNIX` socket
// (docs/PROTOCOL.md §"Local: window host"): the accept-time policy, framed
// input, control both ways, and the cross-stream rule that closes a connection
// naming a stream it never attached.

import XCTest
import Darwin
@testable import ContiguaCore
import ContiguaWindowHost

final class WindowHostSocketTests: XCTestCase {
    private var directory: URL!
    private var listener: WindowHostSocketListener?
    private var clients: [WindowHostSocketConnection] = []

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
                at: "/Users/person/Applications/Contigua Apps/Chrome.app/Contents/MacOS/ContiguaShim",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua Apps/../Elsewhere/Chrome.app/Contents/MacOS/ContiguaShim",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/Users/person/Applications/Contigua Apps/Chrome.app/Contents/MacOS/Other",
                in: folder))
        XCTAssertFalse(
            WindowHostPeer.executableIsShim(
                at: "/tmp/Chrome.app/Contents/MacOS/ContiguaShim", in: folder))
    }

    func testTheSocketPathGuardRefusesAPathSunPathCannotHold() {
        let long = "/" + String(repeating: "a", count: 160)
        let listener = WindowHostSocketListener(
            path: long, authorize: { _ in true }, onConnection: { _ in },
            onFrame: { _, _ in }, onClosed: { _ in }, onRequestKeyframe: { _ in })
        XCTAssertThrowsError(try listener.start())
    }

    // MARK: Framed traffic

    /// An input frame reaches the host; a frame naming a stream the host never
    /// attached closes the connection at once.
    func testInputReachesTheHostAndAnUnattachedStreamClosesTheConnection() throws {
        let connected = expectation(description: "connected")
        let input = expectation(description: "input")
        let closed = expectation(description: "closed")
        var hostConnection: WindowHostSocketConnection?
        let listener = makeListener(
            onConnection: { connection in
                connection.attach(stream: 5)
                hostConnection = connection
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
        XCTAssertNotNil(hostConnection)

        client.send(.inputEvent(stream: 5, event: .nav(WindowHostNav.home)))
        wait(for: [input], timeout: 1)

        // A stream this shim never had: not trustworthy.
        client.send(.inputEvent(stream: 9, event: .nav(WindowHostNav.back)))
        wait(for: [closed], timeout: 1)
        XCTAssertTrue(hostConnection?.isClosed ?? false)
    }

    /// `hello` travels as a `0x01` JSON frame and decodes to the typed value.
    func testHelloArrivesAsItsTypedControlMessage() throws {
        let hello = expectation(description: "hello")
        var received: WindowHostHello?
        let listener = makeListener(onFrame: { _, frame in
            guard case .control(let data) = frame,
                let control = try? WindowHostControl.decode(data),
                case .hello(let value) = control
            else { return }
            received = value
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
        XCTAssertEqual(received?.deviceId, "dev")
        XCTAssertEqual(received?.pid, 7)
        XCTAssertTrue(received?.automatic ?? false)
    }

    /// The host's `ping` reaches the shim as the typed message.
    func testTheHostWritesAPingTheShimReads() throws {
        let connected = expectation(description: "connected")
        let pinged = expectation(description: "ping")
        var hostConnection: WindowHostSocketConnection?
        var ping: WindowHostPing?
        let listener = makeListener(onConnection: { connection in
            hostConnection = connection
            connected.fulfill()
        })
        try listener.start()
        let client = try XCTUnwrap(
            connect(onFrame: { _, frame in
                guard case .control(let data) = frame,
                    let control = try? WindowHostControl.decode(data),
                    case .ping(let value) = control
                else { return }
                ping = value
                pinged.fulfill()
            }))
        wait(for: [connected], timeout: 1)
        hostConnection?.send(.ping(WindowHostPing(n: 42)))
        wait(for: [pinged], timeout: 1)
        XCTAssertEqual(ping?.n, 42)
        XCTAssertNotNil(client)
    }

    /// The framed video kinds keep their documented layout over the socket.
    func testVideoFramesRoundTripOverTheSocket() throws {
        let config = expectation(description: "config")
        let data = expectation(description: "data")
        let picture = PictureRect(x: 0, y: 0, w: 100, h: 200)
        let videoConfig = VideoConfig(width: 100, height: 200, parameterSets: [0x67])
        let videoFrame = VideoFrameData(ptsUs: 9, flags: 1, annexB: [0, 0, 1, 0x65])
        let listener = makeListener(
            onConnection: { $0.attach(stream: 3) },
            onFrame: { _, frame in
                switch frame {
                case .videoConfig(let stream, let receivedPicture, let receivedConfig):
                    XCTAssertEqual(stream, 3)
                    XCTAssertEqual(receivedPicture, picture)
                    XCTAssertEqual(receivedConfig, videoConfig)
                    config.fulfill()
                case .videoData(let stream, let seq, let receivedAtUs, let received):
                    XCTAssertEqual(stream, 3)
                    XCTAssertEqual(seq, 8)
                    XCTAssertEqual(receivedAtUs, 9)
                    XCTAssertEqual(received, videoFrame)
                    data.fulfill()
                default:
                    break
                }
            })
        try listener.start()
        let client = try XCTUnwrap(connect())
        client.send(.videoConfig(stream: 3, picture: picture, config: videoConfig))
        client.send(.videoData(stream: 3, seq: 8, receivedAtUs: 9, frame: videoFrame))
        wait(for: [config, data], timeout: 1)
    }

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
