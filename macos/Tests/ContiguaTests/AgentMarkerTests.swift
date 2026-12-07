// WIN-90: while an agent holds a window (MCP-22), its band shows the agent
// marker; the marker's menu has Keep, which makes the window the person's
// (the ledger's opener). The person's input is never blocked.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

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
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)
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

    func testWIN90_TheBandShowsTheMarkerDuringTheHoldAndNotAfter() {
        let window = agentsWindow()
        XCTAssertFalse(showsMarker(window), "[WIN-90] the marker shows before any agent call")
        let start = ProcessInfo.processInfo.systemUptime
        window.agentCalled(at: start)
        XCTAssertTrue(showsMarker(window), "[WIN-90] the band shows no marker during the agent hold")
        XCTAssertEqual(window.chrome.actionsForTesting.first?.kind, .agent, "[WIN-90] the marker leads the bar")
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
        let (after, again) = try keepItem(window)
        XCTAssertFalse(try XCTUnwrap(after.item(at: again)).isEnabled, "[WIN-90] a kept window offers Keep again")
        XCTAssertTrue(showsMarker(window), "[WIN-90] Keep ended the hold's marker: the agent may still act")
    }

    func testWIN90_ThePersonsWindowOffersNoKeep() throws {
        let window = fixture.open()
        window.agentCalled(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertTrue(showsMarker(window), "[WIN-90] an agent using the person's window shows the marker too")
        let (menu, index) = try keepItem(window)
        XCTAssertFalse(try XCTUnwrap(menu.item(at: index)).isEnabled, "[WIN-90] the person's window offers Keep")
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
