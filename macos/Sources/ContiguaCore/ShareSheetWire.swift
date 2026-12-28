// The link from the "Contigua" share extension (SHARE-30…32) and from a phone
// app's Dock icon (SHARE-35) to the app: one JSON line each way over a unix
// socket in the profile's folder, one connection per question. The files go
// open (SCM_RIGHTS), so the app never needs its own access to the person's folders.
//
// Built into the app, the Dock apps' library and, by scripts/bundle.sh, the
// sandboxed extension: it imports nothing of ours.

import Foundation

/// A chat or an app's screen the files can go to, as the sheet shows it.
public struct ShareSheetTarget: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let app: String
    public let person: Bool

    public init(id: String, label: String, app: String, person: Bool) {
        self.id = id
        self.label = label
        self.app = app
        self.person = person
    }
}

public struct ShareSheetRequest: Codable, Equatable, Sendable {
    /// `drop` is a Dock app's: files were dropped on its icon.
    public enum Op: String, Codable, Sendable { case list, picture, send, drop }

    public var op: Op
    /// The names the files go under; the app takes their type from them.
    public var names: [String]
    /// The `ShareSheetTarget.id` a picture or a send is for.
    public var target: String?
    /// Where on the screen a drop was let go: x, y.
    public var point: [Double]?

    public init(op: Op, names: [String] = [], target: String? = nil, point: [Double]? = nil) {
        self.op = op
        self.names = names
        self.target = target
        self.point = point
    }
}

public enum ShareSheetFailure: String, Error, Codable, Equatable, Sendable, CaseIterable {
    case offline, silent, busy, tooBig, tooMany, empty, unreadable, gone, notOpened
}

public struct ShareSheetReply: Codable, Equatable, Sendable {
    public var targets: [ShareSheetTarget]?
    /// PNG, and for a chat its app's icon beside it.
    public var picture: Data?
    public var badge: Data?
    public var failure: ShareSheetFailure?

    public init(targets: [ShareSheetTarget]? = nil, picture: Data? = nil, badge: Data? = nil, failure: ShareSheetFailure? = nil) {
        self.targets = targets
        self.picture = picture
        self.badge = badge
        self.failure = failure
    }
}

public enum ShareSheetWire {
    struct Failure: Error {}

    public static let socketName = "share.sock"
    /// What the phone shares at once.
    public static let maxFiles = 5
    public static let maxRequest = 64 * 1024
    static let maxReply = 8 * 1024 * 1024

    /// nil when the path does not fit a socket's address.
    public static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// A blocking socket that gives up after `seconds` and never raises SIGPIPE.
    public static func settle(_ fd: Int32, seconds: Int) {
        var one: Int32 = 1
        var limit = timeval(tv_sec: seconds, tv_usec: 0)
        _ = fcntl(fd, F_SETFL, 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    /// One question and its answer. Blocks: never on the main thread.
    public static func ask(_ request: ShareSheetRequest, files: [FileHandle] = [], path: String) throws -> ShareSheetReply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure() }
        defer { close(fd) }
        settle(fd, seconds: 40)
        guard withAddress(path, { connect(fd, $0, $1) }) == 0 else { throw Failure() }
        try send(fd, request, files: files)
        return try JSONDecoder().decode(ShareSheetReply.self, from: receive(fd, limit: maxReply).line)
    }

    public static func send(_ fd: Int32, _ message: some Encodable, files: [FileHandle] = []) throws {
        guard files.count <= maxFiles else { throw Failure() }
        let bytes = [UInt8](try JSONEncoder().encode(message)) + [10]
        var passed = files.map(\.fileDescriptor)
        var offset = 0
        while offset < bytes.count {
            let sent = bytes[offset...].withUnsafeBytes { part in
                var piece = iovec(iov_base: UnsafeMutableRawPointer(mutating: part.baseAddress), iov_len: part.count)
                return control(count: passed.count) { space, header in
                    var message = msghdr()
                    if !passed.isEmpty {
                        space.storeBytes(of: cmsghdr(cmsg_len: socklen_t(space.count), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS),
                                         as: cmsghdr.self)
                        for (index, file) in passed.enumerated() {
                            space.storeBytes(of: file, toByteOffset: header + index * 4, as: Int32.self)
                        }
                        message.msg_control = space.baseAddress
                        message.msg_controllen = socklen_t(space.count)
                    }
                    return withUnsafeMutablePointer(to: &piece) {
                        message.msg_iov = $0
                        message.msg_iovlen = 1
                        return sendmsg(fd, &message, 0)
                    }
                }
            }
            if sent < 0, errno == EINTR { continue }
            guard sent > 0 else { throw Failure() }
            passed = []
            offset += sent
        }
    }

    /// One line and the files that came with it; they close when nobody holds them.
    public static func receive(_ fd: Int32, limit: Int) throws -> (line: Data, files: [FileHandle]) {
        var line = Data()
        var files: [FileHandle] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while line.last != 10 {
            let got = buffer.withUnsafeMutableBytes { part in
                var piece = iovec(iov_base: part.baseAddress, iov_len: part.count)
                return control(count: maxFiles) { space, header in
                    var message = msghdr()
                    message.msg_control = space.baseAddress
                    message.msg_controllen = socklen_t(space.count)
                    let got = withUnsafeMutablePointer(to: &piece) {
                        message.msg_iov = $0
                        message.msg_iovlen = 1
                        return recvmsg(fd, &message, 0)
                    }
                    guard got > 0, Int(message.msg_controllen) >= header else { return got }
                    let found = space.load(as: cmsghdr.self)
                    if found.cmsg_level == SOL_SOCKET, found.cmsg_type == SCM_RIGHTS {
                        for at in stride(from: header, to: min(Int(found.cmsg_len), space.count), by: 4) {
                            let file = space.load(fromByteOffset: at, as: Int32.self)
                            _ = fcntl(file, F_SETFD, FD_CLOEXEC)
                            files.append(FileHandle(fileDescriptor: file, closeOnDealloc: true))
                        }
                    }
                    return got
                }
            }
            if got < 0, errno == EINTR { continue }
            guard got > 0, line.count + got <= limit else { throw Failure() }
            line.append(contentsOf: buffer[0..<got])
        }
        return (line.dropLast(), files)
    }

    /// Room for `count` files' control message, aligned; Darwin packs its payload to 4 bytes.
    private static func control<T>(count: Int, _ body: (UnsafeMutableRawBufferPointer, _ header: Int) -> T) -> T {
        let header = MemoryLayout<cmsghdr>.size
        var words = [UInt32](repeating: 0, count: header / 4 + count)
        return words.withUnsafeMutableBytes { body($0, header) }
    }
}

/// What goes for each thing shared. A folder, or a package such as a .pages
/// bundle, goes as a zip: the phone's apps take neither.
public enum ShareSheetFile {
    public static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    public static func name(of url: URL) -> String { url.lastPathComponent + (isFolder(url) ? ".zip" : "") }

    /// The open file; the system zips a folder first, into its own temporary file.
    public static func open(_ url: URL) throws -> FileHandle {
        guard isFolder(url) else { return try FileHandle(forReadingFrom: url) }
        var refused: NSError?
        var result: Result<FileHandle, Error> = .failure(ShareSheetWire.Failure())
        NSFileCoordinator().coordinate(readingItemAt: url, options: .forUploading, error: &refused) { zip in
            // The zip goes when this returns; the open file keeps its bytes.
            result = Result { try FileHandle(forReadingFrom: zip) }
        }
        if let refused { throw refused }
        return try result.get()
    }
}
