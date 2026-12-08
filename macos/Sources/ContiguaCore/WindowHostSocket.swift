// The WindowHostWire v1 transport (docs/PROTOCOL.md §"Local: window host"): one
// private `AF_UNIX` listener per profile and one framed connection per shim.
//
// The Darwin idioms are `MCPSocketServer`'s: a `0700` folder, a `0600` socket,
// `unlink` before `bind`, `SO_NOSIGPIPE`, `O_NONBLOCK`, a read source and an
// on-demand write source on one serial I/O queue. The two differences are the
// ones the window host needs: frames instead of lines, and a bounded writer
// (`WindowHostWriteQueue`) so a shim that stops reading can never block the
// session's reader — the control lane closes the connection at its bound while
// the video lane drops that stream's deltas to the next IDR.
//
// The three authentication layers are split: layers 1 and 2 run at accept time,
// before a byte is read (`WindowHostPeerIdentity` + the injected policy), and
// layer 3 (`hello`) is the owner's, because only it knows the bundle's token.
// Stream ids are validated here, on the connection: a frame naming a stream the
// host never attached to this shim closes the connection.

import Darwin
import Foundation

public enum WindowHostSocketError: Error, Equatable, LocalizedError {
    case socket(String)
    case pathTooLong(String)
    case bind(String)
    case listen(String)

    public var errorDescription: String? {
        switch self {
        case .socket(let message), .bind(let message), .listen(let message): return message
        case .pathTooLong(let path): return "socket path is too long: \(path)"
        }
    }
}

// MARK: - Peer identity

/// Who is on the other end of an accepted socket: the uid layer 1 checks and
/// the executable layer 2 checks.
public struct WindowHostPeerIdentity: Equatable, Sendable {
    public var uid: uid_t
    public var pid: Int32
    /// The peer's executable path, canonicalized by the caller's policy.
    public var executablePath: String

    public init(uid: uid_t, pid: Int32, executablePath: String) {
        self.uid = uid
        self.pid = pid
        self.executablePath = executablePath
    }
}

public enum WindowHostPeer {
    /// `getpeereid` + `LOCAL_PEERPID` + `proc_pidpath`. Nil when any layer that
    /// reads the kernel's own answer fails; the caller then refuses.
    public static func read(_ fd: Int32) -> WindowHostPeerIdentity? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = buffer.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        guard length > 0 else { return nil }
        let path = String(
            decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self)
        guard !path.isEmpty else { return nil }
        return WindowHostPeerIdentity(uid: uid, pid: Int32(pid), executablePath: path)
    }

    /// Layer 2's rule: the executable is the `ContiguaShim` inside a shim bundle
    /// in `folder`. Both paths are canonicalized first, so `..` and a trailing
    /// slash cannot slip a foreign binary through.
    public static func executableIsShim(at path: String, in folder: String) -> Bool {
        let canonicalFolder = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPath = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let folderPath = canonicalFolder.path.hasSuffix("/") ? canonicalFolder.path : canonicalFolder.path + "/"
        guard canonicalPath.path.hasPrefix(folderPath) else { return false }
        return canonicalPath.path.hasSuffix("/Contents/MacOS/ContiguaShim")
    }
}

// MARK: - Connection

/// One framed shim connection. Every method is callable from any thread; all
/// socket work happens on the connection's own serial I/O queue.
public final class WindowHostSocketConnection: @unchecked Sendable {
    public nonisolated let fd: Int32
    public nonisolated let peerPid: Int32
    public nonisolated let peerExecutable: String

