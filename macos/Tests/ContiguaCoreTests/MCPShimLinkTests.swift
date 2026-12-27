// The stdio shim's link (docs/specs/mcp.md "The shim's link", MCP-128): every
// row of the table, the calls that must fail rather than reach a restarted
// app, and the lines the shim and the app exchange about closing (MCP-129).

import XCTest
@testable import ContiguaCore

final class MCPShimLinkTests: XCTestCase {
    typealias Link = MCPShimLink

    private func call(_ id: Int, seq: Int? = nil) -> Link.Call {
        Link.Call(id: .number(id), line: Data("call \(id)".utf8), seq: seq ?? id)
    }

    private func relay(_ id: Int) -> Link.Action { .relay(Data("call \(id)".utf8)) }
    private func reply(_ id: Int) -> Link.Event { .reply(id: .number(id), line: Data("reply \(id)".utf8)) }
    private func write(_ id: Int) -> Link.Action { .write(Data("reply \(id)".utf8)) }

    /// The link after `events`, and the actions of the last one.
    private func run(_ events: [Link.Event], from start: Link = Link()) -> (Link, [Link.Action]) {
        var link = start
        var actions: [Link.Action] = []
        for event in events { (link, actions) = Link.step(link, event) }
        return (link, actions)
    }

    private func sentence(_ code: MCPErrorCode, _ sent: Link.Sent) -> String {
        MCPToolError.linkSentence(code, sent)
    }

    // MARK: Linking

    /// [MCP-128] The first call links and is held until the link answers; an
    /// agent that only lists tools never links.
    func testTheFirstCallLinks_MCP128() {
        var (link, actions) = run([.list(id: .number(1), line: Data())])
        XCTAssertEqual(link.state, .idle)
        XCTAssertEqual(actions, [.answerList(.number(1))])
        (link, actions) = run([.call(call(2))], from: link)
        XCTAssertEqual(link.state, .linking)
        XCTAssertEqual(actions, [.connect])
        (link, actions) = run([.call(call(3))], from: link)
        XCTAssertEqual(actions, [], "held behind the first")
        (link, actions) = run([.connected], from: link)
        XCTAssertEqual(link.state, .linked)
        XCTAssertEqual(actions, [relay(2), relay(3)])
        (link, actions) = run([reply(3)], from: link)
        XCTAssertEqual(actions, [write(3)])
        (_, actions) = run([.list(id: .number(4), line: Data("list".utf8))], from: link)
        XCTAssertEqual(actions, [.relay(Data("list".utf8))], "the app's own list while linked")
    }

    /// [MCP-128] With nothing to link to, every held call says why, and the
    /// next one tries again.
    func testAFailedLinkFailsTheHeldCallsAndRetries_MCP128() {
        for code in [MCPErrorCode.automationOff, .appNotRunning] {
            var (link, actions) = run([.call(call(1)), .call(call(2)), .connectFailed(code)])
            XCTAssertEqual(link.state, .idle)
            XCTAssertEqual(actions, [.fail(.number(1), code, .no), .fail(.number(2), code, .no)])
            (link, actions) = run([.call(call(3))], from: link)
            XCTAssertEqual(actions, [.connect])
            (link, actions) = run([.connected], from: link)
            XCTAssertEqual(actions, [relay(3)], "no link was ever lost")
        }
    }

    // MARK: Losing it

    /// [MCP-128] [MCP-129] A call in flight when the link ends is answered
    /// once, as unknown, and never sent again.
    func testALostLinkAnswersWhatWasInFlight_MCP128() {
        for event in [Link.Event.eof, .closing(.quitting), .closing(.automationOff)] {
            let (link, actions) = run([.call(call(1)), .connected, .call(call(2)), reply(1),
                                       .list(id: .number(3), line: Data()), event])
            XCTAssertEqual(link.state, .idle, "\(event)")
            XCTAssertTrue(link.lost)
            XCTAssertEqual(actions, [.closeLink, .fail(.number(2), .connectionLost, .unknown),
                                     .answerList(.number(3))], "\(event)")
        }
    }

