// The Mac's share sheet to the phone (SHARE-30…32): its steps, its list, the
// socket between the extension and the app, and the copies the app sends.

import ContiguaCore
import XCTest
@testable import Contigua

final class ShareSheetMachineTests: XCTestCase {
    private let ana = ShareSheetTarget(id: "chat:1", label: "Ana Lima", app: "Chat", person: true)
    private let drive = ShareSheetTarget(id: "way:2", label: "Drive", app: "Drive", person: false)

    private func machine(_ events: ShareSheetMachine.Event...) -> ShareSheetMachine {
        var machine = ShareSheetMachine()
        for event in events { _ = machine.handle(event) }
        return machine
    }

    /// [SHARE-30] [SHARE-32] Asked, picked, sent once, then the sheet goes.
    func testAPickGoesOnceAndTheSheetCloses() {
        var machine = ShareSheetMachine()
        XCTAssertEqual(machine.handle(.started), [.ask])
        XCTAssertEqual(machine.handle(.listed([ana, drive])), [])
        XCTAssertEqual(machine.handle(.picked(id: "way:other")), [], "only what was offered")
        XCTAssertEqual(machine.handle(.picked(id: ana.id)), [.send(ana)])
        XCTAssertEqual(machine.handle(.picked(id: drive.id)), [], "a second click sends nothing")
        XCTAssertEqual(machine.handle(.taken), [.finish])
        XCTAssertEqual(machine.state, .opened(ana))
    }

    /// [SHARE-32] Trying again asks for the list: it never sends by itself.
    func testTryAgainNeverSendsAgain() {
        for var failed in [machine(.refused(.offline)), machine(.listed([ana]), .picked(id: ana.id), .refused(.silent))] {
            XCTAssertEqual(failed.handle(.retried), [.ask])
            XCTAssertEqual(failed.state, .asking)
        }
    }

    /// [SHARE-32] Every event that does not belong to a step changes nothing.
    func testStrayEventsChangeNothing() {
        let all: [ShareSheetMachine.Event] = [.started, .listed([drive]), .picked(id: ana.id), .taken, .refused(.busy), .retried]
        let live: [(ShareSheetMachine, Set<Int>)] = [
            (machine(), [0, 1, 4]), (machine(.listed([ana])), [2]), (machine(.listed([ana]), .picked(id: ana.id)), [3, 4]),
            (machine(.listed([ana]), .picked(id: ana.id), .taken), []), (machine(.refused(.busy)), [5]),
        ]
        for (machine, allowed) in live {
            for (index, event) in all.enumerated() where !allowed.contains(index) {
                var after = machine
                XCTAssertEqual(after.handle(event), [], "\(event)")
                XCTAssertEqual(after, machine, "\(event)")
            }
        }
    }

    /// [SHARE-30] A search finds a chat by its app too, whatever the accents.
    func testSearch() {
        let julia = ShareSheetTarget(id: "3", label: "Júlia", app: "Chat", person: true)
        XCTAssertEqual([ana, julia, drive].matching("julia"), [julia])
        XCTAssertEqual([ana, julia, drive].matching(" chat"), [ana, julia])
        XCTAssertEqual([ana, julia, drive].matching(""), [ana, julia, drive])
    }
}

final class ShareSheetListTests: XCTestCase {
    /// [SHARE-30] Recent apps, then A to Z; a lone screen is its app; an app
    /// with no window is left out; a pick is the phone's own ids.
    func testTheOrderAndTheNames() {
        let offer = ShareOffer(
            ways: [ShareWay(id: "z.app/.S", label: "Send"), ShareWay(id: "b.app/.One", label: "One"), ShareWay(id: "b.app/.Two", label: "Two"),
                   ShareWay(id: "a.app/.S", label: "Send"), ShareWay(id: "no.window/.S", label: "Print")],
            chats: [ShareChat(id: "1", label: "Ana", way: "b.app/.One"), ShareChat(id: "2", label: "Bo", way: "z.app/.S"),
                    ShareChat(id: "3", label: "Cy", way: "no.window/.S")])
        let list = ShareSheetList(offer: offer, apps: ["z.app": "Zed", "b.app": "Bee", "a.app": "Ay"], recent: ["z.app"])
        XCTAssertEqual(list.entries.map(\.target.label), ["Bo", "Ana", "Zed", "Ay", "One", "Two"], "[SHARE-30]")
        XCTAssertEqual(list.entries.map(\.target.person), [true, true, false, false, false, false])
        XCTAssertEqual(list.entry("chat:b.app/.One#1")?.pick, SharePick(way: "b.app/.One", chat: "1"))
        XCTAssertEqual(list.entry("way:b.app/.Two")?.pkg, "b.app")
        XCTAssertNil(list.entry("way:no.window/.S"))
        XCTAssertNil(list.entry(nil))
    }
}

