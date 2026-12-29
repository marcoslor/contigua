// `observe: "changes"` (docs/specs/mcp.md MCP-136): the lines that differ.

import ContiguaCore
import XCTest

final class UITreeChangesTests: XCTestCase {
    private let screen = [
        "# Settings", "Search [e1 Button]", "Network and internet [e2 View]", "Connected devices [e3 View]",
        "Dark theme [e4 Switch unchecked]", "Version 14",
    ]

    private func changes(_ edit: (inout [String]) -> Void) -> String? {
        var now = screen
        edit(&now)
        return UITreeChanges.text(from: screen.joined(separator: "\n"), to: now.joined(separator: "\n"))
    }

    /// [MCP-136] The same screen has no changes: empty, not absent.
    func testTheSameScreenHasNone_MCP136() {
        XCTAssertEqual(changes { _ in }, "")
    }

    /// [MCP-136] An element that stays is one `~` line, as it reads now.
    func testAnElementThatReadsOtherwiseIsOneLine_MCP136() {
        XCTAssertEqual(changes { $0[4] = "Dark theme [e4 Switch checked]" }, "~ Dark theme [e4 Switch checked]")
    }

    /// [MCP-136] New and gone lines, in reading order; words with no ref are a pair.
    func testNewAndGoneLinesInReadingOrder_MCP136() {
        XCTAssertEqual(changes {
            $0.remove(at: 1)
            $0[4] = "Version 15"
            $0.insert("Sound [e9 View]", at: 2)
        }, "- Search [e1 Button]\n+ Sound [e9 View]\n- Version 14\n+ Version 15")
    }

    /// [MCP-136] An element that only moved is no change.
    func testAnElementThatMovedIsNoChange_MCP136() {
        XCTAssertEqual(changes { $0.swapAt(2, 3) }, "")
    }

    /// [MCP-136] Another screen altogether: the screen itself is shorter.
    func testAnotherScreenIsNotSaidAsChanges_MCP136() {
        XCTAssertNil(UITreeChanges.text(from: screen.joined(separator: "\n"), to: "# Camera\nShutter [e20 Button]"))
        XCTAssertNil(UITreeChanges.text(from: "", to: ""))
    }

    /// [MCP-136] A bracket in the words is not a ref.
    func testWordsInBracketsAreNotARef_MCP136() {
        let old = "Note [e]\nA long line that stays the same\nAnother long line"
        XCTAssertEqual(UITreeChanges.text(from: old, to: old.replacingOccurrences(of: "[e]", with: "[east]")),
                       "- Note [e]\n+ Note [east]")
    }
}
