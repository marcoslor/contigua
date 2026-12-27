// The app's end of the automation server (docs/design/mcp.md): a UNIX socket in
// the profile's Application Support folder, newline-delimited requests, at most
// `MCPProtocol.maxClients` clients at once, and a peer-uid check before a client is accepted.
// Every line runs as soon as it is read, beside the connection's other calls,
// and its reply is written when it finishes (MCP-123); a
// `notifications/cancelled` naming a running call drops its reply.
//
// The socket and its folder are private: folder 0700, socket 0600, and
// `getpeereid` must report our own uid. A client that disconnects is dropped;
// stopping the server closes every client and unlinks the socket. A connection
// the app itself ends or refuses hears why first (`MCPClosingReason`, MCP-129).

import Darwin
import Foundation

@MainActor
public final class MCPSocketServer {
    private final class Client {
        let fd: Int32
        let source: DispatchSourceRead
        /// The server's count of accepted connections when this one came in.
        let id: MCPClientID
        var buffer = Data()
        /// A line running now and its JSON-RPC id (nil for a notification).
        struct Running {
            let id: MCPID?
        }
        /// The lines running now, by the server's count: a reply is written
        /// only while its line is here (MCP-123).
        var running: [Int: Running] = [:]
        var nextLine = 0
        /// The client closed its write side (read EOF): keep running and replying,
        /// then close once nothing runs (MCP-10).
        var halfClosed = false

        init(fd: Int32, source: DispatchSourceRead, id: MCPClientID) {
            self.fd = fd
            self.source = source
            self.id = id
        }
    }

    /// The socket file. Tests pass a temp path; the app uses the profile's.
    public let path: String
    private let handler: (Data, MCPClientID) async -> Data?
    /// Accepted connections so far; each gets the next value as its id.
    private var accepted = 0

    /// Whether a connecting process's uid is the app's own (MCP-2). Tests inject
    /// "not ours" to exercise the refusal; the default is the real `getpeereid`.
    private nonisolated let peerIsOurs: @Sendable (Int32) -> Bool

