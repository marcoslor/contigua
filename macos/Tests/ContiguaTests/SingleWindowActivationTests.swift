// Bringing one window forward is one activation of one window (DECK-10,
// DECK-18, WIN-2): macOS 14's single-window activation raises the window the
// app just ordered front, not whichever window was key before. So the target
// window is ordered front first, and only then is the app activated — the Deck
// when the Dock icon or ⌘K asks for it, the stream window when its app does.
//
// `BackgroundMode.onActivateApp` records the activation instead of performing
// it, so a test sees the window order at the exact moment of activation and
// nothing in a test run brings another app forward.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

@MainActor
final class SingleWindowActivationTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        // No real activation from a test run; a test that checks the order
        // replaces this with its own recorder.
        BackgroundMode.onActivateApp = {}
        // Each test brings its own Deck: a closed AppKit window stays in the
        // window list, and DeckWindow.window answers with the first match.
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(DeckWindow.id) == true {
            window.identifier = nil
            window.close()
        }
    }

    override func tearDown() {
        BackgroundMode.onActivateApp = nil
        BackgroundMode.isOn = false
        for window in windows {
            window.identifier = nil
            window.close()
        }
        windows.removeAll()
        pump()
        super.tearDown()
    }

    /// [DECK-10] The Deck is already in front when the app activates: the
    /// activation raises the Deck, never the stream window that was key.
    func testTheDeckIsOrderedFrontBeforeTheAppActivates() throws {
        let deck = makeWindow(id: DeckWindow.id, title: "Contigua")
        let stream = makeWindow(id: "app-stream-test", title: "Maps")
        deck.makeKeyAndOrderFront(nil)
        stream.makeKeyAndOrderFront(nil)
        pump()
        XCTAssertTrue(settles { stream.orderedIndex < deck.orderedIndex },
                      "the stream window is in front before the Dock click")

        var activations = 0
        var orderAtActivation: (deck: Int, stream: Int)?
        BackgroundMode.onActivateApp = {
            activations += 1
            orderAtActivation = (deck.orderedIndex, stream.orderedIndex)
        }

        DeckWindow.show()

        XCTAssertEqual(activations, 1, "the one Deck ask activates the app once")
        XCTAssertTrue(deck.isVisible, "the Deck is on screen")
        let seen = try XCTUnwrap(orderAtActivation, "the app was activated")
        XCTAssertLessThan(seen.deck, seen.stream,
                          "the Deck is in front before activation, so activation raises it")
        XCTAssertLessThan(deck.orderedIndex, stream.orderedIndex,
                          "and the stream window stays where it was")
    }

    /// [DECK-10] Background mode keeps the person's front app: activation
    /// happens only when the app is not in background mode.
    func testActivationIsSkippedInBackgroundModeAndKeptOtherwise() {
        var activations = 0
        BackgroundMode.onActivateApp = { activations += 1 }

        BackgroundMode.isOn = true
        BackgroundMode.activateApp()
        XCTAssertEqual(activations, 0, "background mode never brings the app forward")

        BackgroundMode.isOn = false
        BackgroundMode.activateApp()
        XCTAssertEqual(activations, 1, "the normal app activates once")
    }

    /// [WIN-2] An app window is already in front when the app activates: the
    /// raise puts the target window there, not whichever window had the keys.
    func testAStreamWindowIsOrderedFrontBeforeTheAppActivates() throws {
        let defaults = makeIsolatedDefaults("activation")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        let manager = WindowManager(session: session, defaults: defaults)
        let controller = manager.openOrRaise(pkg: "com.example.app")!
        guard let target = controller.window else { return XCTFail("no stream window") }
        defer { target.close() }
        let other = makeWindow(id: "other-test", title: "Other")
        other.makeKeyAndOrderFront(nil)
        pump()
        XCTAssertTrue(settles { other.orderedIndex < target.orderedIndex },
                      "another window is in front before the raise")

        var orderAtActivation: (target: Int, other: Int)?
        BackgroundMode.onActivateApp = {
            orderAtActivation = (target.orderedIndex, other.orderedIndex)
        }

        let raised = manager.openOrRaise(pkg: "com.example.app")!

        XCTAssertIdentical(raised, controller, "the one window of the app is raised")
        let seen = try XCTUnwrap(orderAtActivation, "the raise activates the app")
        XCTAssertLessThan(seen.target, seen.other,
                          "the stream window is in front before activation, so it is raised")
    }

    private func makeWindow(id: String, title: String) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.title = title
        windows.append(window)
        return window
    }

    private func pump(_ seconds: TimeInterval = 0.2) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }
}
