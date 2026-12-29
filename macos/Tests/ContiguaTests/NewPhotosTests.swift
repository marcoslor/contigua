// New photos on the Mac (docs/specs/photos.md): the shelf against a fake
// session, the folders it shares with Finder, the drag, and the controller
// against a fake phone.

import AppKit
import CryptoKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// Records what the shelf asks; the test answers through its client.
@MainActor
private final class PhotoChannel: FsChannel {
    private(set) var lists: [(id: UInt32, path: String, page: String?)] = []
    private(set) var digests: [(id: UInt32, paths: [String])] = []
    private(set) var thumbs: [(id: UInt32, path: String)] = []
    private(set) var reads: [(id: UInt32, path: String, length: Int, etag: String?)] = []
    private(set) var watches: [(id: UInt32, paths: [String], on: Bool)] = []
    private(set) var cancels: [UInt32] = []
    /// Anything that would change the phone (PHOTOS-7).
    private(set) var writes = 0

    var asked: Int { lists.count + digests.count + thumbs.count + reads.count + watches.count }

    nonisolated func fsList(id: UInt32, path: String, page: String?) {
        MainActor.assumeIsolated { lists.append((id, path, page)) }
    }
    nonisolated func fsDigest(id: UInt32, paths: [String]) {
        MainActor.assumeIsolated { digests.append((id, paths)) }
    }
    nonisolated func fsThumb(id: UInt32, path: String, size: Int, etag: String?) {
        MainActor.assumeIsolated { thumbs.append((id, path)) }
    }
    nonisolated func fsRead(id: UInt32, path: String, offset: Int, length: Int, etag: String?) {
        MainActor.assumeIsolated { reads.append((id, path, length, etag)) }
    }
    nonisolated func fsWatch(id: UInt32, paths: [String], on: Bool) {
        MainActor.assumeIsolated { watches.append((id, paths, on)) }
    }
    nonisolated func fsCancel(id: UInt32) { MainActor.assumeIsolated { cancels.append(id) } }
    nonisolated func fsStat(id: UInt32, path: String) {}
    nonisolated func fsWrite(id: UInt32, path: String, size: Int, sha256: String, etag: String?, exclusive: Bool) {
        MainActor.assumeIsolated { writes += 1 }
    }
    nonisolated func fsWriteData(id: UInt32, bytes: [UInt8], sent: @escaping @Sendable (Bool) -> Void) {
        MainActor.assumeIsolated { writes += 1 }
    }
    nonisolated func fsMove(id: UInt32, from: String, to: String, etag: String?) {
        MainActor.assumeIsolated { writes += 1 }
    }
    nonisolated func fsDelete(id: UInt32, path: String, recursive: Bool, etag: String?) {
        MainActor.assumeIsolated { writes += 1 }
    }
    nonisolated func fsMkdir(id: UInt32, path: String) { MainActor.assumeIsolated { writes += 1 } }
    private(set) var shares: [(id: UInt32, share: FsShare)] = []
    nonisolated func fsShare(id: UInt32, _ share: FsShare) { MainActor.assumeIsolated { shares.append((id, share)) } }
    nonisolated func fsSetAttrs(id: UInt32, path: String, mtime: Int) { MainActor.assumeIsolated { writes += 1 } }
}

@MainActor
final class NewPhotosShelfTests: XCTestCase {
    private let camera = "DCIM/Camera"
    private let shots = "Pictures/Screenshots"
    private let day: TimeInterval = 86_400
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let page = NSObject()

    private struct Rig {
        let shelf: NewPhotosShelf
        let channel: PhotoChannel
        let client: FsClient
        let queue: FilesThumbQueue
    }

    private func makeRig() -> Rig {
        let channel = PhotoChannel()
        let client = FsClient(channel: channel, watches: FsWatchLedger())
        let queue = FilesThumbQueue()
        let shelf = NewPhotosShelf(queue: queue)
        shelf.makeClient = { client }
        shelf.now = { [now] in now }
        return Rig(shelf: shelf, channel: channel, client: client, queue: queue)
    }

    /// On, online and in view.
    private func looking() -> Rig {
        let rig = makeRig()
        rig.shelf.stands(phone: "a", .online)
        rig.shelf.seen(true, by: ObjectIdentifier(page))
        return rig
    }

    private func item(_ name: String, age: TimeInterval = 60, etag: String = "e", size: Int = 3) -> [String: Any] {
        ["name": name, "dir": false, "size": size, "ino": 1, "etag": etag,
         "mtime": Int((now.timeIntervalSince1970 - age) * 1000)]
    }

    private func hex(_ digit: String) -> String { String(repeating: digit, count: 32) }