    private let queue = DispatchQueue(label: "app.contigua.mcp.io")  // gcd: the accept and read DispatchSources of the socket need a queue
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]
    private var running = false

    /// Called on the main actor whenever the accepted-client count changes.
    public var onClientCountChanged: ((Int) -> Void)?
    /// A connection closed: its queued and running calls end (MCP-84).
    public var onClientClosed: ((MCPClientID) -> Void)?
    /// `notifications/cancelled` named a running call on that connection: it
    /// ends as a closed connection's calls do, and gets no reply (MCP-123).
    public var onCallCancelled: ((MCPClientID, MCPID) -> Void)?

    public private(set) var clientCount = 0 {
        didSet { if clientCount != oldValue { onClientCountChanged?(clientCount) } }
    }

    public init(path: String,
         handler: @escaping (Data, MCPClientID) async -> Data?,
         peerIsOurs: @escaping @Sendable (Int32) -> Bool = { fd in
             MCPSocketServer.checkPeerIsOurs(fd)
         }) {
        self.path = path
        self.handler = handler
        self.peerIsOurs = peerIsOurs
    }

    deinit {
        // Sockets are unlinked and closed by stop(); the owner always calls it
        // on shutdown and in the tests. Nothing is retained past that.
    }

    // MARK: Lifecycle

    public func start() throws {
        guard !running else { return }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        // The profile folder may predate this server; the socket must still sit
        // in a folder only this user can traverse.
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MCPServerError.socket("socket: \(errno)") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let nameBytes = Array(path.utf8)
        guard nameBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw MCPServerError.pathTooLong(path)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: nameBytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length)
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw MCPServerError.socket("bind \(path): \(code)")
        }
        chmod(path, 0o600)
        guard listen(fd, Int32(MCPProtocol.maxClients)) == 0 else {
            let code = errno
            close(fd)
            unlink(path)
            throw MCPServerError.socket("listen: \(code)")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        Self.setNoSIGPIPE(fd)
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptConnections(on: fd) }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
        running = true
    }

    /// How long a stop waits for the closing lines to go out: the app may be
    /// about to exit, and a client that stopped reading must not hold it.
    private static let stopGrace: DispatchTimeInterval = .milliseconds(500)

    public func stop(_ reason: MCPClosingReason) {
        guard running else { return }
        running = false
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        for client in clients.values { closeClient(client, reason) }
        clients.removeAll()
        clientCount = 0
        unlink(path)
        let written = DispatchSemaphore(value: 0)
        queue.async { written.signal() }
        _ = written.wait(timeout: .now() + Self.stopGrace)
    }

    /// The menu bar's "Disconnect agent": close every accepted client but keep
    /// the listener (and the socket) in place for later clients.
    public func disconnectClients() {
        for client in clients.values { closeClient(client, .disconnected) }
        clients.removeAll()
        clientCount = 0
    }

    /// The socket left by a crash is not a server: remove it when the setting
    /// is off, so no client mistakes it for one that is merely busy.
    public static func removeStaleSocket(at path: String) {
        unlink(path)
    }

    // MARK: Accepting

    private nonisolated func acceptConnections(on listenFD: Int32) {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return } // EAGAIN when the backlog is empty
            let ours = self.peerIsOurs(fd)
            if !ours {
                close(fd)
                continue
            }
            Self.setNoSIGPIPE(fd)
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            Task { @MainActor [weak self] in self?.adopt(fd) }
        }
    }

    public nonisolated static func checkPeerIsOurs(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        return uid == getuid()
    }

    private func adopt(_ fd: Int32) {
        guard running, clients.count < MCPProtocol.maxClients else {
            let reason: MCPClosingReason = running ? .tooManyClients : .quitting
            queue.async {
                Self.writeClosing(reason, to: fd)
                close(fd)
            }
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        accepted += 1
        let client = Client(fd: fd, source: source, id: MCPClientID(accepted))
        source.setEventHandler { [weak self] in self?.read(client: fd) }
        // The fd closes only once the source's cancellation is done (libdispatch's
        // rule: a number closed earlier can be reused by the next accept while the
        // old source still watches it). closeClient() cancels from `queue`, after
        // any write queued before it. A half-closed client suspends the source
        // instead, so the fd stays open to write its pending replies.
        source.setCancelHandler { close(fd) }
        clients[fd] = client
        source.resume()
        clientCount = clients.count
    }

    // MARK: Reading

    private nonisolated func read(client fd: Int32) {
        var bytes = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(fd, &bytes, bytes.count)
        guard count > 0 else {
            Task { @MainActor [weak self] in self?.halfClose(fd) }
            return
        }
        let chunk = Data(bytes: bytes, count: count)
        Task { @MainActor [weak self] in self?.receive(chunk, from: fd) }
    }

    /// The client's read side reached EOF (the shim half-closed after its stdin
    /// closed). Keep the connection open to finish and write the requests already
    /// read, then close (MCP-10).
    private func halfClose(_ fd: Int32) {
        // EOF keeps the source firing until it is suspended: suspend it once.
        guard let client = clients[fd], !client.halfClosed else { return }
        client.halfClosed = true
        client.source.suspend()    // stop reading; the fd stays open to write
        client.buffer.removeAll()  // a buffered tail without a newline is dropped
        finishIfDone(client)
    }

    private func receive(_ chunk: Data, from fd: Int32) {
        guard let client = clients[fd] else { return }
        client.buffer.append(chunk)
        while let newline = client.buffer.firstIndex(of: 0x0A) {
            var line = Data(client.buffer[client.buffer.startIndex..<newline])
            client.buffer.removeSubrange(client.buffer.startIndex...newline)
            if line.last == 0x0D { line.removeLast() }
            guard !line.isEmpty else { continue }
            guard line.count <= MCPProtocol.maxLineBytes else {
                refuseOversizedLine(client)
                return
            }
            start(line, on: client)
        }
        if client.buffer.count > MCPProtocol.maxLineBytes {
            refuseOversizedLine(client)
        }
    }

    private func refuseOversizedLine(_ client: Client) {
        send(MCPDispatcher.oversizedLine, to: client.fd)
        client.running.removeAll()
        client.buffer.removeAll()
        drop(client.fd)
    }

    /// MCP-123: run the line now, beside the connection's other calls; its
    /// bound (MCP-8) starts here. A `notifications/cancelled` naming one of
    /// this connection's running calls drops that call's reply and tells the
    /// app, which ends the call as a closed connection's (MCP-84); it is
    /// never answered, and one naming no running call is ignored.
    private func start(_ line: Data, on client: Client) {
        if let cancelled = MCPDispatcher.cancelledRequest(line) {
            let named = client.running.filter { $0.value.id == cancelled }.keys
            guard !named.isEmpty else { return }
            for key in named { client.running[key] = nil }
            onCallCancelled?(client.id, cancelled)
            finishIfDone(client)
            return
        }
        client.nextLine += 1
        let key = client.nextLine
        client.running[key] = Client.Running(id: MCPDispatcher.requestID(line))
        Task { @MainActor [weak self] in
            // Cancelled before it started (the cancel came in the same read):
            // it never runs, so it sends nothing.
            guard let self, client.running[key] != nil else { return }
            let reply = await self.handler(line, client.id)
            // Cancelled, or the connection closed meanwhile: no reply.
            guard client.running.removeValue(forKey: key) != nil else { return }
            if let reply, self.clients[client.fd] === client {
                self.send(reply, to: client.fd)
            }
            self.finishIfDone(client)
        }
    }

    /// A half-closed client with nothing left to run or write is closed (MCP-10).
    private func finishIfDone(_ client: Client) {
        guard client.halfClosed, client.running.isEmpty else { return }
        drop(client.fd)
    }

    // MARK: Writing and closing

    private func send(_ data: Data, to fd: Int32) {
        queue.async { [weak self] in
            let ok = MCPSocketServer.writeAll(fd, data)
            if !ok {
                Task { @MainActor [weak self] in self?.drop(fd) }
            }
        }
    }

    private func drop(_ fd: Int32) {
        guard let client = clients.removeValue(forKey: fd) else { return }
        closeClient(client)
        clientCount = clients.count
    }

    /// Cancel a client's read source from `queue`, behind any queued write, so a
    /// reply already queued is written before the cancel handler closes the fd.
    /// A suspended source runs that handler only once resumed. `reason` is
    /// written first when it is the app that ends the connection (MCP-129).
    private func closeClient(_ client: Client, _ reason: MCPClosingReason? = nil) {
        onClientClosed?(client.id)  // MCP-84: its queued and running calls end
        nonisolated(unsafe) let source = client.source
        let suspended = client.halfClosed
        let fd = client.fd
        queue.async {
            if let reason { Self.writeClosing(reason, to: fd) }
            source.cancel()
            if suspended { source.resume() }
        }
    }

    /// One attempt, never a wait: a client whose socket is full learns of the
    /// close from the EOF alone.
    private nonisolated static func writeClosing(_ reason: MCPClosingReason, to fd: Int32) {
        let line = reason.line
        _ = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    private nonisolated static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        // A screenshot response can be well over a megabyte and
                        // the accepted socket is non-blocking. Wait for room
                        // instead of truncating the line.
                        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        if poll(&descriptor, 1, 5000) > 0 { continue }
                    }
                    return false
                }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    private nonisolated static func setNoSIGPIPE(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
}

public enum MCPServerError: Error, Equatable, LocalizedError {
    case socket(String)
    case pathTooLong(String)

    public var errorDescription: String? {
        switch self {
        case .socket(let message): return message
        case .pathTooLong(let path): return "socket path is too long: \(path)"
        }
    }
}
