// The automation server's socket lifecycle: private files, one request/response
// per line, client counting, and a stop that removes the socket and drops
// clients (docs/design/mcp.md).

import Darwin
import XCTest
@testable import ContiguaCore

final class MCPServerTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pd-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: UNIX socket helpers

    private func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MCPServerError.socket("socket: \(errno)") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: Array(path.utf8))
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, length)
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw MCPServerError.socket("connect: \(code)")
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    private func send(_ text: String, to fd: Int32) throws {
        let data = Data(text.utf8)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                guard written > 0 else { throw MCPServerError.socket("write: \(errno)") }
                offset += written
            }
        }
    }

    /// Blocking read off the main actor: the server answers on the main actor.
    private func readLine(from fd: Int32) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                var data = Data()
                var byte: UInt8 = 0
                while true {
                    let count = recv(fd, &byte, 1, 0)
                    if count <= 0 {
                        continuation.resume(returning: data)
                        return
                    }
                    data.append(byte)
                    if byte == 0x0A { break }
                }
                continuation.resume(returning: data)
            }
        }
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)  // real-time: polls a socket server on its own queue, at most 100 × 20 ms
        }
        XCTFail("condition did not become true")
    }

    // MARK: Tests

    @MainActor
    func testStartCreatesAPrivateSocketAndAnswersALine() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            XCTAssertEqual(String(data: line.prefix(1), encoding: .utf8), "{")
            return await MCPDispatcher.handle(
                line: line,
                client: client,
                perform: { call, _ in
                    XCTAssertEqual(call, .phoneStatus)
                    return .answer(["connected": true])
                })
        }
        try server.start()
        defer { server.stop(.quitting) }

        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
        let directoryMode = (try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(directoryMode & 0o777, 0o700)
        let socketMode = (try FileManager.default.attributesOfItem(atPath: socketPath)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(socketMode & 0o777, 0o600)

        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"phone_status","arguments":{}}}"# + "\n", to: fd)
        let reply = try await readLine(from: fd)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 1)
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, #"{"connected":true}"#)
    }

    @MainActor
    func testStopRemovesTheSocketAndDropsClients() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        server.stop(.automationOff)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        await waitFor { server.clientCount == 0 }

        // The client hears why, then its socket is closed: EOF (MCP-129).
        let closing = try await readLine(from: fd)
        XCTAssertEqual(MCPDispatcher.reply(closing), .closing(.automationOff))
        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty)
    }

    @MainActor
    func testEachConnectionHasItsOwnClientID() async throws {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var ids: [MCPClientID] = []
            func add(_ id: MCPClientID) {
                lock.lock()
                ids.append(id)
                lock.unlock()
            }
        }
        let seen = Seen()
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            seen.add(client)
            return await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer([:]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let first = try connect(to: socketPath)
        let second = try connect(to: socketPath)
        defer {
            close(first)
            close(second)
        }
        await waitFor { server.clientCount == 2 }
        for (index, fd) in [first, first, second].enumerated() {
            try send(#"{"jsonrpc":"2.0","id":\#(index),"method":"ping"}"# + "\n", to: fd)
            _ = try await readLine(from: fd)
        }
        XCTAssertEqual(seen.ids.count, 3)
        XCTAssertEqual(seen.ids[0], seen.ids[1], "one connection keeps one id")
        XCTAssertNotEqual(seen.ids[0], seen.ids[2], "another connection gets another id")
    }

    @MainActor
    func testTwoClientsAreCountedSeparately() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let first = try connect(to: socketPath)
        let second = try connect(to: socketPath)
        defer {
            close(first)
            close(second)
        }

        await waitFor { server.clientCount == 2 }
        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: first)
        try send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"# + "\n", to: second)
        let firstReply = try await readLine(from: first)
        let secondReply = try await readLine(from: second)
        let firstObject = try XCTUnwrap(JSONSerialization.jsonObject(with: firstReply) as? [String: Any])
        let secondObject = try XCTUnwrap(JSONSerialization.jsonObject(with: secondReply) as? [String: Any])
        XCTAssertEqual(firstObject["id"] as? Int, 1)
        XCTAssertEqual(secondObject["id"] as? Int, 2)

        close(first)
        await waitFor { server.clientCount == 1 }
    }

    /// [MCP-3] [MCP-129] Sixteen agents connect; the next is told why it is
    /// refused, and takes a place once one is free.
    @MainActor
    func testTheSeventeenthClientIsRefusedWithAReason_MCP129() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        var fds: [Int32] = []
        defer { fds.forEach { close($0) } }
        for count in 1...16 {
            fds.append(try connect(to: socketPath))
            await waitFor { server.clientCount == count }
        }
        let extra = try connect(to: socketPath)
        defer { close(extra) }
        let line = try await readLine(from: extra)
        XCTAssertEqual(MCPDispatcher.reply(line), .closing(.tooManyClients))
        let trailing = try await readLine(from: extra)
        XCTAssertTrue(trailing.isEmpty)
        XCTAssertEqual(server.clientCount, 16)

        close(fds.removeLast())
        await waitFor { server.clientCount == 15 }
        let next = try connect(to: socketPath)
        fds.append(next)
        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: next)
        let reply = try await readLine(from: next)
        XCTAssertEqual(MCPDispatcher.reply(reply), .reply(.number(1)))
    }

    @MainActor
    func testStartingTwiceKeepsOneSocket() throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        try server.start()
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
    }

    // MARK: MCP-2 (the peer-uid check) and MCP-10 (a client's read EOF)

    @MainActor
    func testAForeignUidIsClosed() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath,
            handler: { line, client in
                await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
            },
            peerIsOurs: { _ in false })
        try server.start()
        defer { server.stop(.quitting) }

        // A foreign uid is closed at once: the client reads EOF with no byte,
        // and is never counted as an accepted client.
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        let data = try await readLine(from: fd)
        XCTAssertTrue(data.isEmpty)
        XCTAssertEqual(server.clientCount, 0)
    }

    @MainActor
    func testEOFAfterARequestStillGetsTheReply() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: fd)
        shutdown(fd, SHUT_WR)

        // The reply arrives before the connection closes.
        let reply = try await readLine(from: fd)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 1)
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertTrue(result.isEmpty)

        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty, "the connection closes only after the reply is written")
    }

    @MainActor
    func testEOFWithASlowCallWritesItsReplyFirst() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            try? await Task.sleep(nanoseconds: 300_000_000)  // real-time: a slow tool call
            return await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: fd)
        shutdown(fd, SHUT_WR)

        let reply = try await readLine(from: fd)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 1, "the slow call's reply arrives before EOF")
        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty)
    }

    @MainActor
    func testTwoRequestsBeforeEOFAreBothAnswered() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        // MCP-10: every request read before EOF is answered, each when it
        // finishes (MCP-123 runs them side by side, so in either order).
        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n"
            + #"{"jsonrpc":"2.0","id":2,"method":"ping"}"# + "\n", to: fd)
        shutdown(fd, SHUT_WR)

        var answered: Set<Int> = []
        for _ in 0..<2 {
            let reply = try await readLine(from: fd)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            answered.insert(try XCTUnwrap(object["id"] as? Int))
        }
        XCTAssertEqual(answered, [1, 2])
        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty)
        await waitFor { server.clientCount == 0 }
    }

    @MainActor
    func testDisconnectStillClosesAtOnce() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            try? await Task.sleep(nanoseconds: 1_000_000_000)  // real-time: a slow tool call
            return await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: fd)
        try? await Task.sleep(nanoseconds: 50_000_000)  // real-time: let the slow call start

        let start = ContinuousClock.now
        server.disconnectClients()
        let closing = try await readLine(from: fd)
        XCTAssertEqual(MCPDispatcher.reply(closing), .closing(.disconnected))
        let data = try await readLine(from: fd)
        XCTAssertTrue(data.isEmpty, "disconnect closes with no reply")
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500),
                          "disconnect closes at once, not after the slow call")
        await waitFor { server.clientCount == 0 }
    }

    /// A half-closed client's read source is suspended, not cancelled: closing
    /// it (here by disconnect, mid-call) still closes its fd, and the server
    /// keeps serving the next client (MCP-10).
    @MainActor
    func testDisconnectClosesAHalfClosedClient() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = MCPSocketServer(path: socketPath) { line, client in
            try? await Task.sleep(nanoseconds: 1_000_000_000)  // real-time: a slow tool call
            return await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", to: fd)
        shutdown(fd, SHUT_WR)
        try? await Task.sleep(nanoseconds: 100_000_000)  // real-time: let the server read EOF

        let start = ContinuousClock.now
        server.disconnectClients()
        let closing = try await readLine(from: fd)
        XCTAssertEqual(MCPDispatcher.reply(closing), .closing(.disconnected))
        let data = try await readLine(from: fd)
        XCTAssertTrue(data.isEmpty, "the half-closed client is closed with no reply")
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
        await waitFor { server.clientCount == 0 }

        // Churn: each client half-closes after its request; every one is
        // answered and closed, and none is left counted.
        let quick = directory.appendingPathComponent("quick.sock").path
        let next = MCPSocketServer(path: quick) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        try next.start()
        defer { next.stop(.quitting) }
        for id in 1...40 {
            let client = try connect(to: quick)
            defer { close(client) }
            try send(#"{"jsonrpc":"2.0","id":"# + "\(id)" + #","method":"ping"}"# + "\n", to: client)
            shutdown(client, SHUT_WR)
            let reply = try await readLine(from: client)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            XCTAssertEqual(object["id"] as? Int, id)
            let trailing = try await readLine(from: client)
            XCTAssertTrue(trailing.isEmpty)
        }
        await waitFor { next.clientCount == 0 }
    }

    // MARK: MCP-123 (each call on a connection runs on its own)

    /// A server whose `screenshot` call takes `slowMs`; every other call
    /// answers at once.
    @MainActor
    private func slowServer(_ path: String, slowMs: Int) -> MCPSocketServer {
        MCPSocketServer(path: path) { line, client in
            await MCPDispatcher.handle(line: line, client: client, perform: { call, _ in
                if case .screenshot = call {
                    try? await Task.sleep(for: .milliseconds(slowMs))  // real-time: a slow tool call
                }
                return .answer(["ok": true])
            })
        }
    }

    private func slowCall(_ id: Int) -> String {
        #"{"jsonrpc":"2.0","id":"# + "\(id)" + #","method":"tools/call","params":{"name":"screenshot","arguments":{"window":1}}}"# + "\n"
    }

    private func quickCall(_ id: Int) -> String {
        #"{"jsonrpc":"2.0","id":"# + "\(id)" + #","method":"tools/call","params":{"name":"phone_status","arguments":{}}}"# + "\n"
    }

    private func replyID(_ line: Data) throws -> Int? {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any], "not JSON: \(line)")
        return object["id"] as? Int
    }

    /// [MCP-123] Two `tools/call` lines on one connection: the second answers
    /// by its own bound while the first is still running.
    @MainActor
    func testASecondCallOnOneConnectionDoesNotWaitForTheFirst_MCP123() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = slowServer(socketPath, slowMs: 1500)
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        let sent = ContinuousClock.now
        try send(slowCall(1) + quickCall(2), to: fd)
        let first = try await readLine(from: fd)
        XCTAssertEqual(try replyID(first), 2, "the second call waited for the first")
        XCTAssertLessThan(ContinuousClock.now - sent, .milliseconds(1000))
        let second = try await readLine(from: fd)
        XCTAssertEqual(try replyID(second), 1)
    }

    /// [MCP-123] A `ping` behind a slow call answers at once.
    @MainActor
    func testPingAnswersDuringASlowCall_MCP123() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = slowServer(socketPath, slowMs: 1500)
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(slowCall(1), to: fd)
        try? await Task.sleep(for: .milliseconds(100))  // real-time: the slow call is running
        let sent = ContinuousClock.now
        try send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"# + "\n", to: fd)
        let pong = try await readLine(from: fd)
        XCTAssertEqual(try replyID(pong), 2)
        XCTAssertLessThan(ContinuousClock.now - sent, .milliseconds(500), "the ping waited for the slow call")
        let reply1 = try await readLine(from: fd)
        XCTAssertEqual(try replyID(reply1), 1)
    }

    /// [MCP-123] [MCP-84] `notifications/cancelled` naming a running call ends
    /// it (the app's hook gets its connection and id) and gets no reply: the
    /// call's own reply is never written. A cancel naming no running call of
    /// this connection is ignored.
    @MainActor
    func testCancelledEndsTheNamedCallWithNoReply_MCP123() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = slowServer(socketPath, slowMs: 600)
        var cancelled: [(MCPClientID, MCPID)] = []
        server.onCallCancelled = { client, id in cancelled.append((client, id)) }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(slowCall(7), to: fd)
        try send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}"# + "\n", to: fd)
        try send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"user"}}"# + "\n",
                 to: fd)
        await waitFor { cancelled.count == 1 }
        XCTAssertEqual(cancelled.first?.1, .number(7))
        XCTAssertEqual(cancelled.count, 1, "a cancel naming no running call reached the app")

        // Past the slow call's end: the next line is the ping's, not id 7's.
        try? await Task.sleep(for: .milliseconds(800))  // real-time: the cancelled call has finished by now
        try send(#"{"jsonrpc":"2.0","id":8,"method":"ping"}"# + "\n", to: fd)
        let reply2 = try await readLine(from: fd)
        XCTAssertEqual(try replyID(reply2), 8, "the cancelled call was answered")

        // Nothing is owed: EOF closes at once.
        shutdown(fd, SHUT_WR)
        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty, "a reply was written after the cancel: \(trailing)")
    }

    /// [MCP-123] A cancel that arrives in the same read as the call it names
    /// ends it before it starts: the call never runs and is never answered.
    @MainActor
    func testACancelInTheSameReadAsItsCallRunsNothing_MCP123() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        var ran = 0
        let server = MCPSocketServer(path: socketPath) { line, client in
            ran += 1
            return await MCPDispatcher.handle(line: line, client: client, perform: { _, _ in .answer(["ok": true]) })
        }
        var cancelled: [MCPID] = []
        server.onCallCancelled = { _, id in cancelled.append(id) }
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(slowCall(3)
                 + #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"# + "\n", to: fd)
        await waitFor { cancelled == [.number(3)] }
        try send(#"{"jsonrpc":"2.0","id":4,"method":"ping"}"# + "\n", to: fd)
        let reply = try await readLine(from: fd)
        XCTAssertEqual(try replyID(reply), 4, "the cancelled call was answered")
        XCTAssertEqual(ran, 1, "the cancelled call ran (only the ping should have)")
    }

    /// [MCP-123] [MCP-10] EOF with a slow call and a quick one running side by
    /// side: both replies are written, each as its call finishes, then the
    /// connection closes.
    @MainActor
    func testEOFWithCallsRunningSideBySideWritesEveryReply_MCP123() async throws {
        let socketPath = directory.appendingPathComponent("mcp.sock").path
        let server = slowServer(socketPath, slowMs: 400)
        try server.start()
        defer { server.stop(.quitting) }
        let fd = try connect(to: socketPath)
        defer { close(fd) }
        await waitFor { server.clientCount == 1 }

        try send(slowCall(1) + quickCall(2), to: fd)
        shutdown(fd, SHUT_WR)
        let reply3 = try await readLine(from: fd)
        XCTAssertEqual(try replyID(reply3), 2)
        let reply4 = try await readLine(from: fd)
        XCTAssertEqual(try replyID(reply4), 1)
        let trailing = try await readLine(from: fd)
        XCTAssertTrue(trailing.isEmpty)
        await waitFor { server.clientCount == 0 }
    }
}