    /// [MCP-128] A restarted app counts windows from 1 again, so the first call
    /// after a lost link is not sent, nor is any the client wrote before it
    /// could read that.
    func testAnOldWindowIdNeverReachesANewApp_MCP128() {
        var (link, actions) = run([.call(call(1)), .connected, reply(1), .eof, .call(call(2)), .call(call(3)),
                                   .connected])
        XCTAssertEqual(actions, [.fail(.number(2), .connectionLost, .no), .fail(.number(3), .connectionLost, .no),
                                 .fence])
        XCTAssertFalse(link.lost)
        // Line 5 was read before the two answers were written, line 6 after.
        (link, actions) = run([.fenced(upTo: 5), .call(call(5))], from: link)
        XCTAssertEqual(actions, [.fail(.number(5), .connectionLost, .no)])
        (link, actions) = run([.call(call(6))], from: link)
        XCTAssertEqual(actions, [relay(6)])
        XCTAssertEqual(link.state, .linked)
    }

    /// [MCP-128] The mark outlives a failed link, and a call cancelled before
    /// it was told: somebody still has to hear it.
    func testTheLossIsRememberedUntilItIsTold_MCP128() {
        let lost = run([.call(call(1)), .connected, reply(1), .eof]).0
        var (link, actions) = run([.call(call(2)), .connectFailed(.appNotRunning)], from: lost)
        XCTAssertEqual(actions, [.fail(.number(2), .appNotRunning, .no)])
        XCTAssertTrue(link.lost)
        (link, actions) = run([.call(call(3)), .cancel(id: .number(3), line: Data()), .connected], from: link)
        XCTAssertEqual(actions, [])
        XCTAssertTrue(link.lost)
        (_, actions) = run([.call(call(4))], from: link)
        XCTAssertEqual(actions, [.fail(.number(4), .connectionLost, .no), .fence])
    }

    /// [MCP-128] The person's Disconnect holds until the client starts the shim
    /// again: no call links, whatever happens next.
    func testDisconnectIsNeverUndone_MCP128() {
        var (link, actions) = run([.call(call(1)), .connected, .closing(.disconnected)])
        XCTAssertEqual(link.state, .barred)
        XCTAssertEqual(actions, [.closeLink, .fail(.number(1), .disconnected, .unknown)])
        for event in [Link.Event.call(call(2)), .connected, .eof, .closing(.quitting), .fenced(upTo: 9),
                      .cancel(id: .number(2), line: Data()), .connectFailed(.appNotRunning), reply(1)] {
            (link, actions) = run([event], from: link)
            XCTAssertEqual(link.state, .barred, "\(event)")
            XCTAssertFalse(actions.contains(.connect), "\(event)")
        }
        (_, actions) = run([.call(call(3))], from: link)
        XCTAssertEqual(actions, [.fail(.number(3), .disconnected, .no)])
        (_, actions) = run([.list(id: .number(4), line: Data())], from: link)
        XCTAssertEqual(actions, [.answerList(.number(4))])
    }

    /// [MCP-129] A refused connection ran nothing and lost nothing.
    func testTooManyClientsIsNotSent_MCP129() {
        var (link, actions) = run([.call(call(1)), .connected, .closing(.tooManyClients)])
        XCTAssertEqual(link.state, .idle)
        XCTAssertFalse(link.lost)
        XCTAssertEqual(actions, [.closeLink, .fail(.number(1), .tooManyClients, .no)])
        (link, actions) = run([.call(call(2)), .connected], from: link)
        XCTAssertEqual(actions, [relay(2)])
    }

    // MARK: Cancelling

    /// [MCP-123] [MCP-128] A cancelled call is never answered: held it is never
    /// sent, in flight the app is told and the link's end owes it nothing.
    func testACancelledCallIsNotAnswered_MCP128() {
        let cancel = Link.Event.cancel(id: .number(1), line: Data("cancel".utf8))
        var (link, actions) = run([.call(call(1)), .call(call(2)), cancel, .connected])
        XCTAssertEqual(actions, [relay(2)])
        (link, actions) = run([.call(call(1)), .connected, cancel])
        XCTAssertEqual(actions, [.relay(Data("cancel".utf8))])
        (_, actions) = run([.eof], from: link)
        XCTAssertEqual(actions, [.closeLink])
        (_, actions) = run([cancel])
        XCTAssertEqual(actions, [])
    }