    private func sha(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    private func digest(_ rig: Rig, camera first: String, shots second: String = "not_found") {
        guard let id = rig.channel.digests.last?.id else { return XCTFail("no look was started") }
        rig.client.digests(id: id, values: [camera: first, shots: second, "DCIM/Screenshots": "not_found"])
    }

    private func list(_ rig: Rig, _ items: [[String: Any]], next: String? = nil, digest: String? = nil) {
        guard let id = rig.channel.lists.last?.id else { return XCTFail("no folder was listed") }
        rig.client.items(id: id, page: next, digest: digest, items: items)
    }

    /// One look that ends in one photo.
    private func onePhoto(_ rig: Rig) throws -> NewPhoto {
        digest(rig, camera: hex("1"))
        list(rig, [item("IMG_1.jpg")], digest: hex("1"))
        return try XCTUnwrap(rig.shelf.photos.first)
    }

    private var png: [UInt8] {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return [UInt8](bitmap?.representation(using: .png, properties: [:]) ?? Data())
    }

    private func answerThumb(_ rig: Rig, _ bytes: [UInt8]) throws {
        let id = try XCTUnwrap(rig.channel.thumbs.last?.id)
        rig.client.data(id: id, bytes: bytes)
        rig.client.thumbEnd(id: id, mime: "image/png", size: bytes.count, sha256: sha(bytes))
    }

    // MARK: - Asking

    func testNothingIsAskedWhileOffAwayOrOutOfView() {
        let rig = makeRig()
        rig.shelf.stands(phone: "a", .off)
        rig.shelf.seen(true, by: ObjectIdentifier(page))
        XCTAssertEqual(rig.channel.asked, 0, "[PHOTOS-1] off")
        rig.shelf.stands(phone: "a", .offline)
        XCTAssertEqual(rig.channel.asked, 0, "[PHOTOS-3] away")
        rig.shelf.seen(false, by: ObjectIdentifier(page))
        rig.shelf.stands(phone: "a", .online)
        XCTAssertEqual(rig.channel.asked, 0, "[PHOTOS-3] out of view")
        rig.shelf.seen(true, by: ObjectIdentifier(page))
        XCTAssertEqual(rig.channel.digests.count, 1, "[PHOTOS-3] in view")
    }

    func testALookListsOnlyTheTwoAlbumsAndKeepsTheNewestPictures() {
        let rig = looking()
        XCTAssertEqual(rig.channel.digests.map(\.paths), [[camera, shots, "DCIM/Screenshots"]], "[PHOTOS-2]")
        digest(rig, camera: hex("1"), shots: hex("2"))
        list(rig, [item("old.jpg", age: 8 * day), item("a.jpg", age: 300)], next: "1000")
        XCTAssertEqual(rig.channel.lists.last?.page, "1000", "[PHOTOS-2] every page")
        list(rig, [item("b.heic", age: 100), item("clip.mp4", age: 5), item("notes.txt", age: 5),
                   item("drawing.svg", age: 5)], digest: hex("1"))
        list(rig, [item("s.png", age: 200)], digest: hex("2"))
        XCTAssertEqual(rig.channel.lists.map(\.path), [camera, camera, shots], "[PHOTOS-2] a missing folder is not listed")
        XCTAssertEqual(rig.shelf.photos.map(\.path), ["\(camera)/b.heic", "\(shots)/s.png", "\(camera)/a.jpg"],
                       "[PHOTOS-2]")
        XCTAssertEqual(rig.shelf.photos.map(\.kind), [.photo, .screenshot, .photo], "[PHOTOS-10]")
        XCTAssertEqual(rig.channel.reads.count, 0, "[PHOTOS-5] no original")
        XCTAssertEqual(rig.channel.writes, 0, "[PHOTOS-7]")
    }

    func testAFolderThatDidNotMoveIsNotListedAgain() throws {
        let rig = looking()
        _ = try onePhoto(rig)
        rig.shelf.seen(false, by: ObjectIdentifier(page))
        rig.shelf.seen(true, by: ObjectIdentifier(page))
        digest(rig, camera: hex("1"))
        XCTAssertEqual(rig.channel.lists.count, 1, "[PHOTOS-8] the digest matched")
        XCTAssertEqual(rig.shelf.photos.count, 1, "[PHOTOS-8]")
    }

    func testANewPhotoAppearsByItself() throws {
        let rig = looking()
        _ = try onePhoto(rig)
        rig.client.changes(paths: [camera])
        XCTAssertEqual(rig.channel.digests.count, 2, "[PHOTOS-8]")
        digest(rig, camera: hex("3"))
        list(rig, [item("IMG_1.jpg"), item("IMG_2.jpg", age: 1)], digest: hex("3"))
        XCTAssertEqual(rig.shelf.photos.map(\.fileName), ["IMG_2.jpg", "IMG_1.jpg"], "[PHOTOS-8]")
    }

    func testAPhotoDeletedOnThePhoneTakesItsThumbnailAlong() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        try answerThumb(rig, png)
        XCTAssertNotNil(rig.shelf.thumbs[photo.id], "[PHOTOS-4]")
        rig.client.changes(paths: [camera])
        digest(rig, camera: hex("4"))
        list(rig, [], digest: hex("4"))
        XCTAssertEqual(rig.shelf.state.phase, .empty, "[PHOTOS-9]")
        XCTAssertTrue(rig.shelf.thumbs.isEmpty, "[PHOTOS-4]")
    }