    private let queue: DispatchQueue  // gcd: the connection's serial read/write queue
    private let readSource: DispatchSourceRead
    private var writeSource: DispatchSourceWrite?
    private let lock = NSLock()
    /// Frames the host expects from this shim: its attached streams.
    private var attachedStreams: Set<UInt32> = []
    /// The bounded writer. Control frames are never dropped alone; video
    /// overflow asks for a keyframe and drops that stream's deltas.
    private var writer = WindowHostWriteQueue()
    /// Encoded bytes not yet written, plus the offset already handed to the
    /// kernel (a partial write keeps the rest).
    private var pending: [UInt8] = []
    private var pendingOffset = 0
    private var decoder = WindowHostFrameDecoder()
    private var closed = false
    private var closeNotified = false

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// A frame arrived, on the I/O queue. Video frames are handed straight to
    /// the window here, never through the main actor.
    private let onFrame: (WindowHostSocketConnection, WindowHostFrame) -> Void
    /// The connection ended (EOF, protocol error, a full control lane, a write
    /// failure, or `close()`). Called once.
    private let onClosed: (WindowHostSocketConnection) -> Void
    /// The video lane overflowed: this stream needs one IDR.
    private let onRequestKeyframe: (UInt32) -> Void

    init(
        fd: Int32, peer: WindowHostPeerIdentity, queue: DispatchQueue,  // gcd: one serial I/O queue per connection
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void,
        onClosed: @escaping (WindowHostSocketConnection) -> Void,
        onRequestKeyframe: @escaping (UInt32) -> Void
    ) {
        self.fd = fd
        peerPid = peer.pid
        peerExecutable = peer.executablePath
        self.queue = queue
        self.onFrame = onFrame
        self.onClosed = onClosed
        self.onRequestKeyframe = onRequestKeyframe
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        Self.setNoSIGPIPE(fd)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        readSource.setEventHandler { [weak self] in self?.readOnQueue() }
        readSource.setCancelHandler { Darwin.close(fd) }
        readSource.resume()
    }

    // MARK: Streams

    /// The host attached `stream` to this shim: its frames are legal from now.
    public func attach(stream: UInt32) {
        lock.lock()
        attachedStreams.insert(stream)
        lock.unlock()
    }

    public func detach(stream: UInt32) {
        lock.lock()
        attachedStreams.remove(stream)
        lock.unlock()
    }

    public func isAttached(stream: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return attachedStreams.contains(stream)
    }

    // MARK: Writing

    /// Queue one frame. The control lane closes the connection at its bound;
    /// a video overflow drops that stream's deltas to the next IDR and asks the
    /// phone for one, so the session's reader never blocks.
    public func send(_ frame: WindowHostFrame) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        let outcome = writer.enqueue(frame)
        var bytes: [UInt8] = []
        while let next = writer.dequeue() {
            if let encoded = try? WindowHostFrameCodec.encode(next) { bytes.append(contentsOf: encoded) }
        }
        pending.append(contentsOf: bytes)
        lock.unlock()

