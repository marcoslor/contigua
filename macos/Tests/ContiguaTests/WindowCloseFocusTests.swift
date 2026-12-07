// Closing a stream window that has the keyboard (WIN-88): the same app's next
// window takes it, front to back, even under another app's window; the app's
// last window lets no other Contigua window take it and gives activation back
// to the Mac app used before. A test cannot make the runner's windows key at
// will, so the key window is the manager's own record (`noteKey`), the yield
// is the manager's hook, and a raise is read from `onRaise`.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class WindowCloseFocusTests: XCTestCase {
    private static let whatsapp = AppInfo(json: ["pkg": "com.whatsapp", "label": "WhatsApp"])!

    private var fixture: MultiWindowFixture!
    private var raised: [UInt32] = []
    private var yields: [Int32?] = []

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture(apps: [MultiWindowFixture.chrome, MultiWindowFixture.settings,
                                            Self.whatsapp])
        raised = []
        yields = []
        fixture.manager.onRaise = { [weak self] in self?.raised.append($0) }
        fixture.manager.yieldActivation = { [weak self] in self?.yields.append($0) }
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    /// The window has the keyboard as far as the app knows: it is front and key.
    private func makeKey(_ controller: StreamWindowController) {
        fixture.manager.noteFront(controller.stream)
        fixture.manager.noteKey(controller.stream)
    }

    private func clearRecords() {
        raised = []
        yields = []
    }

    /// [WIN-88] Two Chrome windows with WhatsApp between them: closing the key
    /// Chrome window raises the other Chrome window, not WhatsApp, and yields
    /// nothing.
    func testWIN88_ClosingTheKeyWindowRaisesTheSameAppsNextWindow() throws {
        let older = fixture.open(taskLabel: "Docs")
        let whatsapp = fixture.open(Self.whatsapp)
        let newer = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        makeKey(whatsapp)
        makeKey(newer)
        clearRecords()

        newer.window?.close()

        XCTAssertEqual(raised, [older.stream], "the same app's next window was not the one raised")
        XCTAssertEqual(yields, [], "a close with a sibling yielded activation away")
        XCTAssertEqual(fixture.manager.frontController()?.stream, older.stream,
                       "the other app's window came to the front")
    }

    /// [WIN-88] Three Chrome windows: the next is the front-to-back one, not
    /// the newest.
    func testWIN88_TheSiblingIsTheNextOneFrontToBack() throws {
        let a = fixture.open(taskLabel: "A")
        let b = try XCTUnwrap(fixture.add(taskLabel: "B"))
        let c = try XCTUnwrap(fixture.add(taskLabel: "C"))
        makeKey(b)
        makeKey(a)
        makeKey(c)  // front to back: C, A, B
        clearRecords()

        c.window?.close()

        XCTAssertEqual(raised, [a.stream])
        XCTAssertEqual(fixture.manager.appWindows(pkg: MultiWindowFixture.chrome.pkg).map(\.stream),
                       [a.stream, b.stream])
    }

    /// [WIN-88] A sibling that is off screen cannot take the keyboard: the
    /// close is the app's last and yields.
    func testWIN88_AnOffScreenSiblingIsSkipped() throws {
        let hidden = fixture.open(taskLabel: "Docs")
        let key = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        hidden.window?.orderOut(nil)
        makeKey(key)
        fixture.manager.noteExternalApp(activated: 4242)
        clearRecords()

        key.window?.close()

        XCTAssertEqual(raised, [], "a window off screen was raised")
        XCTAssertEqual(yields, [4242])
    }

    /// [WIN-88] The last window of an app: no other streamed app is raised,
    /// and activation goes back to the Mac app used before.
    func testWIN88_TheLastKeyWindowRaisesNoOtherAppAndYields() {
        let settings = fixture.open(MultiWindowFixture.settings)
        let whatsapp = fixture.open(Self.whatsapp)
        let chrome = fixture.open(taskLabel: "Docs")
        makeKey(settings)
        makeKey(whatsapp)
        makeKey(chrome)
        fixture.manager.noteExternalApp(activated: 4242)
        clearRecords()

        chrome.window?.close()

        XCTAssertEqual(raised, [], "closing an app's last window raised another streamed app")
        XCTAssertEqual(yields, [4242], "activation did not go back to the app used before")
        XCTAssertNil(fixture.manager.keyStream, "another stream window is recorded as key")
    }

    /// [WIN-88] While AppKit closes the key window, every other stream window
    /// refuses key and main; afterwards they take them again.
    func testWIN88_OtherStreamWindowsRefuseKeyWhileTheCloseRuns() throws {
        let whatsapp = fixture.open(Self.whatsapp)
        let chrome = fixture.open(taskLabel: "Docs")
        let other = try XCTUnwrap(whatsapp.window)
        XCTAssertTrue(other.canBecomeKey, "a stream window cannot become key at all")
        makeKey(chrome)
        var during: (key: Bool, main: Bool)?
        fixture.manager.yieldActivation = { _ in during = (other.canBecomeKey, other.canBecomeMain) }

        chrome.window?.close()

        let held = try XCTUnwrap(during, "the close never yielded")
        XCTAssertFalse(held.key, "another streamed app could become key during the close")
        XCTAssertFalse(held.main, "another streamed app could become main during the close")
        XCTAssertTrue(other.canBecomeKey, "the hold outlived the close")
        XCTAssertTrue(other.canBecomeMain, "the hold outlived the close")
    }

    /// [WIN-88] With the remembered app gone, the yield names none.
    func testWIN88_AQuitExternalAppIsForgotten() {
        let chrome = fixture.open(taskLabel: "Docs")
        fixture.open(MultiWindowFixture.settings)
        makeKey(chrome)
        fixture.manager.noteExternalApp(activated: 4242)
        fixture.manager.noteExternalApp(terminated: 4242)
        clearRecords()

        chrome.window?.close()

        XCTAssertEqual(raised, [])
        XCTAssertEqual(yields, [nil])
    }

    /// [WIN-88] Closing a window that was not key moves no focus, even with a
    /// sibling of its own.
    func testWIN88_ANonKeyCloseMovesNothing() throws {
        let background = fixture.open(taskLabel: "Docs")
        _ = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        let settings = fixture.open(MultiWindowFixture.settings)
        makeKey(settings)
        clearRecords()

        background.window?.close()

        XCTAssertEqual(raised, [])
        XCTAssertEqual(yields, [])
        XCTAssertEqual(fixture.manager.keyStream, settings.stream)
    }

    /// [WIN-88] With the Deck (or anything that is not a stream window) key,
    /// a stream window closing behind it raises nothing.
    func testWIN88_ACloseWhileTheDeckIsKeyRaisesNothing() {
        let background = fixture.open(taskLabel: "Docs")
        let settings = fixture.open(MultiWindowFixture.settings)
        fixture.manager.noteKeyLost(settings.stream)
        fixture.manager.noteKeyLost(background.stream)
        clearRecords()

        background.window?.close()

        XCTAssertEqual(raised, [], "a close behind the Deck raised a stream window over it")
        XCTAssertEqual(yields, [])
    }

    /// [WIN-88] The phone closing the key window follows the person's rule.
    func testWIN88_ThePhonesCloseOfTheKeyWindowFollowsTheRule() throws {
        let older = fixture.open(taskLabel: "Docs")
        let whatsapp = fixture.open(Self.whatsapp)
        let newer = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        makeKey(whatsapp)
        makeKey(newer)
        fixture.manager.noteExternalApp(activated: 4242)
        clearRecords()

        newer.closeFromRemote()
        XCTAssertEqual(raised, [older.stream])
        XCTAssertEqual(yields, [])

        makeKey(older)
        clearRecords()
        older.closeFromRemote()
        XCTAssertEqual(raised, [], "the phone's close of the last Chrome window raised WhatsApp")
        XCTAssertEqual(yields, [4242])
    }

    /// [WIN-88] Every window closing at once (a phone switch) moves no focus.
    func testWIN88_ClosingEveryWindowAtOnceMovesNothing() throws {
        let a = fixture.open(taskLabel: "Docs")
        _ = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        fixture.open(Self.whatsapp)
        makeKey(a)
        fixture.manager.noteExternalApp(activated: 4242)
        clearRecords()

        fixture.manager.closeAll(cause: .phoneSwitched)

        XCTAssertEqual(raised, [])
        XCTAssertEqual(yields, [])
        XCTAssertEqual(fixture.manager.openStreams, [])
    }

    /// [WIN-88] The Phone Mirror has no same-app window: its key close yields
    /// and raises no app window.
    func testWIN88_TheKeyPhoneMirrorYields() {
        fixture.open(taskLabel: "Docs")
        let mirror = fixture.manager.openPhoneWindow()
        makeKey(mirror)
        fixture.manager.noteExternalApp(activated: 4242)
        clearRecords()

        mirror.window?.close()

        XCTAssertEqual(raised, [], "closing the mirror raised an app window")
        XCTAssertEqual(yields, [4242])
    }
}