    func testARefusalAndALostLook() throws {
        let rig = looking()
        rig.client.failure(id: try XCTUnwrap(rig.channel.digests.last?.id), code: "fs_denied", message: nil)
        XCTAssertEqual(rig.shelf.state.phase, .denied, "[PHOTOS-9]")
        rig.client.changes(paths: [camera])
        rig.client.failure(id: try XCTUnwrap(rig.channel.digests.last?.id), code: "internal", message: nil)
        XCTAssertEqual(rig.shelf.state.phase, .denied, "[PHOTOS-9] a lost look says nothing new")
        rig.client.changes(paths: [camera])
        _ = try onePhoto(rig)
        XCTAssertEqual(rig.shelf.photos.count, 1, "[PHOTOS-9] allowed again")
    }

    // MARK: - Leaving

    func testOutOfViewStopsTheWatchTheLookAndTheThumbnails() throws {
        let rig = looking()
        XCTAssertEqual(rig.channel.watches.map(\.paths), [[camera], [shots], ["DCIM/Screenshots"]], "[PHOTOS-8]")
        let photo = try onePhoto(rig)
        let asked = rig.channel.thumbs.count
        rig.shelf.seen(false, by: ObjectIdentifier(page))
        XCTAssertEqual(rig.channel.watches.last?.on, false, "[PHOTOS-3]")
        XCTAssertEqual(rig.channel.watches.last?.paths, [camera, "DCIM/Screenshots", shots].sorted(), "[PHOTOS-3]")
        XCTAssertEqual(rig.channel.cancels, [try XCTUnwrap(rig.channel.thumbs.last?.id)], "[PHOTOS-3]")
        XCTAssertEqual(rig.shelf.photos, [photo], "[PHOTOS-4] a covered window keeps them")
        rig.shelf.seen(true, by: ObjectIdentifier(page))
        digest(rig, camera: hex("1"))
        XCTAssertEqual(rig.channel.thumbs.count, asked + 1, "[PHOTOS-3] the missing thumbnail is asked again")
    }

    /// The page fades out after its successor came.
    func testAPageThatLeavesLateDoesNotStopTheNextOne() {
        let rig = looking()
        let next = NSObject()
        rig.shelf.seen(true, by: ObjectIdentifier(next))
        rig.shelf.seen(false, by: ObjectIdentifier(page))
        XCTAssertTrue(rig.shelf.state.seen, "[PHOTOS-3]")
        rig.shelf.seen(false, by: ObjectIdentifier(next))
        XCTAssertFalse(rig.shelf.state.seen, "[PHOTOS-3]")
    }

    func testTheThumbnailsGoWithTheWindowThePhoneAndTheSwitch() throws {
        let endings: [(String, (NewPhotosShelf) -> Void)] = [
            ("the window", { $0.windowClosed() }),
            ("the phone", { $0.stands(phone: "b", .offline) }),
            ("the switch", { $0.stands(phone: "a", .off) }),
        ]
        for (name, end) in endings {
            let rig = looking()
            _ = try onePhoto(rig)
            try answerThumb(rig, png)
            XCTAssertEqual(rig.shelf.thumbs.count, 1, "[PHOTOS-4] \(name)")
            end(rig.shelf)
            XCTAssertTrue(rig.shelf.thumbs.isEmpty, "[PHOTOS-4] \(name)")
            XCTAssertTrue(rig.shelf.photos.isEmpty, "[PHOTOS-4] \(name)")
        }
    }

    func testALateAnswerNeverBringsPhotosBack() throws {
        let rig = looking()
        digest(rig, camera: hex("1"))
        rig.shelf.stands(phone: "a", .off)
        let id = try XCTUnwrap(rig.channel.lists.last?.id)
        rig.client.items(id: id, page: nil, digest: hex("1"), items: [item("IMG_1.jpg")])
        XCTAssertEqual(rig.shelf.state.phase, .off, "[PHOTOS-4]")
        XCTAssertTrue(rig.channel.thumbs.isEmpty, "[PHOTOS-1]")
    }

    // MARK: - Thumbnails

