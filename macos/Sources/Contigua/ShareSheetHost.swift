// The app's end of the "Contigua" share extension (SHARE-30…32): a socket in the
// profile's folder that answers only the extension inside this bundle. The list
// is the phone's `share.ways`; a send becomes an app drop (AppDrop.swift).

import AppKit
import ContiguaCore
import ContiguaWindowHost
import Foundation
import Security

/// Reads one question per connection and writes its answer.
@MainActor
final class ShareSheetServer {
    typealias Handler = @Sendable (ShareSheetRequest, [FileHandle]) async -> ShareSheetReply

    private nonisolated static let queue = DispatchQueue(label: "app.contigua.share.accept")  // gcd: the socket's accept source needs a queue
    private nonisolated static let workers = DispatchQueue(label: "app.contigua.share.io", attributes: .concurrent)  // gcd: blocking socket reads stay off Swift's own threads

    private let path: String
    private var accepting: DispatchSourceRead?

    init(path: String) { self.path = path }

    func start(peerAllowed: @escaping @Sendable (Int32) -> Bool = ShareSheetPeer.isOurExtension, handler: @escaping Handler) -> Bool {
        guard accepting == nil else { return true }
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        guard ShareSheetWire.withAddress(path, { bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            close(fd)
            return false
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.queue)
        source.setEventHandler { Self.accept(on: fd, peerAllowed, handler) }
        source.setCancelHandler { close(fd) }
        source.resume()
        accepting = source
        return true
    }

    func stop() {
        guard let accepting else { return }
        accepting.cancel()
        self.accepting = nil
        unlink(path)
    }

    private nonisolated static func accept(on listener: Int32, _ peerAllowed: @escaping @Sendable (Int32) -> Bool, _ handler: @escaping Handler) {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            ShareSheetWire.settle(fd, seconds: 5)
            workers.async {
                guard peerAllowed(fd), let (line, files) = try? ShareSheetWire.receive(fd, limit: ShareSheetWire.maxRequest),
                      let request = try? JSONDecoder().decode(ShareSheetRequest.self, from: line) else {
                    close(fd)
                    return
                }
                Task {
                    let reply = await handler(request, files)
                    workers.async {
                        try? ShareSheetWire.send(fd, reply)
                        close(fd)
                    }
                }
            }
        }
    }
}

/// Who asks: the list can name people, and a send reaches the phone.
enum ShareSheetPeer {
    /// The same person's process, whose running code is the extension sealed
    /// inside this bundle. The code hash works with every kind of signature.
    static func isOurExtension(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(), let ours = bundled else { return false }
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let who = [kSecGuestAttributeAudit: Data(bytes: &token, count: Int(size))] as CFDictionary
        var running: SecCode?
        var onDisk: SecStaticCode?
        guard SecCodeCopyGuestWithAttributes(nil, who, [], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(running, [], &onDisk) == errSecSuccess, let onDisk else { return false }
        return codeHash(onDisk) == ours
    }

    /// Read once: an app replaced under us answers again after its next start.
    private static let bundled: Data? = {
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("ShareFile.appex") else { return nil }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        return codeHash(code)
    }()

    private static func codeHash(_ code: SecStaticCode) -> Data? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }
}

/// The phone's answer as the sheet shows it, and back to what was picked.
struct ShareSheetList: Equatable {
    struct Entry: Equatable {
        let target: ShareSheetTarget
        let pkg: String
        let pick: SharePick
        var chat: ShareChat?
    }

    let entries: [Entry]

    /// The apps opened from this Mac last come first, then A to Z; the chats keep
    /// the phone's order inside that. Only an app that can have a window is
    /// there: the share opens in it.
    init(offer: ShareOffer, apps: [String: String], recent: [String]) {
        func app(_ way: String) -> String { String(way.prefix { $0 != "/" }) }
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let ways = offer.ways.filter { apps[app($0.id)] != nil }
        let count = Dictionary(grouping: ways) { app($0.id) }.mapValues(\.count)
        let screens = ways.enumerated().sorted { a, b in
            let (x, y) = (app(a.element.id), app(b.element.id))
            guard x != y else { return a.offset < b.offset }
            let (p, q) = (rank[x] ?? .max, rank[y] ?? .max)
            guard p == q else { return p < q }
            let order = (apps[x] ?? "").localizedStandardCompare(apps[y] ?? "")
            return order == .orderedSame ? x < y : order == .orderedAscending
        }.map(\.element)
        let chats = offer.chats.enumerated().filter { apps[app($0.element.way)] != nil }.sorted { a, b in
            let (p, q) = (rank[app(a.element.way)] ?? .max, rank[app(b.element.way)] ?? .max)
            return p == q ? a.offset < b.offset : p < q
        }.map(\.element)
        entries = chats.map { chat in
            let pkg = app(chat.way)
            return Entry(target: ShareSheetTarget(id: "chat:\(chat.way)#\(chat.id)", label: chat.label, app: apps[pkg] ?? "", person: true),
                         pkg: pkg, pick: SharePick(way: chat.way, chat: chat.id), chat: chat)
        } + screens.map { way in
            let pkg = app(way.id), name = apps[pkg] ?? ""
            return Entry(target: ShareSheetTarget(id: "way:\(way.id)", label: count[pkg] == 1 ? name : way.label, app: name, person: false),
                         pkg: pkg, pick: SharePick(way: way.id))
        }
    }

