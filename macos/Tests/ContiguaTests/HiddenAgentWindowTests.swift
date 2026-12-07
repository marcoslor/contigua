// MCP-127: `open_app` and `send_link` with `hidden: true` open a window that
// streams but is never on screen, never key and never front until the person
// chooses Show in the Deck's Agents section (DECK-36). It pauses between calls
// (WIN-18 counts it as fully covered) and the agent hold keeps it live from each
// call's start until 15 s after (MCP-22). `screenshot` and `ui_tree` work on
// it. `hidden` on a raise of a window already on screen changes nothing.
//
// The fake phone has no encoder: an open answers at its (shortened) bound with
// `state: "opening"`, and a screenshot has no frame to decode, so its proof here
// is the keyframe it asks for on a live window; e2e `mcp-hidden` decodes one.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class HiddenAgentWindowTests: XCTestCase {
    private var fixture: TypeTextFixture!
    private var steps: [UInt32: [WindowFront.Step]] = [:]
    private var person: NSWindow?

    override func setUp() async throws {
        try await super.setUp()
        fixture = try TypeTextFixture()
        steps = [:]
        fixture.controller.windows.onFrontStep = { [weak self] stream, step in
            self?.steps[stream, default: []].append(step)
        }
    }

    override func tearDown() async throws {
        person?.close()
        person = nil
        for stream in fixture.controller.windows.openStreams {
            fixture.controller.windows.controller(for: stream)?.window?.close()
        }
        fixture.close()
        fixture = nil
        try await super.tearDown()
    }

    private var windows: WindowManager { fixture.controller.windows }

    /// Another Mac app's window stands in for what the person types in.
    private func keyWindowOfThePerson() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        person = window
        return window
    }

    /// An open's call, answered at a 1 s bound (the fake phone sends no frame).
    private func open(_ tool: String, _ arguments: [String: Any]) async throws -> (StreamWindowController, [String: Any]) {
        var host = MCPToolHost(controller: fixture.controller)
        host.openBound = .seconds(1)
        let before = Set(windows.openStreams)
        var args = arguments
        args["wait"] = "none"
        args["observe"] = "none"
        let (answer, _) = await fixture.call(tool, args, host: host)
        XCTAssertEqual(answer["isError"] as? Bool, false, "\(tool) failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
        let id = try XCTUnwrap(structured["window"] as? Int, "\(structured)")
        let controller = try XCTUnwrap(windows.controller(for: UInt32(id)))
        if before.contains(UInt32(id)) { XCTAssertEqual(structured["opened"] as? String, "raised") }
        return (controller, structured)
    }

    private func assertNeverShown(_ controller: StreamWindowController, keyBefore: NSWindow?, _ what: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(steps[controller.stream], "[MCP-127] \(what) took steps to the front: \(steps[controller.stream] ?? [])",
                     file: file, line: line)
        XCTAssertFalse(controller.window?.isVisible == true, "[MCP-127] \(what) is on screen", file: file, line: line)
        XCTAssertFalse(controller.window?.isKeyWindow == true, "[MCP-127] \(what) is key", file: file, line: line)
        XCTAssertFalse(onScreen(controller.window), "[MCP-127] \(what) is in the WindowServer's on-screen list",
                       file: file, line: line)
        XCTAssertNotEqual(windows.frontController()?.stream, controller.stream,
                          "[MCP-127] \(what) is the front window", file: file, line: line)
        XCTAssertTrue(NSApp.keyWindow === keyBefore, "[MCP-127] \(what) moved the keyboard", file: file, line: line)
    }

    /// The WindowServer's own answer: is the window in its on-screen list?
    /// (`NSApp.orderedWindows` also lists windows that were never ordered in.)
    private func onScreen(_ window: NSWindow?) -> Bool {
        guard let window, window.windowNumber > 0 else { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
    }

    private func row(_ stream: UInt32) -> DeckAgentRow? {
        fixture.controller.deckAgentRows.first { $0.stream == stream }
    }

    func testMCP127_AHiddenOpenAppIsNeverOnScreenOrKeyUntilShow() async throws {
        let live = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        _ = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]

        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        XCTAssertNotEqual(clock.stream, live.stream)
        XCTAssertEqual(fixture.sent("window.open").filter { $0.int("stream") == Int(clock.stream) }.count, 1,
                       "[MCP-127] a hidden open does not stream (one window.open)")
        assertNeverShown(clock, keyBefore: keyBefore, "the hidden open_app window")
        XCTAssertEqual(row(clock.stream)?.state, .hidden, "[MCP-127] the Agents section does not list it as hidden")

        // The agent's later calls never show it; only Show does.
        _ = await fixture.call("ui_tree", ["window": Int(clock.stream)], clearSent: false)
        assertNeverShown(clock, keyBefore: keyBefore, "the hidden window after a ui_tree")

        fixture.controller.deckAgentAct(.show, stream: clock.stream)
        XCTAssertEqual(steps[clock.stream], [.orderFrontRegardless],
                       "[MCP-127] Show is not MCP-125's steps (never key, never activating)")
        XCTAssertTrue(clock.window?.isVisible == true, "[MCP-127] Show left the window hidden")
        let listed = await fixture.wait(until: { self.onScreen(clock.window) }, timeout: 3)
        XCTAssertTrue(listed, "[MCP-127] Show left the window out of the WindowServer's on-screen list")
        XCTAssertFalse(clock.window?.isKeyWindow == true, "[MCP-127] Show made the window key")
        XCTAssertTrue(NSApp.keyWindow === keyBefore, "[MCP-127] Show took the keyboard")
        XCTAssertEqual(row(clock.stream)?.state, .onScreen, "[MCP-127] the row still says Hidden after Show")
    }

    func testMCP127_AHiddenSendLinkIsNeverOnScreenUntilShow() async throws {
        _ = try await fixture.liveWindow()
        _ = keyWindowOfThePerson()
        let keyBefore = NSApp.keyWindow
        steps = [:]

        let (link, _) = try await open("send_link", ["url": "https://example.com", "hidden": true])
        XCTAssertEqual(fixture.sent("link.open").count, 1, "[MCP-127] a hidden send_link sends no link.open")
        assertNeverShown(link, keyBefore: keyBefore, "the hidden send_link window")
        XCTAssertEqual(row(link.stream)?.state, .hidden)

        fixture.controller.deckAgentAct(.show, stream: link.stream)
        XCTAssertTrue(link.window?.isVisible == true, "[MCP-127] Show left the link window hidden")
        XCTAssertEqual(steps[link.stream], [.orderFrontRegardless])
    }

    func testMCP127_AHiddenWindowPausesOutsideTheHoldAndIsLiveDuringIt() async throws {
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        let id = Int(clock.stream)
        let ended = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(AgentHold.isHeld(clock.agentHold), "[MCP-127] the opening call does not hold its hidden window")
        XCTAssertFalse(clock.isPaused, "[MCP-127] the hidden window paused during its opening call's hold")
        XCTAssertTrue(fixture.sent("window.pause").filter { $0.int("stream") == id }.isEmpty,
                      "[MCP-127] window.pause went out during the hold")

        clock.tickFrameWatchdog(at: ended + AgentHold.holdSeconds - 0.5)
        XCTAssertFalse(clock.isPaused, "[MCP-127] the hidden window paused before the hold ended")
        clock.tickFrameWatchdog(at: ended + AgentHold.holdSeconds + 0.5)
        XCTAssertTrue(clock.isPaused, "[MCP-127] a hidden window is not paused once the hold ends (WIN-18: fully covered)")
        let paused = await fixture.wait { !self.fixture.sent("window.pause").filter { $0.int("stream") == id }.isEmpty }
        XCTAssertTrue(paused, "[MCP-127] the hold's end sent no window.pause")
        XCTAssertEqual(fixture.sent("window.pause").filter { $0.int("stream") == id }.count, 1,
                       "[MCP-127] the hold's end sent more than one window.pause")

        // The next call resumes it for its hold, and it answers.
        let (tree, _) = await fixture.call("ui_tree", ["window": id])
        XCTAssertEqual(tree["isError"] as? Bool, false, "[MCP-127] ui_tree on a hidden window failed: \(tree)")
        XCTAssertFalse(clock.isPaused, "[MCP-127] a call on a hidden window does not make it live")
        let resumed = await fixture.wait { !self.fixture.sent("window.resume").filter { $0.int("stream") == id }.isEmpty }
        XCTAssertTrue(resumed, "[MCP-127] the call sent no window.resume")
        XCTAssertFalse(clock.window?.isVisible == true, "[MCP-127] the call put the hidden window on screen")
    }

    func testMCP127_ScreenshotAndUITreeAnswerOnAHiddenWindow() async throws {
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        clock.noteFirstFrame()
        let id = Int(clock.stream)
        fixture.treeNodes = [["id": 1, "text": "Alarm", "cls": "android.widget.TextView",
                              "b": [0, 0, 100, 40]]]

        let (tree, _) = await fixture.call("ui_tree", ["window": id])
        XCTAssertEqual(tree["isError"] as? Bool, false, "[MCP-127] ui_tree on a hidden window failed: \(tree)")
        XCTAssertFalse(fixture.sent("ui.tree").isEmpty, "[MCP-127] ui_tree never read the hidden window")

        let (shot, _) = await fixture.call("screenshot", ["window": id])
        XCTAssertFalse(fixture.sent("window.keyframe").filter { $0.int("stream") == id }.isEmpty,
                       "[MCP-127] screenshot asked no fresh keyframe of the hidden window (MCP-60)")
        // No encoder here: the answer is MCP-61's no_frame for a live window,
        // never a refusal for being hidden.
        if shot["isError"] as? Bool == true {
            let error = try XCTUnwrap(errorObject(shot), "\(shot)")
            XCTAssertEqual(error["code"] as? String, "no_frame", "[MCP-127] \(shot)")
            XCTAssertEqual(error["state"] as? String, "live", "[MCP-127] the hidden window was not live for its screenshot")
        }
        XCTAssertFalse(clock.window?.isVisible == true, "[MCP-127] a screenshot put the hidden window on screen")
    }

    func testMCP127_HiddenOnARaiseOfAWindowOnScreenChangesNothing() async throws {
        let settings = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"]])
        _ = keyWindowOfThePerson()
        steps = [:]

        let (raised, _) = try await open("open_app", ["app": "Settings", "hidden": true])
        XCTAssertEqual(raised.stream, settings.stream)
        XCTAssertEqual(steps[settings.stream], [.orderFrontRegardless],
                       "[MCP-127] hidden changed MCP-125's raise of a window on screen")
        XCTAssertTrue(settings.window?.isVisible == true, "[MCP-127] hidden took a window on screen off it")
        XCTAssertFalse(settings.isAgentHidden)
    }

    func testMCP127_HiddenOnARaiseOfAHiddenWindowLeavesItHidden() async throws {
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        steps = [:]
        let (again, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        XCTAssertEqual(again.stream, clock.stream, "[MCP-127] a second hidden open_app made another window")
        XCTAssertNil(steps[clock.stream], "[MCP-127] a hidden raise of a hidden window brought it front")
        XCTAssertFalse(clock.window?.isVisible == true)
    }

    func testMCP127_KeepShowsAHiddenWindowFirst() async throws {
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        fixture.controller.deckAgentAct(.keep, stream: clock.stream)
        XCTAssertTrue(clock.window?.isVisible == true, "[MCP-127] a kept hidden window stayed out of sight")
        XCTAssertEqual(windows.ledger.openedBy(clock.stream, asker: nil), "person", "[DECK-36] Keep did not keep")
        XCTAssertNil(row(clock.stream), "[DECK-36] a kept window stays in the Agents section")
    }

    private func errorObject(_ result: [String: Any]) -> [String: Any]? {
        guard let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return object["error"] as? [String: Any]
    }
}
