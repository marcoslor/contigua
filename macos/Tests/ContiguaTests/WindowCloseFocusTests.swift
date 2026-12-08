// Closing a stream window that has the keyboard (WIN-88): the same app's next
// window takes it, front to back, even under another app's window; the app's
// last window lets no other Contigua window take it (another streamed app, the
// Deck, Settings) and activates no other Mac app, as ⌘W on a Mac app's last
// window does. A test cannot make the runner's windows key at will, so the key
// window is the manager's own record (`noteKey`), a raise is read from
// `onRaise`, and what other windows may do while AppKit closes the window is
// read from that window's `willClose` notification, which AppKit posts inside
// the close.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class WindowCloseFocusTests: XCTestCase {
    private static let whatsapp = AppInfo(json: ["pkg": "com.whatsapp", "label": "WhatsApp"])!

    private var fixture: MultiWindowFixture!
    private var raised: [UInt32] = []
    /// What `observed` read inside the close, once per close.
    private var during: [(key: Bool, main: Bool, holding: Bool)] = []
    private var plainWindows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture(apps: [MultiWindowFixture.chrome, MultiWindowFixture.settings,
                                            Self.whatsapp])
        raised = []
        during = []
        plainWindows = []
        fixture.manager.onRaise = { [weak self] in self?.raised.append($0) }
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        for window in plainWindows { window.close() }
        plainWindows = []
        XCTAssertFalse(CloseFocusHold.isHolding, "a test left the hold up")
        super.tearDown()
    }

    /// The window has the keyboard as far as the app knows: it is front and key.
    private func makeKey(_ controller: StreamWindowController) {
        fixture.manager.noteFront(controller.stream)
        fixture.manager.noteKey(controller.stream)
    }

    /// A window that is not a stream window, standing in for SwiftUI's Deck
    /// and Settings windows: titled, on screen, able to take the keyboard.
    private func plainWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        plainWindows.append(window)
        return window
    }

    /// Closes `controller`'s window and reads `other`'s key and main while
    /// AppKit runs the close.
    private func close(_ controller: StreamWindowController, observing other: NSWindow) throws {
        let closing = try XCTUnwrap(controller.window)
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: closing, queue: nil
        ) { [weak self, weak other] _ in
            MainActor.assumeIsolated {
                guard let other else { return }
                self?.during.append((other.canBecomeKey, other.canBecomeMain, CloseFocusHold.isHolding))
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        closing.close()
    }

    /// [WIN-88] Two Chrome windows with WhatsApp between them: closing the key
    /// Chrome window raises the other Chrome window, not WhatsApp, with no hold.
    func testWIN88_ClosingTheKeyWindowRaisesTheSameAppsNextWindow() throws {
        let older = fixture.open(taskLabel: "Docs")
        let whatsapp = fixture.open(Self.whatsapp)
        let newer = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        makeKey(whatsapp)
        makeKey(newer)
        raised = []

        try close(newer, observing: try XCTUnwrap(older.window))

        XCTAssertEqual(raised, [older.stream], "the same app's next window was not the one raised")
        XCTAssertEqual(during.map(\.holding), [false], "a close with a sibling held key promotion")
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
        raised = []

        c.window?.close()

        XCTAssertEqual(raised, [a.stream])
        XCTAssertEqual(fixture.manager.appWindows(pkg: MultiWindowFixture.chrome.pkg).map(\.stream),
                       [a.stream, b.stream])
    }

    /// [WIN-88] A sibling that is off screen cannot take the keyboard: the
    /// close is the app's last and holds quiet, raising nothing.
    func testWIN88_AnOffScreenSiblingIsSkipped() throws {
        let hidden = fixture.open(taskLabel: "Docs")
        let key = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        let hiddenWindow = try XCTUnwrap(hidden.window)
        hiddenWindow.orderOut(nil)
        makeKey(key)
        raised = []

        try close(key, observing: hiddenWindow)

        XCTAssertEqual(raised, [], "a window off screen was raised")
        XCTAssertEqual(during.map(\.holding), [true], "the app's last visible window did not hold")
        XCTAssertFalse(hiddenWindow.isVisible, "the window off screen was brought back")
    }

    /// [WIN-88] The last window of an app: no other streamed app is raised or
    /// recorded as key, the hold is up only while AppKit closes it, and the
    /// other windows keep their order.
    func testWIN88_TheLastKeyWindowRaisesNoOtherApp() throws {
        let settings = fixture.open(MultiWindowFixture.settings)
        let whatsapp = fixture.open(Self.whatsapp)
        let chrome = fixture.open(taskLabel: "Docs")
        makeKey(settings)
        makeKey(whatsapp)
        makeKey(chrome)
        raised = []

        try close(chrome, observing: try XCTUnwrap(whatsapp.window))

        XCTAssertEqual(raised, [], "closing an app's last window raised another streamed app")
        XCTAssertEqual(during.map(\.holding), [true], "the hold was not up while AppKit closed the window")
        XCTAssertFalse(CloseFocusHold.isHolding, "the hold outlived the close")
        XCTAssertNil(fixture.manager.keyStream, "another stream window is recorded as key")
        XCTAssertEqual(fixture.manager.frontController()?.stream, whatsapp.stream,
                       "the windows left behind changed order")
    }

    /// [WIN-88] While AppKit closes the key window, every other stream window
    /// refuses key and main; afterwards they take them again.
    func testWIN88_OtherStreamWindowsRefuseKeyWhileTheCloseRuns() throws {
        let whatsapp = fixture.open(Self.whatsapp)
        let chrome = fixture.open(taskLabel: "Docs")
        let other = try XCTUnwrap(whatsapp.window)
        XCTAssertTrue(other.canBecomeKey, "a stream window cannot become key at all")
        makeKey(chrome)

        try close(chrome, observing: other)

        let held = try XCTUnwrap(during.first, "the close never ran")
        XCTAssertFalse(held.key, "another streamed app could become key during the close")
        XCTAssertFalse(held.main, "another streamed app could become main during the close")
        XCTAssertTrue(other.canBecomeKey, "the hold outlived the close")
        XCTAssertTrue(other.canBecomeMain, "the hold outlived the close")
    }

    /// [WIN-88] A window that is not a stream window (the Deck, Settings: the
    /// SwiftUI windows) refuses key and main too while the last key stream
    /// window closes, and takes them again after.
    func testWIN88_TheDeckAndSettingsWindowsRefuseKeyWhileTheCloseRuns() throws {
        let deck = plainWindow()
        XCTAssertTrue(deck.canBecomeKey, "the stand-in window cannot become key at all")
        XCTAssertTrue(deck.canBecomeMain, "the stand-in window cannot become main at all")
        let chrome = fixture.open(taskLabel: "Docs")
        makeKey(chrome)
        raised = []

        try close(chrome, observing: deck)

        let held = try XCTUnwrap(during.first, "the close never ran")
        XCTAssertFalse(held.key, "the Deck could become key during the close")
        XCTAssertFalse(held.main, "the Deck could become main during the close")
        XCTAssertEqual(raised, [])
        XCTAssertTrue(deck.canBecomeKey, "the hold outlived the close")
        XCTAssertTrue(deck.canBecomeMain, "the hold outlived the close")
    }

    /// [WIN-88] The hold reaches every window, whatever its class, and only
    /// while it is up.
    func testWIN88_TheHoldGatesEveryWindowAndLiftsCleanly() throws {
        let deck = plainWindow()
        let stream = fixture.open(taskLabel: "Docs")
        let streamWindow = try XCTUnwrap(stream.window)

        CloseFocusHold.setHolding(true)
        XCTAssertFalse(deck.canBecomeKey)
        XCTAssertFalse(deck.canBecomeMain)
        XCTAssertFalse(streamWindow.canBecomeKey)
        XCTAssertFalse(streamWindow.canBecomeMain)
        // A second hold installs nothing twice: lifting it once lifts it.
        CloseFocusHold.setHolding(true)
        CloseFocusHold.setHolding(false)

        XCTAssertTrue(deck.canBecomeKey)
        XCTAssertTrue(deck.canBecomeMain)
        XCTAssertTrue(streamWindow.canBecomeKey)
        XCTAssertTrue(streamWindow.canBecomeMain)
    }

    /// [WIN-88] Closing a window that was not key moves no focus and holds
    /// nothing, even with a sibling of its own.
    func testWIN88_ANonKeyCloseMovesNothing() throws {
        let background = fixture.open(taskLabel: "Docs")
        let sibling = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        let settings = fixture.open(MultiWindowFixture.settings)
        makeKey(settings)
        raised = []

        try close(background, observing: try XCTUnwrap(sibling.window))

        XCTAssertEqual(raised, [])
        XCTAssertEqual(during.map(\.holding), [false], "a non-key close held key promotion")
        XCTAssertEqual(fixture.manager.keyStream, settings.stream)
    }

    /// [WIN-88] With the Deck (or anything that is not a stream window) key,
    /// a stream window closing behind it raises nothing, and the Deck keeps
    /// the right to the keyboard.
    func testWIN88_ACloseWhileTheDeckIsKeyRaisesNothing() throws {
        let deck = plainWindow()
        let background = fixture.open(taskLabel: "Docs")
        let settings = fixture.open(MultiWindowFixture.settings)
        fixture.manager.noteKeyLost(settings.stream)
        fixture.manager.noteKeyLost(background.stream)
        raised = []

        try close(background, observing: deck)

        XCTAssertEqual(raised, [], "a close behind the Deck raised a stream window over it")
        XCTAssertEqual(during.map(\.holding), [false])
        XCTAssertEqual(during.first?.key, true, "a close behind the Deck took the keyboard from it")
    }

    /// [WIN-88] The phone closing the key window follows the person's rule.
    func testWIN88_ThePhonesCloseOfTheKeyWindowFollowsTheRule() throws {
        let older = fixture.open(taskLabel: "Docs")
        let whatsapp = fixture.open(Self.whatsapp)
        let newer = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        makeKey(whatsapp)
        makeKey(newer)
        raised = []

        newer.closeFromRemote()
        XCTAssertEqual(raised, [older.stream])

        makeKey(older)
        raised = []
        older.closeFromRemote()
        XCTAssertEqual(raised, [], "the phone's close of the last Chrome window raised WhatsApp")
        XCTAssertNil(fixture.manager.keyStream, "WhatsApp is recorded as key")
        XCTAssertFalse(CloseFocusHold.isHolding, "the hold outlived the close")
    }

    /// [WIN-88] Every window closing at once (a phone switch) moves no focus
    /// and holds nothing, so the Deck may take the keyboard.
    func testWIN88_ClosingEveryWindowAtOnceMovesNothing() throws {
        let deck = plainWindow()
        let a = fixture.open(taskLabel: "Docs")
        _ = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        fixture.open(Self.whatsapp)
        makeKey(a)
        raised = []
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: a.window, queue: nil
        ) { [weak self, weak deck] _ in
            MainActor.assumeIsolated {
                guard let deck else { return }
                self?.during.append((deck.canBecomeKey, deck.canBecomeMain, CloseFocusHold.isHolding))
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        fixture.manager.closeAll(cause: .phoneSwitched)

        XCTAssertEqual(raised, [])
        XCTAssertEqual(during.map(\.holding), [false], "a bulk close held key promotion")
        XCTAssertEqual(fixture.manager.openStreams, [])
    }

    /// [WIN-88] The Phone Mirror has no same-app window: its key close holds
    /// quiet and raises no app window, and the Deck does not take the keyboard.
    func testWIN88_TheKeyPhoneMirrorHoldsQuiet() throws {
        let deck = plainWindow()
        fixture.open(taskLabel: "Docs")
        let mirror = fixture.manager.openPhoneWindow()
        makeKey(mirror)
        raised = []

        try close(mirror, observing: deck)

        XCTAssertEqual(raised, [], "closing the mirror raised an app window")
        let held = try XCTUnwrap(during.first, "the close never ran")
        XCTAssertTrue(held.holding)
        XCTAssertFalse(held.key, "the Deck could become key while the mirror closed")
        XCTAssertFalse(held.main, "the Deck could become main while the mirror closed")
    }
}
