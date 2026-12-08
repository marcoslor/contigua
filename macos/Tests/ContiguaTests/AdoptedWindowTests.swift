// WIN-44…WIN-49 and [WIN-89] on the Mac: a task the app started itself enters the same
// New-item rule as ⌘N, opens one more window with one `window.adopt`, and a
// refusal or a move to the phone closes that window quietly.

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AdoptedWindowTests: XCTestCase {
    private var fixture: MultiWindowFixture!

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    private var chrome: AppInfo { MultiWindowFixture.chrome }
    private var settings: AppInfo { MultiWindowFixture.settings }

    @discardableResult
    private func adopt(taskId: Int = 42, label: String? = "New tab", stream: UInt32? = nil) -> AppWindowController? {
        let source = stream ?? fixture.manager.appWindows(pkg: chrome.pkg).first?.stream ?? 0
        return fixture.manager.noteTaskArrival(stream: source, taskId: taskId, pkg: chrome.pkg, label: label)
    }

    func testAReportedTaskOpensOneMoreWindowAndSendsOneAdopt() {
        let first = fixture.open(taskLabel: "Docs")
        fixture.session.clearSent()
        let adopted = adopt()

        XCTAssertNotNil(adopted)
        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).count, 2)
        let adopts = fixture.session.sent("window.adopt")
        XCTAssertEqual(adopts.count, 1)
        XCTAssertEqual(adopts.first?["taskId"] as? Int, 42)
        XCTAssertEqual(adopts.first?["pkg"] as? String, chrome.pkg)
        XCTAssertEqual(adopts.first?["stream"] as? Int, adopted.map { Int($0.stream) })
        XCTAssertTrue(fixture.session.sent("window.open").isEmpty, "an adopt is not a window.open")
        XCTAssertEqual(adopted?.window?.title, "Chrome — New tab (Pixel 9)")
        XCTAssertTrue(first.window?.isVisible == true, "the source window stays open")
    }

    func testAnAppThatOpensOneWindowSendsNothing() {
        fixture.open(settings)
        let adopted = fixture.manager.noteTaskArrival(stream: 1, taskId: 42,
                                                     pkg: settings.pkg, label: "Settings")
        XCTAssertNil(adopted)
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertEqual(fixture.manager.appWindows(pkg: settings.pkg).count, 1)
    }

    func testAtTheMacsCapNoWindowOpensAndTheDeckSaysWhy() {
        fixture.manager.setMaxWindows(1)
        fixture.open(taskLabel: "Docs")
        var notice: String?
        fixture.manager.onTooManyWindows = { notice = $0 }

        let adopted = adopt()

        XCTAssertNil(adopted)
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).count, 1)
        XCTAssertEqual(notice, "Close a Chrome window to open another.")
    }

    func testAWindowStillOpeningBlocksTheAdoptWithoutANotice() {
        fixture.open(taskLabel: "Docs", firstFrame: false)
        var notice: String?
        fixture.manager.onTooManyWindows = { notice = $0 }

        let adopted = adopt()

        XCTAssertNil(adopted)
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertNil(notice)
    }

    func testADownLinkBlocksTheAdopt() {
        fixture.open(taskLabel: "Docs")
        fixture.manager.linkLost()
        XCTAssertNil(adopt())
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
    }

    func testCannotAdoptClosesThatWindowQuietly() {
        fixture.open(taskLabel: "Docs")
        let adopted = adopt()
        var notice: String?
        fixture.manager.onTooManyWindows = { notice = $0 }

        fixture.manager.handle(.phoneError(code: "cannot_adopt", message: nil,
                                           stream: adopted!.stream))

        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).count, 1)
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty,
                      "a refused adopt closes without a window.close")
        XCTAssertNil(notice)
    }

    func testMovedToPhoneClosesThatWindowQuietly() {
        let first = fixture.open(taskLabel: "Docs")
        let adopted = adopt()
        XCTAssertNotNil(adopted)

        fixture.manager.handle(.windowClosed(stream: first.stream, reason: "moved_to_phone"))

        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).count, 1)
        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).first?.stream, adopted?.stream)
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty)
    }

    func testClosingTheAdoptedWindowClosesOnlyItsOwnStream() {
        let first = fixture.open(taskLabel: "Docs")
        let adopted = adopt()

        adopted?.window?.close()

        let closes = fixture.session.sent("window.close")
        XCTAssertEqual(closes.count, 1)
        XCTAssertEqual(closes.first?["stream"] as? Int, adopted.map { Int($0.stream) })
        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).first?.stream, first.stream,
                       "the first window and its task are untouched")
    }

    // MARK: - Another app's task (WIN-89)

    func testWIN89AnotherAppsTaskOpensItsOwnFirstWindowEvenWhenItOpensOneWindow() {
        let chromeWindow = fixture.open(taskLabel: "Docs")
        fixture.session.clearSent()

        let adopted = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi")

        XCTAssertNotNil(adopted)
        XCTAssertEqual(adopted?.pkg, settings.pkg)
        XCTAssertEqual(adopted?.remembersFrame, true, "the app's first window keeps its own frame (WIN-13)")
        let adopts = fixture.session.sent("window.adopt")
        XCTAssertEqual(adopts.count, 1)
        XCTAssertEqual(adopts.first?["taskId"] as? Int, 42)
        XCTAssertEqual(adopts.first?["pkg"] as? String, settings.pkg)
        XCTAssertTrue(fixture.session.sent("window.open").isEmpty)
        XCTAssertEqual(fixture.manager.appWindows(pkg: chrome.pkg).count, 1, "the source window stays")
        XCTAssertEqual(fixture.manager.appWindows(pkg: settings.pkg).count, 1)
    }

    func testWIN89AnotherAppWithAWindowIsRaisedWithoutAnAdopt() {
        let settingsWindow = fixture.open(settings)
        let chromeWindow = fixture.open(taskLabel: "Docs")
        fixture.session.clearSent()

        let raised = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                    pkg: settings.pkg, label: "Wi-Fi")

        XCTAssertEqual(raised?.stream, settingsWindow.stream)
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertEqual(fixture.manager.appWindows(pkg: settings.pkg).count, 1)
    }

    func testWIN89ATargetStreamRaisesThatWindowAndSendsNothing() {
        let settingsWindow = fixture.open(settings)
        let chromeWindow = fixture.open(taskLabel: "Docs")
        fixture.session.clearSent()

        fixture.manager.handle(.appTaskArrived(stream: chromeWindow.stream, taskId: 42, pkg: settings.pkg,
                                               label: "Wi-Fi", targetStream: settingsWindow.stream))

        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertTrue(fixture.session.sent("window.open").isEmpty)
        XCTAssertEqual(fixture.manager.appWindows(pkg: settings.pkg).first?.stream, settingsWindow.stream,
                       "the target is the front window of its app")
        XCTAssertEqual(fixture.manager.appWindows().first?.stream, settingsWindow.stream, "and in front of the source")
    }

    func testWIN89AtTheCapAnotherAppOpensNothingAndTheDeckSaysWhy() {
        fixture.manager.setMaxWindows(1)
        let chromeWindow = fixture.open(taskLabel: "Docs")
        var notice: String?
        fixture.manager.onTooManyWindows = { notice = $0 }

        let adopted = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi")

        XCTAssertNil(adopted)
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
        XCTAssertEqual(notice, "Close a window to open Settings.")
    }

    func testWIN89ADownLinkOpensNothingForAnotherApp() {
        let chromeWindow = fixture.open(taskLabel: "Docs")
        fixture.manager.linkLost()
        XCTAssertNil(fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi"))
        XCTAssertTrue(fixture.session.sent("window.adopt").isEmpty)
    }

    func testWIN89ARepeatedReportRaisesTheOpeningWindowInsteadOfASecond() {
        let chromeWindow = fixture.open(taskLabel: "Docs")
        let first = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                   pkg: settings.pkg, label: "Wi-Fi")
        let again = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                   pkg: settings.pkg, label: "Wi-Fi")
        XCTAssertEqual(again?.stream, first?.stream)
        XCTAssertEqual(fixture.session.sent("window.adopt").count, 1)
    }

    func testWIN89CannotAdoptClosesAnotherAppsWindowQuietly() {
        let chromeWindow = fixture.open(taskLabel: "Docs")
        let adopted = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi")
        var notice: String?
        fixture.manager.onTooManyWindows = { notice = $0 }

        fixture.manager.handle(.phoneError(code: "cannot_adopt", message: nil, stream: adopted!.stream))

        XCTAssertTrue(fixture.manager.appWindows(pkg: settings.pkg).isEmpty)
        XCTAssertTrue(fixture.session.sent("window.close").isEmpty)
        XCTAssertNil(notice)
    }

    func testWIN89ARememberedFrameTakesPrecedenceOverSourcePlacement() {
        let saved = NSRect(x: 120, y: 140, width: 700, height: 500)
        fixture.manager.saveFrame(saved, forKey: "app.\(settings.pkg)")
        let chromeWindow = fixture.open(taskLabel: "Docs")
        fixture.session.clearSent()

        let adopted = fixture.manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi")

        XCTAssertNotNil(adopted)
        XCTAssertNil(adopted?.placementOverride, "a remembered frame wins over source-screen cascade (WIN-13)")
    }

    func testWIN89ASettledLinkWindowSplitsAnotherAppsTask() {
        let link = fixture.manager.openLink("https://example.com")
        link.adopt(pkg: chrome.pkg)
        fixture.session.clearSent()

        let adopted = fixture.manager.noteTaskArrival(stream: link.stream, taskId: 42,
                                                     pkg: settings.pkg, label: "Wi-Fi")

        XCTAssertNotNil(adopted)
        XCTAssertEqual(adopted?.pkg, settings.pkg)
        XCTAssertEqual(fixture.session.sent("window.adopt").count, 1)
    }
}
