// [SHARE-21] Paste from Phone end to end on the Mac: the controller sends one
// `clip.pull` to a TLS fake phone, never turns the clipboard switch on, and
// shows the spec's line for each answer; a pulled item lands through the
// clipboard sync's echo record; the Phone menu item follows the connection;
// the shortcut answers with the same line. The pasteboard tests use a fake
// board: a K2 run never writes the person's own clipboard.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class PasteFromPhoneTests: XCTestCase {
    private var server: FakeServer!
    private var brain: FakeV2PhoneBrain!
    private var controller: ConnectionController!
    private var profile: Profile!
    private var received: [JSONMessage] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        profile = TestDefaults.profile(prefix: "unit-pastefromphone")!
        controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        server = try FakeServer(trustingClientPem: controller.identity.certPem)
        brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] _, frame in
            guard frame.messageType == .json,
                  let message = JSONFrame.decode(payload: frame.payload) else { return }
            self?.received.append(message)
        }
    }

    override func tearDown() async throws {
        controller.shutdown()
        server.stop()
        TestDefaults.remove(profile)
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func phone(_ json: [String: Any]) {
        guard let connection = try? XCTUnwrap(server.accepted.first) else { return }
        connection.sendJSON(json)
    }

    private func goOnline() {
        received = []
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { self.brain.sawPairRequest }, "never asked to pair: \(controller.link)")
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")
    }

    /// The pull that reached the phone: its seq and the kinds it asked for.
    private func pulled() -> JSONMessage? { received.last(where: { $0.t == "clip.pull" }) }

    /// One pull answered with `kind`; returns the line the controller gave.
    private func pull(answering kind: String) throws -> String? {
        var line: String?
        controller.pasteFromPhone { line = $0 }
        XCTAssertTrue(spin { self.pulled() != nil }, "clip.pull never reached the phone")
        let seq = try XCTUnwrap(pulled()?.int("seq"))
        phone(["t": "clip.pull.result", "seq": seq, "kind": kind])
        XCTAssertTrue(spin { line != nil }, "the pull never ended")
        return line
    }

    // MARK: The flow

    func testOfflineSaysConnectAndSendsNothing() {
        var line: String?
        controller.pasteFromPhone { line = $0 }
        XCTAssertEqual(line, "Connect your phone to paste from it.")
        XCTAssertEqual(controller.banner?.text, "Connect your phone to paste from it.")
    }

    func testThePullAsksForBothKindsAndLeavesTheSwitchOff() throws {
        goOnline()
        XCTAssertEqual(try pull(answering: "none"), "Nothing on the phone's clipboard.")
        let request = try XCTUnwrap(pulled())
        XCTAssertEqual(request.int("seq"), 1)
        XCTAssertEqual(request.bool("text"), true)
        XCTAssertEqual(request.bool("image"), true)
        XCTAssertFalse(received.contains { $0.t == "clip.enable" && $0.bool("on") == true },
                       "Paste from Phone turned the background sync on")
        XCTAssertFalse(ClipboardSync.isEnabled(in: profile.defaults))
    }

    func testTheRefusalsShowTheirLines() throws {
        goOnline()
        XCTAssertEqual(try pull(answering: "sensitive"), "That's marked private, so it didn't leave your phone.")
        XCTAssertEqual(controller.banner?.text, "That's marked private, so it didn't leave your phone.")
        received = []
        XCTAssertEqual(try pull(answering: "too_large"), "That's too large to paste from your phone.")
        received = []
        XCTAssertEqual(try pull(answering: "unavailable"), "Couldn't read your phone's clipboard.")
    }

    func testAStaleResultIsIgnoredAndASecondRequestWaits() throws {
        goOnline()
        var first: String?
        var second: String?
        controller.pasteFromPhone { first = $0 }
        controller.pasteFromPhone { second = $0 }
        XCTAssertTrue(spin { self.pulled() != nil })
        XCTAssertEqual(received.filter { $0.t == "clip.pull" }.count, 1, "a second pull went out while one ran")
        let seq = try XCTUnwrap(pulled()?.int("seq"))
        phone(["t": "clip.pull.result", "seq": seq + 7, "kind": "none"])
        phone(["t": "clip.pull.result", "seq": seq, "kind": "sensitive"])
        XCTAssertTrue(spin { first != nil })
        XCTAssertEqual(first, "That's marked private, so it didn't leave your phone.")
        XCTAssertEqual(second, first, "the waiting request did not get the pull's line")
    }

    // MARK: The echo record

    /// A pasteboard that records writes; the general pasteboard is never touched.
    private final class Board: ClipboardPasteboard {
        private(set) var changeCount = 0
        private var text: String?
        private var image: (data: Data, mime: String)?
        private(set) var textWrites: [String] = []
        private(set) var imageWrites: [Data] = []

        func currentItem() -> (text: String?, types: Set<String>) { (text, []) }
        func write(text: String) {
            textWrites.append(text)
            self.text = text
            image = nil
            changeCount += 1
        }
        func currentImage() -> (data: Data, mime: String)? { text == nil ? image : nil }
        func writeImage(data: Data, mime: String) {
            imageWrites.append(data)
            image = (data, mime)
            text = nil
            changeCount += 1
        }
    }

    private func makeSync(on board: Board, enabled: Bool,
                      sent: @escaping (String) -> Void, sentImage: @escaping (Data) -> Void) -> ClipboardSync {
        ClipboardSync(pasteboard: board, isEnabled: { enabled }, send: sent,
                      sendImage: { data, _ in sentImage(data) },
                      clock: { _, _ in {} })
    }

    func testTextLandsThroughTheEchoRecord() {
        let board = Board()
        var sent: [String] = []
        let sync = makeSync(on: board, enabled: true, sent: { sent.append($0) }, sentImage: { _ in })
        sync.start()
        sync.adopt("synthetic-pulled-text")
        sync.poll()
        XCTAssertEqual(board.textWrites, ["synthetic-pulled-text"])
        XCTAssertEqual(sent, [], "a pulled text was sent back to the phone")
    }

    func testImageLandsThroughTheEchoRecord() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let board = Board()
        var sentImages: [Data] = []
        let on = makeSync(on: board, enabled: true, sent: { _ in }, sentImage: { sentImages.append($0) })
        on.start()
        on.adoptImage(png, mime: "image/png")
        on.poll()
        XCTAssertEqual(board.imageWrites, [png])
        XCTAssertEqual(sentImages, [], "a pulled image was sent back to the phone")

        // With the switch off the pulled image still lands: it is the person's own pull.
        let offBoard = Board()
        let off = makeSync(on: offBoard, enabled: false, sent: { _ in }, sentImage: { sentImages.append($0) })
        off.adoptImage(png, mime: "image/png")
        XCTAssertEqual(offBoard.imageWrites, [png])
    }

    // MARK: The menu item and the shortcut

    func testTheMenuItemFollowsTheConnection() {
        let items = [MenuMarks.Item(title: "Paste from Phone")]
        var state = PhoneControlsState()
        state.connection = .online
        XCTAssertTrue(MenuSnapshot.Phone(state).pasteEnabled)
        XCTAssertEqual(MenuMarks.phoneEdits(items: items, phone: state, stream: StreamMenuState()).first,
                       .enable(["Paste from Phone"], true))
        for offline in [PhoneControlsState.Connection.idle, .reconnecting, .offline, .connecting] {
            state.connection = offline
            XCTAssertFalse(MenuSnapshot.Phone(state).pasteEnabled, "\(offline)")
            XCTAssertEqual(MenuMarks.phoneEdits(items: items, phone: state, stream: StreamMenuState()).first,
                           .enable(["Paste from Phone"], false), "\(offline)")
        }
        XCTAssertEqual(PasteFromPhoneCopy.title, "Paste from Phone")
    }

    func testTheIntentAnswersWithTheSameLine() async {
        let away = IntentPhone(id: "phone-1", name: "Pixel", model: "")
        let line = await IntentsBridge.pasteFromPhone(away, in: controller)
        XCTAssertEqual(line, ClipPullNotice.offline.line(phoneName: "Pixel"))
        XCTAssertEqual(line, "Connect your phone to paste from it.")
    }
}
