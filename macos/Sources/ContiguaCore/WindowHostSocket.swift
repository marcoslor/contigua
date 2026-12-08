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
// Stream ids and directions are validated here, on the connection: the host's
// end closes on a video kind or on a frame naming a stream it never attached to
// this shim (a late frame of a detached stream is dropped), and the shim's end
// closes on an input frame.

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

// MARK: - Layer 3

/// The host's `hello` rule (layer 3), pure so every refusal is tested without
/// a second process: the version, the shutdown, the bundle, the peer's pid and
/// executable, the token, and one connection per shim.
public enum WindowHostHelloCheck {
    /// What the host stored for the `(deviceId, pkg)` the hello names.
    public struct Bundle: Equatable, Sendable {
        public var token: String
        /// `<bundle>/Contents/MacOS/ContiguaShim`.
        public var executablePath: String

        public init(token: String, executablePath: String) {
            self.token = token
            self.executablePath = executablePath
        }

        public init(token: String, bundleURL: URL) {
            self.init(
                token: token,
                executablePath: bundleURL.appendingPathComponent("Contents/MacOS/ContiguaShim").path)
        }
    }

    /// Nil when the hello may bind; otherwise the reason the host answers.
    public static func reason(
        hello: WindowHostHello, peerPid: Int32, peerExecutable: String, bundle: Bundle?,
        alreadyConnected: Bool, shuttingDown: Bool
    ) -> WindowHostRejectReason? {
        guard hello.v == WindowHostProtocol.version else { return .badVersion }
        guard !shuttingDown else { return .shuttingDown }
        guard let bundle else { return .unknownBundle }
        // The token binds a pid to one bundle: the pid is the kernel's, and
        // the executable is that bundle's own launcher, not a sibling's.
        guard hello.pid == peerPid else { return .badToken }
        guard sameFile(peerExecutable, bundle.executablePath) else { return .unknownBundle }
        guard DockToken.matches(message: hello.token, stored: bundle.token) else { return .badToken }
        // One connection per shim: a second hello for a bound shim is refused.
        guard !alreadyConnected else { return .badToken }
        return nil
    }

    static func sameFile(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        let left = URL(fileURLWithPath: lhs).standardizedFileURL.resolvingSymlinksInPath().path
        let right = URL(fileURLWithPath: rhs).standardizedFileURL.resolvingSymlinksInPath().path
        return left == right
    }
}

// MARK: - Connection

/// Which end of the wire a connection is: it decides which frame kinds may
/// arrive (docs/PROTOCOL.md §"Local: window host" §Framing).
public enum WindowHostConnectionRole: Sendable, Equatable {
    /// `Contigua.app`'s end: it reads `0x01` and `0x05`, each stream-scoped
    /// frame only for a stream it attached; a video kind from a shim is a
    /// protocol error.
    case host
    /// A shim's end: it reads `0x01` through `0x04`; an input frame from the
    /// host is a protocol error.
    case shim
}

/// The socket's file descriptor, closed exactly once and only after every
/// dispatch source on it has been cancelled, so a descriptor number the kernel
/// reuses is never read or written by a source that outlived it.
final class WindowHostDescriptor: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var holders = 0
    private var released = false

    init(_ fd: Int32) {
        self.fd = fd
    }

    /// A dispatch source now watches the descriptor.
    func hold() {
        lock.lock()
        holders += 1
        lock.unlock()
    }

    /// A source's cancel handler ran: the last one closes the descriptor.
    func release() {
        lock.lock()
        holders -= 1
        let closeNow = holders <= 0 && !released
        if closeNow { released = true }
        lock.unlock()
        if closeNow { Darwin.close(fd) }
    }
}

/// One framed shim connection. Every method is callable from any thread; all
/// socket work happens on the connection's own serial I/O queue.
public final class WindowHostSocketConnection: @unchecked Sendable {
    public nonisolated let fd: Int32
    public nonisolated let peerPid: Int32
    public nonisolated let peerExecutable: String
    public nonisolated let role: WindowHostConnectionRole

