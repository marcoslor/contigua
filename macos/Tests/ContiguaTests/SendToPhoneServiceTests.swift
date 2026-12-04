import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

// SHARE-20 (docs/specs/share-clipboard.md): Finder's "Send to Phone" Service
// hands the selected files to the same drop route a Deck drop takes — no
// target, a lone app file still installs, and the drop path's own cap, busy
// and offline rules apply — with no dialog of its own.

@MainActor
final class SendToPhoneServiceTests: XCTestCase {
    private var pasteboards: [NSPasteboard] = []
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("send-to-phone-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for pasteboard in pasteboards { pasteboard.releaseGlobally() }
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func pasteboard(_ urls: [URL]) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("send-to-phone-\(UUID().uuidString)"))
        pasteboards.append(pasteboard)
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        return pasteboard
    }

    /// [SHARE-20] Every selected file reaches the drop path once, in order,
    /// with no target (a Deck drop's route).
    func testTheSelectionGoesToTheDropPathWithNoTarget() throws {
        let photo = try file("photo.jpg")
        let report = try file("report.pdf")
        var calls: [([URL], String?)] = []
        let refusal = SendToPhoneService.send(pasteboard([photo, report])) { calls.append(($0, $1)) }
        XCTAssertNil(refusal)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0.map(\.standardizedFileURL), [photo, report].map(\.standardizedFileURL))
        XCTAssertNil(calls.first?.1 ?? nil)
    }

    /// [SHARE-20] A lone app file is handed on as it is; `dropFiles` keeps
    /// SHARE-11's install route for it.
    func testALoneAppFileIsHandedOnForTheInstaller() throws {
        let apk = try file("app.apk")
        var handed: [URL] = []
        XCTAssertNil(SendToPhoneService.send(pasteboard([apk])) { urls, _ in handed = urls })
        XCTAssertEqual(handed.map(\.lastPathComponent), ["app.apk"])
    }

    /// [SHARE-20] A folder never travels; a selection with no regular file
    /// sends nothing and answers Services with one sentence.
    func testFoldersAndEmptySelectionsSendNothing() throws {
        let inner = folder.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        var calls = 0
        XCTAssertEqual(SendToPhoneService.send(pasteboard([inner])) { _, _ in calls += 1 },
                       SendToPhoneService.nothingToSend)
        XCTAssertEqual(SendToPhoneService.send(pasteboard([])) { _, _ in calls += 1 },
                       SendToPhoneService.nothingToSend)
        XCTAssertEqual(calls, 0)

        let kept = try file("kept.txt")
        XCTAssertEqual(SendToPhoneService.files(in: [inner, kept, URL(string: "https://example.com/a")!])
            .map(\.lastPathComponent), ["kept.txt"])
    }

    /// [SHARE-20] With no phone online the Service's files meet the drop
    /// path's own refusal, "Connect a phone to send files to it.", and nothing
    /// is queued.
    func testOfflineTheDropPathRefusesInItsOwnWords() throws {
        _ = NSApplication.shared
        let profile = try XCTUnwrap(TestDefaults.profile(prefix: "unit-send-to-phone"))
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        defer {
            controller.shutdown()
            TestDefaults.remove(profile)
        }
        let report = try file("report.pdf")
        XCTAssertNil(SendToPhoneService.send(pasteboard([report])) { controller.dropFiles($0, target: $1) })
        XCTAssertEqual(controller.transientBanner?.text, "Connect a phone to send files to it.")
    }
}