@MainActor
final class ShareSheetSocketTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        // A socket's path has room for 103 bytes: the temp folder's own is long.
        folder = URL(fileURLWithPath: "/tmp/pd-share-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func ask(_ request: ShareSheetRequest, _ files: [FileHandle] = []) async throws -> ShareSheetReply {
        let path = folder.appendingPathComponent(ShareSheetWire.socketName).path
        return try await Task.detached { try ShareSheetWire.ask(request, files: files, path: path) }.value
    }

    /// [SHARE-31] The open files arrive with their question, in order, and the
    /// answer goes back; the socket is this person's alone.
    func testFilesArriveOpen() async throws {
        let server = ShareSheetServer(path: folder.appendingPathComponent(ShareSheetWire.socketName).path)
        defer { server.stop() }
        XCTAssertTrue(server.start(peer: { _ in .sheet }) { _, request, files in
            let read = files.map { String(decoding: (try? $0.readToEnd()) ?? Data(), as: UTF8.self) }
            return ShareSheetReply(targets: zip(request.names, read).map { ShareSheetTarget(id: $0, label: $1, app: "", person: false) })
        })
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(ShareSheetWire.socketName).path)[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o600, "[SHARE-31]")
        let names = (1...ShareSheetWire.maxFiles).map { "\($0).txt" }
        let files = try names.map { name in
            let url = folder.appendingPathComponent(name)
            try Data("in \(name)".utf8).write(to: url)
            return try ShareSheetFile.open(url)
        }
        let reply = try await ask(ShareSheetRequest(op: .send, names: names), files)
        XCTAssertEqual(reply.targets?.map(\.label), names.map { "in \($0)" }, "[SHARE-31]")
    }

    /// [SHARE-31] A process that is not our extension is not heard: this test is one.
    func testAStrangerIsNotAnswered() async {
        let server = ShareSheetServer(path: folder.appendingPathComponent(ShareSheetWire.socketName).path)
        defer { server.stop() }
        let folder = folder
        XCTAssertTrue(server.start(peer: { ShareSheetPeer.asker($0, dockApps: folder) }, handler: { _, _, _ in ShareSheetReply(targets: []) }))
        do {
            _ = try await ask(ShareSheetRequest(op: .list, names: ["a.txt"]))
            XCTFail("[SHARE-31] a stranger was answered")
        } catch {}
    }

    /// [SHARE-32] A folder goes as a zip, under its own name.
    func testAFolderIsZipped() throws {
        let inside = folder.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: inside.appendingPathComponent("a.txt"))
        XCTAssertEqual(ShareSheetFile.name(of: inside), "Trip.zip", "[SHARE-32]")
        XCTAssertEqual(try ShareSheetFile.open(inside).read(upToCount: 2), Data("PK".utf8), "[SHARE-32]")
    }

    /// [SHARE-32] The app sends its own copies, two of one name too, and refuses
    /// what the phone would before it copies.
    func testTheCopies() throws {
        let source = folder.appendingPathComponent("a.txt"), empty = folder.appendingPathComponent("b.txt")
        try Data("hello".utf8).write(to: source)
        try Data().write(to: empty)
        let root = folder.appendingPathComponent("copies")
        let two = try [FileHandle(forReadingFrom: source), FileHandle(forReadingFrom: source)]
        let copied = try ShareSheetFiles.copy(two, names: ["a.txt", "../a.txt"], root: root).get()
        XCTAssertEqual(copied.files.map(\.lastPathComponent), ["a.txt", "a.txt"])
        XCTAssertTrue(copied.files.allSatisfy { $0.path.hasPrefix(copied.folder.path) })
        XCTAssertEqual(try copied.files.map { try String(contentsOf: $0, encoding: .utf8) }, ["hello", "hello"])
        let again = try ShareSheetFiles.copy(two, names: ["a.txt", "b.txt"], root: root).get()
        XCTAssertEqual(try again.files.map { try String(contentsOf: $0, encoding: .utf8) }, ["hello", "hello"], "[SHARE-35] a second try reads all of it")
        func why(_ files: [FileHandle], _ names: [String]) -> ShareSheetFailure? {
            if case .failure(let why) = ShareSheetFiles.copy(files, names: names, root: root) { why } else { nil }
        }
        XCTAssertEqual(why([try FileHandle(forReadingFrom: empty)], ["b.txt"]), .empty)
        XCTAssertEqual(why([try FileHandle(forReadingFrom: source)], []), .unreadable)
        XCTAssertEqual(["", "..", "/", "x/y.pdf"].map(ShareSheetFiles.name), ["File", "File", "File", "y.pdf"])
    }
}