    func entry(_ id: String?) -> Entry? { entries.first { $0.target.id == id } }
}

/// The app's own copies of what the extension passed: its files close when the sheet goes.
enum ShareSheetFiles {
    static func copy(_ files: [FileHandle], names: [String], root: URL = FileManager.default.temporaryDirectory) -> Result<(folder: URL, files: [URL]), ShareSheetFailure> {
        guard !files.isEmpty, files.count == names.count else { return .failure(.unreadable) }
        for file in files {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .failure(.unreadable) }
            guard info.st_size > 0 else { return .failure(.empty) }
            guard info.st_size <= DropLimits.current else { return .failure(.tooBig) }
        }
        guard let folder = try? DropScratch.makeFolder(in: root) else { return .failure(.unreadable) }
        var copies: [URL] = []
        for (index, file) in files.enumerated() {
            // Two files may share a name, so each has its own folder.
            let place = folder.appendingPathComponent(String(index), isDirectory: true)
            let copy = place.appendingPathComponent(name(names[index]))
            guard (try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)) != nil,
                  write(file, to: copy) else {
                DropScratch.remove(folder)
                return .failure(.unreadable)
            }
            copies.append(copy)
        }
        return .success((folder, copies))
    }

    /// One path component, whatever was sent.
    static func name(_ sent: String) -> String {
        let last = sent.replacingOccurrences(of: "\0", with: "").split(separator: "/").last.map(String.init) ?? ""
        return ["", ".", ".."].contains(last) || last.utf8.count > 255 ? "File" : last
    }

    private static func write(_ file: FileHandle, to copy: URL) -> Bool {
        let out = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else { return false }
        defer { close(out) }
        return fcopyfile(file.fileDescriptor, out, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
    }
}

@MainActor
final class ShareSheetHost {
    /// How long a list waits for a phone after a start for the sheet itself.
    private static let startUp: Duration = .seconds(12)

    private weak var controller: ConnectionController?
    private let server: ShareSheetServer
    private let started = ContinuousClock.now
    private var list = ShareSheetList(offer: ShareOffer(), apps: [:], recent: [])
    private var ways: [Int: CheckedContinuation<ShareOffer?, Never>] = [:]
    private var pictures: [String: [CheckedContinuation<Data?, Never>]] = [:]

    init(controller: ConnectionController, folder: URL) {
        self.controller = controller
        server = ShareSheetServer(path: folder.appendingPathComponent(ShareSheetWire.socketName).path)
    }

    func start() {
        let up = server.start { [weak self] request, files in
            await self?.answer(request, files) ?? ShareSheetReply(failure: .offline)
        }
        if !up { Log.app.error("share sheet: no socket") }
    }

    func stop() { server.stop() }

    /// Whether the answer was for the sheet.
    func waysReplied(seq: Int, offer: ShareOffer?) -> Bool {
        guard let waiting = ways.removeValue(forKey: seq) else { return false }
        waiting.resume(returning: offer)
        return true
    }

    func pictureReplied(id: String, png: Data?) {
        for waiting in pictures.removeValue(forKey: id) ?? [] { waiting.resume(returning: png) }
    }

    private func answer(_ request: ShareSheetRequest, _ files: [FileHandle]) async -> ShareSheetReply {
        guard let controller else { return ShareSheetReply(failure: .offline) }
        switch request.op {
        case .list: return await targets(request.names, controller)
        case .picture: return await picture(request.target, controller)
        case .send: return ShareSheetReply(failure: await send(request, files, controller))
        }
    }

