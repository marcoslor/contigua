// WIN-90: while an agent owns a window or holds it (MCP-22), its band shows
// the agent marker; on a window an agent owns the marker's menu has Keep, which
// makes the window the person's (the ledger's opener). The person's input is
// never blocked.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AgentMarkerTests: XCTestCase {
    private let c1 = MCPClientID(1)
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

    /// A Chrome window an agent opened, with its first frame.
    private func agentsWindow() -> AppWindowController {
        let window = fixture.manager.opening(by: .client(c1)) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)!
        }
        window.noteFirstFrame()
        return window
    }

    private func showsMarker(_ controller: StreamWindowController) -> Bool {
        controller.chrome.actionsForTesting.contains { $0.kind == .agent }
    }

    private func keepItem(_ controller: StreamWindowController) throws -> (NSMenu, Int) {
        let menu = controller.agentMenu()
        let index = menu.indexOfItem(withTitle: "Keep")
        XCTAssertNotEqual(index, -1, "the marker's menu has no Keep")
        return (menu, index)
    }

    private func offersKeep(_ controller: StreamWindowController) -> Bool {
        controller.agentMenu().indexOfItem(withTitle: "Keep") != -1
    }

    private func menuLines(_ controller: StreamWindowController) -> [String] {
        controller.agentMenu().items.map(\.title)
    }

    func testWIN90_AnAgentsWindowShowsTheMarkerFromItsOpenEvenWhenTheAgentIsQuiet() {
        let window = agentsWindow()
        XCTAssertTrue(showsMarker(window), "[WIN-90] an agent's window shows no marker before the agent acts")
        XCTAssertEqual(window.chrome.actionsForTesting.first?.kind, .agent, "[WIN-90] the marker leads the bar")
        let start = ProcessInfo.processInfo.systemUptime
        window.agentCalled(at: start)
        window.tickFrameWatchdog(at: start + AgentHold.holdSeconds)
        XCTAssertTrue(showsMarker(window),
                      "[WIN-90] the marker went with the hold while the agent still owns the window (Keep unreachable)")
    }

    func testWIN90_ThePersonsWindowShowsTheMarkerOnlyDuringTheHold() {
        let window = fixture.open()
        XCTAssertFalse(showsMarker(window), "[WIN-90] the person's window shows the marker with no agent")
        let start = ProcessInfo.processInfo.systemUptime
        window.agentCalled(at: start)
        XCTAssertTrue(showsMarker(window), "[WIN-90] the band shows no marker during the agent hold")
        window.tickFrameWatchdog(at: start + AgentHold.holdSeconds - 0.1)
        XCTAssertTrue(showsMarker(window), "[WIN-90] the marker went before the hold ended")
        window.tickFrameWatchdog(at: start + AgentHold.holdSeconds)
        XCTAssertFalse(showsMarker(window), "[WIN-90] the marker stayed after the hold ended")
    }

    func testWIN90_TheMarkerStaysLiveUnderAFrozenPictureAndAnOfflineLink() {
        let window = agentsWindow()
        window.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        let marker = window.chrome.actionsForTesting.first { $0.kind == .agent }
        XCTAssertNotNil(marker)
        XCTAssertTrue(HeaderActionPolicy.isEnabled(.agent, frozen: true, offline: true),
                      "[WIN-90] Keep is the Mac's own: a frozen picture or a down link never dims it")
    }

    func testWIN90_KeepMakesTheWindowThePersons() throws {
        let window = agentsWindow()
        window.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(fixture.manager.ledger.openedBy(window.stream, asker: c1), "you")
        let (menu, index) = try keepItem(window)
        XCTAssertTrue(try XCTUnwrap(menu.item(at: index)).isEnabled, "[WIN-90] Keep is off on an agent's window")

        menu.performActionForItem(at: index)

        XCTAssertEqual(fixture.manager.ledger.openedBy(window.stream, asker: c1), "person",
                       "[WIN-90] Keep left the window in the agent's task")
        XCTAssertEqual(fixture.manager.ledger.openedBy(window.stream, asker: MCPClientID(2)), "person")
        XCTAssertFalse(offersKeep(window), "[WIN-90] a kept window offers Keep again")
        XCTAssertTrue(menuLines(window).contains(AgentMarker.yoursLine), "[WIN-90] a kept window doesn't say it's yours")
        XCTAssertTrue(showsMarker(window), "[WIN-90] Keep ended the hold's marker: the agent may still act")
        window.tickFrameWatchdog(at: ProcessInfo.processInfo.systemUptime + AgentHold.holdSeconds + 1)
        XCTAssertFalse(showsMarker(window), "[WIN-90] a kept window kept the marker after the hold ended")
    }

    func testWIN90_ThePersonsWindowOffersNoKeep() throws {
        let window = fixture.open()
        window.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertTrue(showsMarker(window), "[WIN-90] an agent using the person's window shows the marker too")
        XCTAssertFalse(offersKeep(window), "[WIN-90] the person's window offers Keep")
        XCTAssertTrue(menuLines(window).contains(AgentMarker.yoursLine), "[WIN-90] the person's window doesn't say it's yours")
    }

    func testWIN90_ThePersonsInputIsNeverBlocked() {
        let window = agentsWindow()
        window.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        fixture.session.clearSent()

        window.navigateBack(nil)

        let backs = fixture.session.sent("nav").filter { $0["action"] as? String == "back" }
        XCTAssertEqual(backs.count, 1, "[WIN-90] the person's Back during the agent hold never reached the phone")
    }
}

/// MCP-124 through the app's own hook: an MCP connection that ends (EOF,
/// Disconnect agent, the setting off all land in `onClientClosed`) closes the
/// window its `open_app` opened, and the phone is told with one `window.close`.
@MainActor
final class AgentDisconnectTests: XCTestCase {
    func testMCP124_AConnectionsEndClosesTheWindowItsOpenAppOpened() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let live = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.android.deskclock", "label": "Clock"]])
        let windows = fixture.controller.windows
        let call = Task { await fixture.call("open_app", ["app": "Clock", "wait": "none", "observe": "none"],
                                             client: MCPClientID(7)) }
        let opened = await fixture.wait { windows.openStreams.count == 2 }
        XCTAssertTrue(opened, "open_app opened no window")
        let clock = try XCTUnwrap(windows.openStreams.first { $0 != live.stream })

        fixture.controller.mcp.onClientClosed?(MCPClientID(7))
        _ = await call.value

        XCTAssertEqual(windows.openStreams, [live.stream], "[MCP-124] the agent's window outlived its connection")
        let closes = await fixture.wait { fixture.sent("window.close").contains { $0.int("stream") == Int(clock) } }
        XCTAssertTrue(closes, "[MCP-124] the phone was never told to close the agent's window")
        XCTAssertFalse(fixture.sent("window.close").contains { $0.int("stream") == Int(live.stream) },
                       "[MCP-124] the person's window was closed too")
        let record = windows.ledger.closeRecord(clock, asker: MCPClientID(8), now: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(record?.reason, "closed")
        XCTAssertEqual(record?.closedBy, "another_agent")
    }
}
