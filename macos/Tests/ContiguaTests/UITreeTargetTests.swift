// `target` (docs/specs/mcp.md MCP-133): one on-screen element by its exact
// words or view id, or none, or several; it never guesses.

import XCTest
@testable import ContiguaCore

final class UITreeTargetTests: XCTestCase {
    private func nodes(_ rows: [[String: Any]]) throws -> [UITree.Node] {
        let keyed = rows.enumerated().map { index, row in
            ["i": index, "k": index + 1, "role": "View", "box": [0, 0, 10, 10]].merging(row) { _, new in new }
        }
        let data = try JSONSerialization.data(withJSONObject: ["snapshot": 1, "nodes": keyed] as [String: Any])
        return try XCTUnwrap(UITreeText.nodes(JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]))
    }

    private func refs(_ target: MCPTarget, _ rows: [[String: Any]]) throws -> [String] {
        switch UITreeTarget.resolve(target, in: try nodes(rows)) {
        case .one(let node): return [node.ref]
        case .none: return []
        case .several(let found): return found.map(\.ref)
        }
    }

    /// [MCP-133] The whole text, description or hint, case and accents ignored.
    func testTextIsMatchedWhole_MCP133() throws {
        let rows: [[String: Any]] = [
            ["ref": "e1", "text": " Café ", "click": true],
            ["ref": "e2", "desc": "Search", "click": true],
            ["ref": "e3", "text": "Cafeteria", "click": true],
        ]
        XCTAssertEqual(try refs(.text("cafe"), rows), ["e1"])
        XCTAssertEqual(try refs(.text("search"), rows), ["e2"])
        XCTAssertEqual(try refs(.text("caf"), rows), [])
    }

    /// [MCP-133] A view id is matched exactly, and an id is not a text.
    func testAnIdIsMatchedExactly_MCP133() throws {
        let rows: [[String: Any]] = [["ref": "e1", "id": "buy", "text": "Pay", "click": true]]
        XCTAssertEqual(try refs(.id("buy"), rows), ["e1"])
        XCTAssertEqual(try refs(.id("Buy"), rows), [])
        XCTAssertEqual(try refs(.text("buy"), rows), [])
    }

    /// [MCP-133] Off-screen rows and rows with no ref cannot be pressed.
    func testOnlyAPressableRowMatches_MCP133() throws {
        XCTAssertEqual(try refs(.text("Buy"), [["ref": "e1", "text": "Buy", "off": true], ["k": NSNull(), "text": "Buy"]]), [])
    }

    /// [MCP-133] Two rows inside one control are one element; two controls are two.
    func testMatchesInOneControlCountOnce_MCP133() throws {
        XCTAssertEqual(try refs(.text("Buy"), [
            ["ref": "e1", "click": true, "desc": "Buy"],
            ["ref": "e2", "p": 0, "text": "Buy"],
        ]), ["e1"])
        XCTAssertEqual(try refs(.text("Buy"), [
            ["ref": "e1", "click": true], ["ref": "e2", "p": 0, "text": "Buy"],
            ["ref": "e3", "click": true], ["ref": "e4", "p": 2, "text": "Buy"],
        ]), ["e2", "e4"])
    }

    /// [MCP-133] A title does not stand in the way of the control of its name.
    func testALabelYieldsToAControl_MCP133() throws {
        XCTAssertEqual(try refs(.text("Timer"), [
            ["ref": "e1", "text": "Timer"],
            ["ref": "e2", "click": true, "desc": "Timer"], ["ref": "e3", "p": 1, "text": "Timer"],
        ]), ["e2"])
        XCTAssertEqual(try refs(.text("Name"), [
            ["ref": "e1", "text": "Name"], ["ref": "e2", "edit": true, "hintText": "Name", "hint": true],
        ]), ["e2"])
        // Two labels and no control: still not guessed.
        XCTAssertEqual(try refs(.text("Name"), [["ref": "e1", "text": "Name"], ["ref": "e2", "text": "Name"]]), ["e1", "e2"])
    }

    /// [MCP-133] The chosen tab of a bottom bar is selected and not clickable,
    /// and so is every row in it: one control, by its outermost selected row.
    func testASelectedTabIsOneControl_MCP133() throws {
        let tab: [[String: Any]] = [
            ["ref": "e1", "text": "Timer"],
            ["ref": "e2", "sel": true, "desc": "Timer"], ["ref": "e3", "p": 1, "sel": true],
            ["ref": "e4", "p": 2, "sel": true, "text": "Timer"],
        ]
        XCTAssertEqual(try refs(.text("Timer"), tab), ["e2"])
        // A card of that name acts too: two controls are never guessed between.
        XCTAssertEqual(try refs(.text("Timer"), tab + [["ref": "e5", "click": true, "desc": "Timer"]]), ["e2", "e5"])
    }

    /// [MCP-133] A malformed parent loop ends.
    func testAParentLoopEnds_MCP133() throws {
        XCTAssertEqual(try refs(.text("Buy"), [
            ["ref": "e1", "p": 1, "text": "Buy"], ["ref": "e2", "p": 0],
        ]), ["e1"])
        XCTAssertEqual(try refs(.text("Buy"), [
            ["ref": "e1", "p": 1, "sel": true, "text": "Buy"], ["ref": "e2", "p": 0, "sel": true],
        ]), ["e1"])
    }

    /// [MCP-133] `ambiguous` lists at most ten matches and says how many there are.
    func testTheListOfMatchesIsCapped_MCP133() throws {
        let rows = (1...12).map { ["ref": "e\($0)", "text": "Add", "click": true] as [String: Any] }
        let found = UITreeTarget.resolve(.text("Add"), in: try nodes(rows))
        let refusal = try XCTUnwrap(UITreeTarget.refusal(found, target: .text("Add"), window: 3))
        XCTAssertEqual(refusal.code, .ambiguous)
        XCTAssertEqual(refusal.message,
                       "12 elements on window 3 match \"Add\", so nothing was pressed. Pass one of these refs as ref.")
        XCTAssertEqual((refusal.extra["matches"] as? [[String: Any]])?.count, UITreeTarget.maxMatches)
        let one = UITreeTarget.resolve(.text("Add"), in: try nodes([rows[0]]))
        XCTAssertNil(UITreeTarget.refusal(one, target: .text("Add"), window: 3))
    }
}
