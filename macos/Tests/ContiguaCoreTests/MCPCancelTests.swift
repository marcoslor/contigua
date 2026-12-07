// `notifications/cancelled` (MCP-123): the line names a request by its
// JSON-RPC id, and the registry finds that connection's running call.

import XCTest
@testable import ContiguaCore

final class MCPCancelTests: XCTestCase {

    private func line(_ text: String) -> Data { Data(text.utf8) }

    /// [MCP-123] A cancel names its request by `params.requestId`, a number or
    /// a string; any other line names none.
    func testACancelNamesItsRequest_MCP123() {
        XCTAssertEqual(MCPDispatcher.cancelledRequest(line(
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3,"reason":"user"}}"#)),
                       .number(3))
        XCTAssertEqual(MCPDispatcher.cancelledRequest(line(
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"a"}}"#)), .string("a"))
        for other in [
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"notifications/cancelled","params":{"requestId":3}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":true}}"#,
            "not json",
        ] {
            XCTAssertNil(MCPDispatcher.cancelledRequest(line(other)), other)
        }
    }

    /// [MCP-123] A request line's id; a notification or a broken line has none.
    func testARequestLinesIdIsRead_MCP123() {
        XCTAssertEqual(MCPDispatcher.requestID(line(#"{"jsonrpc":"2.0","id":4,"method":"ping"}"#)), .number(4))
        XCTAssertEqual(MCPDispatcher.requestID(line(#"{"jsonrpc":"2.0","id":"x","method":"ping"}"#)), .string("x"))
        XCTAssertNil(MCPDispatcher.requestID(line(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)))
        XCTAssertNil(MCPDispatcher.requestID(line(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#)))
        XCTAssertNil(MCPDispatcher.requestID(line("{")))
    }

    /// [MCP-123] The registry finds the call by its connection and id: the
    /// same id on another connection is another call, and an answered call is
    /// found no more.
    func testTheRegistryFindsTheCallOnItsOwnConnection_MCP123() {
        var registry = MCPCallRegistry()
        let one = MCPClientID(1)
        let two = MCPClientID(2)
        let first = registry.begin(client: one, id: .number(7))
        let other = registry.begin(client: two, id: .number(7))
        let note = registry.begin(client: one, id: nil)
        XCTAssertNotEqual(first, other)
        XCTAssertNotEqual(first, note)
        XCTAssertEqual(registry.count, 2, "a call with no id cannot be cancelled, so it is not kept")

        XCTAssertNil(registry.cancel(client: one, id: .number(8)))
        XCTAssertNil(registry.cancel(client: one, id: .string("7")), "a string id is not the number")
        XCTAssertEqual(registry.cancel(client: one, id: .number(7)), first)
        XCTAssertNil(registry.cancel(client: one, id: .number(7)), "a call is cancelled once")
        XCTAssertEqual(registry.count, 1)

        registry.end(other)
        XCTAssertNil(registry.cancel(client: two, id: .number(7)), "an answered call is not cancelled")
        XCTAssertEqual(registry.count, 0)
        registry.end(note)
        XCTAssertEqual(registry.count, 0)
    }

    /// [MCP-123] A later call that reuses an id replaces nothing it should not:
    /// ending the earlier call leaves the later one cancellable.
    func testEndingAnEarlierCallKeepsALaterOneWithTheSameId_MCP123() {
        var registry = MCPCallRegistry()
        let client = MCPClientID(1)
        let earlier = registry.begin(client: client, id: .number(1))
        let later = registry.begin(client: client, id: .number(1))
        registry.end(earlier)
        XCTAssertEqual(registry.cancel(client: client, id: .number(1)), later)
    }

    /// [MCP-123] Every `timeout` error carries `stage`, one of six.
    func testATimeoutCarriesItsStage_MCP123() {
        XCTAssertEqual(MCPTimeoutStage.allCases.map(\.rawValue),
                       ["queued", "opening", "settle", "read", "input", "drop"])
        for stage in MCPTimeoutStage.allCases {
            let error = MCPToolError.timeout("Pixel", stage: stage)
            let object = error.object["error"] as? [String: Any]
            XCTAssertEqual(object?["code"] as? String, "timeout")
            XCTAssertEqual(object?["stage"] as? String, stage.rawValue)
            XCTAssertEqual(object?["message"] as? String,
                           "Pixel did not answer in time. Try again; if it keeps failing, check phone_status.")
        }
        // A read that ran out (UITreeError.timedOut) is the read's stage.
        let mapped = MCPToolError.mapping(UITreeError.timedOut, phone: nil).object["error"] as? [String: Any]
        XCTAssertEqual(mapped?["stage"] as? String, "read")
    }
}
