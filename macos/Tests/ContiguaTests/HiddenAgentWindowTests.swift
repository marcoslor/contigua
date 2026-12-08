// MCP-127: `open_app` and `send_link` with `hidden: true` open a window that
// streams but is never on screen, never key and never front until the person
// chooses Show in the Deck's Agents section (DECK-36). It pauses between calls
// (WIN-18 counts it as fully covered) and the agent hold keeps it live from each
// call's start until 15 s after (MCP-22). `screenshot` and `ui_tree` work on
// it. `hidden` on a raise of a window already on screen changes nothing. The
// person's explicit raise (a Deck tile, the Dock, a window menu row) shows it
// the WIN-2 way; an implicit raise (a task the app started, the close-focus
// raise, ⌘`) leaves it hidden (HiddenAgentWindowRaiseTests).
//
// The fake phone has no encoder: an open answers at its (shortened) bound with
// `state: "opening"`, and a screenshot has no frame to decode, so its proof here
// is the keyframe it asks for on a live window; e2e `mcp-hidden` decodes one.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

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

    func testMCP127_ADockClickShowsAHiddenWindowTheWIN2Way() async throws {
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let (clock, _) = try await open("open_app", ["app": "Clock", "hidden": true])
        let ended = ProcessInfo.processInfo.systemUptime
        clock.tickFrameWatchdog(at: ended + AgentHold.holdSeconds + 0.5)
        XCTAssertTrue(clock.isPaused, "the hidden window is paused once the hold ends")

        // The Dock shim bound to the window is clicked (what DockApps.onOpen
        // runs). The binding watches its pid, so a live one stands in for the
        // shim's.
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        fixture.controller.dockApps.bind(pid: pid, stream: clock.stream, pkg: "com.android.deskclock")
        steps = [:]
        fixture.controller.openFromDock(deviceId: "phone-1", pkg: "com.android.deskclock", pid: pid)

        XCTAssertEqual(steps[clock.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[MCP-127] the Dock's raise of a hidden window is not WIN-2's steps")
        XCTAssertFalse(clock.isAgentHidden, "[MCP-127] a Dock click left the window's state hidden")
        XCTAssertTrue(clock.window?.isVisible == true, "[MCP-127] a Dock click left the window off screen")
        XCTAssertEqual(row(clock.stream)?.state, .onScreen, "[MCP-127] the row still says Hidden after a Dock click")
        // A test process is never the active app: the window cannot be key,
        // and whatever the person has in front on this Mac may cover it, so
        // AppKit's occlusion here is the desktop's. What is fixed is the rule:
        // once its occlusion is reported, the shown window pauses exactly as
        // WIN-18 says for any window on screen, never as a hidden one (which
        // pauses whatever its inputs say).
        let window = try XCTUnwrap(clock.window)
        clock.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification,
                                                         object: window))
        let visible = window.occlusionState.contains(.visible)
        let byWIN18 = StreamPause.shouldPause(miniaturized: window.isMiniaturized, key: window.isKeyWindow,
                                              main: window.isMainWindow, occludedVisible: visible,
                                              menuTracking: MenuTracking.isTracking, agentHold: false, hidden: false)
        XCTAssertEqual(clock.isPaused, byWIN18,
                       "[MCP-127] after a Dock click the window pauses as a hidden one, not by WIN-18 (visible: \(visible))")
    }

    private func errorObject(_ result: [String: Any]) -> [String: Any]? {
        guard let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return object["error"] as? [String: Any]
    }
}