    /// The encoded bytes taken from the bounded writer at once: the writer's
    /// bounds hold everything else, so a stalled peer fills the writer, not
    /// an unbounded byte buffer.
    static let batchBytes = 256 * 1024
    /// The longest `flushAndClose` waits for a slow peer before closing anyway.
    public static let flushTimeout: TimeInterval = 0.15

    private let queue: DispatchQueue  // gcd: the connection's serial read/write queue
    private let queueKey: DispatchSpecificKey<UInt8>
    private let descriptor: WindowHostDescriptor
    private let readSource: DispatchSourceRead
    private var writeSource: DispatchSourceWrite?
    private let lock = NSLock()
    /// Frames the host expects from this shim: its attached streams.
    private var attachedStreams: Set<UInt32> = []
    /// Streams the host detached: a late frame naming one is dropped, never
    /// fatal (the shim may have sent it before it read the detach).
    private var retiredStreams: Set<UInt32> = []
    /// The bounded writer. Control frames are never dropped alone; video
    /// overflow asks for a keyframe and drops that stream's deltas. Frames
    /// stay here until the bytes before them reached the kernel.
    private var writer: WindowHostWriteQueue
    /// One batch of encoded bytes taken from `writer`, plus the offset already
    /// handed to the kernel (a partial write keeps the rest).
    private var pending: [UInt8] = []
    private var pendingOffset = 0
    private var flushScheduled = false
    private var decoder = WindowHostFrameDecoder()
    private var closed = false

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// Frames the writer still holds plus bytes not yet written; for tests and
    /// diagnostics.
    public var queuedFrameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return writer.queuedCount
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
        fd: Int32, peer: WindowHostPeerIdentity, role: WindowHostConnectionRole,
        queue: DispatchQueue,  // gcd: one serial I/O queue per connection
        queueKey: DispatchSpecificKey<UInt8>,
        writer: WindowHostWriteQueue = WindowHostWriteQueue(),
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void,
        onClosed: @escaping (WindowHostSocketConnection) -> Void,
        onRequestKeyframe: @escaping (UInt32) -> Void
    ) {
        self.fd = fd
        self.role = role
        peerPid = peer.pid
        peerExecutable = peer.executablePath
        self.queue = queue
        self.queueKey = queueKey
        self.writer = writer
        self.onFrame = onFrame
        self.onClosed = onClosed
        self.onRequestKeyframe = onRequestKeyframe
        let descriptor = WindowHostDescriptor(fd)
        self.descriptor = descriptor
        Self.setNoSIGPIPE(fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        descriptor.hold()
        readSource.setEventHandler { [weak self] in self?.readOnQueue() }
        readSource.setCancelHandler { descriptor.release() }
        readSource.resume()
    }

    deinit {
        // Released without `close()`: the sources go, and the last cancel
        // handler closes the descriptor.
        if !closed {
            readSource.cancel()
            writeSource?.cancel()
        }
    }

    // MARK: Streams

    /// The host attached `stream` to this shim: its frames are legal from now.
    public func attach(stream: UInt32) {
        lock.lock()
        attachedStreams.insert(stream)
        retiredStreams.remove(stream)
        lock.unlock()
    }

    /// The stream ended: its queued video leaves the writer, and a frame the
    /// shim sent before it heard is dropped rather than fatal.
    public func detach(stream: UInt32) {
        lock.lock()
        if attachedStreams.remove(stream) != nil { retiredStreams.insert(stream) }
        writer.removeStream(stream)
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
        let flush = needsFlushLocked(outcome)
        lock.unlock()

        switch outcome {
        case .enqueued, .droppedAwaitingKeyframe:
            break
        case .fatalOverflow:
            // The shim stopped reading: never drop a control message alone.
            close()
            return
        case .requestKeyframe(let stream):
            onRequestKeyframe(stream)
        }
        if flush { queue.async { [weak self] in self?.flushOnQueue() } }
    }

    /// Sends a control payload.
    public func send(_ control: WindowHostControl) {
        guard let data = try? control.encode() else { return }
        send(.control(data))
    }

    /// One flush per burst: none while one is scheduled or the write source
    /// waits for the socket to drain.
    private func needsFlushLocked(_ outcome: WindowHostWriteQueue.Outcome) -> Bool {
        switch outcome {
        case .enqueued, .requestKeyframe: break
        case .droppedAwaitingKeyframe, .fatalOverflow: return false
        }
        guard !flushScheduled, writeSource == nil else { return false }
        flushScheduled = true
        return true
    }

    public func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let write = writeSource
        writeSource = nil
        lock.unlock()
        readSource.cancel()
        write?.cancel()
        onClosed(self)
    }

    /// Writes what the writer holds, waiting at most `timeout` for a slow
    /// peer, then closes. The last messages before an exit or a shutdown
    /// (`host.shutdown`, `app.quit`, a last `window.closed`) reach the socket
    /// before its descriptor goes.
    public func flushAndClose(timeout: TimeInterval = WindowHostSocketConnection.flushTimeout) {
        let deadline = Date().addingTimeInterval(max(0, timeout))
        let drain = { [self] in
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            while true {
                guard drainLocked() == .wouldBlock else { return }
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { return }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&descriptor, 1, Int32(max(1, (remaining * 1000).rounded(.up))))
            }
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {  // gcd: already on the connection's queue
            drain()
        } else {
            queue.sync(execute: drain)
        }
        close()
    }

    private func flushOnQueue() {
        lock.lock()
        flushScheduled = false
        guard !closed else {
            lock.unlock()
            return
        }
        let result = drainLocked()
        switch result {
        case .done:
            stopWriteSourceLocked()
        case .wouldBlock:
            startWriteSourceLocked()
        case .failed:
            break
        }
        lock.unlock()
        if result == .failed { close() }
    }

    private enum WriteResult { case done, wouldBlock, failed }

    /// Writes batch after batch until the writer is empty, the kernel's buffer
    /// is full, or the write fails. A frame leaves the writer only once every
    /// byte before it reached the kernel.
    private func drainLocked() -> WriteResult {
        while true {
            if pendingOffset >= pending.count {
                pending.removeAll(keepingCapacity: true)
                pendingOffset = 0
                while pending.count < Self.batchBytes, let next = writer.dequeue() {
                    if let encoded = try? WindowHostFrameCodec.encode(next) {
                        pending.append(contentsOf: encoded)
                    }
                }
                if pending.isEmpty { return .done }
            }
            let result = writePendingLocked()
            guard result == .done else { return result }
        }
    }

    private func writePendingLocked() -> WriteResult {
        let total = pending.count
        return pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return .done }
            while pendingOffset < total {
                let written = Darwin.write(fd, base.advanced(by: pendingOffset), total - pendingOffset)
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
    }

    private func startWriteSourceLocked() {
        guard writeSource == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        let descriptor = self.descriptor
        descriptor.hold()
        source.setEventHandler { [weak self] in self?.flushOnQueue() }
        source.setCancelHandler { descriptor.release() }
        writeSource = source
        source.resume()
    }

    private func stopWriteSourceLocked() {
        writeSource?.cancel()
        writeSource = nil
    }

    // MARK: Reading

    /// What the reading end does with one arrived frame.
    enum Admission: Equatable {
        case deliver
        /// A late frame of a stream the host detached: ignored.
        case drop
        /// A kind this end never reads, or a stream it never attached: the
        /// connection is not trustworthy and closes.
        case reject
    }

    private func readOnQueue() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count < 0 {
            let code = errno
            // A spurious wake-up is not an error.
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return }
            close()
            return
        }
        guard count > 0 else {
            // EOF: the peer's windows end with it.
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
                switch admission(of: frame) {
                case .deliver:
                    onFrame(self, frame)
                case .drop:
                    continue
                case .reject:
                    close()
                    return
                }
            }
        } catch {
            close()
        }
    }

    /// The direction rule and, on the host's end, the stream rule.
    func admission(of frame: WindowHostFrame) -> Admission {
        switch role {
        case .shim:
            // Host → shim kinds; an input frame never travels this way.
            if case .inputEvent = frame { return .reject }
            return .deliver
        case .host:
            switch frame {
            case .videoConfig, .videoData, .videoChunkIncomplete:
                return .reject
            case .inputEvent, .control:
                guard let stream = Self.streamScope(of: frame) else { return .deliver }
                lock.lock()
                defer { lock.unlock() }
                if attachedStreams.contains(stream) { return .deliver }
                return retiredStreams.contains(stream) ? .drop : .reject
            }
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
            case .pasteIntent(let value): return value.stream
            case .dropFiles(let value): return value.stream
            case .dropDrag(let value): return value.stream
            // A pick names a window only when it acted on one; then that
            // window must be this connection's.
            case .menuPick(let value): return value.stream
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
    /// Nil when the socket is absent, refuses, or is not ready this instant;
    /// the caller retries on its own tick. It never waits on the calling
    /// thread. The returned connection reads as `.shim`.
    public static func connect(
        path: String,
        writer: WindowHostWriteQueue = WindowHostWriteQueue(),
        onFrame: @escaping (WindowHostSocketConnection, WindowHostFrame) -> Void,
        onClosed: @escaping (WindowHostSocketConnection) -> Void,
        onRequestKeyframe: @escaping (UInt32) -> Void
    ) -> WindowHostSocketConnection? {
        guard let fd = connectedSocket(path: path) else { return nil }
        let peer = WindowHostPeerIdentity(
            uid: geteuid(), pid: Int32(getpid()),
            executablePath: Bundle.main.executableURL?.path ?? "")
        let queue = DispatchQueue(label: "app.contigua.windowhost.client")  // gcd: the shim's one serial socket queue
        let key = DispatchSpecificKey<UInt8>()
        queue.setSpecific(key: key, value: 1)
        return WindowHostSocketConnection(
            fd: fd, peer: peer, role: .shim, queue: queue, queueKey: key, writer: writer,
            onFrame: onFrame, onClosed: onClosed, onRequestKeyframe: onRequestKeyframe)
    }

    /// Whether a host listens at `path` right now. A socket file a crashed or
    /// flag-off host left behind refuses (`ECONNREFUSED`): no host.
    public static func hostIsListening(path: String) -> Bool {
        guard let fd = connectedSocket(path: path) else { return false }
        Darwin.close(fd)
        return true
    }

    /// One non-blocking connect that never waits: a local socket either
    /// answers at once or is retried on the caller's next tick.
    static func connectedSocket(path: String) -> Int32? {
        guard WindowHostSocketPath.fits(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let nameBytes = Array(path.utf8)
        guard nameBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: nameBytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        WindowHostSocketConnection.setNoSIGPIPE(fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        if result == 0 { return fd }
        guard errno == EINPROGRESS else {
            Darwin.close(fd)
            return nil
        }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var code: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard poll(&descriptor, 1, 0) > 0,
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &size) == 0, code == 0
        else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}

// MARK: - Listener

/// The profile's one window-host listener. Layers 1 and 2 of the handshake run
/// here, before a byte is read; the owner runs layer 3 (`hello`) on the
/// accepted connection.
public final class WindowHostSocketListener: @unchecked Sendable {
    public nonisolated let path: String

    private let queue: DispatchQueue  // gcd: the listener's accept queue, shared with its connections
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var running = false
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: WindowHostSocketConnection] = [:]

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
        queue.setSpecific(key: queueKey, value: 1)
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
                fd: fd, peer: peer, role: .host, queue: queue, queueKey: queueKey,
                onFrame: onFrame,
                onClosed: { [weak self] closed in
                    self?.lock.lock()
                    self?.connections.removeValue(forKey: ObjectIdentifier(closed))
                    self?.lock.unlock()
                    self?.onClosed(closed)
                },
                onRequestKeyframe: onRequestKeyframe)
            lock.lock()
            connections[ObjectIdentifier(connection)] = connection
            lock.unlock()
            onConnection(connection)
        }
    }
}
