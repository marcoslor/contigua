// Reading less of a window (plan T9, #170): the text view of a tree (MCP-74),
// `find` over its nodes, the off-screen ones included (MCP-75, MCP-106), a hint
// read as a hint (MCP-104), and the arguments that ask for them.

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class UITreeTextTests: XCTestCase {

    /// A phone's `ui.tree` reply holding [nodes], parsed as the Mac parses it.
    private func tree(_ nodes: [[String: Any]]) throws -> UITree {
        let raw: [String: Any] = ["t": "ui.tree", "stream": 3, "seq": 1, "ok": true,
                                  "displayId": 2, "size": [1080, 2340], "truncated": false,
                                  "layers": [["i": 0, "type": "app", "active": true]],
                                  "nodes": nodes]
        return try XCTUnwrap(UITree(message: JSONMessage(raw: raw)))
    }

    /// The tool's answer for [tree] before any filter: its encoded JSON.
    private func answer(_ tree: UITree) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tree.encoded().utf8)) as? [String: Any])
    }

    private func box(_ row: Int) -> [Int] { [0, row * 20, 1080, row * 20 + 20] }

    // MARK: The text view (MCP-74)

    // [MCP-74]
    func testTheTextViewReadsInOrderWithRefs() throws {
        let read = try tree([
            ["i": 0, "k": 3, "role": "TextView", "text": "Ada Lovelace", "heading": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 1, "k": 5, "role": "TextView", "text": "Born 1815", "box": box(2), "at": [0.5, 0.02]],
            ["i": 2, "k": 9, "role": "Button", "text": "Read more", "click": true,
             "box": box(3), "at": [0.5, 0.03]],
            ["i": 3, "k": 4, "role": "EditText", "pwd": true, "edit": true, "text": "hunter2",
             "box": box(4), "at": [0.5, 0.04]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "# Ada Lovelace\nBorn 1815\nRead more [e9 Button]\n[e4 EditText edit pwd]")
    }

    // [MCP-74] A node with no label and nothing to do gives no line; a focused
    // field names its states after the role.
    func testTheTextViewSkipsUnlabelledLayoutAndNamesStates() throws {
        let read = try tree([
            ["i": 0, "k": 1, "role": "FrameLayout", "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 12, "p": 0, "role": "Button", "desc": "Close", "click": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 4, "p": 0, "role": "EditText", "text": "milk", "edit": true, "focus": true,
             "box": box(2), "at": [0.5, 0.02]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes), "Close [e12 Button]\nmilk [e4 EditText edit focus]")
    }

    // [MCP-104] [MCP-106]
    func testAHintReadsAsAHint() throws {
        let read = try tree([
            ["i": 0, "k": 7, "role": "EditText", "hint": true, "hintText": "Search", "edit": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 1, "k": 20, "role": "RecyclerView", "scroll": true, "hidden": [0, 41],
             "box": box(2), "at": [0.5, 0.02]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "Search (hint) [e7 EditText edit]\n[e20 RecyclerView scroll, 0 before, 41 after]")
    }

    // [MCP-74] A formatted value and a different accessible description are
    // both said: the visible text alone loses what the page reads out.
    func testDistinctDescIsShownAlongsideText_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 31, "role": "TextView", "text": "R$ 36 69",
             "desc": "36 reais com 69 centavos", "box": box(1), "at": [0.5, 0.01]],
            ["i": 1, "k": 32, "role": "TextView", "text": "Settings", "desc": "Settings",
             "box": box(2), "at": [0.5, 0.02]],
            ["i": 2, "k": 33, "role": "EditText", "text": "36", "desc": "Price",
             "edit": true, "box": box(3), "at": [0.5, 0.03]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "R$ 36 69 — 36 reais com 69 centavos\nSettings\n36 — Price [e33 EditText edit]")
    }

    // [MCP-74] An unlabelled clickable wrapper adopts the labels of its
    // non-actionable children, so a cross-platform toolkit's icon button reads
    // as one line.
    func testUnlabelledClickableWrapperAdoptsNonActionableChildLabels_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 16, "role": "View", "click": true, "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 17, "p": 0, "role": "TextView", "desc": "Settings",
             "box": box(1), "at": [0.5, 0.01]],
            // A clickable card holding a clickable button keeps the button: an
            // actionable descendant is never swallowed.
            ["i": 2, "k": 18, "role": "View", "click": true, "box": box(2), "at": [0.5, 0.02]],
            ["i": 3, "k": 19, "p": 2, "role": "TextView", "text": "Item 3",
             "box": box(3), "at": [0.5, 0.03]],
            ["i": 4, "k": 20, "p": 2, "role": "Button", "text": "Add to cart", "click": true,
             "box": box(4), "at": [0.5, 0.04]],
            // An off-screen descendant keeps its own line: a swipe may reach it.
            ["i": 5, "k": 21, "role": "View", "click": true, "box": box(5), "at": [0.5, 0.05]],
            ["i": 6, "k": 22, "p": 5, "role": "TextView", "text": "Row 7", "off": true],
        ])
        // A clickable card reads as its own words, with its inner button on
        // its own line: an actionable descendant is never swallowed.
        let expected = "Settings [e16 View]\nItem 3 [e18 View]\nAdd to cart [e20 Button]\n"
            + "[e21 View]\nRow 7 [e22 TextView off]"
        XCTAssertEqual(UITreeText.text(read.nodes), expected)
        // The encoded answer's rows read the same way.
        XCTAssertEqual(UITreeText.text(answer: try answer(read)), expected)
    }

    // [MCP-74] A card takes its own words and leaves its button's to the
    // button: what sits under a control that acts is that control's.
    func testAClickableCardReadsAsOneLine_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 18, "role": "View", "click": true, "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 19, "p": 0, "role": "TextView", "text": "Item 3", "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 20, "p": 0, "role": "View", "click": true, "box": box(2), "at": [0.5, 0.02]],
            ["i": 3, "k": 21, "p": 2, "role": "TextView", "text": "Add to cart",
             "box": box(3), "at": [0.5, 0.03]],
            ["i": 4, "k": 22, "p": 0, "role": "TextView", "text": "R$ 10", "box": box(4), "at": [0.5, 0.04]],
        ])
        let expected = "Item 3 R$ 10 [e18 View]\nAdd to cart [e20 View]"
        XCTAssertEqual(UITreeText.text(read.nodes), expected)
        XCTAssertEqual(UITreeText.text(answer: try answer(read)), expected)
    }

    // [MCP-74] A clickable root around a whole page is no card: it would drag
    // the page onto one line, so its labels stay apart.
    func testAPageWideWrapperTakesNoLabels_MCP74() throws {
        let button: [String: Any] = ["i": 40, "k": 40, "p": 0, "role": "Button", "text": "Next",
                                     "click": true, "box": box(40), "at": [0.5, 0.9]]
        let root: [String: Any] = ["i": 0, "k": 1, "role": "FrameLayout", "click": true,
                                   "box": box(0), "at": [0.5, 0.0]]
        func label(_ n: Int, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["i": n, "k": n + 1, "p": 0, "role": "TextView", "text": "Line \(n)",
             "box": box(n), "at": [0.5, 0.1]].merging(extra) { _, new in new }
        }
        let six = try tree([root] + (1...6).map { label($0) } + [button])
        XCTAssertEqual(UITreeText.text(six.nodes),
                       "Line 1 Line 2 Line 3 Line 4 Line 5 Line 6 [e1 FrameLayout]\nNext [e40 Button]")
        let seven = try tree([root] + (1...7).map { label($0) } + [button])
        XCTAssertEqual(UITreeText.text(seven.nodes).split(separator: "\n").count, 9, "more than 6 labels")
        let heading = try tree([root, label(1, ["heading": true]), label(2), button])
        XCTAssertEqual(UITreeText.text(heading.nodes),
                       "[e1 FrameLayout]\n# Line 1\nLine 2\nNext [e40 Button]", "a heading")
        let list = try tree([root, label(1),
                             ["i": 2, "k": 3, "p": 0, "role": "RecyclerView", "scroll": true,
                              "box": box(2), "at": [0.5, 0.2]]])
        XCTAssertEqual(UITreeText.text(list.nodes), "[e1 FrameLayout]\nLine 1\n[e3 RecyclerView scroll]", "a list")
    }

    // [MCP-74] A switch that is off says so: without a word it reads as no
    // switch at all, and `off` alone is an off-screen row.
    func testASwitchSaysWhichWayItIs_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 16, "role": "Switch", "text": "Wi-Fi", "click": true, "check": false,
             "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 17, "role": "CheckBox", "text": "Bluetooth", "check": true,
             "box": box(1), "at": [0.5, 0.01]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "Wi-Fi [e16 Switch unchecked]\nBluetooth [e17 CheckBox checked]")
    }

    // [MCP-74] A control with no words is named by its view id; one with words,
    // and a layout that takes no input, are not.
    func testAnUnlabelledControlNamesItsViewId_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 5, "role": "ImageButton", "id": "send", "click": true,
             "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 6, "role": "Button", "text": "Buy", "id": "buy", "click": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 7, "role": "FrameLayout", "id": "container", "box": box(2), "at": [0.5, 0.02]],
            ["i": 3, "k": 8, "role": "EditText", "id": "message", "edit": true, "focus": true,
             "box": box(3), "at": [0.5, 0.03]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "[e5 ImageButton #send]\nBuy [e6 Button]\n[e8 EditText #message edit focus]")
    }

    // [MCP-74] The tree omits off-screen rows, so a row's `i` and its position
    // in the read differ: the wrapper fold compares nodes by `i`, never by
    // position, or it silently stops folding on a real screen.
    func testUnlabelledClickableWrapperFoldsWithNonContiguousIndices_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 1, "role": "TextView", "text": "Before", "box": box(0), "at": [0.5, 0.0]],
            ["i": 10, "k": 10, "role": "LinearLayout", "click": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 11, "k": 11, "p": 10, "role": "TextView", "hint": true, "hintText": "Search",
             "box": box(2), "at": [0.5, 0.02]],
            ["i": 20, "k": 20, "role": "View", "click": true, "box": box(3), "at": [0.5, 0.03]],
            ["i": 21, "k": 21, "p": 20, "role": "TextView", "desc": "Settings",
             "box": box(4), "at": [0.5, 0.04]],
        ])
        let expected = "Before\nSearch (hint) [e10 LinearLayout]\nSettings [e20 View]"
        XCTAssertEqual(UITreeText.text(read.nodes), expected)
        // The encoded answer's rows fold the same way.
        XCTAssertEqual(UITreeText.text(answer: try answer(read)), expected)
    }

    // [MCP-74] [MCP-75] One gapped tree read three ways — the parsed nodes, the
    // encoded answer and a `find`'s answer — keeps every feature in parity: a
    // heading, a password, a shown hint, a distinct desc, both covers, a
    // scrollable's counts, an off-screen row with its way and list, and an
    // unlabelled clickable wrapper. Every feature a row can carry lives in one
    // parser (UITree.Node.parse), so the text view cannot drift from `find`.
    func testEveryNodeFeatureStaysInParityAcrossTreeTextObserveAndFind_MCP74_MCP75() throws {
        let read = try tree([
            ["i": 0, "k": 3, "role": "TextView", "text": "Ada Lovelace", "heading": true,
             "box": box(0), "at": [0.5, 0.0]],
            ["i": 10, "k": 4, "role": "EditText", "pwd": true, "edit": true, "text": "hunter2",
             "id": "password_field", "box": box(1), "at": [0.5, 0.01]],
            ["i": 11, "k": 7, "role": "EditText", "hint": true, "hintText": "Buscar ofertas",
             "edit": true, "box": box(2), "at": [0.5, 0.02]],
            ["i": 20, "k": 31, "role": "TextView", "text": "R$ 36 69",
             "desc": "36 reais com 69 centavos", "box": box(3), "at": [0.5, 0.03]],
            ["i": 30, "k": 40, "role": "Button", "text": "Read more", "click": true,
             "covered": 99, "box": box(4), "at": [0.5, 0.04]],
            ["i": 31, "k": 41, "role": "Button", "text": "Continue", "click": true,
             "covered": "window", "box": box(5), "at": [0.5, 0.05]],
            ["i": 40, "k": 20, "role": "RecyclerView", "scroll": true, "hidden": [2, 5],
             "box": box(6), "at": [0.5, 0.06]],
            ["i": 50, "k": 33, "p": 40, "role": "TextView", "text": "Row 50",
             "off": true, "where": "below"],
            ["i": 60, "k": 16, "role": "View", "click": true, "box": box(7), "at": [0.5, 0.07]],
            ["i": 61, "k": 17, "p": 60, "role": "TextView", "desc": "Settings",
             "box": box(8), "at": [0.5, 0.08]],
        ])

        // 1. The parsed nodes and the encoded answer read identically, every
        // feature on its own line's words.
        let fromNodes = UITreeText.text(read.nodes)
        XCTAssertEqual(UITreeText.text(answer: try answer(read)), fromNodes,
                       "the encoded answer drifted from the parsed nodes")
        let lines = fromNodes.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [
            "# Ada Lovelace",
            "[e4 EditText #password_field edit pwd]",
            "Buscar ofertas (hint) [e7 EditText edit]",
            "R$ 36 69 — 36 reais com 69 centavos",
            "Read more [e40 Button, covered by e99]",
            "Continue [e41 Button, covered by window]",
            "[e20 RecyclerView scroll, 2 before, 5 after]",
            "Row 50 [e33 TextView off below]",
            "Settings [e16 View]",
        ], "the text view lost a feature: \(lines)")

        // 2. `find` reads every field the text view does, and its answer's text
        // is the text of the rows it kept, with the same `in`.
        let needles: [(String, [Int])] = [
            ("buscar", [11]),          // a shown hint's words (MCP-104)
            ("ada", [0]),              // a heading's text
            ("reais", [20]),           // a desc that differs from the text
            ("password_field", [10]),  // a view id
            ("row 50", [50]),          // an off-screen row, by its text
            ("settings", [61]),        // a wrapped child's desc
        ]
        for (needle, rows) in needles {
            let found = UITreeText.find(needle, in: read.nodes)
            XCTAssertEqual(found.rows, rows, "find \(needle): \(found.rows)")
            XCTAssertEqual(found.total, read.nodes.count, "find \(needle) lost rows from total")
            let filtered = UITreeText.findAnswer(try answer(read), found)
            let kept = read.nodes.filter { Set(found.rows).contains($0.index) }
            XCTAssertEqual(UITreeText.text(answer: filtered),
                           UITreeText.text(kept, within: found.within),
                           "find \(needle)'s answer drifted from its own rows")
        }
        XCTAssertEqual(UITreeText.find("row 50", in: read.nodes).within, [50: "e20"],
                       "an off-screen match lost the list that holds it")
        XCTAssertEqual(UITreeText.find("nowhere", in: read.nodes).matched, 0)
    }

    // MARK: find (MCP-75, MCP-106)

    // [MCP-75] A shown hint is where an empty field keeps its words (MCP-104),
    // so `find` reads it too: a search bar with no text still matches.
    func testFindMatchesHintText_MCP75() throws {
        let read = try tree([
            ["i": 0, "k": 7, "role": "EditText", "hint": true, "hintText": "Buscar productos",
             "edit": true, "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 8, "role": "EditText", "hint": true, "hintText": "Café",
             "edit": true, "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 9, "role": "TextView", "text": "Tea", "box": box(2), "at": [0.5, 0.02]],
        ])
        XCTAssertEqual(UITreeText.find("buscar", in: read.nodes).rows, [0])
        XCTAssertEqual(UITreeText.find("PRODUCTOS", in: read.nodes).rows, [0], "case")
        XCTAssertEqual(UITreeText.find("cafe", in: read.nodes).rows, [1], "diacritics")
        XCTAssertEqual(UITreeText.find("nowhere", in: read.nodes).matched, 0)
    }

    // [MCP-73] [MCP-74] A covered node says so in the text view: a promo
    // modal's button is not the same control as one nothing sits over.
    func testCoveredNodeIsMarkedInTextView_MCP74() throws {
        let read = try tree([
            ["i": 0, "k": 9, "role": "Button", "text": "Read more", "click": true,
             "box": box(0), "at": [0.5, 0.0], "covered": 31],
            ["i": 1, "k": 10, "role": "Button", "text": "Read more", "click": true,
             "box": box(1), "at": [0.5, 0.01], "covered": "window"],
            ["i": 2, "k": 11, "role": "Button", "text": "Read more", "click": true,
             "box": box(2), "at": [0.5, 0.02]],
        ])
        let expected = "Read more [e9 Button, covered by e31]\n"
            + "Read more [e10 Button, covered by window]\nRead more [e11 Button]"
        XCTAssertEqual(UITreeText.text(read.nodes), expected)
        // An observed read comes back encoded: it reads the same way.
        XCTAssertEqual(UITreeText.text(answer: try answer(read)), expected)
    }

    // [MCP-75]
    func testFindKeepsOnlyMatches() throws {
        var rows: [[String: Any]] = (0..<86).map { n in
            ["i": n, "k": 100 + n, "role": "TextView", "text": "Row \(n)", "box": box(n), "at": [0.5, 0.1]]
        }
        rows.insert(["i": 40, "k": 3, "role": "TextView", "text": "Ada Lovelace", "heading": true,
                     "box": box(40), "at": [0.5, 0.4]], at: 40)
        for n in 41..<rows.count { rows[n]["i"] = n }
        let read = try tree(rows)
        XCTAssertEqual(read.nodes.count, 87)

        let found = UITreeText.find("lovel", in: read.nodes)
        XCTAssertEqual(found.matched, 1)
        XCTAssertEqual(found.total, 87)
        let filtered = UITreeText.findAnswer(try answer(read), found)
        let nodes = try XCTUnwrap(filtered["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes.first?["ref"] as? String, "e3")
        XCTAssertEqual(nodes.first?["text"] as? String, "Ada Lovelace")
        XCTAssertEqual(filtered["matched"] as? Int, 1)
        XCTAssertEqual(filtered["total"] as? Int, 87)

        XCTAssertEqual(UITreeText.find("ADA", in: read.nodes).matched, 1, "case")

        let cafe = try tree([
            ["i": 0, "k": 1, "role": "TextView", "text": "Café", "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 2, "role": "ImageButton", "desc": "Café menu", "click": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 5, "role": "Button", "id": "cafe_order", "click": true,
             "box": box(2), "at": [0.5, 0.02]],
            ["i": 3, "k": 6, "role": "TextView", "text": "Tea", "box": box(3), "at": [0.5, 0.03]],
        ])
        XCTAssertEqual(UITreeText.find("cafe", in: cafe.nodes).matched, 3,
                       "diacritics, over text, description and view id")

        let none = UITreeText.find("nowhere", in: read.nodes)
        let empty = UITreeText.findAnswer(try answer(read), none)
        XCTAssertEqual((empty["nodes"] as? [Any])?.count, 0)
        XCTAssertEqual(empty["matched"] as? Int, 0)
        XCTAssertEqual(empty["total"] as? Int, 87)
    }

    // [MCP-106] The pure half: an off-screen match names the scrollable that
    // holds it as `in`, and has no `at`.
    func testAnOffScreenMatchNamesItsScrollable() throws {
        let read = try tree([
            ["i": 0, "k": 1, "role": "FrameLayout", "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 20, "p": 0, "role": "RecyclerView", "scroll": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 2, "k": 21, "p": 1, "role": "LinearLayout", "off": true],
            ["i": 3, "k": 33, "p": 2, "role": "TextView", "text": "Row 50", "off": true],
            ["i": 4, "k": 34, "p": 1, "role": "TextView", "text": "Row 1", "box": box(2), "at": [0.5, 0.02]],
            ["i": 5, "k": 35, "p": 0, "role": "TextView", "text": "Row 99", "off": true],
        ])
        let filtered = UITreeText.findAnswer(try answer(read), UITreeText.find("row", in: read.nodes))
        let nodes = try XCTUnwrap(filtered["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.compactMap { $0["ref"] as? String }, ["e33", "e34", "e35"])
        XCTAssertEqual(nodes[0]["in"] as? String, "e20")
        XCTAssertNil(nodes[0]["at"])
        XCTAssertEqual(nodes[0]["off"] as? Bool, true)
        XCTAssertNil(nodes[1]["in"], "an on-screen match needs no swipe")
        XCTAssertNil(nodes[2]["in"], "no scrollable holds it")
    }

    // [MCP-106] Through the tool: `find` asks the phone with `offscreen: true`,
    // the match comes back `off` with no `at` and `in` the list's ref; a plain
    // `ui_tree` read does not ask for off-screen nodes.
    @MainActor
    func testFindReachesAnOffScreenNode() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
            ["i": 1, "k": 33, "p": 0, "role": "TextView", "text": "Row 50", "off": true,
             "where": "below"],
        ]
        let (found, _) = await fixture.call("ui_tree", ["window": Int(window.stream), "find": "row 50",
                                                        "format": "tree"])
        XCTAssertEqual(found["isError"] as? Bool, false, "ui_tree failed: \(found)")
        let reads = fixture.sent("ui.tree")
        XCTAssertEqual(reads.count, 1, "one ui.tree: \(fixture.sentTypes())")
        XCTAssertEqual(reads.first?.bool("offscreen"), true, "find must ask for off-screen nodes")
        let structured = try XCTUnwrap(found["structuredContent"] as? [String: Any])
        let nodes = try XCTUnwrap(structured["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes.first?["ref"] as? String, "e33")
        XCTAssertEqual(nodes.first?["off"] as? Bool, true)
        XCTAssertEqual(nodes.first?["where"] as? String, "below")
        XCTAssertNil(nodes.first?["at"])
        XCTAssertEqual(nodes.first?["in"] as? String, "e20")
        XCTAssertEqual(structured["matched"] as? Int, 1)
        XCTAssertEqual(structured["total"] as? Int, 2)

        let (plain, _) = await fixture.call("ui_tree", ["window": Int(window.stream)])
        XCTAssertEqual(plain["isError"] as? Bool, false, "ui_tree failed: \(plain)")
        let plainReads = fixture.sent("ui.tree")
        XCTAssertEqual(plainReads.count, 1)
        XCTAssertNil(plainReads.first?.raw["offscreen"], "a plain read must not ask for off-screen nodes")
    }

    // [MCP-75] `where` rides right after `off` in the bracket; without it
    // the bracket is what it was.
    func testAnOffScreenBracketNamesWhere_MCP75() throws {
        let read = try tree([
            ["i": 0, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
            ["i": 1, "k": 33, "p": 0, "role": "TextView", "text": "Row 50",
             "off": true, "where": "below"],
            ["i": 2, "k": 34, "p": 0, "role": "TextView", "text": "Row 99",
             "off": true, "where": "hidden"],
            ["i": 3, "k": 35, "p": 0, "role": "TextView", "text": "Row 7", "off": true],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes, within: [1: "e20", 2: "e20", 3: "e20"]),
                       "[e20 RecyclerView scroll]\nRow 50 [e33 TextView off below, in e20]\n"
                       + "Row 99 [e34 TextView off hidden, in e20]\nRow 7 [e35 TextView off, in e20]")
    }

    // [MCP-75] `find` with `format: "text"`: the text view of the matches only,
    // an off-screen one bracketed `off, in <the list's ref>`.
    @MainActor
    func testFindWithTheTextFormatReadsOnlyTheMatches() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
            ["i": 1, "k": 31, "p": 0, "role": "TextView", "text": "Other",
             "box": [0, 200, 1080, 300], "at": [0.5, 0.1]],
            ["i": 2, "k": 33, "p": 0, "role": "TextView", "text": "Row 50", "off": true],
        ]
        let (answer, _) = await fixture.call("ui_tree", ["window": Int(window.stream),
                                                         "find": "row 50", "format": "text"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "ui_tree failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["text"] as? String, "Row 50 [e33 TextView off, in e20]")
        XCTAssertNil(structured["nodes"])
        XCTAssertEqual(structured["matched"] as? Int, 1)
        XCTAssertEqual(structured["total"] as? Int, 3)
        XCTAssertEqual(fixture.sent("ui.tree").first?.bool("offscreen"), true)
    }

    // [MCP-74] Through the tool: `format: "text"` answers `text` and no nodes.
    @MainActor
    func testTheTextFormatAnswersText() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 2, "role": "Button", "text": "Continue", "click": true,
             "box": [100, 1400, 980, 1600], "at": [0.5, 0.64]],
        ]
        let (answer, _) = await fixture.call("ui_tree", ["window": Int(window.stream), "format": "text"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "ui_tree failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["format"] as? String, "text")
        XCTAssertEqual(structured["text"] as? String, "Continue [e2 Button]")
        XCTAssertNil(structured["nodes"])
        XCTAssertEqual(structured["window"] as? Int, Int(window.stream))
        XCTAssertNotNil(structured["snapshot"] as? Int)
        XCTAssertNotNil(structured["state"] as? String)
        XCTAssertNil(fixture.sent("ui.tree").first?.raw["offscreen"])
    }

    // [MCP-116] A clipped row reads as a `clipped` state in its bracket, a
    // plain label included: a sliver is never read as the whole control.
    func testAClippedNodeReadsAsClipped_MCP116() throws {
        let read = try tree([
            ["i": 0, "k": 12, "role": "Button", "text": "Buy", "click": true, "clipped": true,
             "box": box(1), "at": [0.5, 0.01]],
            ["i": 1, "k": 13, "role": "TextView", "text": "Label", "clipped": true,
             "box": box(2), "at": [0.5, 0.02]],
            ["i": 2, "k": 14, "role": "TextView", "text": "Whole", "box": box(3), "at": [0.5, 0.03]],
        ])
        XCTAssertEqual(UITreeText.text(read.nodes),
                       "Buy [e12 Button clipped]\nLabel [e13 TextView clipped]\nWhole")
    }

    // [MCP-116] `root` keeps the row and its descendants by `p` against kept
    // `i` values: the rows an off-screen read leaves out make `i` and a
    // position differ, so a position would keep the wrong rows.
    func testRootKeepsTheSubtreeWithGappedIndices_MCP116() throws {
        let read = try tree([
            ["i": 0, "k": 1, "role": "TextView", "text": "Before", "box": box(0), "at": [0.5, 0.0]],
            ["i": 1, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 20, 1080, 600], "at": [0.5, 0.2]],
            ["i": 2, "k": 21, "p": 1, "role": "TextView", "text": "Row 1", "box": box(2), "at": [0.5, 0.02]],
            ["i": 10, "k": 22, "p": 1, "role": "TextView", "text": "Row 10", "box": box(3), "at": [0.5, 0.03]],
            ["i": 11, "k": 23, "role": "TextView", "text": "After", "box": box(4), "at": [0.5, 0.04]],
        ])
        XCTAssertEqual(UITreeText.scope("e20", in: read.nodes)?.map(\.index), [1, 2, 10])
        XCTAssertEqual(UITreeText.scope("e21", in: read.nodes)?.map(\.index), [2])
        XCTAssertNil(UITreeText.scope("e99", in: read.nodes), "a ref the read does not name")
    }

    // [MCP-116] Through the tool: a find under a row of a list searches only
    // the subtree, counts it in `total`, and `in` still names the list above
    // it, the scrollable a client must swipe.
    @MainActor
    func testRootScopesFindAndNamesTheListAboveIt_MCP116() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
            ["i": 1, "k": 21, "p": 0, "role": "LinearLayout",
             "box": [0, 200, 1080, 400], "at": [0.5, 0.1]],
            ["i": 2, "k": 22, "p": 1, "role": "TextView", "text": "Row 2", "off": true,
             "where": "below"],
            ["i": 3, "k": 24, "role": "TextView", "text": "Outside",
             "box": [0, 600, 1080, 700], "at": [0.5, 0.2]],
        ]
        let (answer, _) = await fixture.call("ui_tree", ["window": Int(window.stream),
                                                         "root": "e21", "find": "row",
                                                         "format": "tree"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "ui_tree failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        let nodes = try XCTUnwrap(structured["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.compactMap { $0["ref"] as? String }, ["e22"], "only the subtree's match")
        XCTAssertEqual(nodes.first?["in"] as? String, "e20", "the list above the subtree holds it")
        XCTAssertEqual(structured["matched"] as? Int, 1)
        XCTAssertEqual(structured["total"] as? Int, 2, "total counts the subtree")
        XCTAssertNotNil(structured["snapshot"] as? Int)
    }

    // [MCP-116] Through the tool: `root` scopes the tree answer and the text
    // view alike, so a sibling outside the subtree never reaches the reader.
    @MainActor
    func testRootScopesTheTextView_MCP116() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 20, "role": "RecyclerView", "scroll": true,
             "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
            ["i": 1, "k": 21, "p": 0, "role": "TextView", "text": "Row 1",
             "box": [0, 200, 1080, 300], "at": [0.5, 0.1]],
            ["i": 2, "k": 24, "role": "TextView", "text": "Outside",
             "box": [0, 600, 1080, 700], "at": [0.5, 0.2]],
        ]
        let (treeAnswer, _) = await fixture.call("ui_tree", ["window": Int(window.stream), "root": "e21",
                                                             "format": "tree"])
        XCTAssertEqual(treeAnswer["isError"] as? Bool, false, "ui_tree failed: \(treeAnswer)")
        let tree = try XCTUnwrap(treeAnswer["structuredContent"] as? [String: Any])
        XCTAssertEqual((tree["nodes"] as? [[String: Any]])?.compactMap { $0["ref"] as? String }, ["e21"])

        let (textAnswer, _) = await fixture.call("ui_tree", ["window": Int(window.stream),
                                                            "root": "e20", "format": "text"])
        XCTAssertEqual(textAnswer["isError"] as? Bool, false, "ui_tree failed: \(textAnswer)")
        let text = try XCTUnwrap(textAnswer["structuredContent"] as? [String: Any])
        XCTAssertEqual(text["text"] as? String, "[e20 RecyclerView scroll]\nRow 1",
                       "the list and its row, nothing outside")
    }

    // MARK: Arguments

    // [MCP-34] [MCP-74] [MCP-75]
    func testTheReadLessArgumentsParse() throws {
        XCTAssertEqual(try MCPArguments.call("list_apps", [:]), .listApps())
        XCTAssertEqual(try MCPArguments.call("list_apps", ["query": "calc", "limit": 5]),
                       .listApps(query: "calc", limit: 5))
        XCTAssertThrowsError(try MCPArguments.call("list_apps", ["limit": 0]))
        XCTAssertThrowsError(try MCPArguments.call("list_apps", ["limit": 501]))
        XCTAssertThrowsError(try MCPArguments.call("list_apps", ["query": ""]))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "format": "text"]),
                       .uiTree(window: 3, format: .text))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "find": "Ada"]),
                       .uiTree(window: 3, format: .text, find: "Ada"))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3]),
                       .uiTree(window: 3, format: .text, find: nil))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "format": "tree"]),
                       .uiTree(window: 3, format: .tree))
        XCTAssertThrowsError(try MCPArguments.call("ui_tree", ["window": 3, "format": "xml"]))
        XCTAssertThrowsError(try MCPArguments.call("ui_tree", ["window": 3, "find": ""]))
    }

    // MARK: observe: "text" (MCP-82)

    // [MCP-82] Every tool that observes takes `text`.
    func testObserveTakesText() throws {
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5, "observe": "text"]),
                       .tap(window: 3, x: 0.5, y: 0.5, observe: .text))
        XCTAssertEqual(try MCPArguments.call("press_key", ["window": 3, "key": "back", "observe": "text"]),
                       .pressKey(window: 3, key: .back, observe: .text))
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "ms": 10, "observe": "text"]),
                       .wait(window: 3, mode: .clock(ms: 10), timeoutMs: 10000, observe: .text))
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Shop", "observe": "text"]),
                       .openApp("Shop", newWindow: false, observe: .text))
    }

    // [MCP-82] A text observe reads the tree after the settle, as a tree observe does.
    func testObserveTextReadsAfterTheSettle() {
        var machine = MCPActMachine(path: .input, wait: .none, observe: .text)
        var actions: [MCPActMachine.Action]
        (machine, actions) = MCPActMachine.step(machine, .turn(.live))
        XCTAssertEqual(actions, [.sendInput])
        (machine, actions) = MCPActMachine.step(machine, .inputSent)
        XCTAssertEqual(actions, [.sendTree(req: 1)])
        (machine, actions) = MCPActMachine.step(machine, .treeReply(req: 1, "{}"))
        XCTAssertEqual(actions, [.answer(MCPActMachine.Answer(settle: MCPActMachine.Settle(state: "not_waited"),
                                                              tree: "{}"))])
    }

    // [MCP-82] [MCP-74] The act, open and wait answers carry the text view
    // as `text`, in place of `tree`.
    func testObserveTextCarriesTheTextView() throws {
        let read = try tree([
            ["i": 0, "k": 2, "role": "Button", "text": "Continue", "click": true,
             "box": box(1), "at": [0.5, 0.01]],
        ])
        let result = MCPActMachine.Answer(settle: MCPActMachine.Settle(state: "settled", waitedMs: 300),
                                          tree: read.encoded())
        let text = MCPActEnvelope.answer(window: 3, did: MCPActDid.key("back"), frameAtInput: 1,
                                         result: result, observe: .text)
        XCTAssertEqual(text["text"] as? String, "Continue [e2 Button]")
        XCTAssertNil(text["tree"])
        let nodes = MCPActEnvelope.answer(window: 3, did: MCPActDid.key("back"), frameAtInput: 1,
                                          result: result, observe: .tree)
        XCTAssertNotNil(nodes["tree"] as? [String: Any])
        XCTAssertNil(nodes["text"])

        let opened = MCPOpenAnswer.answer(window: 3, kind: .app, package: "com.example.shop", label: "Shop",
                                          opened: .new, openedBy: "you", size: [1080, 2340], result: result,
                                          observe: .text)
        XCTAssertEqual(opened["text"] as? String, "Continue [e2 Button]")
        XCTAssertNil(opened["tree"])

        var waited = MCPWaitAnswer(waitedMs: 10)
        waited.observed(try answer(read), .text)
        XCTAssertEqual(waited.object(window: 3)["text"] as? String, "Continue [e2 Button]")
        XCTAssertNil(waited.object(window: 3)["tree"])
    }

    // [MCP-82] A cut or still loading screen says so beside its text, in the
    // act, open and wait answers alike, and every schema declares the keys.
    func testObserveTextKeepsWhatTheReadSaysOfItself_MCP82() throws {
        let read: [String: Any] = ["window": 3, "note": "no nodes", "truncated": true, "loading": true,
                                   "nodes": [[String: Any]]()]
        let result = MCPActMachine.Answer(settle: MCPActMachine.Settle(state: "settled"), tree: MCPJSON.string(read))
        var waited = MCPWaitAnswer(waitedMs: 10)
        waited.observed(read, .text)
        let answers: [(MCPToolName, [String: Any])] = [
            (.tap, MCPActEnvelope.answer(window: 3, did: MCPActDid.key("back"), frameAtInput: 1,
                                         result: result, observe: .text)),
            (.openApp, MCPOpenAnswer.answer(window: 3, kind: .app, package: nil, label: nil, opened: .new,
                                            openedBy: "you", size: [1, 1], result: result, observe: .text)),
            (.wait, waited.object(window: 3)),
        ]
        for (tool, answer) in answers {
            let declared = try XCTUnwrap(MCPOutputSchemas.schema(for: tool)["properties"] as? [String: Any])
            XCTAssertEqual(answer["note"] as? String, "no nodes", tool.rawValue)
            for key in ["truncated", "loading"] { XCTAssertEqual(answer[key] as? Bool, true, "\(tool) \(key)") }
            for key in ["note", "truncated", "loading"] { XCTAssertNotNil(declared[key], "\(tool) \(key)") }
        }
        var whole = MCPWaitAnswer(waitedMs: 10)
        whole.observed(["nodes": [[String: Any]](), "truncated": false], .text)
        XCTAssertNil(whole.object(window: 3)["truncated"], "a whole read says nothing")
    }

    // [MCP-82] Through the tool: a tap with `observe: "text"` answers the text view.
    @MainActor
    func testATapObservingTextAnswersTheTextView() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 2, "role": "Button", "text": "Continue", "click": true,
             "box": [100, 1400, 980, 1600], "at": [0.5, 0.64]],
        ]
        let (answer, _) = await fixture.call("tap", ["window": Int(window.stream), "x": 0.5, "y": 0.2,
                                                     "observe": "text"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "tap failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["text"] as? String, "Continue [e2 Button]")
        XCTAssertNil(structured["tree"])
    }
}