/// MCP-127: which raises show a hidden window. The person's explicit raise (a
/// Deck tile, a window menu row) shows it the WIN-2 way, a hand-over (MCP-126)
/// with the keyboard; a task the app
/// started, the close-focus raise (WIN-88) and Next Window ⌘` (WIN-30) leave
/// it hidden and take no step.
@MainActor
final class HiddenAgentWindowRaiseTests: XCTestCase {
    private var fixture: MultiWindowFixture!
    private var steps: [UInt32: [WindowFront.Step]] = [:]
    private var raised: [UInt32] = []

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
        steps = [:]
        raised = []
        fixture.manager.onFrontStep = { [weak self] stream, step in
            self?.steps[stream, default: []].append(step)
        }
        fixture.manager.onRaise = { [weak self] in self?.raised.append($0) }
    }

    override func tearDown() {
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    private var manager: WindowManager { fixture.manager }
    private let chrome = MultiWindowFixture.chrome.pkg

    /// An agent's `open_app` with `hidden: true`: the app's first window, or
    /// one more when the app has one.
    private func hiddenWindow(_ pkg: String = MultiWindowFixture.chrome.pkg,
                              file: StaticString = #filePath, line: UInt = #line) throws -> AppWindowController {
        let window = try XCTUnwrap(manager.opening(by: .client(MCPClientID(1)), hidden: true) {
            manager.appWindows(pkg: pkg).isEmpty ? manager.openOrRaise(pkg: pkg)! : manager.openAdditional(pkg: pkg)
        }, file: file, line: line)
        window.noteFirstFrame()
        XCTAssertTrue(window.isAgentHidden, "the agent's window opened hidden", file: file, line: line)
        steps = [:]
        raised = []
        return window
    }

    private func assertStillHidden(_ window: AppWindowController, _ what: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(steps[window.stream], "[MCP-127] \(what) took steps for a hidden window: \(steps[window.stream] ?? [])",
                     file: file, line: line)
        XCTAssertFalse(raised.contains(window.stream), "[MCP-127] \(what) raised a hidden window", file: file, line: line)
        XCTAssertTrue(window.isAgentHidden, "[MCP-127] \(what) showed a hidden window", file: file, line: line)
        XCTAssertFalse(window.window?.isVisible == true, "[MCP-127] \(what) put a hidden window on screen",
                       file: file, line: line)
    }

    func testMCP127_ATaskTheAppStartedLeavesAHiddenWindowHidden() throws {
        let settings = try hiddenWindow(MultiWindowFixture.settings.pkg)
        // The agent taps a link inside its hidden window and the app's task
        // lands in that same window (WIN-89's raise).
        let target = manager.noteTaskArrival(stream: settings.stream, taskId: 42, pkg: settings.pkg,
                                             label: "Wi-Fi", targetStream: settings.stream)
        XCTAssertEqual(target?.stream, settings.stream)
        assertStillHidden(settings, "a task the app started in its window")

        // Another app's task for an app whose only window is hidden.
        let chromeWindow = fixture.open(taskLabel: "Docs")
        steps = [:]
        raised = []
        let other = manager.noteTaskArrival(stream: chromeWindow.stream, taskId: 43, pkg: settings.pkg, label: nil)
        XCTAssertEqual(other?.stream, settings.stream)
        assertStillHidden(settings, "another app's task for the hidden window's app")
    }

    func testMCP127_ClosingTheKeyWindowNeverRaisesAHiddenSibling() throws {
        let person = fixture.open(taskLabel: "Docs")
        let hidden = try hiddenWindow()
        manager.noteFront(person.stream)
        manager.noteKey(person.stream)
        steps = [:]
        raised = []

        person.window?.close()

        XCTAssertEqual(raised, [], "[MCP-127] the close-focus raise (WIN-88) raised something")
        assertStillHidden(hidden, "the close-focus raise")
    }

    func testMCP127_NextWindowSkipsAHiddenWindow() throws {
        let person = fixture.open(taskLabel: "Docs")
        let hidden = try hiddenWindow()
        manager.noteFront(person.stream)
        manager.noteKey(person.stream)
        XCTAssertFalse(manager.canCycleWindows, "[MCP-127] ⌘` counts a hidden window")
        XCTAssertNil(manager.cycleWindows(pkg: chrome), "[MCP-127] ⌘` went to a hidden window")
        assertStillHidden(hidden, "⌘`")

        let other = try XCTUnwrap(fixture.add(taskLabel: "Mail"))
        manager.noteKey(other.stream)
        steps = [:]
        raised = []
        let first = manager.cycleWindows(pkg: chrome)?.stream
        let second = manager.cycleWindows(pkg: chrome)?.stream
        XCTAssertEqual(Set([first, second].compactMap { $0 }), [person.stream, other.stream],
                       "[MCP-127] ⌘` does not cycle the windows on screen")
        assertStillHidden(hidden, "⌘` among windows on screen")
    }

    func testMCP126_MCP127_AHandOverShowsAHiddenWindowWithTheKeyboard() throws {
        let hidden = try hiddenWindow()
        manager.handOver(hidden.stream, reason: "Log in with your account, then press Done.")
        XCTAssertEqual(steps[hidden.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[MCP-126] [MCP-127] a hand-over of a hidden window is not the hand-over's steps")
        XCTAssertFalse(hidden.isAgentHidden, "[MCP-127] a hand-over left the window's state hidden")
        XCTAssertTrue(hidden.window?.isVisible == true, "[MCP-126] a hand-over left the window off screen")
        XCTAssertEqual(manager.agentWindowRows().first { $0.stream == hidden.stream }?.state, .waiting,
                       "[MCP-127] the row says Hidden while the person has the window")

        // Past the agent hold the window pauses by WIN-18 as any window on
        // screen (the test process is never active, so not key), never as a
        // hidden one, which pauses whatever its inputs say.
        hidden.tickFrameWatchdog(at: ProcessInfo.processInfo.systemUptime + AgentHold.holdSeconds + 1)
        let window = try XCTUnwrap(hidden.window)
        let byWIN18 = StreamPause.shouldPause(miniaturized: window.isMiniaturized, key: window.isKeyWindow,
                                              main: window.isMainWindow,
                                              occludedVisible: window.occlusionState.contains(.visible),
                                              menuTracking: MenuTracking.isTracking, agentHold: false, hidden: false)
        XCTAssertEqual(hidden.isPaused, byWIN18, "[MCP-127] a handed-over window pauses as a hidden one")
    }

    func testMCP127_PickingAHiddenWindowsMenuRowShowsItTheWIN2Way() throws {
        fixture.open(taskLabel: "Docs")
        let hidden = try hiddenWindow()
        let row = try XCTUnwrap(manager.windowMenuRows(pkg: chrome).first { $0.action == .raise(stream: hidden.stream) },
                                "the app's window menu lists the hidden window")
        XCTAssertTrue(manager.pickWindowMenuRow(row, pkg: chrome))
        XCTAssertEqual(steps[hidden.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[MCP-127] a menu row's raise of a hidden window is not WIN-2's steps")
        XCTAssertFalse(hidden.isAgentHidden, "[MCP-127] picking its row left the window hidden")
        XCTAssertTrue(hidden.window?.isVisible == true)
    }

    func testMCP127_TheDeckTileShowsAnAppsOnlyHiddenWindow() throws {
        let hidden = try hiddenWindow()
        XCTAssertEqual(manager.openOrRaise(pkg: chrome)!.stream, hidden.stream)
        XCTAssertEqual(steps[hidden.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[MCP-127] the Deck tile's raise of a hidden window is not WIN-2's steps")
        XCTAssertFalse(hidden.isAgentHidden, "[MCP-127] the Deck tile left the window hidden")
        XCTAssertTrue(hidden.window?.isVisible == true)
    }
}
