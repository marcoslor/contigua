// MCP-126: `ask_person` through the real dispatcher, host and window manager,
// against the fake phone. The window comes front with the keyboard, the band
// shows "Your turn" with the agent's reason and Done, every agent is locked
// out of the window (nothing reaches the phone) until Done or the window's
// close, the call's 50 s bound answers `still_waiting` on an injected clock,
// and a disconnect leaves the window open as the person's.
//
// A test process is never the active app, so the steps the manager took
// (`onFrontStep`) are the proof of "key and activated", beside the key window
// where the runner has one.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// The `ask_person` bound's clock: the test fires it; nothing waits 50 s.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var firedCount = 0
    private var asked: [Duration] = []

    func fire() { lock.withLock { firedCount += 1 } }
    var bounds: [Duration] { lock.withLock { asked } }

    /// Sleeps until the next `fire()` after the call, or until cancelled.
    var sleep: @Sendable (Duration) async -> Void {
        { [self] bound in
            let start = lock.withLock { () -> Int in
                asked.append(bound)
                return firedCount
            }
            while lock.withLock({ firedCount }) == start, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))  // real-time: polls the test's own clock, never the 50 s bound
            }
        }
    }
}

@MainActor
final class AskPersonTests: XCTestCase {
    private var fixture: TypeTextFixture!
    private var steps: [UInt32: [WindowFront.Step]] = [:]
    private var other: NSWindow?
    private let clock = ManualClock()
    private let c1 = MCPClientID(1)
    private let c2 = MCPClientID(2)
    private let reason = "Log in with your account, then press Done."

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

    private var windows: WindowManager { fixture.controller.windows }

    private var host: MCPToolHost {
        var host = MCPToolHost(controller: fixture.controller)
        host.handOverSleep = clock.sleep
        return host
    }

    /// The structured answer of a `tools/call`, or its error object.
    private func structured(_ result: [String: Any]) -> [String: Any] {
        (result["structuredContent"] as? [String: Any]) ?? [:]
    }

    private func errorCode(_ result: [String: Any]) -> String? {
        guard result["isError"] as? Bool == true,
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return (object["error"] as? [String: Any])?["code"] as? String
    }

    /// Starts `ask_person` on `window` and waits until it is waiting.
    private func askPerson(_ window: StreamWindowController, reason: String? = nil,
                           client: MCPClientID? = nil) async -> Task<([String: Any], [String]), Never> {
        let fixture = self.fixture!
        let host = self.host
        let before = windows.handOvers.waiterCount(window.stream)
        let asked = clock.bounds.count
        let arguments: [String: Any] = ["window": Int(window.stream), "reason": reason ?? self.reason]
        let call = Task { await fixture.call("ask_person", arguments, client: client ?? c1, host: host) }
        let waiting = await fixture.wait { self.windows.handOvers.waiterCount(window.stream) > before }
        XCTAssertTrue(waiting, "ask_person never started waiting")
        // The bound's timer is its own task: on a slow runner it starts after
        // the waiter is queued, so a fire() before it would be missed.
        let timing = await fixture.wait { self.clock.bounds.count > asked }
        XCTAssertTrue(timing, "ask_person's bound never started")
        return call
    }

    /// The person's own key window, another app's stand-in.
    private func keyWindowOfThePerson() {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        other = window
    }

    /// An app window an agent (client 1) opened, live.
    private func agentsWindow() async throws -> StreamWindowController {
        _ = try await fixture.liveWindow()
        let clock = windows.opening(by: .client(c1)) { windows.openOrRaise(pkg: "com.android.deskclock")! }
        clock.noteFirstFrame()
        return clock
    }