        switch outcome {
        case .enqueued, .droppedAwaitingKeyframe:
            scheduleFlush()
        case .fatalOverflow:
            close()
        case .requestKeyframe(let stream):
            onRequestKeyframe(stream)
            scheduleFlush()
        }
    }

    /// Sends a control payload.
    public func send(_ control: WindowHostControl) {
        guard let data = try? control.encode() else { return }
        send(.control(data))
    }

    public func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let notify = !closeNotified
        closeNotified = true
        lock.unlock()
        let source = readSource
        let write = writeSource
        queue.async {
            source.cancel()
            write?.cancel()
        }
        if notify { onClosed(self) }
    }

    private func scheduleFlush() {
        queue.async { [weak self] in self?.flushOnQueue() }
    }

    private func flushOnQueue() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        let result = writePendingLocked()
        var notifyClosed = false
        switch result {
        case .done:
            break
        case .wouldBlock:
            startWriteSourceLocked()
        case .failed:
            closed = true
            notifyClosed = !closeNotified
            closeNotified = true
            let source = readSource
            let write = writeSource
            queue.async {
                source.cancel()
                write?.cancel()
            }
        }
        lock.unlock()
        if notifyClosed { onClosed(self) }
    }

    private enum WriteResult { case done, wouldBlock, failed }

    private func writePendingLocked() -> WriteResult {
        guard pendingOffset < pending.count else {
            pending.removeAll(keepingCapacity: true)
            pendingOffset = 0
            return .done
        }
        let result: WriteResult = pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return .done }
            while pendingOffset < raw.count {
                let written = Darwin.write(
                    fd, base.advanced(by: pendingOffset), raw.count - pendingOffset)
                if written > 0 {
                    pendingOffset += written
                    continue
                }
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
                }
                return .failed
            }
            return .done
        }
        if result == .done {
            pending.removeAll(keepingCapacity: true)
            pendingOffset = 0
        }
        return result
    }

    private func startWriteSourceLocked() {
        guard writeSource == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let result = self.writePendingLocked()
            if result != .wouldBlock {
                self.writeSource?.cancel()
                self.writeSource = nil
            }
            self.lock.unlock()
            if result == .failed { self.close() }
        }
        writeSource = source
        source.resume()
    }

    // MARK: Reading

    private func readOnQueue() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(fd, &buffer, buffer.count)
        guard count > 0 else {
            // EOF or an error: the shim's windows end with it.
            close()
            return
        }
        lock.lock()
        let closedNow = closed
        lock.unlock()
        guard !closedNow else { return }
        do {
            let frames = try decoder.append([UInt8](buffer[0..<count]))
            for frame in frames {
                if let stream = Self.streamScope(of: frame) {
                    lock.lock()
                    let allowed = attachedStreams.contains(stream)
                    lock.unlock()
                    guard allowed else {
                        // A frame naming a stream this shim never had: the
                        // connection is not trustworthy.
                        close()
                        return
                    }
                }
                onFrame(self, frame)
            }
        } catch {
            close()
        }
    }

    /// The stream a frame must name, when it is stream-scoped. `hello`, `pong`
    /// and the app messages name none.
    static func streamScope(of frame: WindowHostFrame) -> UInt32? {
        switch frame {
        case .videoConfig(let stream, _, _), .videoData(let stream, _, _, _),
            .videoChunkIncomplete(let stream), .inputEvent(let stream, _):
            return stream
        case .control(let data):
            guard let control = try? WindowHostControl.decode(data) else { return nil }
            switch control {
            case .openedAck(let value): return value.stream
            case .windowClosed(let value): return value.stream
            case .streamControl(let value): return value.stream
            case .occluded(let value): return value.stream
            case .resize(let value): return value.stream
            case .frameDiscarded(let value): return value.stream
            case .chromeState(let value): return value.stream
            default: return nil
            }
        }
    }

    static func setNoSIGPIPE(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
}

// MARK: - Client

/// A shim's end of the socket: connect to `<profileSupportDir>/windowhost.sock`
/// and speak WindowHostWire. The host authenticates; the shim only names
/// itself in `hello`.
public enum WindowHostSocketClient: Sendable {
    /// Nil when the socket is absent, refuses, or the path is unusable. The
    /// returned connection is not connected to any host state: its `onFrame`
    /// is the shim's.
    public static func connect(
        path: String,
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void,
        onClosed: @escaping (WindowHostSocketConnection) -> Void,
        onRequestKeyframe: @escaping (UInt32) -> Void
    ) -> WindowHostSocketConnection? {
        guard WindowHostSocketPath.fits(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let nameBytes = Array(path.utf8)
        guard nameBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: nameBytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketConnect(fd, $0, length) }
        }
        guard connected else {
            close(fd)
            return nil
        }
        let peer = WindowHostPeerIdentity(
            uid: geteuid(), pid: Int32(getpid()),
            executablePath: Bundle.main.executableURL?.path ?? "")
        let connection = WindowHostSocketConnection(
            fd: fd, peer: peer,
            queue: DispatchQueue(label: "app.contigua.windowhost.client"),  // gcd: the shim's one serial socket queue
            onFrame: onFrame, onClosed: onClosed, onRequestKeyframe: onRequestKeyframe)
        return connection
    }

    /// One non-blocking connect, bounded by a short wait for a local socket.
    private static func socketConnect(
        _ fd: Int32, _ address: UnsafePointer<sockaddr>,
        _ length: socklen_t
    ) -> Bool {
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        if Darwin.connect(fd, address, length) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, 1000) > 0 else { return false }
        var code: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &size) == 0 else { return false }
        return code == 0
    }
}

// MARK: - Listener

