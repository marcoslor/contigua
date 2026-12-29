// The new photos the Mac holds for the phone in use (docs/specs/photos.md).
// `NewPhotosMachine` decides; this runs its actions over the phone files
// protocol: `fs.watch` for a change, `fs.digest` and `fs.list` for the newest,
// `fs.thumb` for the pictures and `fs.read` for an original.
//
// Listing and thumbnails live in memory only. Log lines carry counts, sizes and
// codes, never a name or a path.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class NewPhotosShelf {
    /// The long side asked for: a tile's square at 2x, cut from a tall screenshot.
    static let thumbPixels = 512
    static let thumbDeadline: TimeInterval = 8

    private(set) var state = NewPhotosMachine.State()
    private(set) var thumbs: [NewPhoto.ID: NSImage] = [:]
    /// What the page shows now, the newest first.
    var photos: [NewPhoto] {
        if case .showing(let photos) = state.phase { return photos }
        return []
    }

    /// The originals on their way to an app.
    private(set) var opening: Set<NewPhoto.ID> = []

    /// A client on the live session of the phone in use, nil without one.
    @ObservationIgnored var makeClient: @MainActor () -> FsClient? = { nil }
    @ObservationIgnored var openFile: @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    @ObservationIgnored var onFailedOriginal: @MainActor () -> Void = {}
    @ObservationIgnored var onSendFromPhone: @MainActor (NewPhoto) -> Void = { _ in }
    @ObservationIgnored var onSaved: @MainActor () -> Void = {}
    @ObservationIgnored var downloads: @MainActor () -> URL = { .downloadsDirectory }
    /// The original Quick Look shows; nil closes it.
    var preview: URL?
    /// The photo under the pointer: Space looks at it.
    @ObservationIgnored var pointed: NewPhoto?
    /// The photo the keyboard is on.
    @ObservationIgnored var focused: NewPhoto?
    /// What Space looks at and Return opens: the keyboard's own, before the pointer's.
    var underHand: NewPhoto? { focused ?? pointed }
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    /// One folder as the last look found it.
    private struct Listed {
        var digest: String?
        var newest: [NewPhoto]
    }

    /// The thumbnail queue asks through this, not through the shelf itself.
    private final class ThumbHost: FilesThumbHost {
        let client: FsClient

        init(client: FsClient) { self.client = client }

        func thumb(item: String, size: Int, onStart: @escaping (UInt32) -> Void,
                   completion: @escaping (Result<FilesThumb, FsError>) -> Void) {
            client.streamThumb(path: item, size: size, etag: nil, onStart: onStart, completion: completion)
        }

        func cancel(id: UInt32) { client.cancel(id: id) }
    }

    /// Finder's queue too: the phone takes three thumbnails at a time from a
    /// session, whoever asks (FILES-25).
    @ObservationIgnored private let queue: FilesThumbQueue
    @ObservationIgnored private var client: FsClient?
    @ObservationIgnored private var listed: [String: Listed] = [:]
    @ObservationIgnored private var watched: Set<String> = []
    @ObservationIgnored private var asked: Set<NewPhoto.ID> = []
    /// Pictures the phone cannot make a thumbnail of.
    @ObservationIgnored private var withoutThumb: Set<NewPhoto.ID> = []
    @ObservationIgnored private var thumbId: UInt32 = 0
    /// The pages that are in view now.
    @ObservationIgnored private var viewers: Set<ObjectIdentifier> = []
    /// A look's answers count only while it is the current one.
    @ObservationIgnored private var turn = 0

    init(queue: FilesThumbQueue? = nil) { self.queue = queue ?? FilesBridge.shared.thumbQueue }

    // MARK: Events

    func stands(phone: String?, _ standing: NewPhotosMachine.Standing) { step(.stands(phone: phone, standing)) }

    /// The leaving page can go after the next one came, so each counts alone.
    func seen(_ seen: Bool, by viewer: ObjectIdentifier) {
        if seen { viewers.insert(viewer) } else { viewers.remove(viewer) }
        step(.seen(!viewers.isEmpty))
    }

    func windowClosed() { step(.windowClosed) }

    /// `--preview catch-up`: made-up photos, with no phone behind them.
    func stage(_ staged: [(photo: NewPhoto, picture: NSImage)]) {
        state.phase = .showing(staged.map(\.photo))
        thumbs = Dictionary(uniqueKeysWithValues: staged.map { ($0.photo.id, $0.picture) })
        // The first two are here already, the others are still promises.
        for (photo, picture) in staged.prefix(2) {
            guard let folder = try? DropScratch.makeFolder() else { continue }
            let file = folder.appendingPathComponent(photo.fileName)
            try? picture.tiffRepresentation?.write(to: file)
            originals[photo.id] = .here(file)
        }
    }

    /// The session is gone, and every request on it.
    func sessionEnded() {
        client?.connectionLost()
        client = nil
        watched = []
    }

    /// Takes the answers to this shelf's own requests; every other event, and
    /// `fs.changes`, goes on to the session's other clients.
    func take(_ event: SessionEvent) -> Bool {
        guard let client else { return false }
        switch event {
        case .fsItems(let id, let page, let digest, let items) where client.owns(id):
            client.items(id: id, page: page, digest: digest, items: items)
        case .fsDigest(let id, let digests) where client.owns(id):
            client.digests(id: id, values: digests)
        case .fsData(let id, let bytes) where client.owns(id):
            client.data(id: id, bytes: bytes)
        case .fsReadEnd(let id, let size, let sha256) where client.owns(id):
            client.readEnd(id: id, size: size, sha256: sha256)
        case .fsThumbEnd(let id, let mime, let size, let sha256) where client.owns(id):
            client.thumbEnd(id: id, mime: mime, size: size, sha256: sha256)
        case .fsResult(let id, let ok, let item, let code, let message) where client.owns(id):
            client.result(id: id, ok: ok, item: item, code: code, message: message)
        case .fsError(let id, let code, let message) where client.owns(id):
            client.failure(id: id, code: code, message: message)
        case .fsChanges(let paths):
            client.changes(paths: paths)
            return false
        default:
            return false
        }
        return true
    }

    private func step(_ event: NewPhotosMachine.Event) {
        let (next, actions) = NewPhotosMachine.handle(state, event)
        if next != state { state = next }
        for action in actions { perform(action) }
    }

    private func perform(_ action: NewPhotosMachine.Action) {
        switch action {
        case .look: look()
        case .stop: stop()
        case .showThumbs(let photos): showThumbs(photos)
        case .dropThumbs: dropThumbs()
        case .dropReads:
            client?.cancelAll()
            client = nil
        }
    }

    private func liveClient() -> FsClient? {
        if client == nil {
            client = makeClient()
            client?.onChanges = { [weak self] _ in self?.step(.changed) }
        }
        return client
    }

    // MARK: Looking

    /// The watch goes first, so nothing that lands during the look is missed.
    private func look() {
        guard let client = liveClient() else { return step(.failed) }
        let turn = self.turn + 1
        self.turn = turn
        watch(client)
        client.digest(paths: NewPhotosRule.folders.map(\.path)) { [weak self] result in
            guard let self, self.turn == turn else { return }
            switch result {
            case .success(let digests):
                let moved = NewPhotosRule.folders.filter { folder in
                    switch digests[folder.path] {
                    case .digest(let digest)?:
                        return self.listed[folder.path]?.digest != digest
                    case .notFound?:
                        self.listed[folder.path] = nil
                        return false
                    case nil:
                        return true
                    }
                }
                self.list(moved[...], on: client, turn: turn)
            case .failure(let error):
                self.ended(error)
            }
        }
    }

    /// One by one: a phone without one of the folders still has the others.
    private func watch(_ client: FsClient) {
        for path in NewPhotosRule.folders.map(\.path) where watched.insert(path).inserted {
            client.watch(paths: [path], on: true) { [weak self] result in
                if case .failure = result { self?.watched.remove(path) }
            }
        }
    }

    private func list(_ folders: ArraySlice<NewPhotosRule.Folder>, on client: FsClient, turn: Int) {
        guard let folder = folders.first else {
            let photos = NewPhotosRule.shown(listed.values.flatMap(\.newest), now: now())
            Log.files.notice("photos: found count=\(photos.count, privacy: .public)")
            return step(.found(photos))
        }
        page(nil, of: folder, newest: [], on: client, turn: turn) { [weak self] in
            self?.list(folders.dropFirst(), on: client, turn: turn)
        }
    }

    private func page(_ cursor: String?, of folder: NewPhotosRule.Folder, newest: [NewPhoto],
                      on client: FsClient, turn: Int, done: @escaping () -> Void) {
        client.list(path: folder.path, page: cursor) { [weak self] result in
            guard let self, self.turn == turn else { return }
            switch result {
            case .success(let page):
                let kept = NewPhotosRule.newest(newest + page.items.compactMap { Self.photo($0, in: folder) })
                if let next = page.next {
                    self.page(next, of: folder, newest: kept, on: client, turn: turn, done: done)
                } else {
                    self.listed[folder.path] = Listed(digest: page.digest, newest: kept)
                    done()
                }
            case .failure(let error) where error.code == "fs_not_found":
                self.listed[folder.path] = nil
                done()
            case .failure(let error):
                self.ended(error)
            }
        }
    }

    private func ended(_ error: FsError) {
        Log.files.notice("photos: look failed code=\(error.code, privacy: .public)")
        step(error.code == "fs_denied" ? .refused : .failed)
    }

    /// A picture by its name's type; a drawing that can carry scripts is none.
    static func photo(_ item: FsItem, in folder: NewPhotosRule.Folder) -> NewPhoto? {
        guard !item.dir, !item.name.contains("/"),
              let type = UTType(filenameExtension: (item.name as NSString).pathExtension),
              type.conforms(to: .image), !type.conforms(to: .svg) else { return nil }
        return NewPhoto(path: "\(folder.path)/\(item.name)", etag: item.etag, size: item.size,
                        takenAt: Date(timeIntervalSince1970: Double(item.mtime) / 1000), kind: folder.kind)
    }

    private func stop() {
        turn += 1
        queue.cancel(client: ObjectIdentifier(self))
        if !watched.isEmpty {
            client?.watch(paths: watched.sorted(), on: false) { _ in }
            watched = []
        }
    }

    // MARK: Thumbnails

    private func showThumbs(_ photos: [NewPhoto]) {
        let ids = Set(photos.map(\.id))
        if thumbs.contains(where: { !ids.contains($0.key) }) { thumbs = thumbs.filter { ids.contains($0.key) } }
        withoutThumb.formIntersection(ids)
        guard let client = liveClient() else { return }
        let host = ThumbHost(client: client)
        for photo in photos where thumbs[photo.id] == nil && !withoutThumb.contains(photo.id)
            && asked.insert(photo.id).inserted {
            thumbId += 1
            queue.request(id: thumbId, client: ObjectIdentifier(self), item: photo.path, size: Self.thumbPixels,
                          deadline: Self.thumbDeadline, host: host) { [weak self] answer in
                self?.answered(photo, answer)
            }
        }
    }

    private func answered(_ photo: NewPhoto, _ answer: ThumbAnswer) {
        asked.remove(photo.id)
        switch answer {
        case .success(let thumb):
            guard photos.contains(photo) else { return }
            Log.files.notice("photos: thumb bytes=\(thumb.data.count, privacy: .public)")
            if let image = NSImage(data: Data(thumb.data)) {
                thumbs[photo.id] = image
            } else {
                withoutThumb.insert(photo.id)
            }
        case .failure(let code):
            // Lost ones are asked for again at the next look.
            if code == "fs_no_thumb" { withoutThumb.insert(photo.id) }
            if code != "cancelled" {
                Log.files.notice("photos: thumb failed code=\(code, privacy: .public)")
            }
        }
    }

    private func dropThumbs() {
        queue.cancel(client: ObjectIdentifier(self))
        if !thumbs.isEmpty { thumbs = [:] }
        withoutThumb = []
        listed = [:]
        dropOriginals()
    }

    // MARK: Originals

    /// An original ahead of its click or drag: on its way, with who waits for
    /// it, or in a temporary folder of its own.
    private enum Original {
        case coming([(FsError?) -> Void])
        case here(URL)
    }

    /// The largest original fetched before it is asked for.
    static let aheadLimit = 40 * 1024 * 1024
    @ObservationIgnored private var originals: [NewPhoto.ID: Original] = [:]

    /// The pointer rests on a photo: its original comes now, so the click opens
    /// it at once and the drag carries a file any app takes (PHOTOS-6). One that
    /// does not come says nothing: nobody asked for it yet.
    func prepare(_ photo: NewPhoto) {
        guard photo.size <= Self.aheadLimit, originals[photo.id] == nil,
              state.phase != .off, state.phase != .offline,
              let folder = try? DropScratch.makeFolder() else { return }
        originals[photo.id] = .coming([])
        let file = folder.appendingPathComponent(photo.fileName)
        read(photo, to: file) { [weak self] error in
            guard let self, case .coming(let waiting) = self.originals[photo.id] else {
                return DropScratch.remove(folder)
            }
            self.originals[photo.id] = error == nil ? .here(file) : nil
            if error != nil { DropScratch.remove(folder) }
            for answer in waiting { answer(error) }
        }
    }

    /// The original's file when it is here. Whoever takes it has it for good:
    /// an app may read it late or write to it, and the day-old sweep removes it.
    func takeOriginal(_ photo: NewPhoto) -> URL? {
        guard case .here(let file) = originals[photo.id] else { return nil }
        // A copy for each: the next drag of the same photo has a file too.
        guard let folder = try? DropScratch.makeFolder() else { return nil }
        let copy = folder.appendingPathComponent(file.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: file, to: copy)
            return copy
        } catch {
            originals[photo.id] = nil
            DropScratch.remove(folder)
            return nil
        }
    }

    /// Originals nobody took go with the photos.
    private func dropOriginals() {
        for case .here(let file) in originals.values { DropScratch.remove(file.deletingLastPathComponent()) }
        originals = originals.filter { if case .coming = $0.value { true } else { false } }
    }

    /// The original in a temporary folder of its own, for one verb (PHOTOS-5, PHOTOS-11).
    func use(_ photo: NewPhoto, _ then: @escaping (URL) -> Void) {
        if let file = takeOriginal(photo) { return then(file) }
        guard !opening.contains(photo.id) else { return }
        guard let folder = try? DropScratch.makeFolder() else { return onFailedOriginal() }
        opening.insert(photo.id)
        let file = folder.appendingPathComponent(photo.fileName)
        fetch(photo, to: file) { [weak self] error in
            self?.opening.remove(photo.id)
            if error == nil { then(file) } else { DropScratch.remove(folder) }
        }
    }

    /// The original into `file`: the one that is here or on its way, else a
    /// fetch. A failure is said, because a person asked.
    func fetch(_ photo: NewPhoto, to file: URL, completion: @escaping (FsError?) -> Void) {
        if case .coming(let waiting) = originals[photo.id] {
            originals[photo.id] = .coming(waiting + [{ [weak self] error in
                guard let self else { return completion(FsError(code: "cancelled")) }
                if let error {
                    if error.code != "cancelled" { self.onFailedOriginal() }
                    return completion(error)
                }
                self.fetch(photo, to: file, completion: completion)
            }])
            return
        }
        if let here = takeOriginal(photo) {
            defer { DropScratch.remove(here.deletingLastPathComponent()) }
            do {
                try FileManager.default.copyItem(at: here, to: file)
                return completion(nil)
            } catch {
                onFailedOriginal()
                return completion(FsError(code: "failed"))
            }
        }
        guard state.phase != .off, state.phase != .offline else {
            onFailedOriginal()
            return completion(FsError(code: "offline"))
        }
        read(photo, to: file) { [weak self] error in
            if let error, error.code != "cancelled" { self?.onFailedOriginal() }
            completion(error)
        }
    }

    /// The phone shares its own original with one of its apps (SHARE-37): nil once it did.
    func send(_ photo: NewPhoto, to pkg: String, pick: SharePick, wait: Duration = .seconds(20),
              completion: @escaping (ShareSheetFailure?) -> Void) {
        guard let way = pick.way else { return completion(.gone) }
        guard state.phase != .off, state.phase != .offline, let client = liveClient() else { return completion(.offline) }
        let share = FsShare(path: photo.path, etag: photo.etag,
                            mime: DropPreparation.commonMime([URL(fileURLWithPath: "/" + photo.fileName)]),
                            target: pkg, way: way, chat: pick.chat)
        let id = client.share(share) { result in
            guard case .failure(let error) = result else { return completion(nil) }
            Log.files.notice("photos: send failed code=\(error.code, privacy: .public)")
            completion(Self.failure(error.code))
        }
        guard let id else { return }
        // A phone with an older Contigua says nothing at all.
        Task { [weak client] in
            try? await Task.sleep(for: wait)
            client?.cancel(id: id)
        }
    }

    private static func failure(_ code: String) -> ShareSheetFailure {
        switch code {
        case "chat_gone", "fs_not_found", "fs_stale": .gone
        case "fs_too_large": .tooBig
        case "offline": .offline
        case "busy": .busy
        default: .notOpened
        }
    }

    /// The original's bytes into `file`, checked against the phone's digest.
    private func read(_ photo: NewPhoto, to file: URL, completion: @escaping (FsError?) -> Void) {
        guard let client = liveClient() else { return completion(FsError(code: "offline")) }
        client.read(path: photo.path, offset: 0, length: photo.size, etag: photo.etag, to: file) { result in
            switch result {
            case .success(let read):
                Log.files.notice("photos: original bytes=\(read.bytes, privacy: .public)")
                completion(nil)
            case .failure(let error):
                Log.files.notice("photos: original failed code=\(error.code, privacy: .public)")
                completion(error)
            }
        }
    }
}

extension ConnectionController {
    private var newPhotosStore: NewPhotosStore { NewPhotosStore(defaults: profile.defaults) }

    func newPhotosOn(deviceId: String) -> Bool { newPhotosStore.isOn(deviceId: deviceId) }

    /// Settings ▸ the phone ▸ New photos (SET-DEV-30).
    func setNewPhotos(_ on: Bool, for ref: PhoneRef) {
        newPhotosStore.setOn(on, deviceId: ref.id)
        newPhotosStand(online: link.isOnline)
    }

    func newPhotosForgotten(_ ref: PhoneRef) { newPhotosStore.forget(deviceId: ref.id) }

    /// The phone in use, its switch or its link may have changed.
    func newPhotosStand(online: Bool) {
        guard let id = activePhone?.id, !id.isEmpty else { return newPhotos.stands(phone: nil, .off) }
        newPhotos.stands(phone: id, !newPhotosOn(deviceId: id) ? .off : online ? .online : .offline)
    }

    func newPhotosSessionEnded() {
        newPhotos.sessionEnded()
        newPhotosStand(online: false)
    }
}
