import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

// SHARE-8/11 (docs/specs/share-clipboard.md): a `.webloc` dropped on a stream
// window takes the same link path a drop on the Deck takes, so the phone opens
// the link instead of saving the `.webloc` as a file; every other file in the
// drop keeps the drop transfer.

@MainActor
final class WindowLinkDropTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("window-link-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func webloc(_ name: String, _ link: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try PropertyListSerialization.data(fromPropertyList: ["URL": link], format: .xml, options: 0).write(to: url)
        return url
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    /// The window's own wiring: what `StreamWindow` calls when a drag ends on the picture.
    private func drop(_ controller: ConnectionController, _ files: [URL], target: String?) throws {
        let onDrop = try XCTUnwrap(controller.windows.onDropDrag)
        onDrop(DropDrag(files: files), target)
    }

    private func withController(_ body: (ConnectionController) throws -> Void) throws {
        _ = NSApplication.shared
        let profile = try XCTUnwrap(TestDefaults.profile(prefix: "unit-window-link-drop"))
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        defer {
            controller.shutdown()
            TestDefaults.remove(profile)
        }
        try body(controller)
    }

    /// [SHARE-8] [SHARE-11] A `.webloc` dropped on an app window is a link for
    /// the phone, as on the Deck: with no phone it waits and the Mac says
    /// "Pair a phone to open links on it.", never the file refusal.
    func testAWeblocOnAStreamWindowTakesTheDecksLinkPath() throws {
        try withController { controller in
            let link = try webloc("Example.webloc", "https://example.com/a")
            try drop(controller, [link], target: "com.example.app")
            XCTAssertEqual(controller.pendingLink?.request.url, "https://example.com/a")
            XCTAssertEqual(controller.transientBanner?.text, "Pair a phone to open links on it.")
        }
    }

    /// [SHARE-11] The window and the Deck route the same `.webloc` the same
    /// way: the Deck's drop leaves the same pending link.
    func testTheDeckAndTheWindowAgreeOnAWebloc() throws {
        let link = try webloc("Example.webloc", "https://example.com/b")
        var deck: String?
        var window: String?
        try withController { controller in
            controller.dropDeck(DropDrag(files: [link]))
            deck = controller.pendingLink?.request.url
        }
        try withController { controller in
            try drop(controller, [link], target: nil)
            window = controller.pendingLink?.request.url
        }
        XCTAssertEqual(deck, "https://example.com/b")
        XCTAssertEqual(window, deck)
    }

    /// [SHARE-11] A `.webloc` beside other files opens as a link, and the
    /// other files still meet the drop transfer's own rules (offline here:
    /// "Connect a phone to send files to it.").
    func testAWeblocBesideFilesOpensAndTheFilesStillGoToTheDropPath() throws {
        try withController { controller in
            let link = try webloc("Example.webloc", "https://example.com/c")
            let report = try file("report.pdf")
            try drop(controller, [link, report], target: "com.example.app")
            XCTAssertEqual(controller.pendingLink?.request.url, "https://example.com/c")
            XCTAssertEqual(controller.transientBanner?.text, "Connect a phone to send files to it.")
        }
    }

    /// [SHARE-11] A file that is not a link keeps the drop transfer: nothing
    /// waits as a link.
    func testOtherFilesOnAWindowAreNotLinks() throws {
        try withController { controller in
            let report = try file("report.pdf")
            try drop(controller, [report], target: "com.example.app")
            XCTAssertNil(controller.pendingLink)
            XCTAssertEqual(controller.transientBanner?.text, "Connect a phone to send files to it.")
        }
    }

    /// [SHARE-11] The scripted `dropfile` path ends in the same handler.
    func testTheScriptedDropFileTakesTheLinkPathToo() throws {
        try withController { controller in
            let link = try webloc("Example.webloc", "https://example.com/d")
            controller.dropFiles([link], target: "com.example.app")
            XCTAssertEqual(controller.pendingLink?.request.url, "https://example.com/d")
        }
    }

    /// [SHARE-7] [SHARE-11] A `.webloc` whose link is not `http`/`https` (a
    /// `file:` or `javascript:` link) is never opened as a link.
    func testAWeblocWithAnUnsafeLinkIsNeverOpened() throws {
        try withController { controller in
            for (index, link) in ["file:///etc/hosts", "javascript:alert(1)", "contigua://open?url=x"].enumerated() {
                let unsafe = try webloc("Unsafe\(index).webloc", link)
                try drop(controller, [unsafe], target: "com.example.app")
                XCTAssertNil(controller.pendingLink, link)
            }
        }
    }
}