    func testMCP126_TheWindowBecomesKeyAndContiguaActivates() async throws {
        let window = try await fixture.liveWindow()
        keyWindowOfThePerson()
        steps = [:]

        let call = await askPerson(window)
        XCTAssertEqual(steps[window.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[MCP-126] the hand-over did not make the window key and activate Contigua")
        XCTAssertTrue(window.window?.isVisible == true)
        if NSApp.isActive {
            XCTAssertTrue(window.window?.isKeyWindow == true, "[MCP-126] the window is not key")
        }
        windows.handOverDone(window.stream)
        let (result, _) = await call.value
        XCTAssertEqual(structured(result)["answer"] as? String, "done", "\(result)")
    }

    func testMCP126_TheBandShowsYourTurnWithTheReasonInQuotesAndDone() async throws {
        let window = try await fixture.liveWindow()
        XCTAssertTrue(window.chrome.handOverStrip.isHidden)

        let call = await askPerson(window)
        let strip = window.chrome.handOverStrip
        XCTAssertFalse(strip.isHidden, "[MCP-126] no \"Your turn\" strip")
        XCTAssertEqual(strip.quoteText, "AI agent: \u{201C}\(reason)\u{201D}",
                       "[MCP-126] the reason is not the agent's quoted words")
        XCTAssertEqual(strip.doneButton.title, "Done")
        XCTAssertEqual(strip.accessibilityLabel() ?? "", "Your turn. AI agent: \u{201C}\(reason)\u{201D}")
        XCTAssertGreaterThan(strip.frame.height, 0)
        XCTAssertTrue(window.chrome.contentRect.contains(strip.frame), "the strip hangs inside the picture")
        let marker = window.chrome.actionsForTesting.first
        XCTAssertEqual(marker?.kind, .agent, "[MCP-126] the waiting marker does not lead the bar")
        XCTAssertEqual(marker?.symbol, "hand.raised")
        XCTAssertEqual(marker?.help, "An AI agent is waiting for you")
        XCTAssertEqual(window.agentMenu().items.first?.title, HandOverCopy.waitingLine)

        // The person's Done: the real button.
        strip.doneButton.performClick(nil)
        let (result, _) = await call.value
        XCTAssertEqual(structured(result)["answer"] as? String, "done", "\(result)")
        XCTAssertTrue(strip.isHidden, "[MCP-126] the strip stayed after Done")
        XCTAssertNotEqual(window.chrome.actionsForTesting.first?.symbol, "hand.raised",
                          "[MCP-126] the waiting marker stayed after Done")
        XCTAssertFalse(windows.personHas(window.stream))
    }

    func testMCP126_ReadsInputAndCloseAreRefusedAndNothingReachesThePhone() async throws {
        let window = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"]])
        let id = Int(window.stream)
        let call = await askPerson(window)
        let touches = fixture.touches

        let calls: [(String, [String: Any])] = [
            ("ui_tree", ["window": id]),
            ("ui_tree", ["window": id, "wait": "settle"]),
            ("screenshot", ["window": id]),
            ("wait", ["window": id, "ms": 10]),
            ("wait", ["window": id, "text": "OK"]),
            ("tap", ["window": id, "x": 0.5, "y": 0.5]),
            ("tap", ["window": id, "ref": "e3"]),
            ("swipe", ["window": id, "direction": "up"]),
            ("type_text", ["window": id, "text": "4111"]),
            ("press_key", ["window": id, "key": "enter"]),
            ("send_link", ["url": "https://example.com", "window": id]),
            ("close_window", ["window": id]),
            ("close_window", ["window": id, "force": true]),
        ]
        for (tool, arguments) in calls {
            for client in [c1, c2] {
                let (result, lines) = await fixture.call(tool, arguments, client: client, host: host)
                XCTAssertEqual(errorCode(result), "person_has_it", "[MCP-126] \(tool) \(arguments): \(result)")
                XCTAssertEqual(fixture.sentTypes(), [], "[MCP-126] \(tool) sent something to the phone")
                XCTAssertEqual(lines.count, 1)
                XCTAssertTrue(lines.allSatisfy { $0.contains("code=person_has_it") }, "\(lines)")
            }
        }
        // open_app that raises the window reads nothing of it.
        let (raised, _) = await fixture.call("open_app", ["app": "Settings"], host: host)
        XCTAssertEqual(errorCode(raised), "person_has_it", "[MCP-126] open_app raising it: \(raised)")
        let reads: Set<String> = ["ui.tree", "ui.settle", "ui.press", "ui.type", "ui.scroll", "link.navigate",
                                  "window.close", "key", "text", "nav"]
        XCTAssertTrue(reads.isDisjoint(with: fixture.sentTypes()), "\(fixture.sentTypes())")
        XCTAssertEqual(fixture.touches, touches, "[MCP-126] a touch reached the phone")
        XCTAssertNotNil(windows.controller(for: window.stream), "[MCP-126] the window closed")
        XCTAssertTrue(windows.personHas(window.stream))

        // After Done the agent has the window again.
        windows.handOverDone(window.stream)
        _ = await call.value
        let (tree, _) = await fixture.call("ui_tree", ["window": id], host: host)
        XCTAssertNil(errorCode(tree), "\(tree)")
        XCTAssertFalse(fixture.sent("ui.tree").isEmpty, "the read after Done never reached the phone")
    }

    func testMCP126_AnInputQueuedBeforeTheHandOverSendsNothing() async throws {
        let window = try await fixture.liveWindow()
        let id = Int(window.stream)
        let fixture = self.fixture!
        let host = self.host
        // The phone holds the first call's typing, so the second queues for
        // the window's turn; the hand-over begins while it queues.
        fixture.hold("ui.type")
        let first = Task {
            await fixture.call("type_text", ["window": id, "text": "one", "observe": "none"], client: c2, host: host)
        }
        let typed = await fixture.wait { fixture.sent("ui.type").count == 1 }
        XCTAssertTrue(typed, "the first call sent no ui.type: \(fixture.sentTypes())")
        let second = Task {
            await fixture.call("tap", ["window": id, "x": 0.5, "y": 0.5, "observe": "none"], client: c2,
                               clearSent: false, host: host)
        }
        try await Task.sleep(for: .milliseconds(200))  // real-time: lets the tap reach the window's queue
        let touches = fixture.touches
        let call = await askPerson(window)
        fixture.release("ui.type")
        _ = await first.value
        let (queued, _) = await second.value
        XCTAssertEqual(errorCode(queued), "person_has_it", "[MCP-126] a queued tap: \(queued)")
        XCTAssertEqual(fixture.touches, touches, "[MCP-126] the queued tap reached the phone")
        windows.handOverDone(window.stream)
        _ = await call.value
    }

    func testMCP126_ClosingTheWindowAnswersClosed() async throws {
        let window = try await fixture.liveWindow()
        let call = await askPerson(window)
        window.window?.close()  // the person's close light
        let (result, _) = await call.value
        XCTAssertEqual(structured(result)["answer"] as? String, "closed", "\(result)")
        XCTAssertEqual(windows.handOversWaiting, [])
    }

    func testMCP126_TheBoundAnswersStillWaitingAndAFurtherCallKeepsWaiting() async throws {
        let window = try await fixture.liveWindow()
        let first = await askPerson(window)
        XCTAssertEqual(clock.bounds, [.seconds(50)], "[MCP-126] the call's bound is not 50 s")
        clock.fire()
        let (stillWaiting, _) = await first.value
        XCTAssertEqual(structured(stillWaiting)["answer"] as? String, "still_waiting", "\(stillWaiting)")
        XCTAssertNotNil(structured(stillWaiting)["waitedMs"] as? Int)
        XCTAssertTrue(windows.personHas(window.stream), "[MCP-126] the bound ended the hand-over")
        XCTAssertFalse(window.chrome.handOverStrip.isHidden)

        // A further call waits on the same hand-over; the band keeps the first reason.
        let second = await askPerson(window, reason: "Something else entirely.")
        XCTAssertEqual(window.chrome.handOverStrip.quoteText, "AI agent: \u{201C}\(reason)\u{201D}")
        windows.handOverDone(window.stream)
        let (done, _) = await second.value
        XCTAssertEqual(structured(done)["answer"] as? String, "done", "\(done)")
    }

    func testMCP126_ACancelLeavesTheHandOverOn() async throws {
        let window = try await fixture.liveWindow()
        let call = await askPerson(window)
        // notifications/cancelled reaches the hand-over through the app's hook.
        windows.handOvers.cancel(call: MCPCallID(0))  // another call: nothing
        XCTAssertEqual(windows.handOvers.waiterCount(window.stream), 1)
        windows.handOvers.clientGone(c2)  // another connection: nothing
        XCTAssertEqual(windows.handOvers.waiterCount(window.stream), 1)
        windows.handOvers.clientGone(c1)
        _ = await call.value
        XCTAssertTrue(windows.personHas(window.stream), "[MCP-126] the call's end ended the hand-over")
        windows.handOverDone(window.stream)
    }

    func testMCP126_ADisconnectKeepsTheWindowAndMakesItThePersons() async throws {
        let window = try await agentsWindow()
        let other = windows.opening(by: .client(c1)) { windows.openOrRaise(pkg: "com.android.calculator")! }
        other.noteFirstFrame()
        XCTAssertEqual(windows.ledger.openedBy(window.stream, asker: c2), "another_agent")
        let call = await askPerson(window, client: c1)
        fixture.clearSent()

        // The connection ends: the app's own hook (MCP-124's path).
        fixture.controller.mcp.onClientClosed?(c1)
        let (_, _) = await call.value
        let stayed = await fixture.wait { self.windows.controller(for: other.stream) == nil }
        XCTAssertTrue(stayed, "MCP-124: the agent's other window still closes")
        XCTAssertNotNil(windows.controller(for: window.stream), "[MCP-126] the handed-over window closed")
        XCTAssertEqual(fixture.sent("window.close").compactMap { $0.int("stream") }, [Int(other.stream)],
                       "[MCP-126] the handed-over window's close reached the phone")
        XCTAssertEqual(windows.ledger.openedBy(window.stream, asker: c2), "person",
                       "[MCP-126] the window is not the person's after the disconnect")
        XCTAssertTrue(windows.personHas(window.stream), "[MCP-126] the disconnect ended the hand-over")
        XCTAssertFalse(window.chrome.handOverStrip.isHidden)
        // Done ends it; the window stays the person's.
        windows.handOverDone(window.stream)
        XCTAssertFalse(windows.personHas(window.stream))
        fixture.controller.mcp.onClientClosed?(c1)
        XCTAssertNotNil(windows.controller(for: window.stream))
    }

    func testDECK36_TheDeckFollowsAHandOverAndItsDone() async throws {
        let window = try await agentsWindow()
        let before = fixture.controller.openWindowsRevision
        let call = await askPerson(window)
        XCTAssertGreaterThan(fixture.controller.openWindowsRevision, before,
                             "[DECK-36] the Deck heard no change for the hand-over")
        XCTAssertEqual(fixture.controller.deckAgentRows.first { $0.stream == window.stream }?.state, .waiting,
                       "[DECK-36] the Deck's row does not say the hand-over waits")
        let asked = fixture.controller.openWindowsRevision
        fixture.controller.deckAgentAct(.done, stream: window.stream)
        // A Done that did nothing leaves the call waiting: its bound ends it.
        if windows.personHas(window.stream) { clock.fire() }
        let (result, _) = await call.value
        XCTAssertEqual(structured(result)["answer"] as? String, "done", "[DECK-36] the row's Done is not Done: \(result)")
        XCTAssertGreaterThan(fixture.controller.openWindowsRevision, asked, "[DECK-36] the Deck heard no change for Done")
        XCTAssertEqual(fixture.controller.deckAgentRows.first { $0.stream == window.stream }?.state, .onScreen)
    }

    func testMCP126_WaitingWindowsAreExposedAndTheReasonIsNeverLogged() async throws {
        let window = try await fixture.liveWindow()
        XCTAssertEqual(windows.handOversWaiting, [])
        let call = await askPerson(window)
        XCTAssertEqual(windows.handOversWaiting, [window.stream], "[MCP-126] the waiting window is not exposed")
        XCTAssertEqual(fixture.controller.mcp.handOversWaiting, 1, "[MCP-126] the menu bar's count")
        windows.handOverDone(window.stream)
        let (_, lines) = await call.value
        XCTAssertEqual(windows.handOversWaiting, [])
        XCTAssertEqual(fixture.controller.mcp.handOversWaiting, 0)
        XCTAssertEqual(lines.count, 1)
        XCTAssertFalse(lines.contains { $0.contains("Log in") || $0.contains("Done.") }, "\(lines)")
        XCTAssertTrue(lines[0].hasPrefix("mcp ask_person "), "\(lines)")
    }
}