    func testAPictureWithoutAThumbnailIsNotAskedTwice() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        rig.client.failure(id: try XCTUnwrap(rig.channel.thumbs.last?.id), code: "fs_no_thumb", message: nil)
        rig.client.changes(paths: [camera])
        digest(rig, camera: hex("1"))
        XCTAssertEqual(rig.channel.thumbs.count, 1, "[PHOTOS-3]")
        XCTAssertEqual(rig.shelf.photos, [photo], "[PHOTOS-10] it is still there to open")
    }

    func testAtMostThreeThumbnailsAreAskedAtOnce() {
        let rig = looking()
        digest(rig, camera: hex("1"))
        list(rig, (0..<8).map { item("\($0).jpg", age: Double($0)) }, digest: hex("1"))
        XCTAssertEqual(rig.channel.thumbs.map(\.path), (0..<3).map { "\(camera)/\($0).jpg" }, "[PHOTOS-3] newest first")
    }

    // MARK: - Originals

    func testAClickFetchesTheOriginalOnceAndOpensIt() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        var opened: [URL] = []
        rig.shelf.openFile = { opened.append($0) }
        rig.shelf.run(.open, on: photo)
        rig.shelf.run(.open, on: photo)
        XCTAssertEqual(rig.channel.reads.count, 1, "[PHOTOS-5]")
        let read = try XCTUnwrap(rig.channel.reads.first)
        XCTAssertEqual(read.path, photo.path, "[PHOTOS-5]")
        XCTAssertEqual(read.etag, photo.etag, "[PHOTOS-5]")
        XCTAssertEqual(rig.shelf.opening, [photo.id], "[PHOTOS-5]")
        rig.client.data(id: read.id, bytes: [1, 2, 3])
        rig.client.readEnd(id: read.id, size: 3, sha256: sha([1, 2, 3]))
        let file = try XCTUnwrap(opened.first)
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(file.lastPathComponent, "IMG_1.jpg", "[PHOTOS-5]")
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]), "[PHOTOS-5]")
        XCTAssertTrue(rig.shelf.opening.isEmpty, "[PHOTOS-5]")
        XCTAssertEqual(rig.channel.writes, 0, "[PHOTOS-7]")
    }

    func testAnOriginalThatDoesNotComeOpensNothingAndSaysSo() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        var opened = 0, failed = 0
        rig.shelf.openFile = { _ in opened += 1 }
        rig.shelf.onFailedOriginal = { failed += 1 }
        rig.shelf.run(.open, on: photo)
        rig.client.failure(id: try XCTUnwrap(rig.channel.reads.last?.id), code: "fs_stale", message: nil)
        XCTAssertEqual(opened, 0, "[PHOTOS-5]")
        XCTAssertEqual(failed, 1, "[PHOTOS-5]")
        XCTAssertTrue(rig.shelf.opening.isEmpty, "[PHOTOS-5]")
    }

    func testTurningItOffStopsAnOriginalAndClosingTheWindowDoesNot() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        rig.shelf.run(.open, on: photo)
        let id = try XCTUnwrap(rig.channel.reads.last?.id)
        rig.shelf.windowClosed()
        XCTAssertFalse(rig.channel.cancels.contains(id), "[PHOTOS-4]")
        rig.shelf.stands(phone: "a", .off)
        XCTAssertTrue(rig.channel.cancels.contains(id), "[PHOTOS-1]")
        XCTAssertTrue(rig.shelf.opening.isEmpty, "[PHOTOS-5]")
    }

    func testADragPromisesTheOriginalUnderItsOwnName() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        let provider = PhotoPromise.provider(for: photo, from: rig.shelf)
        XCTAssertEqual(provider.fileType, "public.jpeg", "[PHOTOS-6]")
        let promise = try XCTUnwrap(provider.delegate, "[PHOTOS-6] the provider must keep its promise alive")
        XCTAssertEqual(promise.filePromiseProvider(provider, fileNameForType: provider.fileType), "IMG_1.jpg",
                       "[PHOTOS-6]")
        XCTAssertEqual(rig.channel.reads.count, 0, "[PHOTOS-6] nothing is fetched before the drop")

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("contigua-photo-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let ended = expectation(description: "the promise is kept")
        promise.filePromiseProvider(provider, writePromiseTo: file) { error in
            XCTAssertNil(error, "[PHOTOS-6]")
            ended.fulfill()
        }
        let id = try XCTUnwrap(rig.channel.reads.last?.id)
        rig.client.data(id: id, bytes: [7, 8, 9])
        rig.client.readEnd(id: id, size: 3, sha256: sha([7, 8, 9]))
        wait(for: [ended], timeout: 2)
        XCTAssertEqual(try Data(contentsOf: file), Data([7, 8, 9]), "[PHOTOS-6]")
    }

    /// [PHOTOS-6] A photo the pointer rested on is a real file by the time it is
    /// dragged, and each drag of it has a file of its own.
    func testEveryDragOfAPreparedOriginalIsAFileOfItsOwn() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        rig.shelf.prepare(photo)
        rig.shelf.prepare(photo)
        XCTAssertEqual(rig.channel.reads.count, 1, "[PHOTOS-6] one fetch, however long the pointer stays")
        XCTAssertTrue(PhotoPromise.writer(for: photo, from: rig.shelf) is NSFilePromiseProvider,
                      "[PHOTOS-6] on its way it is a promise")
        let id = try XCTUnwrap(rig.channel.reads.last?.id)
        rig.client.data(id: id, bytes: [7, 8, 9])
        rig.client.readEnd(id: id, size: 3, sha256: sha([7, 8, 9]))
        let file = try XCTUnwrap(PhotoPromise.writer(for: photo, from: rig.shelf) as? URL, "[PHOTOS-6]")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(file.lastPathComponent, "IMG_1.jpg", "[PHOTOS-6]")
        XCTAssertEqual(try Data(contentsOf: file), Data([7, 8, 9]), "[PHOTOS-6]")
        let next = try XCTUnwrap(PhotoPromise.writer(for: photo, from: rig.shelf) as? URL, "[PHOTOS-6] the next drag too")
        addTeardownBlock { try? FileManager.default.removeItem(at: next.deletingLastPathComponent()) }
        XCTAssertNotEqual(next, file, "[PHOTOS-6]")
        try Data([0]).write(to: file)
        XCTAssertEqual(try Data(contentsOf: next), Data([7, 8, 9]), "[PHOTOS-6] what one app writes stays its own")
        XCTAssertEqual(rig.channel.reads.count, 1, "[PHOTOS-6]")
        rig.shelf.windowClosed()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "[PHOTOS-6] a dragged file outlives the window")
    }

    /// [PHOTOS-5] A click on an original that is on its way waits for it; one
    /// nobody asked for fails in silence.
    func testAClickJoinsTheOriginalOnItsWay() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        var opened: [URL] = [], failed = 0
        rig.shelf.openFile = { opened.append($0) }
        rig.shelf.onFailedOriginal = { failed += 1 }
        rig.shelf.prepare(photo)
        rig.client.failure(id: try XCTUnwrap(rig.channel.reads.last?.id), code: "fs_stale", message: nil)
        XCTAssertEqual(failed, 0, "[PHOTOS-5]")
        rig.shelf.prepare(photo)
        rig.shelf.run(.open, on: photo)
        XCTAssertEqual(rig.channel.reads.count, 2, "[PHOTOS-5] the click starts no fetch of its own")
        let id = try XCTUnwrap(rig.channel.reads.last?.id)
        rig.client.data(id: id, bytes: [1, 2, 3])
        rig.client.readEnd(id: id, size: 3, sha256: sha([1, 2, 3]))
        let file = try XCTUnwrap(opened.first, "[PHOTOS-5]")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]), "[PHOTOS-5]")
        XCTAssertTrue(rig.shelf.opening.isEmpty, "[PHOTOS-5]")
    }

    /// [PHOTOS-12] Copy gives the Finder a file and other apps the picture; Save
    /// never writes over a file that is there.
    func testCopyAndSaveHandOverTheOriginal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("contigua-photo-\(UUID().uuidString)")
        let downloads = folder.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("IMG_1.jpg")
        try Data([1, 2, 3]).write(to: file)

        let board = NSPasteboard.withUniqueName()
        NewPhotosShelf.copy(file, type: "public.jpeg", to: board)
        XCTAssertEqual(board.string(forType: .fileURL), file.absoluteString, "[PHOTOS-12]")
        XCTAssertEqual(board.data(forType: .init("public.jpeg")), Data([1, 2, 3]), "[PHOTOS-12]")

        XCTAssertEqual(NewPhotosShelf.save(file, in: downloads)?.lastPathComponent, "IMG_1.jpg", "[PHOTOS-12]")
        XCTAssertEqual(NewPhotosShelf.save(file, in: downloads)?.lastPathComponent, "IMG_1 2.jpg", "[PHOTOS-12]")
        XCTAssertNil(NewPhotosShelf.save(file, in: folder.appendingPathComponent("none")), "[PHOTOS-12]")
    }

    /// [PHOTOS-12] Quick Look and Save each fetch the original once and change
    /// nothing on the phone (PHOTOS-7).
    func testAMenuVerbWaitsForTheOriginal() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("contigua-photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var saved = 0
        rig.shelf.downloads = { folder }
        rig.shelf.onSaved = { saved += 1 }
        for verb in [PhotoVerb.quickLook, .save] {
            rig.shelf.run(verb, on: photo)
            let id = try XCTUnwrap(rig.channel.reads.last?.id)
            rig.client.data(id: id, bytes: [1, 2, 3])
            rig.client.readEnd(id: id, size: 3, sha256: sha([1, 2, 3]))
        }
        XCTAssertEqual(rig.channel.reads.count, 2, "[PHOTOS-12]")
        XCTAssertEqual(rig.shelf.preview?.lastPathComponent, "IMG_1.jpg", "[PHOTOS-12]")
        XCTAssertEqual(saved, 1, "[PHOTOS-12]")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["IMG_1.jpg"], "[PHOTOS-12]")
        XCTAssertEqual(rig.channel.writes, 0, "[PHOTOS-7]")
    }

    /// [SHARE-37] The phone sends its own original: nothing is fetched, and nothing is written there.
    func testThePhoneSendsItsOwnPhoto() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        var chosen: [NewPhoto] = []
        rig.shelf.onSendFromPhone = { chosen.append($0) }
        rig.shelf.run(.sendFromPhone, on: photo)
        XCTAssertEqual(chosen, [photo], "[SHARE-37]")

        var ends: [ShareSheetFailure?] = []
        let pick = SharePick(way: "a.chat/.Pick", chat: "c1")
        rig.shelf.send(photo, to: "a.chat", pick: pick) { ends.append($0) }
        let asked = try XCTUnwrap(rig.channel.shares.last)
        XCTAssertEqual(asked.share, FsShare(path: photo.path, etag: photo.etag, mime: "image/jpeg", target: "a.chat",
                                            way: "a.chat/.Pick", chat: "c1"), "[SHARE-37]")
        XCTAssertEqual(ends, [], "[SHARE-37] not before the phone says so")
        rig.client.result(id: asked.id, ok: true, item: nil, code: nil, message: nil)
        XCTAssertEqual(ends, [nil], "[SHARE-37]")
        XCTAssertEqual(rig.channel.reads.count, 0, "[SHARE-37] no original")
        XCTAssertEqual(rig.channel.writes, 0, "[PHOTOS-7]")
    }

    /// [SHARE-37] Every way it can fail is said, a phone that never answers included.
    func testAPhotoThePhoneDidNotSendSaysWhy() async throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        let pick = SharePick(way: "a.chat/.Pick")
        for (code, why) in [("chat_gone", ShareSheetFailure.gone), ("fs_not_found", .gone), ("fs_stale", .gone),
                            ("fs_too_large", .tooBig), ("no_window", .notOpened), ("failed", .notOpened)] {
            var end: ShareSheetFailure??
            rig.shelf.send(photo, to: "a.chat", pick: pick) { end = $0 }
            rig.client.result(id: try XCTUnwrap(rig.channel.shares.last?.id), ok: false, item: nil, code: code, message: nil)
            XCTAssertEqual(end, .some(why), "[SHARE-37] \(code)")
        }
        let silent = await withCheckedContinuation { waiting in
            rig.shelf.send(photo, to: "a.chat", pick: pick, wait: .milliseconds(20)) { waiting.resume(returning: $0) }
        }
        XCTAssertEqual(silent, .notOpened, "[SHARE-37] an older Contigua on the phone")
        rig.shelf.stands(phone: "a", .offline)
        var away: ShareSheetFailure??
        rig.shelf.send(photo, to: "a.chat", pick: pick) { away = $0 }
        XCTAssertEqual(away, .some(.offline), "[SHARE-37]")
    }

    /// [PHOTOS-12] The menu's click reaches the menu under the view that drags.
    /// Space went to the button under the keyboard, which opened the photo's app.
    func testTheKeyboardsPhotoComesBeforeThePointers() {
        let shelf = makeRig().shelf
        func photo(_ name: String) -> NewPhoto {
            NewPhoto(path: "\(camera)/\(name).jpg", etag: "e", size: 1, takenAt: now, kind: .photo)
        }
        XCTAssertNil(shelf.underHand, "[PHOTOS-12]")
        shelf.pointed = photo("pointed")
        XCTAssertEqual(shelf.underHand, photo("pointed"), "[PHOTOS-12]")
        shelf.focused = photo("focused")
        XCTAssertEqual(shelf.underHand, photo("focused"), "[PHOTOS-12]")
        shelf.focused = nil
        XCTAssertEqual(shelf.underHand, photo("pointed"), "[PHOTOS-12]")
    }

    func testASecondaryClickIsTheMenus() throws {
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        XCTAssertTrue(DragSourceView.isSecondary(try event(.rightMouseDown)), "[PHOTOS-12]")
        XCTAssertTrue(DragSourceView.isSecondary(try event(.leftMouseDown, .control)), "[PHOTOS-12]")
        XCTAssertFalse(DragSourceView.isSecondary(try event(.leftMouseDown)), "[PHOTOS-12]")
        XCTAssertFalse(DragSourceView.isSecondary(nil), "[PHOTOS-12]")
    }

    /// [PHOTOS-13] An app's icon gets the original, fetched into the drop's folder.
    func testAnAppInContiguaGetsTheOriginal() throws {
        let rig = looking()
        let photo = try onePhoto(rig)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("contigua-photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var got: [URL] = []
        PhotoDrop(photo: photo, shelf: rig.shelf).receive(into: folder) { got = (try? $0.get()) ?? [] }
        let id = try XCTUnwrap(rig.channel.reads.last?.id)
        rig.client.data(id: id, bytes: [7, 8, 9])
        rig.client.readEnd(id: id, size: 3, sha256: sha([7, 8, 9]))
        XCTAssertEqual(got.map(\.lastPathComponent), ["IMG_1.jpg"], "[PHOTOS-13]")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(got.first)), Data([7, 8, 9]), "[PHOTOS-13]")
    }

    /// [PHOTOS-6] However far the pointer is at its first move, the picture hangs
    /// where it was pressed; and a press that only woke the window is no click.
    func testADragStartsFromItsPress() throws {
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 20), modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let view = DragSourceView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var starts: [CGFloat] = [], clicks = 0
        view.drag = { DragOut(item: NSString(string: "a"), image: NSImage(size: NSSize(width: 10, height: 10)), operations: .copy) }
        view.begin = { _, event in
            starts.append(event.locationInWindow.x)
            return nil
        }
        view.onClick = { clicks += 1 }
        for _ in 0..<3 {
            view.mouseDown(with: try event(.leftMouseDown, 30))
            view.mouseDragged(with: try event(.leftMouseDragged, 400))
            view.mouseDragged(with: try event(.leftMouseDragged, 500))
            view.mouseUp(with: try event(.leftMouseUp, 500))
        }
        XCTAssertEqual(starts, [30, 30, 30], "[PHOTOS-6] each press drags once, from where it was")
        XCTAssertEqual(clicks, 0, "[PHOTOS-6]")

        XCTAssertTrue(view.acceptsFirstMouse(for: nil), "[PHOTOS-6] a window behind another one drags at once")
        view.mouseDown(with: try event(.leftMouseDown, 30))
        view.mouseUp(with: try event(.leftMouseUp, 30))
        XCTAssertEqual(clicks, 0, "[PHOTOS-5] the click that wakes the window opens nothing")
        view.mouseDown(with: try event(.leftMouseDown, 30))
        view.mouseUp(with: try event(.leftMouseUp, 30))
        XCTAssertEqual(clicks, 1, "[PHOTOS-5]")
    }

    func testADragLeavesTheAppAndIsSquare() {
        let out = DragOut(item: NSString(), image: NSImage(), operations: .copy, inside: DropDrag())
        XCTAssertEqual(DragSourceView.operations(out, for: .outsideApplication), .copy, "[PHOTOS-6]")
        XCTAssertEqual(DragSourceView.operations(out, for: .withinApplication), .copy, "[PHOTOS-13]")
        XCTAssertEqual(DragSourceView.operations(nil, for: .outsideApplication), [], "[PHOTOS-6]")
        let tall = NSImage(size: NSSize(width: 40, height: 90))
        XCTAssertEqual(PhotoPromise.square(tall, side: 92).size, NSSize(width: 92, height: 92), "[PHOTOS-6]")
        XCTAssertEqual(PhotoPromise.square(nil, side: 92).size, NSSize(width: 92, height: 92), "[PHOTOS-6]")
    }

    func testAPhotoKeepsOneShapeAndNeverTheCircle() {
        for index in 0..<40 {
            let photo = NewPhoto(path: "\(camera)/\(index).jpg", etag: "e", size: 1, takenAt: now,
                                 kind: index.isMultiple(of: 2) ? .photo : .screenshot)
            XCTAssertNotEqual(photo.shape, .circle, "[PHOTOS-10]")
            XCTAssertEqual(photo.shape, photo.shape, "[PHOTOS-10]")
        }
    }

    /// Every value a log line carries is a count, a size or a code.
    func testLogLinesCarryNoNameAndNoPath() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Contigua/NewPhotosShelf.swift")
        let lines = try String(contentsOf: source, encoding: .utf8).split(separator: "\n").filter { $0.contains("Log.") }
        XCTAssertFalse(lines.isEmpty, "[PHOTOS-11]")
        for line in lines {
            let values = line.components(separatedBy: "\\(").dropFirst()
            XCTAssertTrue(values.allSatisfy { value in
                ["photos.count,", "thumb.data.count,", "read.bytes,", "code,", "error.code,"].contains { value.hasPrefix($0) }
            }, "[PHOTOS-11] \(line)")
        }
    }

    // MARK: - The folders shared with Finder

    func testAFolderFinderHasOpenStaysWatched() {
        let channel = PhotoChannel()
        let ledger = FsWatchLedger()
        let finder = FsClient(channel: channel, watches: ledger)
        let photos = FsClient(channel: channel, watches: ledger)
        var finderHeard: [[String]] = [], photosHeard: [[String]] = []
        finder.onChanges = { finderHeard.append($0) }
        photos.onChanges = { photosHeard.append($0) }

        finder.watch(paths: [camera], on: true) { _ in }
        photos.watch(paths: [camera, shots], on: true) { _ in }
        for client in [finder, photos] { client.changes(paths: [shots]) }
        XCTAssertEqual(finderHeard, [], "[PHOTOS-8] a folder only the photos watch")
        XCTAssertEqual(photosHeard, [[shots]], "[PHOTOS-8]")

        photos.watch(paths: [camera, shots], on: false) { _ in }
        XCTAssertEqual(channel.watches.last?.paths, [shots], "[PHOTOS-8] Finder still has the camera folder open")
        let sent = channel.watches.count
        photos.watch(paths: [camera], on: true) { _ in }
        finder.watch(paths: [camera], on: false) { _ in }
        XCTAssertEqual(channel.watches.count, sent + 1, "[PHOTOS-8] and the photos keep it when Finder leaves")
        photos.watch(paths: [camera], on: false) { _ in }
        XCTAssertEqual(channel.watches.last?.on, false, "[PHOTOS-8] the last one lets it go")
    }

    func testARefusedWatchHoldsNothing() throws {
        let channel = PhotoChannel()
        let ledger = FsWatchLedger()
        let photos = FsClient(channel: channel, watches: ledger)
        photos.watch(paths: [shots], on: true) { _ in }
        photos.failure(id: try XCTUnwrap(channel.watches.last?.id), code: "fs_not_found", message: nil)
        let finder = FsClient(channel: channel, watches: ledger)
        finder.watch(paths: [shots], on: true) { _ in }
        finder.watch(paths: [shots], on: false) { _ in }
        XCTAssertEqual(channel.watches.last?.on, false, "[PHOTOS-8]")
    }
}