/// The profile's one window-host listener. Layers 1 and 2 of the handshake run
/// here, before a byte is read; the owner runs layer 3 (`hello`) on the
/// accepted connection.
public final class WindowHostSocketListener: @unchecked Sendable {
    public nonisolated let path: String

    private let queue: DispatchQueue  // gcd: the listener's accept queue, shared with its connections
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var running = false
    private let lock = NSLock()
    private var connections: [Int32: WindowHostSocketConnection] = [:]

    /// Whether an accepted peer may stay (layers 1 and 2). Injectable so K2 can
    /// exercise each refusal without a second user or a second bundle.
    private let authorize: @Sendable (WindowHostPeerIdentity) -> Bool
    private let onConnection: @Sendable (WindowHostSocketConnection) -> Void
    private let onFrame: @Sendable (WindowHostSocketConnection, WindowHostFrame) -> Void
    private let onClosed: @Sendable (WindowHostSocketConnection) -> Void
    private let onRequestKeyframe: @Sendable (UInt32) -> Void

    public init(
        path: String,
        authorize: @escaping @Sendable (WindowHostPeerIdentity) -> Bool,
        onConnection: @escaping @Sendable (WindowHostSocketConnection) -> Void,
        onFrame: @escaping @Sendable (WindowHostSocketConnection, WindowHostFrame) -> Void,
        onClosed: @escaping @Sendable (WindowHostSocketConnection) -> Void,
        onRequestKeyframe: @escaping @Sendable (UInt32) -> Void
    ) {
        self.path = path
        self.authorize = authorize
        self.onConnection = onConnection
        self.onFrame = onFrame
        self.onClosed = onClosed
        self.onRequestKeyframe = onRequestKeyframe
        queue = DispatchQueue(label: "app.contigua.windowhost.io")  // gcd: the accept and connection sources need a queue
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        guard WindowHostSocketPath.fits(path) else { throw WindowHostSocketError.pathTooLong(path) }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: WindowHostProtocol.directoryPermissions])
        try? manager.setAttributes(
            [.posixPermissions: WindowHostProtocol.directoryPermissions],
            ofItemAtPath: directory.path)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw WindowHostSocketError.socket("socket: \(errno)") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let nameBytes = Array(path.utf8)
        guard nameBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw WindowHostSocketError.pathTooLong(path)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: nameBytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw WindowHostSocketError.bind("bind \(path): \(code)")
        }
        chmod(path, mode_t(WindowHostProtocol.socketPermissions))
        guard listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            unlink(path)
            throw WindowHostSocketError.listen("listen: \(code)")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        WindowHostSocketConnection.setNoSIGPIPE(fd)
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOnQueue() }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
        running = true
    }

    public func stop() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        let all = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        for connection in all { connection.close() }
        unlink(path)
    }

    /// The socket a crashed host left behind is not a server.
    public static func removeStaleSocket(at path: String) {
        unlink(path)
    }

    public func connectionCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return connections.count
    }

    /// Layers 1 and 2's default: our own uid, and a shim inside `folder`.
    public static func shimAuthorizer(folder: String) -> @Sendable (WindowHostPeerIdentity) -> Bool {
        { peer in
            guard peer.uid == geteuid() else { return false }
            return WindowHostPeer.executableIsShim(at: peer.executablePath, in: folder)
        }
    }

    private func acceptOnQueue() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }  // EAGAIN when the backlog is empty
            guard let peer = WindowHostPeer.read(fd) else {
                close(fd)
                continue
            }
            guard authorize(peer) else {
                close(fd)
                continue
            }
            let connection = WindowHostSocketConnection(
                fd: fd, peer: peer, queue: queue,
                onFrame: onFrame,
                onClosed: { [weak self] closed in
                    self?.lock.lock()
                    self?.connections.removeValue(forKey: closed.fd)
                    self?.lock.unlock()
                    self?.onClosed(closed)
                },
                onRequestKeyframe: onRequestKeyframe)
            lock.lock()
            connections[fd] = connection
            lock.unlock()
            onConnection(connection)
        }
    }
}
