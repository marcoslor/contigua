// MCP-125: an agent's `open_app` and `send_link`, whether they open a window
// or raise one, bring it in front without the keyboard: the window that was
// key stays key and Contigua is not activated. WIN-2: a Deck open still makes
// its window key and activates.
//
// A test process is never the active app, so AppKit's own key window cannot
// prove the rule on every runner: the steps the manager took (`onFrontStep`)
// are the proof, beside the real window order and the key window where the
// runner has one.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AgentWindowFrontTests: XCTestCase {
    private var fixture: TypeTextFixture!
    private var steps: [UInt32: [WindowFront.Step]] = [:]
    private var other: NSWindow!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try TypeTextFixture()
        steps = [:]
        fixture.controller.windows.onFrontStep = { [weak self] stream, step in
            self?.steps[stream, default: []].append(step)
        }
    }

    override func tearDown() async throws {
        other?.close()
        other = nil
        for stream in fixture.controller.windows.openStreams {
            fixture.controller.windows.controller(for: stream)?.window?.close()
        }
        fixture.close()
        fixture = nil
        try await super.tearDown()
    }

    /// The person's window, key as far as AppKit allows: another Mac app's
    /// window stands in for the terminal the person types in.
    private func keyWindowOfThePerson() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        other = window
        return window
    }

    private func isInFront(_ window: NSWindow?, of other: NSWindow) -> Bool {
        let order = NSApp.orderedWindows
        guard let window, let mine = order.firstIndex(of: window) else { return false }
        guard let theirs = order.firstIndex(of: other) else { return true }
        return mine < theirs
    }

    /// The call runs while the test reads the window it made; closing that
    /// window ends the call (it answers `closed`), so no test waits the open bound.
    private func callUntilAWindowAppears(_ tool: String, _ arguments: [String: Any],
                                         before: Set<UInt32>) async throws -> StreamWindowController {
        let fixture = self.fixture!
        let call = Task { await fixture.call(tool, arguments) }
        let appeared = await fixture.wait { !Set(fixture.controller.windows.openStreams).subtracting(before).isEmpty }
        XCTAssertTrue(appeared, "\(tool) opened no window")
        let stream = try XCTUnwrap(Set(fixture.controller.windows.openStreams).subtracting(before).first)
        let controller = try XCTUnwrap(fixture.controller.windows.controller(for: stream))
        addTeardownBlock { @MainActor [weak controller] in
            controller?.window?.close()
            _ = await call.value
        }
        return controller
    }

    private func assertAgentFront(_ controller: StreamWindowController, keyBefore: NSWindow?, person: NSWindow,
                                  _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let taken = steps[controller.stream] ?? []
        XCTAssertFalse(taken.contains(.makeKeyAndOrderFront), "[MCP-125] \(what) made the window key: \(taken)",
                       file: file, line: line)
        XCTAssertFalse(taken.contains(.activateApp), "[MCP-125] \(what) activated Contigua: \(taken)",
                       file: file, line: line)
        XCTAssertTrue(taken.contains(.orderFrontRegardless), "[MCP-125] \(what) never ordered the window front: \(taken)",
                      file: file, line: line)
        XCTAssertTrue(controller.window?.isVisible == true, "[MCP-125] \(what): the window is not on screen",
                      file: file, line: line)
        XCTAssertTrue(isInFront(controller.window, of: person), "[MCP-125] \(what): the window is not in front",
                      file: file, line: line)
        XCTAssertTrue(NSApp.keyWindow === keyBefore, "[MCP-125] \(what): the key window changed",
                      file: file, line: line)
        XCTAssertFalse(controller.window?.isKeyWindow == true, "[MCP-125] \(what): the window is key",
                       file: file, line: line)
    }

    func testMCP125_OpenAppLeavesTheKeyboardWhereItWas() async throws {
        let live = try await fixture.liveWindow()
        let person = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])

        let clock = try await callUntilAWindowAppears("open_app", ["app": "Clock", "wait": "none", "observe": "none"],
                                                      before: [live.stream])
        assertAgentFront(clock, keyBefore: keyBefore, person: person, "open_app (new window)")
    }

    func testMCP125_SendLinkLeavesTheKeyboardWhereItWas() async throws {
        let live = try await fixture.liveWindow()
        let person = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]

        let link = try await callUntilAWindowAppears("send_link", ["url": "https://example.com", "wait": "none",
                                                                   "observe": "none"], before: [live.stream])
        assertAgentFront(link, keyBefore: keyBefore, person: person, "send_link")
    }

    func testMCP125_OpenAppRaisingAWindowLeavesTheKeyboardWhereItWas() async throws {
        let settings = try await fixture.liveWindow()
        let person = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"]])

        let (answer, _) = await fixture.call("open_app", ["app": "Settings", "wait": "none", "observe": "none"])
        XCTAssertEqual((answer["structuredContent"] as? [String: Any])?["opened"] as? String, "raised", "\(answer)")
        assertAgentFront(settings, keyBefore: keyBefore, person: person, "open_app (raise)")
    }

    func testMCP125_AMinimisedWindowComesBackWithoutTheKeyboard() async throws {
        let settings = try await fixture.liveWindow()
        let window = try XCTUnwrap(settings.window)
        window.miniaturize(nil)
        // The Dock animation is asynchronous.
        let docked = await fixture.wait { window.isMiniaturized }
        XCTAssertTrue(docked, "the window is in the Dock")
        let person = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"]])

        _ = await fixture.call("open_app", ["app": "Settings", "wait": "none", "observe": "none"])
        XCTAssertEqual(steps[settings.stream], [.deminiaturize, .keepKey, .orderFrontRegardless])
        assertAgentFront(settings, keyBefore: keyBefore, person: person, "open_app (minimised raise)")
    }

    func testWIN2_ADeckOpenStillMakesItsWindowKeyAndActivates() async throws {
        let settings = try await fixture.liveWindow()
        let raised = steps[settings.stream] ?? []
        XCTAssertTrue(raised.contains(.makeKeyAndOrderFront), "[WIN-2] the Deck's open did not make the window key: \(raised)")
        XCTAssertTrue(raised.contains(.activateApp), "[WIN-2] the Deck's open did not activate Contigua: \(raised)")
        steps = [:]
        _ = keyWindowOfThePerson()

        // The Deck's tile opens or raises through the same function (WIN-2).
        fixture.controller.windows.openOrRaise(pkg: "com.android.settings")
        XCTAssertEqual(steps[settings.stream], [.makeKeyAndOrderFront, .activateApp], "[WIN-2] a Deck raise")
    }
}