    // MARK: Leaving (MCP-11)

    /// [MCP-11] stdin's end drains what was asked, then exits 0; a call that
    /// failed for the link makes it 1 with that sentence.
    func testStdinEOFDrainsThenExits_MCP11() {
        XCTAssertEqual(run([.stdinEOF]).1, [.exit(nil)])
        XCTAssertEqual(run([.call(call(1)), .connected, reply(1), .stdinEOF]).1, [.exit(nil)])

        var (link, actions) = run([.call(call(1)), .call(call(2)), .connected, .stdinEOF])
        XCTAssertEqual(link.state, .draining)
        XCTAssertEqual(actions, [])
        (link, actions) = run([reply(2)], from: link)
        XCTAssertEqual(actions, [write(2)])
        (link, actions) = run([reply(1)], from: link)
        XCTAssertEqual(actions, [write(1), .exit(nil)])
        XCTAssertEqual(link.state, .done)
        XCTAssertEqual(run([.call(call(3))], from: link).1, [])

        // A pipe that closes before the link is up still gets its answers.
        (link, actions) = run([.call(call(1)), .stdinEOF])
        XCTAssertEqual(link.state, .linking)
        XCTAssertEqual(actions, [])
        XCTAssertEqual(run([.connected, reply(1)], from: link).1, [write(1), .exit(nil)])
        XCTAssertEqual(run([.connectFailed(.automationOff)], from: link).1,
                       [.fail(.number(1), .automationOff, .no), .exit(sentence(.automationOff, .no))])
        XCTAssertEqual(run([.connected, .eof], from: link).1,
                       [.closeLink, .fail(.number(1), .connectionLost, .unknown),
                        .exit(sentence(.connectionLost, .unknown))])
        XCTAssertEqual(run([.connected, .closing(.disconnected)], from: link).1,
                       [.closeLink, .fail(.number(1), .disconnected, .unknown),
                        .exit(sentence(.disconnected, .unknown))])
        XCTAssertEqual(run([.call(call(1)), .connectFailed(.appNotRunning), .stdinEOF]).1,
                       [.exit(sentence(.appNotRunning, .no))])
        XCTAssertEqual(run([.call(call(1)), .connected, .closing(.disconnected), .stdinEOF]).1,
                       [.exit(sentence(.disconnected, .unknown))])
        // A lost link with nothing owed failed no call.
        XCTAssertEqual(run([.call(call(1)), .connected, reply(1), .eof, .stdinEOF]).1, [.exit(nil)])
        // The held call that hears of a loss is the last thing before the exit.
        XCTAssertEqual(run([.call(call(1)), .connected, reply(1), .eof, .call(call(2)), .stdinEOF, .connected]).1,
                       [.fail(.number(2), .connectionLost, .no), .fence, .exit(sentence(.connectionLost, .no))])
    }

    /// [MCP-128] An event a state does not take changes nothing.
    func testEventsOutOfPlaceAreIgnored_MCP128() {
        let states: [(Link, [Link.Event])] = [
            (run([]).0, [.connected, .connectFailed(.appNotRunning), reply(1), .closing(.disconnected), .eof,
                         .cancel(id: .number(1), line: Data())]),
            (run([.call(call(1))]).0, [reply(1), .closing(.disconnected), .eof]),
            (run([.call(call(1)), .connected]).0, [.connected, .connectFailed(.appNotRunning)]),
            (run([.call(call(1)), .connected, .stdinEOF]).0,
             [.call(call(2)), .list(id: .number(3), line: Data()), .cancel(id: .number(1), line: Data()), .connected,
              .connectFailed(.appNotRunning), .stdinEOF, .fenced(upTo: 9)]),
            (run([.stdinEOF]).0, [.call(call(1)), .connected, reply(1), .eof, .stdinEOF]),
        ]
        for (link, events) in states {
            for event in events {
                let (next, actions) = Link.step(link, event)
                XCTAssertEqual(next, link, "\(link.state) \(event)")
                XCTAssertEqual(actions, [], "\(link.state) \(event)")
            }
        }
    }

