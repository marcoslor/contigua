// DECK-36: the Deck's Agents section lists exactly the windows an agent's task
// owns, appears and goes with that ownership, and each row's Show, Keep and
// Close do what the row says: Show brings the window front without the
// keyboard (MCP-125's steps), Keep is the agent marker's Keep (WIN-90), Close
// is the person's ⌘W.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class DeckAgentsTests: XCTestCase {
    private let c1 = MCPClientID(1)
    private let c2 = MCPClientID(2)
    private var fixture: MultiWindowFixture!
    private var steps: [UInt32: [WindowFront.Step]] = [:]
    private var other: NSWindow?

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture()
        steps = [:]
        fixture.manager.onFrontStep = { [weak self] stream, step in
            self?.steps[stream, default: []].append(step)
        }
    }

    override func tearDown() {
        other?.close()
        other = nil
        fixture.closeAll()
        fixture = nil
        super.tearDown()
    }

    private var manager: WindowManager { fixture.manager }

    private func agentsWindow(_ app: AppInfo = MultiWindowFixture.chrome,
                              client: MCPClientID? = nil) -> AppWindowController {
        let window = manager.opening(by: .client(client ?? c1)) {
            manager.openOrRaise(pkg: app.pkg)!
        }
        window.noteFirstFrame()
        return window
    }

    private func rows() -> [UInt32] { manager.agentWindowRows().map(\.stream) }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))  // real-time: the Dock's minimise animation is AppKit's own
        }
        return condition()
    }

    func testDECK36_TheSectionListsExactlyTheWindowsAgentsOwn() {
        let persons = fixture.open(MultiWindowFixture.settings)
        let agents = agentsWindow()
        let apps = manager.opening(by: .app) { manager.openLink("https://example.com") }
        let anothers = manager.opening(by: .client(c2)) { manager.openLink("https://example.org") }

        XCTAssertEqual(rows(), [agents.stream, anothers.stream],
                       "[DECK-36] the section lists the agents' windows in open order, and nothing else")
        XCTAssertFalse(rows().contains(persons.stream), "[DECK-36] the person's window is listed")
        XCTAssertFalse(rows().contains(apps.stream), "[DECK-36] the app's own window is listed")
    }

    func testDECK36_TheWindowListsOnlyWhatNeedsThePerson() {
        let rows = DeckAgents.rows([
            .init(stream: 1, owned: true, label: "Maps", package: nil),
            .init(stream: 2, owned: true, label: "Notes", package: nil, hidden: true),
            .init(stream: 3, owned: false, label: "Mail", package: nil, waiting: true),
        ])
        XCTAssertEqual(DeckAgents.needingYou(rows).map(\.stream), [2, 3],
                       "[DECK-36] a window on screen has its own marker; a hidden or a waiting one is listed")
    }

    func testDECK36_TheSectionAppearsAndGoesWithOwnership() {
        fixture.open(MultiWindowFixture.settings)
        XCTAssertEqual(rows(), [], "[DECK-36] the section shows with no agent window")
        var changes = 0
        manager.onChange = { changes += 1 }

        let agents = agentsWindow()
        XCTAssertEqual(rows(), [agents.stream], "[DECK-36] an agent's open does not add its row")
        XCTAssertGreaterThan(changes, 0, "[DECK-36] the Deck hears no change for the agent's open")

        changes = 0
        manager.keep(agents.stream)
        XCTAssertEqual(rows(), [], "[DECK-36] a kept window stays in the section")
        XCTAssertGreaterThan(changes, 0, "[DECK-36] the Deck hears no change for a Keep")

        let link = manager.opening(by: .client(c2)) { manager.openLink("https://example.org") }
        XCTAssertEqual(rows(), [link.stream])
        manager.agentGone(c2)
        XCTAssertEqual(rows(), [], "[DECK-36] the agent's end leaves its row behind")
    }

    func testDECK36_ShowBringsTheWindowFrontWithoutTheKeyboard() throws {
        let agents = agentsWindow()
        steps = [:]
        manager.agentAct(.show, stream: agents.stream)
        XCTAssertEqual(steps[agents.stream], [.orderFrontRegardless],
                       "[DECK-36] Show is not MCP-125's steps (never key, never activating)")
        XCTAssertTrue(agents.window?.isVisible == true, "[DECK-36] Show left the window off screen")
        XCTAssertEqual(manager.frontController()?.stream, agents.stream, "[DECK-36] Show did not make it the front window")
        XCTAssertEqual(manager.ledger.openedBy(agents.stream, asker: nil), "another_agent",
                       "[DECK-36] Show changed who owns the window")
    }

    func testDECK36_ShowBringsAMinimisedWindowBackWithoutTheKeyboard() throws {
        let agents = agentsWindow()
        let window = try XCTUnwrap(agents.window)
        window.miniaturize(nil)
        XCTAssertTrue(spin { window.isMiniaturized }, "the window is in the Dock")
        steps = [:]
        manager.agentAct(.show, stream: agents.stream)
        XCTAssertEqual(steps[agents.stream], [.deminiaturize, .keepKey, .orderFrontRegardless],
                       "[DECK-36] a minimised window's Show is not MCP-125's steps")
    }

    func testDECK36_KeepMakesTheWindowThePersons() {
        let agents = agentsWindow()
        manager.agentAct(.keep, stream: agents.stream)
        XCTAssertEqual(manager.ledger.openedBy(agents.stream, asker: c1), "person",
                       "[DECK-36] Keep is not the marker's Keep (WIN-90)")
        XCTAssertEqual(rows(), [], "[DECK-36] a kept window stays in the section")
        XCTAssertNotNil(manager.controller(for: agents.stream), "[DECK-36] Keep closed the window")
        manager.agentGone(c1)
        XCTAssertNotNil(manager.controller(for: agents.stream), "[DECK-36] the agent's end closed a kept window")
    }

    func testDECK36_CloseIsThePersonsClose() throws {
        let agents = agentsWindow()
        let before = fixture.closeRequests.count
        manager.agentAct(.close, stream: agents.stream)
        XCTAssertNil(manager.controller(for: agents.stream), "[DECK-36] Close left the window open")
        XCTAssertEqual(fixture.closeRequests.count - before, 1, "[DECK-36] Close is not one window.close")
        let record = try XCTUnwrap(manager.ledger.closeRecord(agents.stream, asker: c1,
                                                              now: ProcessInfo.processInfo.systemUptime))
        XCTAssertEqual(record.reason, "closed")
        XCTAssertEqual(record.closedBy, "person", "[DECK-36] Close is not the person's close (MCP-52)")
        XCTAssertEqual(rows(), [])
    }

    func testDECK36_AnActionOnAWindowNoAgentOwnsDoesNothing() {
        let persons = fixture.open(MultiWindowFixture.settings)
        steps = [:]
        for action in DeckAgentAction.allCases { manager.agentAct(action, stream: persons.stream) }
        XCTAssertNil(steps[persons.stream], "[DECK-36] a stale row's Show moved the person's window")
        XCTAssertNotNil(manager.controller(for: persons.stream), "[DECK-36] a stale row's Close closed the person's window")
    }

    func testDECK36_ARowNamesItsWindow() {
        let chrome = agentsWindow()
        let link = manager.opening(by: .client(c1)) { manager.openLink("https://example.com") }
        let rows = manager.agentWindowRows()
        XCTAssertEqual(rows.map(\.label), ["Chrome", DeckAgents.linkLabel],
                       "[DECK-36] a row names its app, or Link until a link window learns it")
        XCTAssertEqual(rows.map(\.state), [.onScreen, .onScreen])
        XCTAssertEqual(rows.first?.package, MultiWindowFixture.chrome.pkg)
        XCTAssertEqual(rows.map(\.stream), [chrome.stream, link.stream])

        let pure = DeckAgents.rows([
            DeckAgents.Window(stream: 7, owned: true, label: "Maps", package: "com.example.maps"),
            DeckAgents.Window(stream: 3, owned: true, label: "Clock", package: "com.example.clock"),
            DeckAgents.Window(stream: 5, owned: false, label: "Mail", package: "com.example.mail"),
        ])
        XCTAssertEqual(pure.map(\.stream), [3, 7], "[DECK-36] the rows are the owned windows in open order")
        XCTAssertEqual(rows.first?.actions.map(\.title), ["Show", "Keep", "Close"],
                       "[DECK-36] a row's buttons are not Show, Keep and Close")
    }

    // MARK: A hand-over waiting for the person (MCP-126)

    private let reason = "Log in with your account, then press Done."

    private func state(_ stream: UInt32) -> DeckAgentRow.State? {
        manager.agentWindowRows().first { $0.stream == stream }?.state
    }

    func testDECK36_AHandOverWaitingIsARowWithShowDoneAndClose() throws {
        let agents = agentsWindow()
        manager.handOver(agents.stream, reason: reason)
        let row = try XCTUnwrap(manager.agentWindowRows().first { $0.stream == agents.stream })
        XCTAssertEqual(row.state, .waiting, "[DECK-36] a hand-over's row does not say it waits")
        XCTAssertEqual(row.state.text, "Waiting for you")
        XCTAssertEqual(row.actions, [.show, .done, .close],
                       "[DECK-36] a waiting row's buttons are not Show, Done and Close (no Keep: the person has it)")
        XCTAssertEqual(row.actions.map(\.title), ["Show", "Done", "Close"])
    }

    func testDECK36_ShowOnAWaitingRowGivesTheKeyboardAsTheHandOverDoes() {
        let agents = agentsWindow()
        manager.handOver(agents.stream, reason: reason)
        steps = [:]
        manager.agentAct(.show, stream: agents.stream)
        XCTAssertEqual(steps[agents.stream], [.makeKeyAndOrderFront, .activateApp],
                       "[DECK-36] a waiting row's Show is not the hand-over's steps (key, Contigua activated)")
    }

    func testDECK36_DoneOnAWaitingRowEndsTheHandOver() {
        let agents = agentsWindow()
        manager.handOver(agents.stream, reason: reason)
        manager.agentAct(.done, stream: agents.stream)
        XCTAssertFalse(manager.personHas(agents.stream), "[DECK-36] Done left the hand-over on")
        XCTAssertEqual(manager.handOversWaiting, [], "[DECK-36] Done is not the strip's Done (MCP-126)")
        XCTAssertEqual(state(agents.stream), .onScreen, "[DECK-36] the agent's window left the section after Done")
        XCTAssertEqual(manager.agentWindowRows().first?.actions, [.show, .keep, .close])
        manager.agentAct(.done, stream: agents.stream)
        XCTAssertFalse(manager.personHas(agents.stream), "[DECK-36] Done with nothing waiting started something")
    }

    func testDECK36_KeepOnAWaitingRowDoesNothing() {
        let agents = agentsWindow()
        manager.handOver(agents.stream, reason: reason)
        manager.agentAct(.keep, stream: agents.stream)
        XCTAssertEqual(manager.ledger.openedBy(agents.stream, asker: nil), "another_agent",
                       "[DECK-36] Keep acted on a window the person already has")
        XCTAssertTrue(manager.personHas(agents.stream), "[DECK-36] Keep ended the hand-over")
        XCTAssertEqual(state(agents.stream), .waiting)
    }

    func testDECK36_AWaitingRowStaysAfterItsAgentLeft() {
        let agents = agentsWindow()
        manager.handOver(agents.stream, reason: reason)
        manager.agentGone(c1)
        XCTAssertNotNil(manager.controller(for: agents.stream), "MCP-126: the handed-over window stays")
        XCTAssertEqual(rows(), [agents.stream],
                       "[DECK-36] the waiting window left the section when its agent left; the person must still press Done")
        XCTAssertEqual(state(agents.stream), .waiting)
        XCTAssertEqual(manager.agentWindowRows().first?.actions, [.show, .done, .close])

        manager.agentAct(.done, stream: agents.stream)
        XCTAssertFalse(manager.personHas(agents.stream), "[DECK-36] Done did nothing once the agent left")
        XCTAssertEqual(rows(), [], "[DECK-36] the person's window stays in the section after Done")
        XCTAssertNotNil(manager.controller(for: agents.stream))

        // Close on a waiting row whose agent left is the person's close too.
        let link = manager.opening(by: .client(c2)) { manager.openLink("https://example.org") }
        manager.handOver(link.stream, reason: reason)
        manager.agentGone(c2)
        manager.agentAct(.close, stream: link.stream)
        XCTAssertNil(manager.controller(for: link.stream), "[DECK-36] Close on a waiting row left the window open")
    }
}