/// [PHOTOS-1] [SET-DEV-30] The switch, and the controller against a fake phone.
@MainActor
final class NewPhotosSwitchTests: XCTestCase {
    private var received: [JSONMessage] = []

    func testTheSwitchIsOffByDefaultAndPerPhone() {
        let defaults = makeIsolatedDefaults("new-photos")
        let store = NewPhotosStore(defaults: defaults)
        XCTAssertFalse(store.isOn(deviceId: "a"), "[SET-DEV-30] off by default")
        store.setOn(true, deviceId: "a")
        XCTAssertTrue(NewPhotosStore(defaults: defaults).isOn(deviceId: "a"), "[SET-DEV-30] kept")
        XCTAssertFalse(store.isOn(deviceId: "b"), "[SET-DEV-30] per phone")
        store.forget(deviceId: "a")
        XCTAssertNil(defaults.object(forKey: NewPhotosStore.switchKey("a")), "[SET-DEV-30] forgotten")
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    /// What the phone was asked about the photos' folders. Finder's own
    /// requests go over the same session.
    private var fileRequests: [String] {
        let folders = Set(NewPhotosRule.folders.map(\.path))
        return received.filter { message in
            guard message.t.hasPrefix("fs.") else { return false }
            let paths = message.raw["paths"] as? [String] ?? [message.raw["path"] as? String ?? ""]
            return !folders.isDisjoint(with: paths)
        }.map(\.t)
    }

    func testOffAsksThePhoneForNothingAndOnReachesIt() throws {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-photos")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        let server = try FakeServer(trustingClientPem: controller.identity.certPem)
        let brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] _, frame in
            guard frame.messageType == .json, let message = JSONFrame.decode(payload: frame.payload) else { return }
            self?.received.append(message)
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.shutdown()
                server.stop()
            }
        }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")

        controller.newPhotos.seen(true, by: ObjectIdentifier(self))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(fileRequests, [], "[PHOTOS-1] asked while off")

        let phone = try XCTUnwrap(controller.activePhone)
        controller.setNewPhotos(true, for: phone)
        XCTAssertTrue(spin { fileRequests.contains("fs.digest") }, "[PHOTOS-3] on asked nothing")
        let digest = try XCTUnwrap(received.last { $0.t == "fs.digest" && ($0.raw["paths"] as? [String])?.contains("DCIM/Camera") == true })
        server.accepted.first?.sendJSON(["t": "fs.digest", "id": try XCTUnwrap(digest.int("id")),
                                         "digests": ["DCIM/Camera": String(repeating: "1", count: 32),
                                                     "Pictures/Screenshots": "not_found",
                                                     "DCIM/Screenshots": "not_found"]])
        XCTAssertTrue(spin { fileRequests.contains("fs.list") }, "[PHOTOS-2] the camera folder was not listed")
        let list = try XCTUnwrap(received.last { $0.t == "fs.list" && $0.raw["path"] as? String == "DCIM/Camera" })
        let taken = Int(Date().timeIntervalSince1970 * 1000)
        server.accepted.first?.sendJSON(["t": "fs.items", "id": try XCTUnwrap(list.int("id")), "page": NSNull(),
                                         "items": [["name": "IMG_1.jpg", "dir": false, "size": 3, "mtime": taken,
                                                    "ino": 1, "etag": "e"]]])
        XCTAssertTrue(spin { controller.newPhotos.photos.count == 1 }, "[PHOTOS-2]")

        controller.setNewPhotos(false, for: phone)
        XCTAssertEqual(controller.newPhotos.state.phase, .off, "[PHOTOS-4]")
        XCTAssertTrue(controller.newPhotos.photos.isEmpty, "[PHOTOS-4]")

        controller.setNewPhotos(true, for: phone)
        server.stop()
        XCTAssertTrue(spin { controller.newPhotos.state.phase == .offline }, "[PHOTOS-9]")
    }

    /// The phone can be away while its session waits for a path to join.
    func testAPathOutageIsAwayAndItsEndLooksAgain() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Contigua/ConnectionController.swift"), encoding: .utf8)
        let body = try XCTUnwrap(source.range(of: "private func setPathsDown"))
        XCTAssertTrue(source[body.lowerBound...].prefix(1200).contains("newPhotosStand(online: link.isOnline)"),
                      "[PHOTOS-9] both ends of an outage reach the photos")

        var state = NewPhotosMachine.State(phase: .showing([]), seen: true, phone: "a")
        state = NewPhotosMachine.handle(state, .stands(phone: "a", .offline)).state
        XCTAssertEqual(state.phase, .offline, "[PHOTOS-9]")
        let back = NewPhotosMachine.handle(state, .stands(phone: "a", .online))
        XCTAssertEqual(back.state.phase, .loading, "[PHOTOS-9]")
        XCTAssertEqual(back.actions, [.look], "[PHOTOS-9]")
    }
}
