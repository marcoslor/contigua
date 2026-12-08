import CryptoKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

final class ShareInTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sharein-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: classify

    func testWebLinksAreLinks() {
        XCTAssertEqual(ShareInPolicy.classify("https://example.com/a?b=1"), .link(URL(string: "https://example.com/a?b=1")!))
        XCTAssertEqual(ShareInPolicy.classify("  HTTP://Example.com \n"), .link(URL(string: "HTTP://Example.com")!))
        XCTAssertEqual(ShareInPolicy.classify("Look at this: https://example.com/x."),
                       .link(URL(string: "https://example.com/x")!))
    }

    func testOtherTextIsText() {
        for text in ["hello world", "two https://a.com and https://b.com", "https://", "https:///path",
                     "http://exa\u{0}mple.com", "example.com"] {
            XCTAssertEqual(ShareInPolicy.classify(text), .text(text), text)
        }
    }

    func testOnlyHttpAndHttpsAreEverOpened() {
        for text in ["file:///etc/passwd", "javascript:alert(1)", "contigua://open?url=https%3A%2F%2Fx.com",
                     "intent://scan/#Intent;scheme=zxing;end", "myapp://do/something", "tel:+351210000000",
                     "mailto:a@example.com", "geo:38.7,-9.1", "FILE:///Users", "javascript:https://x.com",
                     "ftp://example.com/file"] {
            XCTAssertEqual(ShareInPolicy.classify(text), .text(text), text)
        }
    }

    func testEmptyAndOversizedTextIsIgnored() {
        XCTAssertNil(ShareInPolicy.classify(""))
        XCTAssertNil(ShareInPolicy.classify("  \n"))
        XCTAssertNil(ShareInPolicy.classify(String(repeating: "x", count: ShareInPolicy.maxTextBytes + 1)))
        XCTAssertNotNil(ShareInPolicy.classify(String(repeating: "x", count: ShareInPolicy.maxTextBytes)))
    }

    // MARK: names

    func testSanitizedNames() {
        XCTAssertEqual(ShareFileName.sanitize("IMG_2024.jpg", mime: "image/jpeg"), "IMG_2024.jpg")
        XCTAssertEqual(ShareFileName.sanitize("../../etc/passwd", mime: "image/png"), "passwd.png")
        XCTAssertEqual(ShareFileName.sanitize(".hidden.png", mime: "image/png"), "hidden.png")
        XCTAssertEqual(ShareFileName.sanitize("photo", mime: "image/webp"), "photo.webp")
        XCTAssertEqual(ShareFileName.sanitize("", mime: "image/png"), "Image.png")
        XCTAssertEqual(ShareFileName.sanitize("写真.jpg", mime: "image/jpeg"), "Image.jpg")
        XCTAssertEqual(ShareFileName.sanitize("a:b*c?.gif", mime: "image/gif"), "abc.gif")
        let long = ShareFileName.sanitize(String(repeating: "a", count: 300) + ".png", mime: "image/png")
        XCTAssertEqual(long.count, ShareFileName.maxLength)
        XCTAssertTrue(long.hasSuffix(".png"))
    }

    /// [SHARE-22] a document, audio, video, archive, contact or event keeps its own extension.
    func testNonImageFilesAreSavedWithTheirExtension() {
        XCTAssertEqual(ShareFileName.sanitize("Report Q3.pdf", mime: "application/pdf"), "Report Q3.pdf")
        XCTAssertEqual(ShareFileName.sanitize("Voice 001.m4a", mime: "audio/mp4"), "Voice 001.m4a")
        XCTAssertEqual(ShareFileName.sanitize("clip.mov", mime: "video/quicktime"), "clip.mov")
        XCTAssertEqual(ShareFileName.sanitize("photos.zip", mime: "application/zip"), "photos.zip")
        XCTAssertEqual(ShareFileName.sanitize("Ana.vcf", mime: "text/x-vcard"), "Ana.vcf")
        XCTAssertEqual(ShareFileName.sanitize("Dinner.ics", mime: "text/calendar"), "Dinner.ics")
        XCTAssertEqual(ShareFileName.sanitize("notes.markdown", mime: "text/markdown"), "notes.markdown",
                       "an extension of up to 10 characters is kept as one")
        XCTAssertEqual(ShareFileName.sanitize("../../Library/LaunchAgents/x.plist", mime: "application/xml"), "x.plist")
        XCTAssertEqual(ShareFileName.sanitize(".bash_profile", mime: "text/plain"), "bash_profile.txt")
    }

    /// [SHARE-22] the MIME table adds only non-executable extensions; parameters are ignored.
    func testMimeFallbackExtensions() {
        let table: [(String, String)] = [
            ("image/jpeg", "jpg"), ("image/png", "png"), ("image/gif", "gif"), ("image/webp", "webp"),
            ("image/heic", "heic"), ("image/heif", "heif"), ("application/pdf", "pdf"), ("text/plain", "txt"),
            ("text/csv", "csv"), ("application/json", "json"), ("audio/mpeg", "mp3"), ("audio/mp4", "m4a"),
            ("audio/wav", "wav"), ("audio/ogg", "ogg"), ("video/mp4", "mp4"), ("video/quicktime", "mov"),
            ("video/webm", "webm"), ("application/zip", "zip"), ("text/x-vcard", "vcf"), ("text/vcard", "vcf"),
            ("text/calendar", "ics"),
        ]
        for (mime, ext) in table {
            XCTAssertEqual(ShareFileName.fallbackExtension(mime: mime), ext, mime)
            XCTAssertFalse(ShareFileName.isBlocked(ext), ext)
        }
        XCTAssertEqual(ShareFileName.fallbackExtension(mime: "Text/Plain; charset=utf-8"), "txt")
        XCTAssertNil(ShareFileName.fallbackExtension(mime: "application/octet-stream"))
        XCTAssertNil(ShareFileName.fallbackExtension(mime: "application/x-sh"))
        XCTAssertEqual(ShareFileName.sanitize("scan", mime: "application/pdf"), "scan.pdf")
        XCTAssertEqual(ShareFileName.sanitize("contact", mime: "text/vcard"), "contact.vcf")
        XCTAssertEqual(ShareFileName.sanitize("blob", mime: "application/octet-stream"), "blob")
    }

    /// [SHARE-22] a phone-supplied extension that runs code on a Mac is never kept, anywhere in the name.
    func testExecutableExtensionsAreNeverKept() {
        XCTAssertEqual(ShareFileName.sanitize("run.command", mime: "application/octet-stream"), "run")
        XCTAssertEqual(ShareFileName.sanitize("install.sh", mime: "application/x-sh"), "install")
        XCTAssertEqual(ShareFileName.sanitize("Setup.pkg", mime: "application/octet-stream"), "Setup")
        XCTAssertEqual(ShareFileName.sanitize("Disk.DMG", mime: "application/x-apple-diskimage"), "Disk")
        XCTAssertEqual(ShareFileName.sanitize("evil.app", mime: "image/png"), "evil.png")
        XCTAssertEqual(ShareFileName.sanitize("report.pdf.app", mime: "application/pdf"), "report.pdf.pdf")
        XCTAssertEqual(ShareFileName.sanitize("a.sh.command", mime: "text/plain"), "a_sh.txt")
        XCTAssertEqual(ShareFileName.sanitize("x.applescript", mime: "application/octet-stream"), "x_applescript",
                       "a blocked extension too long to split is defused inside the name")
        XCTAssertEqual(ShareFileName.sanitize("go.webloc", mime: "application/octet-stream"), "go")
        XCTAssertEqual(ShareFileName.sanitize("flow.workflow", mime: "application/zip"), "flow.zip")
        XCTAssertEqual(ShareFileName.sanitize(".command", mime: "application/octet-stream"), "File")
        for name in ["run.command", "x.scpt", "y.tool", "z.terminal", "a.jar", "b.fileloc", "c.inetloc"] {
            let saved = ShareFileName.sanitize(name, mime: "application/octet-stream")
            XCTAssertFalse(ShareFileName.isBlocked((saved as NSString).pathExtension), "\(name) → \(saved)")
        }
    }

    /// [SHARE-22] nothing of the name left: "Image" for an image, "File" for anything else.
    func testDefaultStemsAreImageAndFile() {
        XCTAssertEqual(ShareFileName.sanitize("", mime: "image/png"), "Image.png")
        XCTAssertEqual(ShareFileName.sanitize("", mime: "application/pdf"), "File.pdf")
        XCTAssertEqual(ShareFileName.sanitize("文件.pdf", mime: "application/pdf"), "File.pdf")
        XCTAssertEqual(ShareFileName.sanitize("...", mime: "application/octet-stream"), "File")
        let long = ShareFileName.sanitize(String(repeating: "b", count: 300) + ".docx", mime: "application/msword")
        XCTAssertEqual(long.count, ShareFileName.maxLength)
        XCTAssertTrue(long.hasSuffix(".docx"))
    }

    func testCollisionsGetANumber() {
        var taken: Set<String> = ["a.png", "a 2.png", "noext"]
        let dir = URL(fileURLWithPath: "/tmp/x")
        let exists: (URL) -> Bool = { taken.contains($0.lastPathComponent) }
        XCTAssertEqual(ShareFileName.unique("a.png", in: dir, exists: exists).lastPathComponent, "a 3.png")
        XCTAssertEqual(ShareFileName.unique("b.png", in: dir, exists: exists).lastPathComponent, "b.png")
        XCTAssertEqual(ShareFileName.unique("noext", in: dir, exists: exists).lastPathComponent, "noext 2")
        taken.removeAll()
    }

    // MARK: receiver

    private func hex(_ data: [UInt8]) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func leftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix(".") }
    }

    func testSavesAnImageAndNumbersASecondOne() throws {
        let receiver = ShareFileReceiver(directory: directory)
        let bytes: [UInt8] = Array(0..<200).map { UInt8($0) }
        for expected in ["pic.png", "pic 2.png"] {
            receiver.begin(id: 1, name: "pic.png", mime: "image/png")
            receiver.data(id: 1, bytes: Array(bytes[..<100]))
            receiver.data(id: 9, bytes: [1, 2, 3])
            receiver.data(id: 1, bytes: Array(bytes[100...]))
            guard case .saved(let url) = receiver.end(id: 1, size: 200, sha256: hex(bytes)) else {
                return XCTFail("not saved")
            }
            XCTAssertEqual(url.lastPathComponent, expected)
            XCTAssertEqual(try Data(contentsOf: url), Data(bytes))
        }
        XCTAssertEqual(leftovers(), [])
    }

    func testSizeCapRefusesAndCleansUp() {
        let receiver = ShareFileReceiver(directory: directory, maxBytes: 10)
        receiver.begin(id: 2, name: "big.jpg", mime: "image/jpeg")
        receiver.data(id: 2, bytes: [UInt8](repeating: 1, count: 8))
        receiver.data(id: 2, bytes: [UInt8](repeating: 1, count: 8))
        XCTAssertEqual(leftovers(), [])
        XCTAssertEqual(receiver.end(id: 2, size: 16, sha256: hex([UInt8](repeating: 1, count: 16))),
                       .failed("larger than 0 MB"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("big.jpg").path))
    }

    func testExactlyTheCapIsSaved() {
        let receiver = ShareFileReceiver(directory: directory, maxBytes: 10)
        let bytes = [UInt8](repeating: 7, count: 10)
        receiver.begin(id: 3, name: "x.png", mime: "image/png")
        receiver.data(id: 3, bytes: bytes)
        guard case .saved = receiver.end(id: 3, size: 10, sha256: hex(bytes)) else { return XCTFail("not saved") }
    }

    func testDefaultCapIsFiftyMegabytes() {
        XCTAssertEqual(ShareInPolicy.maxFileBytes, 50 * 1_048_576)
    }

    /// [SHARE-5] [SHARE-22] a mismatch, an empty type or a malformed one is refused; nothing is left.
    func testChecksumMismatchAndEmptyTypesAreRefused() {
        let receiver = ShareFileReceiver(directory: directory)
        receiver.begin(id: 4, name: "x.png", mime: "image/png")
        receiver.data(id: 4, bytes: [1, 2, 3])
        XCTAssertEqual(receiver.end(id: 4, size: 3, sha256: hex([1, 2, 4])), .failed("checksum mismatch"))
        for (id, mime) in [(5, ""), (6, "pdf"), (7, "/plain"), (8, "text/"), (9, "text plain/x")] as [(UInt32, String)] {
            receiver.begin(id: id, name: "x.pdf", mime: mime)
            receiver.data(id: id, bytes: [1])
            XCTAssertEqual(receiver.end(id: id, size: 1, sha256: hex([1])), .failed("no file type"), mime)
        }
        XCTAssertNil(receiver.end(id: 99, size: 0, sha256: ""))
        XCTAssertEqual(leftovers(), [])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [], [])
    }

    /// [SHARE-22] any non-empty type is received, verified and saved under its sanitized name.
    func testAnyTypeIsReceivedAndSaved() throws {
        let receiver = ShareFileReceiver(directory: directory)
        let bytes: [UInt8] = Array(repeating: 42, count: 64)
        for (id, name, mime, expected) in [
            (UInt32(1), "Report.pdf", "application/pdf", "Report.pdf"),
            (2, "song", "audio/mpeg", "song.mp3"),
            (3, "x.sh", "application/x-sh", "x"),
            (4, "", "application/octet-stream", "File"),
        ] {
            receiver.begin(id: id, name: name, mime: mime)
            receiver.data(id: id, bytes: bytes)
            guard case .saved(let url) = receiver.end(id: id, size: bytes.count, sha256: hex(bytes)) else {
                return XCTFail("not saved: \(mime)")
            }
            XCTAssertEqual(url.lastPathComponent, expected)
            XCTAssertEqual(try Data(contentsOf: url), Data(bytes))
        }
        XCTAssertEqual(leftovers(), [])
    }

    /// [SHARE-22] a non-image over the cap is refused and nothing partial is kept.
    func testANonImageOverTheCapIsRefusedAndCleanedUp() {
        let receiver = ShareFileReceiver(directory: directory, maxBytes: 10)
        receiver.begin(id: 2, name: "movie.mp4", mime: "video/mp4")
        receiver.data(id: 2, bytes: [UInt8](repeating: 1, count: 11))
        XCTAssertEqual(leftovers(), [])
        XCTAssertEqual(receiver.end(id: 2, size: 11, sha256: hex([UInt8](repeating: 1, count: 11))),
                       .failed("larger than 0 MB"))
        receiver.begin(id: 3, name: "doc.pdf", mime: "application/pdf")
        receiver.data(id: 3, bytes: [1])
        receiver.abort(id: 3)
        receiver.begin(id: 4, name: "doc.pdf", mime: "application/pdf")
        receiver.data(id: 4, bytes: [1])
        receiver.discard()
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [], [])
    }

    func testAbortAndNewBeginDropThePartialFile() {
        let receiver = ShareFileReceiver(directory: directory)
        receiver.begin(id: 6, name: "x.png", mime: "image/png")
        receiver.data(id: 6, bytes: [1])
        receiver.begin(id: 7, name: "y.png", mime: "image/png")
        XCTAssertNil(receiver.end(id: 6, size: 1, sha256: hex([1])))
        receiver.abort(id: 7)
        XCTAssertEqual(leftovers(), [])
    }

    // MARK: inbox

    @MainActor
    func testInboxRoutesLinksTextAndImages() {
        let actions = RecordingActions()
        let inbox = ShareInbox(directory: directory, actions: actions)
        inbox.phoneName = "Pixel"
        inbox.text("https://example.com")
        inbox.text("file:///etc/passwd")
        inbox.fileBegin(id: 1, name: "a.png", mime: "image/png")
        inbox.fileData(id: 1, bytes: [1, 2])
        inbox.fileEnd(id: 1, size: 2, sha256: hex([1, 2]))
        XCTAssertEqual(actions.opened, [URL(string: "https://example.com")!])
        XCTAssertEqual(actions.texts, ["file:///etc/passwd"])
        XCTAssertEqual(actions.images.map(\.lastPathComponent), ["a.png"])
        XCTAssertEqual(actions.notes, ["Copied from Pixel", "Image from Pixel"])
        XCTAssertEqual(actions.noteFiles.map { $0?.lastPathComponent }, [nil, "a.png"])
    }

    /// [SHARE-22] a non-image file is saved, never put on the pasteboard, and its
    /// notification names the file and carries it for Show in Finder.
    @MainActor
    func testANonImageFileNeverTouchesThePasteboard() {
        let actions = RecordingActions()
        let inbox = ShareInbox(directory: directory, actions: actions)
        inbox.phoneName = "Pixel"
        for (id, name, mime) in [(UInt32(1), "Report.pdf", "application/pdf"), (2, "Ana.vcf", "text/x-vcard"),
                                 (3, "Dinner.ics", "text/calendar"), (4, "clip.mp4", "video/mp4")] {
            inbox.fileBegin(id: id, name: name, mime: mime)
            inbox.fileData(id: id, bytes: [1, 2, 3])
            inbox.fileEnd(id: id, size: 3, sha256: hex([1, 2, 3]))
        }
        XCTAssertEqual(actions.images, [], "no image copy for a non-image")
        XCTAssertEqual(actions.texts, [], "the text clipboard is untouched")
        XCTAssertEqual(actions.opened, [], "nothing is opened")
        XCTAssertEqual(actions.notes, Array(repeating: "File from Pixel", count: 4))
        XCTAssertEqual(actions.bodies, ["Report.pdf", "Ana.vcf", "Dinner.ics", "clip.mp4"])
        XCTAssertEqual(actions.noteFiles.map { $0?.lastPathComponent }, ["Report.pdf", "Ana.vcf", "Dinner.ics", "clip.mp4"])
        // An image after them keeps SHARE-5's behaviour.
        inbox.fileBegin(id: 5, name: "a.png", mime: "image/png")
        inbox.fileData(id: 5, bytes: [9])
        inbox.fileEnd(id: 5, size: 1, sha256: hex([9]))
        XCTAssertEqual(actions.images.map(\.lastPathComponent), ["a.png"])
        XCTAssertEqual(actions.notes.last, "Image from Pixel")
    }

    /// [SHARE-22] a refused non-image says "file", and a lost connection forgets the kind.
    @MainActor
    func testANonImageRefusalNamesAFile() {
        let actions = RecordingActions()
        let inbox = ShareInbox(directory: directory, actions: actions)
        inbox.phoneName = "Pixel"
        inbox.fileBegin(id: 1, name: "Report.pdf", mime: "application/pdf")
        inbox.fileData(id: 1, bytes: [1])
        inbox.fileEnd(id: 1, size: 1, sha256: hex([2]))
        inbox.fileBegin(id: 2, name: "a.png", mime: "image/png")
        inbox.fileData(id: 2, bytes: [1])
        inbox.fileEnd(id: 2, size: 1, sha256: hex([2]))
        inbox.fileBegin(id: 3, name: "a.png", mime: "image/png")
        inbox.connectionLost()
        inbox.fileEnd(id: 3, size: 0, sha256: hex([]))
        XCTAssertEqual(actions.notes, ["Couldn't save the file from Pixel", "Couldn't save the image from Pixel"])
        XCTAssertEqual(actions.noteFiles, [nil, nil])
        XCTAssertEqual(actions.images, [])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [], [])
    }

    /// [SHARE-5] [SHARE-22] [CONV-PD-09] A refusal's body is a plain sentence
    /// that says what to do next: never an internal phrase, a code or a path.
    @MainActor
    func testRefusalBodiesArePlainSentences() throws {
        let actions = RecordingActions()
        let inbox = ShareInbox(directory: directory, actions: actions)
        inbox.phoneName = "Pixel"
        // Damaged on the way.
        inbox.fileBegin(id: 1, name: "a.png", mime: "image/png")
        inbox.fileData(id: 1, bytes: [1])
        inbox.fileEnd(id: 1, size: 1, sha256: hex([2]))
        inbox.fileBegin(id: 2, name: "Report.pdf", mime: "application/pdf")
        inbox.fileData(id: 2, bytes: [1])
        inbox.fileEnd(id: 2, size: 1, sha256: hex([2]))
        // No type to save it as.
        inbox.fileBegin(id: 3, name: "x", mime: "pdf")
        inbox.fileData(id: 3, bytes: [1])
        inbox.fileEnd(id: 3, size: 1, sha256: hex([1]))
        // Over the cap.
        inbox.fileBegin(id: 4, name: "big.mp4", mime: "video/mp4")
        let chunk = [UInt8](repeating: 0, count: 1_048_576)
        for _ in 0...(ShareInPolicy.maxFileBytes / chunk.count) { inbox.fileData(id: 4, bytes: chunk) }
        inbox.fileEnd(id: 4, size: ShareInPolicy.maxFileBytes + chunk.count, sha256: hex([]))
        // The folder cannot be made: a file stands where its parent should be.
        let blocked = directory.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocked)
        let stuck = ShareInbox(directory: blocked.appendingPathComponent("Contigua"), actions: actions)
        stuck.phoneName = "Pixel"
        stuck.fileBegin(id: 5, name: "b.png", mime: "image/png")
        stuck.fileData(id: 5, bytes: [1])
        stuck.fileEnd(id: 5, size: 1, sha256: hex([1]))
        XCTAssertEqual(actions.notes, [
            "Couldn't save the image from Pixel", "Couldn't save the file from Pixel",
            "Couldn't save the file from Pixel", "Couldn't save the file from Pixel",
            "Couldn't save the image from Pixel",
        ])
        XCTAssertEqual(actions.bodies, [
            "The image didn't arrive in one piece. Try sharing it again.",
            "The file didn't arrive in one piece. Try sharing it again.",
            "The phone didn't say what kind of file this is. Try sharing it again.",
            "The file is larger than 50 MB. Share a smaller one.",
            "Contigua couldn't save the image in Downloads. Try sharing it again.",
        ])
        for body in actions.bodies {
            XCTAssertFalse(body.contains("/"), body)
            XCTAssertFalse(body.lowercased().contains("checksum"), body)
        }
    }

    // MARK: link rate limit (sec H-2)

    func testTheOpenLimiterAllowsOneLinkPerPhonePerWindow() {
        var limiter = ShareOpenLimiter()
        XCTAssertTrue(limiter.allow(phone: "p", now: 10))
        XCTAssertFalse(limiter.allow(phone: "p", now: 10.5))
        XCTAssertFalse(limiter.allow(phone: "p", now: 12.99))
        XCTAssertTrue(limiter.allow(phone: "p", now: 13))
        XCTAssertTrue(limiter.allow(phone: "q", now: 13), "the window is per phone")
        XCTAssertFalse(limiter.allow(phone: "p", now: 12), "a backwards clock does not open early")
    }

    @MainActor
    func testTheInboxHoldsASecondLinkInsideTheWindowAsANotification() {
        let actions = RecordingActions()
        let inbox = ShareInbox(directory: directory, actions: actions)
        inbox.phoneName = "Pixel"
        inbox.phoneId = "phone-1"
        var now: TimeInterval = 100
        inbox.clock = { now }

        inbox.text("https://first.example.com/a?b=1")
        now += 1
        inbox.text("https://second.example.com/secret/path?q=1")
        XCTAssertEqual(actions.opened.compactMap(\.host), ["first.example.com"])
        XCTAssertEqual(actions.links.count, 1)
        XCTAssertEqual(actions.links.first?.title, "Link from Pixel")
        XCTAssertEqual(actions.links.first?.body, "second.example.com", "the notification carries the host only")
        XCTAssertEqual(actions.links.first?.url.absoluteString, "https://second.example.com/secret/path?q=1",
                       "the click target is the whole link")

        // Another phone has its own window.
        inbox.phoneId = "phone-2"
        inbox.text("https://other.example.com")
        XCTAssertEqual(actions.opened.compactMap(\.host), ["first.example.com", "other.example.com"])

        // The same phone after the window opens again.
        inbox.phoneId = "phone-1"
        now += 2
        inbox.text("https://third.example.com")
        XCTAssertEqual(actions.opened.compactMap(\.host),
                       ["first.example.com", "other.example.com", "third.example.com"])
    }

    func testCopiedShareIsNotEchoedBack() {        let pasteboard = FakeBoard()
        var sent: [String] = []
        let sync = ClipboardSync(pasteboard: pasteboard, isEnabled: { false }, send: { sent.append($0) },
                                 clock: { _, _ in {} })
        sync.start()
        sync.adopt("from phone")
        XCTAssertEqual(pasteboard.text, "from phone")
        sync.poll()
        XCTAssertEqual(sent, [])
    }
}

private final class RecordingActions: ShareInActions {
    var opened: [URL] = []
    var texts: [String] = []
    var images: [URL] = []
    var notes: [String] = []
    var bodies: [String] = []
    var noteFiles: [URL?] = []
    var links: [(title: String, body: String, url: URL)] = []
    func open(_ url: URL) { opened.append(url) }
    func copy(text: String) { texts.append(text) }
    func copy(imageFile: URL) { images.append(imageFile) }
    func notify(title: String, body: String, file: URL?) {
        notes.append(title)
        bodies.append(body)
        noteFiles.append(file)
    }
    func notifyLink(title: String, body: String, url: URL) { links.append((title, body, url)) }
}

private final class FakeBoard: ClipboardPasteboard {
    var changeCount = 0
    var text: String?
    func currentItem() -> (text: String?, types: Set<String>) { (text, []) }
    func write(text: String) {
        self.text = text
        changeCount += 1
    }
    // The share tests never touch images; the conformance is inert here.
    func currentImage() -> (data: Data, mime: String)? { nil }
    func writeImage(data: Data, mime: String) {}
}