    private func targets(_ names: [String], _ controller: ConnectionController) async -> ShareSheetReply {
        while !controller.link.isOnline || controller.apps.isEmpty, ContinuousClock.now - started < Self.startUp {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard controller.link.isOnline else { return ShareSheetReply(failure: .offline) }
        let files = names.map { URL(fileURLWithPath: "/" + ShareSheetFiles.name($0)) }
        let offer: ShareOffer? = await withCheckedContinuation { waiting in
            let seq = controller.nextShareWays()
            ways[seq] = waiting
            controller.askShareWays(seq: seq, pkg: nil, files: files)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                _ = self?.waysReplied(seq: seq, offer: nil)
            }
        }
        guard var offer else { return ShareSheetReply(failure: .offline) }
        // The switch may have gone off since the question.
        if !controller.asksForChats { offer.chats = [] }
        let recent = controller.activePhone.map { DeckRecents.load(deviceId: $0.id, from: controller.profile.defaults) } ?? []
        list = ShareSheetList(offer: offer, apps: Dictionary(controller.apps.map { ($0.pkg, $0.displayLabel) }, uniquingKeysWith: { a, _ in a }),
                              recent: recent)
        Log.app.notice("share sheet: files=\(names.count, privacy: .public) chats=\(offer.chats.count, privacy: .public) ways=\(offer.ways.count, privacy: .public) shown=\(self.list.entries.count, privacy: .public)")
        return ShareSheetReply(targets: list.entries.map(\.target))
    }

    private func picture(_ id: String?, _ controller: ConnectionController) async -> ShareSheetReply {
        guard let entry = list.entry(id) else { return ShareSheetReply(failure: .gone) }
        let icon = (controller.deckIcons[entry.pkg] ?? controller.icons[entry.pkg]).flatMap(Self.png)
        guard let chat = entry.chat else { return ShareSheetReply(picture: icon) }
        guard controller.link.isOnline, controller.asksForChats else { return ShareSheetReply() }
        let face: Data? = await withCheckedContinuation { waiting in
            pictures[chat.id, default: []].append(waiting)
            if pictures[chat.id]?.count == 1 { controller.requestChatPicture(chat, pkg: entry.pkg) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.pictureReplied(id: chat.id, png: nil)
            }
        }
        return ShareSheetReply(picture: face.flatMap { $0.isEmpty ? nil : $0 }, badge: icon)
    }

    private func send(_ request: ShareSheetRequest, _ files: [FileHandle], _ controller: ConnectionController) async -> ShareSheetFailure? {
        guard let entry = list.entry(request.target) else { return .gone }
        guard controller.link.isOnline else { return .offline }
        guard controller.canShareFromSheet else { return .busy }
        let names = request.names
        switch await Task.detached(operation: { ShareSheetFiles.copy(files, names: names) }).value {
        case .failure(let why): return why
        case .success(let copied):
            // The copy took a while: another drop may have begun.
            guard controller.canShareFromSheet else {
                DropScratch.remove(copied.folder)
                return .busy
            }
            let opened = await controller.shareFromSheet(copied.files, folder: copied.folder, pkg: entry.pkg, pick: entry.pick)
            Log.app.notice("share sheet: sent files=\(files.count, privacy: .public) chat=\(entry.chat != nil, privacy: .public) opened=\(opened, privacy: .public)")  // log-ok: two states
            return opened ? nil : .notOpened
        }
    }

    /// 96 px: a tile's 48 points on a Retina screen.
    private static func png(_ image: NSImage) -> Data? {
        guard let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: map)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
        return map.representation(using: .png, properties: [:])
    }
}

extension ConnectionController {
    var canShareFromSheet: Bool { appDrop.state == .idle && !dropSender.isBusy }

    /// True once the app's window is open and the files are on their way to it.
    func shareFromSheet(_ files: [URL], folder: URL, pkg: String, pick: SharePick) async -> Bool {
        await withCheckedContinuation { waiting in
            appDropFiles = files
            sheetFolder = folder
            sheetSettled = { waiting.resume(returning: $0) }
            appDropped(.chosen(pkg: pkg, pick: pick))
        }
    }

    /// The sheet hears once how its share went; what never left the Mac goes.
    func settleSheet(_ opened: Bool) {
        let settled = sheetSettled
        sheetSettled = nil
        if !opened { removeSheetFiles() }
        settled?(opened)
    }

    func removeSheetFiles() {
        DropScratch.remove(sheetFolder)
        sheetFolder = nil
    }
}