    // MARK: The lines

    /// [MCP-129] The closing line reads back as its reason; one from a newer
    /// app still ends the link.
    func testTheClosingLineReadsBack_MCP129() {
        for reason in MCPClosingReason.allCases {
            XCTAssertEqual(MCPDispatcher.reply(reason.line), .closing(reason))
            XCTAssertEqual(reason.line.last, 0x0A)
        }
        let newer = Data(#"{"jsonrpc":"2.0","method":"notifications/contigua/closing","params":{"reason":"new"}}"#.utf8)
        XCTAssertEqual(MCPDispatcher.reply(newer), .closing(.quitting))
        XCTAssertEqual(MCPDispatcher.reply(Data(#"{"jsonrpc":"2.0","id":"a","result":{}}"#.utf8)), .reply(.string("a")))
        XCTAssertEqual(MCPDispatcher.reply(Data(#"{"jsonrpc":"2.0","id":null,"error":{}}"#.utf8)), .reply(nil))
    }

    /// [MCP-6] [MCP-128] Every link failure says whether the call was sent, and
    /// names no window, app or path.
    func testLinkErrorsSayWhetherTheCallWasSent_MCP128() throws {
        for code in [MCPErrorCode.automationOff, .appNotRunning, .tooManyClients, .disconnected, .connectionLost] {
            let error = MCPToolError.link(code, .no)
            XCTAssertEqual(error.code, code)
            XCTAssertEqual(error.extra["sent"] as? Bool, false)
            XCTAssertFalse(error.message.isEmpty)
        }
        XCTAssertEqual(MCPToolError.link(.connectionLost, .unknown).extra["sent"] as? String, "unknown")
        XCTAssertNotEqual(sentence(.connectionLost, .unknown), sentence(.connectionLost, .no))
        let line = MCPDispatcher.failed(id: .number(7), .link(.automationOff, .no))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 7)
        XCTAssertEqual((object["result"] as? [String: Any])?["isError"] as? Bool, true)
    }

    /// [MCP-128] The client is told only when the list it was shown is not the
    /// app's.
    func testAStaleToolListIsNoticed_MCP128() {
        let own = MCPDispatcher.list(id: .number(1), devTools: false)
        let app = MCPDispatcher.list(id: .string("probe"), devTools: true)
        var tools = MCPShimTools()
        XCTAssertFalse(tools.isStale(app), "nothing was shown yet")
        tools.answered(own)
        XCTAssertTrue(tools.isStale(app))
        XCTAssertFalse(tools.isStale(MCPDispatcher.list(id: .number(9), devTools: false)))
        tools.answered(MCPDispatcher.failed(id: .number(2), .link(.appNotRunning, .no)))
        XCTAssertTrue(tools.isStale(app), "another answer is no list")
        tools.answered(app)
        XCTAssertFalse(tools.isStale(app))
    }

    /// [MCP-3] [MCP-128] What the shim answers itself, and what it links for.
    func testRoutesALine_MCP128() {
        func route(_ text: String) -> MCPDispatcher.Route { MCPDispatcher.route(Data(text.utf8), version: "9.9") }
        XCTAssertEqual(route(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"tap"}}"#), .call(.number(1)))
        XCTAssertEqual(route(#"{"jsonrpc":"2.0","id":"x","method":"tools/list"}"#), .list(.string("x")))
        XCTAssertEqual(route(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), .ignore)
        XCTAssertEqual(route(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":4}}"#),
                       .cancel(.number(4)))
        guard case .answer(let hello) = route(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#) else {
            return XCTFail("initialize is answered by the shim")
        }
        XCTAssertTrue(String(decoding: hello, as: UTF8.self).contains(#""version":"9.9""#))
        for line in ["nope", "[]", #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#] {
            guard case .answer = route(line) else { return XCTFail(line) }
        }
    }
}
