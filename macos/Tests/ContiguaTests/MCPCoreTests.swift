// MCP core: the initialize handshake, the stable tool list, argument validation
// for every tool, and the JSON-RPC error boundaries (docs/design/mcp.md).

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class MCPCoreTests: XCTestCase {

    /// Records calls from the async perform closure without tripping concurrency checks.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [MCPCall] = []
        var calls: [MCPCall] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
        func add(_ call: MCPCall) {
            lock.lock(); storage.append(call); lock.unlock()
        }
    }

    private func line(_ object: [String: Any]) -> Data {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return data + Data("\n".utf8)
    }

    private func request(_ id: Int, _ method: String, _ params: [String: Any]? = nil) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        return line(object)
    }

    private func decode(_ data: Data?) throws -> [String: Any] {
        let unwrapped = try XCTUnwrap(data)
        let object = try JSONSerialization.jsonObject(with: unwrapped)
        return try XCTUnwrap(object as? [String: Any])
    }

    private func errorCode(_ data: Data?) throws -> Int {
        let object = try decode(data)
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        return try XCTUnwrap(error["code"] as? Int)
    }

    private func toolNames() -> [String] {
        MCPTools.all.map(\.name.rawValue)
    }

    // MARK: initialize

    func testInitializeHandshake() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: request(1, "initialize", ["protocolVersion": MCPProtocol.version,
                                           "capabilities": [:],
                                           "clientInfo": ["name": "test", "version": "1"]]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        XCTAssertEqual(response["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(response["id"] as? Int, 1)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
        XCTAssertNotNil(capabilities["tools"])
        let info = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(info["name"] as? String, "contigua")
        XCTAssertFalse((info["version"] as? String ?? "").isEmpty)
    }

    /// MCP-3: serverInfo reports the app's version from its bundle, never a
    /// number of its own that drifts from `VERSION`.
    func testServerInfoVersionIsTheAppsVersion() {
        XCTAssertEqual(MCPProtocol.appVersion(["CFBundleShortVersionString": "0.2.0"]), "0.2.0")
        XCTAssertEqual(MCPProtocol.appVersion(["CFBundleShortVersionString": ""]), "unknown")
        XCTAssertEqual(MCPProtocol.appVersion(nil), "unknown")
    }

    func testInitializedNotificationGetsNoReply() async {
        let data = await MCPDispatcher.handle(
            line: line(["jsonrpc": "2.0", "method": "notifications/initialized"]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertNil(data)
    }

    func testPingAnswersAnEmptyResult() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: request(7, "ping"), client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        XCTAssertEqual((response["result"] as? [String: Any])?.count, 0)
    }

    // MARK: tools/list

    func testToolListIsStable() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: request(2, "tools/list", [:]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "phone_status", "list_apps", "open_app", "list_windows", "screenshot", "ui_tree",
            "wait", "tap", "swipe", "type_text", "press_key", "run_steps",
            "close_window", "ask_person", "send_link", "send_file", "list_notifications", "read_clipboard",
        ])
        for tool in tools {
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            XCTAssertNotNil(schema["properties"] as? [String: Any])
        }
    }

    func testTapSchemaIsExactlyTheDocumentedShape() throws {
        let tap = try XCTUnwrap(MCPTools.tool("tap"))
        let expected: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["window"],
            "properties": [
                "window": ["type": "integer", "minimum": 1, "maximum": 1_000_000,
                           "description": "Window id from list_windows."],
                "x": ["type": "number", "minimum": 0, "maximum": 1,
                      "description": "Horizontal position, 0 (left) to 1 (right), in the window's video rect."],
                "y": ["type": "number", "minimum": 0, "maximum": 1,
                      "description": "Vertical position, 0 (top) to 1 (bottom), in the window's video rect."],
                "ref": ["type": "string", "minLength": 1, "maxLength": 32, "pattern": "^e[0-9]+$",
                        "description": "Element ref from ui_tree, e.g. \"e5\". Takes precedence over x and y."],
                // MCP-88 (T2).
                "holdMs": ["type": "integer", "minimum": 1, "maximum": 3000,
                           "description": "Hold the press this many milliseconds (1 to 3000): a long press."],
                // MCP-81, MCP-82 (T5; `text` T9).
                "wait": ["type": "string", "enum": ["settle", "none"],
                         "description": "settle (the default for an action) waits until the screen stops changing and loading, at most 2 s; none answers at once."],
                "observe": ["type": "string", "enum": ["tree", "text", "changes", "none"],
                            "description": "text (the default) returns the screen read after the settle, as ui_tree's text; changes returns only its lines that differ from the last screen you were given for this window; tree returns ui_tree's nodes; none returns no screen."],
            ],
        ]
        var schema = tap.schema
        var properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertNotNil(properties.removeValue(forKey: "target"), "its own test: testATargetIsOneOfTextOrId_MCP133")
        schema["properties"] = properties
        XCTAssertEqual(schema as NSDictionary, expected as NSDictionary)
    }

    func testTapTakesARefOrAPointButNotNeither() throws {
        // WIN-79: a ref names an element in the tree the client just read.
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "ref": "e5"]),
                       .tapRef(window: 3, ref: "e5"))
        // A ref wins over a point, so a client may send both.
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "ref": "e5", "x": 0.2, "y": 0.4]),
                       .tapRef(window: 3, ref: "e5"))
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3]))
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3, "x": 0.5]))
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3, "ref": ""]))
    }

    /// [MCP-135] Every step is its own tool's call, checked before any runs.
    func testStepsAreCheckedAsTheirOwnCalls_MCP135() throws {
        XCTAssertEqual(try MCPArguments.call("run_steps", ["window": 3, "observe": "changes", "steps": [
            ["tool": "tap", "target": ["text": "Buy"]], ["tool": "wait", "text": "Done"],
        ]]), .runSteps(window: 3, steps: [
            .tapTarget(window: 3, target: .text("Buy"), observe: .none),
            .wait(window: 3, mode: .text("Done", gone: false), timeoutMs: 10000, observe: .none),
        ], observe: .changes))
        let key: [String: Any] = ["tool": "press_key", "key": "back"]
        let refused: [(Any, String)] = [
            ([Any](), "“steps” must hold 1 to 10 steps"), (Array(repeating: key, count: 11), "“steps” must hold 1 to 10 steps"),
            ("tap", "“steps” must be an array of steps"), (["tap"], "step 1 must be an object"),
            ([key, ["tool": "close_window"]], "step 2: “tool” must be one of tap, type_text, press_key, swipe, wait"),
            ([key, ["tool": "run_steps", "steps": [key]]], "step 2: “tool” must be one of tap, type_text, press_key, swipe, wait"),
            ([key.merging(["window": 4]) { _, new in new }], "step 1 takes no window: it goes beside steps"),
            ([key.merging(["observe": "text"]) { _, new in new }], "step 1 takes no observe: it goes beside steps"),
            ([key, ["tool": "press_key", "key": "volume"]],
             "step 2: “key” must be one of \(MCPKey.allCases.map(\.rawValue).joined(separator: ", "))"),
        ]
        for (steps, message) in refused {
            XCTAssertThrowsError(try MCPArguments.call("run_steps", ["window": 3, "steps": steps]), message) {
                XCTAssertEqual(($0 as? MCPArgumentError)?.message, message)
            }
        }
    }

    /// [MCP-133] `target` names one element by text or by id, instead of a
    /// ref or a point; anything else is refused before the phone is asked.
    func testATargetIsOneOfTextOrId_MCP133() throws {
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "target": ["text": "Buy"], "holdMs": 600]),
                       .tapTarget(window: 3, target: .text("Buy"), holdMs: 600))
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "target": ["id": "buy_button"]]),
                       .tapTarget(window: 3, target: .id("buy_button")))
        XCTAssertEqual(try MCPArguments.call("type_text", ["window": 3, "text": "a", "target": ["text": "Search"]]),
                       .typeText(window: 3, text: "a", target: .text("Search")))
        let refused: [(String, [String: Any], String)] = [
            ("tap", ["target": ["text": "a"], "ref": "e1"], "target takes no ref: it names the element itself"),
            ("tap", ["target": ["text": "a"], "x": 0.5, "y": 0.5], "target takes no x: it names the element itself"),
            ("tap", ["target": "Buy"], "“target” must be an object with text or id"),
            ("tap", ["target": [String: Any]()], "target takes exactly one of text or id"),
            ("tap", ["target": ["text": "a", "id": "b"]], "target takes exactly one of text or id"),
            ("tap", ["target": ["role": "Button"]], "unknown argument “target.role”: target takes text or id"),
            ("tap", ["target": ["text": "  "]], "“text” must not be empty"),
            ("type_text", ["text": "x", "target": ["text": "a"], "ref": "e1"],
             "target takes no ref: it names the element itself"),
        ]
        for (tool, arguments, message) in refused {
            XCTAssertThrowsError(try MCPArguments.call(tool, arguments.merging(["window": 3]) { a, _ in a }), message) {
                XCTAssertEqual(($0 as? MCPArgumentError)?.message, message)
            }
        }
        let long = String(repeating: "a", count: MCPTools.maxQuery + 1)
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3, "target": ["text": long]]))
        for name in ["tap", "type_text"] {
            let properties = try XCTUnwrap(MCPTools.tool(name)?.schema["properties"] as? [String: Any])
            let own = try XCTUnwrap(properties["target"] as? [String: Any])
            // The rules are the same; the words are on `tap` alone (MCP-5).
            XCTAssertEqual(MCPCoreTests.wordless(own) as NSDictionary,
                           MCPCoreTests.wordless(MCPTools.target) as NSDictionary, name)
        }
        let tap = MCPTools.tool("tap")?.schema["properties"] as? [String: Any]
        XCTAssertEqual(tap?["target"] as? NSDictionary, MCPTools.target as NSDictionary)
    }

    // MARK: argument validation, every tool

    func testEveryToolValidatesItsArguments() throws {
        let cases: [(String, [String: Any], MCPCall)] = [
            ("phone_status", [:], .phoneStatus),
            ("list_apps", [:], .listApps()),
            ("open_app", ["app": "com.android.settings"], .openApp("com.android.settings", newWindow: false)),
            ("open_app", ["app": "com.android.chrome", "newWindow": true],
             .openApp("com.android.chrome", newWindow: true)),
            ("list_windows", [:], .listWindows),
            ("screenshot", ["window": 3], .screenshot(window: 3, ref: nil)),
            ("screenshot", ["window": 3, "ref": "e1"], .screenshot(window: 3, ref: "e1")),
            ("ui_tree", ["window": 3], .uiTree(window: 3)),
            ("wait", ["window": 3, "ms": 1000],
             .wait(window: 3, mode: .clock(ms: 1000), timeoutMs: 10000, observe: .text)),
            ("tap", ["window": 3, "x": 0.25, "y": 1], .tap(window: 3, x: 0.25, y: 1)),
            ("tap", ["window": 3, "x": 0, "y": 0.5, "holdMs": 3000],
             .tap(window: 3, x: 0, y: 0.5, holdMs: 3000)),
            ("swipe", ["window": 3, "x1": 0.1, "y1": 0.2, "x2": 0.9, "y2": 0.8, "ms": 2000],
             .swipe(window: 3, x1: 0.1, y1: 0.2, x2: 0.9, y2: 0.8, ms: 2000)),
            ("swipe", ["window": 3, "direction": "down", "ref": "e2"],
             .swipeDirection(window: 3, direction: .down, ref: "e2", ms: 300)),
            ("type_text", ["window": 3, "text": "hello"], .typeText(window: 3, text: "hello")),
            ("press_key", ["window": 3, "key": "enter"], .pressKey(window: 3, key: .enter)),
            ("run_steps", ["window": 3, "steps": [["tool": "press_key", "key": "back"]]],
             .runSteps(window: 3, steps: [.pressKey(window: 3, key: .back, observe: .none)])),
            ("input_probe", ["window": 3, "x": 0.5, "y": 0.5],
             .inputProbe(window: 3, x: 0.5, y: 0.5, width: nil, height: nil)),
            ("input_probe", ["window": 3, "x": 0.5, "y": 0.5, "w": 0.4, "h": 0.4],
             .inputProbe(window: 3, x: 0.5, y: 0.5, width: 0.4, height: 0.4)),
            ("close_window", ["window": 3], .closeWindow(window: 3)),
            ("close_window", ["window": 3, "force": true], .closeWindow(window: 3, force: true)),
            ("ask_person", ["window": 3, "reason": "Log in, then press Done."],
             .askPerson(window: 3, reason: "Log in, then press Done.")),
            ("send_link", ["url": "https://example.com"], .sendLink("https://example.com")),
            ("send_file", ["path": "/tmp/a.bin"], .sendFile("/tmp/a.bin")),
            ("list_notifications", [:], .listNotifications()),
            ("list_notifications", ["query": "bank", "limit": 5], .listNotifications(query: "bank", limit: 5)),
            ("read_clipboard", [:], .readClipboard),
        ]
        XCTAssertEqual(Set(cases.map { $0.0 }), Set(toolNames()))
        for (name, args, expected) in cases {
            XCTAssertEqual(try MCPArguments.call(name, args, devTools: true), expected, name)
        }
    }

    func testEveryToolRejectsMissingRequiredArguments() {
        for tool in MCPTools.all {
            let required = tool.schema["required"] as? [String] ?? []
            guard !required.isEmpty else { continue }
            XCTAssertThrowsError(try MCPArguments.call(tool.name.rawValue, [:], devTools: true), tool.name.rawValue) { error in
                XCTAssertTrue(error is MCPArgumentError)
            }
        }
    }

    func testCoordinatesMustBeInsideTheWindow() {
        for bad in [-0.01, 1.01, 42.0] {
            XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 1, "x": bad, "y": 0.5]))
            XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 1, "x": 0.5, "y": bad]))
        }
        XCTAssertThrowsError(try MCPArguments.call("swipe",
            ["window": 1, "x1": 0, "y1": 0, "x2": 2, "y2": 1]))
        XCTAssertThrowsError(try MCPArguments.call("input_probe",
            ["window": 1, "x": 0.5, "y": 0.5, "w": 0.01], devTools: true))
        XCTAssertThrowsError(try MCPArguments.call("input_probe",
            ["window": 1, "x": 0.5, "y": 0.5, "h": 1.01], devTools: true))
    }

    func testWindowMustBeAPositiveInteger() {
        for bad: Any in [0, -1, 1.5, "1", true] {
            XCTAssertThrowsError(try MCPArguments.call("tap",
                ["window": bad, "x": 0.5, "y": 0.5]), "\(bad)")
        }
        XCTAssertThrowsError(try MCPArguments.call("screenshot", ["window": 1_000_001]))
    }

    func testGestureDurationsAreCapped() {
        XCTAssertThrowsError(try MCPArguments.call("tap",
            ["window": 1, "x": 0.5, "y": 0.5, "holdMs": 3001]))
        XCTAssertThrowsError(try MCPArguments.call("tap",
            ["window": 1, "x": 0.5, "y": 0.5, "holdMs": 0]))
        XCTAssertThrowsError(try MCPArguments.call("swipe",
            ["window": 1, "x1": 0, "y1": 0, "x2": 1, "y2": 1, "ms": 2001]))
    }

    func testTextIsCappedAtTwoThousandCharacters() {
        XCTAssertNoThrow(try MCPArguments.call("type_text",
            ["window": 1, "text": String(repeating: "a", count: 2000)]))
        XCTAssertThrowsError(try MCPArguments.call("type_text",
            ["window": 1, "text": String(repeating: "a", count: 2001)]))
        XCTAssertThrowsError(try MCPArguments.call("type_text", ["window": 1, "text": 7]))
    }

    /// MCP-92's 2000 is the phone's unit: code points, not grapheme clusters.
    /// A thumbs-up with a skin tone is one character to a reader and two code
    /// points to the phone, so 1500 of them passed this side and then failed
    /// on the phone with a generic `failed`; 1000 fits, 1500 is `-32602` here.
    /// Empty text is refused too: the phone answers `failed` for it.
    func testTextIsCountedInCodePointsAndIsNeverEmpty() async throws {
        let thumbsUp = "👍🏽"
        XCTAssertEqual(thumbsUp.unicodeScalars.count, 2)
        XCTAssertEqual(thumbsUp.count, 1)
        XCTAssertNoThrow(try MCPArguments.call("type_text",
            ["window": 1, "text": String(repeating: thumbsUp, count: 1000)]))
        XCTAssertThrowsError(try MCPArguments.call("type_text",
            ["window": 1, "text": String(repeating: thumbsUp, count: 1500)]))
        // Through the dispatcher: an argument error is `-32602`, not a tool
        // failure the client only learns by reading the answer.
        for text in [String(repeating: thumbsUp, count: 1500), ""] {
            let data = await MCPDispatcher.handle(
                line: callRequest("type_text", ["window": 1, "text": text]),
                client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602)
        }
        XCTAssertNoThrow(try MCPArguments.call("type_text", ["window": 1, "text": "a"]))
    }

    func testPressKeyOnlyAcceptsTheDocumentedKeys() {
        for key in MCPKey.allCases {
            XCTAssertNoThrow(try MCPArguments.call("press_key", ["window": 1, "key": key.rawValue]))
        }
        XCTAssertThrowsError(try MCPArguments.call("press_key", ["window": 1, "key": "volume_up"]))
    }

    func testUnknownArgumentsAreRefused() {
        XCTAssertThrowsError(try MCPArguments.call("tap",
            ["window": 1, "x": 0.5, "y": 0.5, "pressure": 2])) { error in
            XCTAssertEqual((error as? MCPArgumentError)?.message,
                           "unknown argument “pressure”: tap takes holdMs, observe, ref, target, wait, window, x, y")
        }
    }

    // MARK: tools/call over the dispatcher

    private func callRequest(_ name: String, _ arguments: [String: Any]) -> Data {
        request(9, "tools/call", ["name": name, "arguments": arguments])
    }

    func testToolCallReachesTheExecutorWithValidatedArguments() async throws {
        let recorder = Recorder()
        let response = try decode(await MCPDispatcher.handle(
            line: callRequest("tap", ["window": 4, "x": 0.5, "y": 0.75]),
            client: MCPClientID(1), perform: { call, _ in recorder.add(call); return .answer(["ok": true]) }))
        XCTAssertEqual(recorder.calls, [.tap(window: 4, x: 0.5, y: 0.75)])
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, #"{"ok":true}"#)
    }

    func testRuntimeFailureIsAToolErrorNotAProtocolError() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: callRequest("screenshot", ["window": 7]),
            client: MCPClientID(1), perform: { _, _ in .failure(.noWindow(7)) }))
        XCTAssertNil(response["error"])
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let error = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "no_window")
        XCTAssertEqual(error["message"] as? String, "No window 7. Call list_windows to see what is open.")
    }

    func testImageResultCarriesBase64PNG() async throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47])
        let response = try decode(await MCPDispatcher.handle(
            line: callRequest("screenshot", ["window": 1]),
            client: MCPClientID(1), perform: { _, _ in .image(png, ["window": 1]) }))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertEqual(content.first?["mimeType"] as? String, "image/png")
        XCTAssertEqual(Data(base64Encoded: content.first?["data"] as? String ?? ""), png)
    }

    // MARK: Answers, errors and the log line (plan T1)

    private func call(_ name: String, _ args: [String: Any],
                      _ result: MCPToolResult) async throws -> [String: Any] {
        let response = try decode(await MCPDispatcher.handle(
            line: callRequest(name, args), client: MCPClientID(1),
            perform: { _, _ in result }))
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    // [MCP-5]
    func testEveryAnswerIsStructuredAndMirroredAsText() async throws {
        let data = await MCPDispatcher.handle(
            line: callRequest("list_windows", [:]), client: MCPClientID(1),
            perform: { _, _ in .answer(["window": 3]) })
        let text = String(decoding: try XCTUnwrap(data), as: UTF8.self)
        XCTAssertTrue(text.contains(
            #""result":{"content":[{"text":"{\"window\":3}","type":"text"}],"isError":false,"structuredContent":{"window":3}}"#),
            text)
        let result = try await call("list_windows", [:], .answer(["window": 3]))
        XCTAssertEqual(result["isError"] as? Bool, false)
        XCTAssertEqual((result["structuredContent"] as? [String: Any])?["window"] as? Int, 3)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["type"] as? String, "text")
        XCTAssertEqual(content[0]["text"] as? String, #"{"window":3}"#)
        // No 17-digit doubles: a point prints as it was written.
        let point = try await call("list_windows", [:], .answer(["x": 0.651]))
        let pointText = (point["content"] as? [[String: Any]])?.first?["text"] as? String
        XCTAssertEqual(pointText, #"{"x":0.651}"#)
    }

    // [MCP-5] [MCP-62] A field an agent reads wrong for want of a description:
    // `image` is pixel dimensions, not bytes, and `size` is the space `box` is
    // in. Every one of `screenshot`'s own fields says what it is.
    func testScreenshotSchemaDescribesItsFields_MCP62() throws {
        let schema = MCPOutputSchemas.schema(for: .screenshot)
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        func description(_ key: String) -> String? {
            (properties[key] as? [String: Any])?["description"] as? String
        }
        XCTAssertEqual(description("image"),
                       "PNG pixel dimensions [width, height]; the PNG itself is returned in the image content block.")
        XCTAssertEqual(description("size"),
                       "Window display pixel dimensions [width, height] (the coordinate space of ui_tree box).")
        XCTAssertEqual(description("blank"),
                       "Present and true only when the frame is a single flat colour (e.g. a blank splash or secure screen).")
        let frame = try XCTUnwrap(properties["frame"] as? [String: Any])
        let still = try XCTUnwrap((frame["properties"] as? [String: Any])?["still"] as? [String: Any])
        XCTAssertEqual(still["description"] as? String,
                       "Present and true when the window was still and answered its displayed frame.")
    }

    // [MCP-117] `screenshot` takes `ocr` and `grid`, both off unless asked:
    // they are booleans, and an argument of another type is refused.
    func testScreenshotTakesOcrAndGrid_MCP117() throws {
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3]),
                       .screenshot(window: 3, ref: nil))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3, "ocr": true, "grid": true]),
                       .screenshot(window: 3, ref: nil, ocr: true, grid: true))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3, "ref": "e7", "ocr": true]),
                       .screenshot(window: 3, ref: "e7", ocr: true))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3, "grid": false]),
                       .screenshot(window: 3, ref: nil, grid: false))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3, "ocr": true, "picture": false]),
                       .screenshot(window: 3, ref: nil, ocr: true, picture: false))
        XCTAssertThrowsError(try MCPArguments.call("screenshot", ["window": 3, "picture": false])) {
            XCTAssertEqual(($0 as? MCPArgumentError)?.message,
                           "picture: false needs ocr: true: the answer would hold nothing")
        }
        for bad: Any in ["true", 1, 0] {
            XCTAssertThrowsError(try MCPArguments.call("screenshot", ["window": 3, "ocr": bad]),
                                 "ocr \(bad)") { error in
                XCTAssertEqual((error as? MCPArgumentError)?.message, "“ocr” must be true or false")
            }
            XCTAssertThrowsError(try MCPArguments.call("screenshot", ["window": 3, "grid": bad]),
                                 "grid \(bad)") { error in
                XCTAssertEqual((error as? MCPArgumentError)?.message, "“grid” must be true or false")
            }
        }
        let input = try XCTUnwrap(MCPTools.tool("screenshot")?.schema["properties"] as? [String: Any])
        XCTAssertEqual((input["ocr"] as? [String: Any])?["type"] as? String, "boolean")
        XCTAssertEqual((input["grid"] as? [String: Any])?["type"] as? String, "boolean")
    }

    // [MCP-117] [MCP-5] The answer's `ocr` is declared, strict and described:
    // one item per line with `text`, `box` and `at`, and the key only appears
    // when the call asked for it.
    func testScreenshotOutputSchemaDeclaresOcr_MCP117() throws {
        let schema = MCPOutputSchemas.schema(for: .screenshot)
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let ocr = try XCTUnwrap(properties["ocr"] as? [String: Any])
        XCTAssertEqual(ocr["type"] as? String, "array")
        XCTAssertNotNil(ocr["description"])
        let line = try XCTUnwrap(ocr["items"] as? [String: Any])
        XCTAssertEqual(line["additionalProperties"] as? Bool, false)
        XCTAssertEqual(Set(line["required"] as? [String] ?? []), ["text", "box", "at"])
        let fields = try XCTUnwrap(line["properties"] as? [String: Any])
        for key in ["text", "box", "at"] {
            XCTAssertNotNil((fields[key] as? [String: Any])?["description"], key)
        }
        XCTAssertEqual((fields["box"] as? [String: Any])?["type"] as? String, "array")
        XCTAssertEqual((fields["at"] as? [String: Any])?["type"] as? String, "array")
        // Optional: a screenshot that did not ask for ocr still validates.
        XCTAssertFalse((schema["required"] as? [String] ?? []).contains("ocr"))
        XCTAssertEqual((MCPCoreTests.sampleAnswers()[.screenshot]?["ocr"] as? [Any])?.count, 1)
        XCTAssertEqual(MCPCoreTests.schemaProblems(MCPCoreTests.sampleAnswers()[.screenshot] ?? [:],
                                                   schema), [])
    }

    // [MCP-5] The fields a client could misread from their names alone in the
    // tree, settle and frame objects say what they are: `omitted` is a count,
    // `where` is a swipe's way, `ageMs` is an age, and a `still_changing`
    // settle is not an error.
    func testTreeSettleAndFrameSchemasDescribeTheirFields_MCP5() throws {
        let tree = MCPOutputSchemas.schema(for: .uiTree)
        let properties = try XCTUnwrap(tree["properties"] as? [String: Any])
        func described(_ properties: [String: Any], _ key: String) -> String? {
            (properties[key] as? [String: Any])?["description"] as? String
        }
        XCTAssertEqual(described(properties, "omitted"),
                       "Count of off-screen or too-small nodes omitted from nodes; use find to locate them or swipe a scrollable.")
        XCTAssertEqual(described(properties, "truncated"),
                       "True when the tree hit its node or depth cap and rows were cut.")
        let rows = try XCTUnwrap((properties["nodes"] as? [String: Any])?["items"] as? [String: Any])
        let row = try XCTUnwrap(rows["properties"] as? [String: Any])
        XCTAssertEqual(described(row, "hidden"),
                       "[before, after] count of omitted off-screen descendants in this scrollable.")
        XCTAssertEqual(described(row, "where"),
                       "Direction to swipe to reach an off-screen match, or hidden if swiping cannot reveal it.")
        XCTAssertEqual(described(row, "covered"),
                       "Ref of the topmost element covering this node's tap point, or \"window\" for another window.")
        let settle = try XCTUnwrap(properties["settle"] as? [String: Any])
        let settleProperties = try XCTUnwrap(settle["properties"] as? [String: Any])
        XCTAssertEqual(described(settleProperties, "state"),
                       "settled when quiet with nothing loading; still_changing is not an error.")
        XCTAssertEqual(described(settleProperties, "reason"),
                       "Why settle stopped early: changes, loading, or deadline.")
        let frame = try XCTUnwrap(properties["frame"] as? [String: Any])
        let frameProperties = try XCTUnwrap(frame["properties"] as? [String: Any])
        XCTAssertEqual(described(frameProperties, "ageMs"),
                       "Milliseconds since the window's newest frame arrived (null before the first frame).")
        let screenshot = MCPOutputSchemas.schema(for: .screenshot)
        let shotFrame = try XCTUnwrap((screenshot["properties"] as? [String: Any])?["frame"] as? [String: Any])
        XCTAssertEqual(described(try XCTUnwrap(shotFrame["properties"] as? [String: Any]), "ageMs"),
                       "Milliseconds since the window's newest frame arrived (null before the first frame).")
    }

    // [MCP-116] `root` is a ref like `tap`'s: the same pattern and the phone's
    // 32-bit key; a row declares `clipped` and says what it means.
    func testRootIsAKeyAndTheSchemaNamesClipped_MCP116() throws {
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "root": "e5"]),
                       .uiTree(window: 3, root: "e5"))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "root": "e2147483647"]),
                       .uiTree(window: 3, root: "e2147483647"))
        for bad in ["e2147483648", "s1e5", "e", "5", "e-1"] {
            XCTAssertThrowsError(try MCPArguments.call("ui_tree", ["window": 3, "root": bad])) {
                XCTAssertEqual((($0 as? MCPArgumentError)?.message),
                               "root must look like e12: use a ref from ui_tree", bad)
            }
        }
        let input = MCPTools.tool("ui_tree")?.schema
        let properties = try XCTUnwrap(input?["properties"] as? [String: Any])
        let root = try XCTUnwrap(properties["root"] as? [String: Any])
        XCTAssertEqual(root["pattern"] as? String, "^e[0-9]+$")
        let output = MCPOutputSchemas.schema(for: .uiTree)
        let outProperties = try XCTUnwrap(output["properties"] as? [String: Any])
        let rows = try XCTUnwrap((outProperties["nodes"] as? [String: Any])?["items"] as? [String: Any])
        let row = try XCTUnwrap(rows["properties"] as? [String: Any])
        let clipped = try XCTUnwrap(row["clipped"] as? [String: Any])
        XCTAssertEqual(clipped["type"] as? String, "boolean")
        XCTAssertEqual(clipped["description"] as? String,
                       "True when the display or a scrollable ancestor clips the node, so only part of it is on screen.")
    }

    // [MCP-5]
    func testImageAnswerPutsTheImageFirst() async throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47])
        let result = try await call("screenshot", ["window": 3], .image(png, ["window": 3]))
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "image")
        XCTAssertEqual(content[0]["mimeType"] as? String, "image/png")
        XCTAssertEqual(Data(base64Encoded: content[0]["data"] as? String ?? ""), png)
        XCTAssertEqual(content[1]["type"] as? String, "text")
        XCTAssertEqual(content[1]["text"] as? String, #"{"window":3}"#)
        XCTAssertEqual((result["structuredContent"] as? [String: Any])?["window"] as? Int, 3)
    }

    // [MCP-5]
    func testToolListDeclaresAnOutputSchemaForEveryTool() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: request(2, "tools/list"), client: MCPClientID(1), devTools: true,
            perform: { _, _ in .answer([:]) }))
        let tools = try XCTUnwrap((response["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, MCPToolName.allCases.count)
        for tool in tools {
            let schema = try XCTUnwrap(tool["outputSchema"] as? [String: Any], "\(tool["name"] ?? "?")")
            XCTAssertEqual(schema["type"] as? String, "object")
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            XCTAssertFalse(properties.isEmpty, "\(tool["name"] ?? "?")")
        }
    }

    // [MCP-4] [MCP-5] Every tool's sample answer — the shape each tool makes
    // today — validates against that tool's own `outputSchema`: every `required`
    // key present and no key outside `properties`. A field a tool emits and the
    // schema never names (`ui_tree`'s `omitted`) is refused by any client that
    // validates, which is what broke after #206.
    func testEveryToolsSampleAnswerMatchesItsOutputSchema() throws {
        let samples = MCPCoreTests.sampleAnswers()
        XCTAssertEqual(Set(samples.keys), Set(MCPToolName.allCases),
                       "a tool with no sample answer is never checked")
        for (tool, answer) in samples {
            let schema = MCPOutputSchemas.schema(for: tool)
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false,
                           "\(tool.rawValue)'s outputSchema does not name its keys")
            XCTAssertEqual(MCPCoreTests.schemaProblems(answer, schema), [],
                           "\(tool.rawValue) breaks its outputSchema")
        }
        // The sample that broke: a tree read carries `omitted`, so the schema
        // must name it.
        let tree = try XCTUnwrap(samples[.uiTree])
        XCTAssertNotNil(tree["omitted"])
    }

    /// A schema without its descriptions, at every depth.
    static func wordless(_ schema: [String: Any]) -> [String: Any] {
        schema.filter { !($0.key == "description" && $0.value is String) }
            .mapValues { ($0 as? [String: Any]).map(wordless) ?? $0 }
    }

    /// [MCP-5] [MCP-135] What `run_steps` declares by name alone is held to the
    /// schema it names: a step to its tool's `did`, an error to MCP-6's shape.
    func testARunsStepsAreHeldToTheirToolsSchemas_MCP135() throws {
        let sample = try XCTUnwrap(MCPCoreTests.sampleAnswers()[.runSteps])
        let tap = try XCTUnwrap(MCPOutputSchemas.schema(for: .tap)["properties"] as? [String: Any])
        let did = try XCTUnwrap(tap["did"] as? [String: Any])
        for step in try XCTUnwrap(sample["steps"] as? [[String: Any]]) {
            XCTAssertEqual(MCPCoreTests.schemaProblems(step, did), [])
        }
        let error = try XCTUnwrap((sample["stopped"] as? [String: Any])?["error"] as? [String: Any])
        XCTAssertNotNil((error["code"] as? String).flatMap(MCPErrorCode.init(rawValue:)))
        XCTAssertTrue(error["message"] is String)
    }

    /// A recursive check of one answer against its schema (the JSON Schema
    /// subset `tools/list` declares): the type, `required` and — since an
    /// `outputSchema` names every field a tool may answer — `properties`, so a
    /// key outside them is a break. `items` is checked for each row.
    static func schemaProblems(_ value: Any, _ schema: [String: Any],
                               _ at: String = "answer") -> [String] {
        var out: [String] = []
        let kinds: [String] = (schema["type"] as? String).map { [$0] }
            ?? (schema["type"] as? [String] ?? [])
        if !kinds.isEmpty, !kinds.contains(where: { kindFits(value, $0) }) {
            return ["\(at) is not one of \(kinds.joined(separator: "/"))"]
        }
        if let object = value as? [String: Any] {
            for key in schema["required"] as? [String] ?? [] where object[key] == nil {
                out.append("\(at) lacks required “\(key)”")
            }
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for key in object.keys.sorted() where properties[key] == nil {
                out.append("\(at) answers “\(key)”, which its schema does not declare")
            }
            for (key, sub) in properties {
                // An observed `tree` is declared by name only (MCP-5): it is
                // held to `ui_tree`'s own rows and keys here.
                // `run_steps`' error is too: testARunsStepsAreHeldToTheirToolsSchemas_MCP135.
                if at == "answer.stopped", key == "error" { continue }
                let nested = key == "tree" ? MCPOutputSchemas.nestedTree : sub as? [String: Any]
                if let held = object[key], let declared = nested {
                    out += schemaProblems(held, declared, "\(at).\(key)")
                }
            }
        }
        if let rows = value as? [Any], let items = schema["items"] as? [String: Any] {
            // `run_steps`' steps are declared by name (MCP-135) and held to
            // their tools' schemas by a test of their own.
            if at == "answer.steps", items["properties"] == nil { return out }
            for (row, item) in rows.enumerated() {
                out += schemaProblems(item, items, "\(at)[\(row)]")
            }
        }
        return out
    }

    private static func kindFits(_ value: Any, _ kind: String) -> Bool {
        switch kind {
        case "null": return value is NSNull
        case "boolean": return MCPValue.isBool(value)
        case "integer":
            return (value as? NSNumber).map { !MCPValue.isBool($0) && $0.doubleValue == $0.doubleValue.rounded() } ?? false
        case "number": return value is NSNumber && !MCPValue.isBool(value)
        case "string": return value is String
        case "array": return value is [Any]
        case "object": return value is [String: Any]
        default: return true
        }
    }

    /// One answer per tool, made by the same builders the tools answer with,
    /// carrying every field they may add.
    static func sampleAnswers() -> [MCPToolName: [String: Any]] {
        let state = "live"
        let frame = FrameClock.object(seq: 1340, ageMs: 35)
        let settle = MCPActMachine.Settle(state: "settled", waitedMs: 412)
        let deadlineSettle = MCPActMachine.Settle(state: "still_changing", waitedMs: 5000, reason: "deadline")
        let observedTree: [String: Any] = [
            "window": 3, "ok": true, "displayId": 64, "snapshot": 8, "truncated": false,
            "size": [1080, 2364], "omitted": 41, "loading": false, "note": "…",
            "layers": [["i": 0, "title": "Wikipedia", "type": "app", "active": true]],
            "nodes": [["i": 0, "ref": "e3", "role": "TextView", "text": "Ada Lovelace", "desc": "…",
                       "id": "…", "heading": true, "box": [48, 420, 1032, 520], "at": [0.5, 0.196],
                       "off": true, "where": "below", "click": true, "edit": true, "scroll": true, "check": true,
                       "sel": true, "focus": true, "disabled": true, "pwd": true, "p": 1, "l": 0,
                       "loading": true, "hint": true, "hintText": "…", "hidden": [0, 41],
                       "covered": "e31", "in": "e20"]],
        ]
        var tree = observedTree
        tree["matched"] = 1
        tree["total"] = 87
        tree["state"] = state
        tree["frame"] = frame
        let treeJSON = MCPJSON.string(observedTree)
        let tapped = MCPActEnvelope.answer(
            window: 3,
            did: MCPActDid(object: ["action": "tap", "at": [0.5, 0.2],
                                    "hit": ["ref": "e3", "role": "Button", "text": "Continue"]],
                           snapshot: 8),
            frameAtInput: 1302,
            result: MCPActMachine.Answer(settle: settle, state: state, tree: treeJSON))
            .merging(["frame": frame]) { a, _ in a }
        // [MCP-118] A page with until: did.mode, did.moved, steps, until, match.
        let swiped = MCPActEnvelope.answer(
            window: 3, did: MCPActDid(object: ["action": "swipe", "mode": "page", "direction": "up",
                                               "ref": "e20"], snapshot: nil),
            frameAtInput: 1302,
            result: MCPActMachine.Answer(settle: settle, state: state, tree: treeJSON, moved: true, steps: 2,
                                         until: "met", match: MCPUntilMatch(ref: "e9", text: "Read more", id: "more")))
            .merging(["frame": frame]) { a, _ in a }
        let keyed = MCPActEnvelope.answer(
            window: 3, did: MCPActDid.key("home", ignored: true),
            frameAtInput: 1302,
            result: MCPActMachine.Answer(settle: deadlineSettle, state: state, tree: treeJSON))
            .merging(["frame": frame]) { a, _ in a }
        let typed = MCPActEnvelope.answer(
            window: 3, did: MCPActDid.type(ref: "e3", characters: 2, clear: false, submit: false, snapshot: 8),
            frameAtInput: nil,
            result: MCPActMachine.Answer(settle: settle, state: state, entry: "inserted", via: "keys"))
            .merging(["frame": frame]) { a, _ in a }
        var waited = MCPWaitAnswer(waitedMs: 5004, until: "met",
                                   match: ["ref": "e14", "text": "00:05.02", "id": "timer"])
        waited.matchedIndex = 1
        waited.tree = observedTree
        let opened = MCPOpenAnswer.answer(window: 5, kind: .app, package: "com.example.shop", label: "Shop",
                                          opened: .new, openedBy: "you", size: [590, 1280],
                                          result: MCPActMachine.Answer(settle: settle, state: state, tree: treeJSON))
            .merging(["frame": frame]) { a, _ in a }
        // [MCP-114] send_link's sample is the navigated shape: `opened` names it.
        let navigated = MCPOpenAnswer.answer(window: 5, kind: .link, package: "org.example.browser",
                                             label: "Browser", opened: .navigated, openedBy: "you",
                                             size: [590, 1280],
                                             result: MCPActMachine.Answer(settle: settle, state: state,
                                                                          tree: treeJSON))
            .merging(["frame": frame]) { a, _ in a }
        let status = MCPToolHost.statusAnswer(
            MCPStatusInput(connected: true, name: "My phone", battery: 81, charging: false, windows: 2,
                           maxWindows: 4,
                           phone: MCPStatusPhone(locked: true, screen: .off, lockSource: .broadcast,
                                                 lockChangedAt: .now),
                           foreground: .pkg("org.example.browser"), apps: []), now: .now)
        return [
            .phoneStatus: status,
            .listApps: ["apps": [["label": "Calculator", "package": "com.google.android.calculator"]],
                        "total": 1],
            .openApp: opened, .sendLink: navigated,
            .listWindows: [
                "windows": [["id": 3, "kind": "app", "package": "com.google.android.calculator",
                             "label": "Calculator", "title": NSNull(),
                             "size": [590, 1280], "state": state, "frame": frame, "openedBy": "you",
                             "openedAgoMs": 42000]],
                "recentlyClosed": [["id": 2, "kind": "link", "package": NSNull(), "reason": "closed",
                                    "closedBy": "another_agent", "closedAgoMs": 5100]],
            ],
            .screenshot: ["window": 3, "state": state,
                          "frame": ["seq": 1340, "ageMs": 35, "still": true],
                          "image": [1280, 740],
                          "size": [2860, 1654], "crop": [130, 1052, 1310, 1148], "blank": true,
                          "ocr": [["text": "Continue", "box": [144, 1060, 1296, 1140],
                                   "at": [0.5, 0.651]]],
                          "settle": MCPActEnvelope.settle(settle)],
            .uiTree: tree,
            .wait: waited.object(window: 3).merging(["state": state, "frame": frame]) { a, _ in a },
            .tap: tapped, .swipe: swiped, .pressKey: keyed,
            .typeText: typed,
            .runSteps: ["window": 3, "finished": 1, "of": 3, "state": state, "frame": frame,
                        "steps": [["action": "tap", "ref": "e3"]],
                        "stopped": ["step": 2, "reason": "failed", "error": ["code": "not_found", "message": "…"]],
                        "alsoActed": ["person"], "changes": "+ Menu", "since": 7, "snapshot": 8],
            .inputProbe: ["ok": true, "window": 3, "frames": 4, "sent_ms": 1823344.2,
                          "changed_ms": 48.1, "state": state, "frame": frame],
            .closeWindow: ["window": 3, "closed": ["reason": "closed", "closedBy": "you"]],
            .askPerson: ["window": 3, "answer": "still_waiting", "waitedMs": 50000],
            .sendFile: ["bytes": 1_048_576, "state": "delivered"],
            .listNotifications: MCPToolHost.notificationsAnswer(
                [AgentNotification(app: "Bank", pkg: "com.example.bank", title: "Code", text: "123456",
                                   when: Date(timeIntervalSince1970: 1000), kind: "message", quiet: true),
                 AgentNotification(pkg: "com.example.other")],
                query: nil, limit: 20, now: Date(timeIntervalSince1970: 1002)),
            .readClipboard: ["kind": "text", "text": "synthetic", "truncated": true],
        ]
    }

    // [MCP-64] `ui_tree` and `screenshot` with `wait: "settle"` carry `settle`:
    // both outputSchemas declare it.
    func testTreeAndScreenshotDeclareSettle_MCP64() throws {
        for tool: MCPToolName in [.screenshot, .uiTree] {
            let schema = MCPOutputSchemas.schema(for: tool)
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            XCTAssertNotNil(properties["settle"], tool.rawValue)
        }
    }

    // [MCP-20] [MCP-21] Every answer that reflects a window's screen declares
    // `state` and `frame` as required, and the stamp fills them in.
    func testScreenAnswersRequireStateAndFrame() throws {
        for tool: MCPToolName in [.screenshot, .uiTree, .tap, .swipe, .typeText,
                                  .pressKey, .inputProbe] {
            let schema = MCPOutputSchemas.schema(for: tool)
            let required = schema["required"] as? [String] ?? []
            XCTAssertTrue(required.contains("state") && required.contains("frame"), "\(tool)")
            let frame = (schema["properties"] as? [String: Any])?["frame"] as? [String: Any]
            XCTAssertEqual(frame?["required"] as? [String], ["seq", "ageMs"], "\(tool)")
        }
        let windows = MCPOutputSchemas.schema(for: .listWindows)
        let row = ((windows["properties"] as? [String: Any])?["windows"] as? [String: Any])?["items"]
            as? [String: Any]
        XCTAssertEqual(Set(row?["required"] as? [String] ?? []),
                       ["id", "package", "size", "state", "frame"])
        let schema = MCPOutputSchemas.schema(for: .screenshot)
        let screenshot = schema["required"] as? [String] ?? []
        // MCP-117: `picture: false` answers no `image`.
        XCTAssertEqual(Set(screenshot), ["window", "state", "frame", "size"])
        // MCP-62: `still` sits inside `frame`, where it explains that frame's own
        // age, and is optional, so a keyframe's frame still matches the schema
        // (additionalProperties: false).
        let fields = schema["properties"] as? [String: Any] ?? [:]
        XCTAssertNil(fields["still"], "still is not a top-level key")
        let screenshotFrame = fields["frame"] as? [String: Any] ?? [:]
        let still = (screenshotFrame["properties"] as? [String: Any])?["still"] as? [String: Any]
        XCTAssertEqual(still?["type"] as? String, "boolean")
        XCTAssertEqual(screenshotFrame["additionalProperties"] as? Bool, false)
        XCTAssertFalse((screenshotFrame["required"] as? [String] ?? []).contains("still"),
                       "frame.still is omitted unless the answer is a still")

        let stamped = MCPFreshness.stamp(["ok": true, "window": 3], state: "paused",
                                         frame: FrameClock.object(seq: 0, ageMs: nil))
        XCTAssertEqual(stamped["state"] as? String, "paused")
        XCTAssertEqual((stamped["frame"] as? [String: Any])?["seq"] as? Int, 0)
        XCTAssertTrue((stamped["frame"] as? [String: Any])?["ageMs"] is NSNull)
        XCTAssertEqual(stamped["ok"] as? Bool, true)
    }

    // [MCP-14]
    func testTheLogLineCarriesNameDurationCodeAndWindowOnly() async throws {
        final class Box: @unchecked Sendable {
            var entries: [(MCPToolName, TimeInterval, MCPErrorCode?, Int?)] = []
        }
        let box = Box()
        _ = await MCPDispatcher.handle(
            line: callRequest("type_text", ["window": 3, "text": "secret"]), client: MCPClientID(1),
            perform: { _, _ in .answer(["window": 3, "characters": 6]) },
            log: { tool, duration, code, window in box.entries.append((tool, duration, code, window)) })
        XCTAssertEqual(box.entries.count, 1)
        let entry = try XCTUnwrap(box.entries.first)
        XCTAssertEqual(entry.0, .typeText)
        XCTAssertGreaterThanOrEqual(entry.1, 0)
        XCTAssertNil(entry.2)
        XCTAssertEqual(entry.3, 3)
        let line = MCPLogLine.format(tool: entry.0, duration: entry.1, code: entry.2, window: entry.3)
        XCTAssertFalse(line.contains("secret"), line)
        XCTAssertTrue(line.hasPrefix("mcp type_text "), line)
        XCTAssertTrue(line.contains("window=3"), line)

        _ = await MCPDispatcher.handle(
            line: callRequest("ui_tree", ["window": 9]), client: MCPClientID(1),
            perform: { _, _ in .failure(.noWindow(9)) },
            log: { tool, duration, code, window in box.entries.append((tool, duration, code, window)) })
        XCTAssertEqual(box.entries.last?.2, .noWindow)
        let failed = MCPLogLine.format(tool: .uiTree, duration: 0.012, code: .noWindow, window: 9)
        XCTAssertEqual(failed, "mcp ui_tree 12 ms code=no_window window=9")
        XCTAssertFalse(failed.contains("No window"), failed)
    }

    func testUnknownToolIsInvalidParams() async throws {
        let data = await MCPDispatcher.handle(
            line: callRequest("teleport", ["window": 1]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32602)
    }

    func testInvalidArgumentsAreInvalidParams() async throws {
        let data = await MCPDispatcher.handle(
            line: callRequest("tap", ["window": 1, "x": 9, "y": 0.5]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32602)
    }

    func testUnknownMethodIsMethodNotFound() async throws {
        let data = await MCPDispatcher.handle(
            line: request(3, "resources/list"), client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32601)
    }

    // MARK: protocol faults

    func testMalformedJSONIsAParseError() async throws {
        let data = await MCPDispatcher.handle(
            line: Data("{not json\n".utf8), client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32700)
    }

    func testNonObjectAndWrongVersionAreInvalidRequests() async throws {
        let array = await MCPDispatcher.handle(
            line: Data("[1,2]\n".utf8), client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(array), -32600)
        let version = await MCPDispatcher.handle(
            line: line(["jsonrpc": "1.0", "id": 1, "method": "ping"]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(version), -32600)
        let badId = await MCPDispatcher.handle(
            line: line(["jsonrpc": "2.0", "id": 1.5, "method": "ping"]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(badId), -32600)
    }

    func testAnOversizedLineIsRefused() async throws {
        let oversized = Data(repeating: 0x20, count: MCPProtocol.maxLineBytes + 1)
        let data = await MCPDispatcher.handle(line: oversized, client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32600)
    }
    // [MCP-71] Review: a ref that is not a key is an argument error.
    func testARefMustBeAKey() async throws {
        for (tool, ref) in [("tap", "s3e1"), ("tap", "x"), ("screenshot", "s3e1"), ("screenshot", "x")] {
            let data = await MCPDispatcher.handle(
                line: callRequest(tool, ["window": 3, "ref": ref]),
                client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "\(tool) \(ref)")
            let message = try XCTUnwrap((try decode(data)["error"] as? [String: Any])?["message"] as? String)
            XCTAssertTrue(message.contains("ref must look like e12: use a ref from ui_tree"), message)
        }
        let response = try decode(await MCPDispatcher.handle(
            line: request(2, "tools/list", [:]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        let tools = try XCTUnwrap((response["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for name in ["tap", "screenshot"] {
            let tool = try XCTUnwrap(tools.first { $0["name"] as? String == name })
            let ref = ((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["ref"] as? [String: Any]
            XCTAssertEqual(ref?["pattern"] as? String, "^e[0-9]+$", name)
        }
    }

    // [MCP-71] #266 item 8: a ref is a key the phone can give (a 32-bit
    // key, at most 2147483647): more digits than that is an argument error,
    // never a stale_ref from the tool.
    func testARefWithTooManyDigitsIsAnArgumentError_MCP71() async throws {
        let long = "e" + String(repeating: "9", count: 25)
        for (tool, ref) in [("tap", long), ("screenshot", long), ("tap", "e2147483648"), ("tap", "e12345678901")] {
            let data = await MCPDispatcher.handle(
                line: callRequest(tool, ["window": 3, "ref": ref]),
                client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "\(tool) \(ref)")
            let message = try XCTUnwrap((try decode(data)["error"] as? [String: Any])?["message"] as? String)
            XCTAssertTrue(message.contains("ref must look like e12: use a ref from ui_tree"), message)
        }
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "ref": "e2147483647"]),
                       .tapRef(window: 3, ref: "e2147483647"))
    }

    // [MCP-113] type_text takes a ref with MCP-71's rule: a key, at most the
    // phone's 32-bit key; anything else is the same argument error as tap's.
    func testTypeTextRefIsAKey_MCP113() async throws {
        XCTAssertEqual(try MCPArguments.call("type_text", ["window": 3, "text": "a", "ref": "e5"]),
                       .typeText(window: 3, text: "a", ref: "e5"))
        XCTAssertEqual(try MCPArguments.call("type_text", ["window": 3, "text": "a", "ref": "e2147483647"]),
                       .typeText(window: 3, text: "a", ref: "e2147483647"))
        for ref in ["s3e1", "x", "e", "e2147483648", "e" + String(repeating: "9", count: 25)] {
            let data = await MCPDispatcher.handle(
                line: callRequest("type_text", ["window": 3, "text": "a", "ref": ref]),
                client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, ref)
            let message = try XCTUnwrap((try decode(data)["error"] as? [String: Any])?["message"] as? String)
            XCTAssertTrue(message.contains("ref must look like e12: use a ref from ui_tree"), ref)
        }
        let tools = try await listedTools(devTools: true)
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "type_text" })
        let ref = ((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["ref"]
            as? [String: Any]
        XCTAssertEqual(ref?["pattern"] as? String, "^e[0-9]+$")
    }

    // [MCP-113] [MCP-5] [MCP-7] The type envelope declares the ref it may
    // carry and no other key, and type_text's description is design/mcp.md's.
    func testTypeTextEnvelopeDeclaresRef_MCP113() async throws {
        let schema = MCPOutputSchemas.schema(for: .typeText)
        let did = try XCTUnwrap((schema["properties"] as? [String: Any])?["did"] as? [String: Any])
        XCTAssertEqual(did["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(did["properties"] as? [String: Any])
        XCTAssertNotNil(properties["ref"], "type_text's did does not declare ref")
        let listed = try await listedTools(devTools: true)
        let tool = try XCTUnwrap(listed.first { $0["name"] as? String == "type_text" })
        let doc = try designDocDescriptions()
        XCTAssertEqual(tool["description"] as? String, doc["type_text"],
                       "tools/list and docs/design/mcp.md disagree on type_text")
        XCTAssertTrue((tool["description"] as? String ?? "").contains("ref"))
    }

    // [MCP-71] T10: the tap and ui_tree descriptions state the key rule.
    func testTheRefRuleIsOneSentence() async throws {
        let target = "A ref names one element for as long as it is on screen, across reads; a ref whose element is gone is refused."
        let s1 = "A ref works only from the window's latest tree; an older one is refused."
        let response = try decode(await MCPDispatcher.handle(
            line: request(2, "tools/list", [:]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        let tools = try XCTUnwrap((response["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for name in ["tap", "ui_tree"] {
            let tool = try XCTUnwrap(tools.first { $0["name"] as? String == name })
            let text = MCPJSON.string(tool)
            XCTAssertTrue(text.contains(target), name)
            XCTAssertFalse(text.contains(s1), name)
        }
    }

    // MARK: descriptions and the tool set (plan T2, #172)

    private func listedTools(devTools: Bool) async throws -> [[String: Any]] {
        let response = try decode(await MCPDispatcher.handle(
            line: request(2, "tools/list", [:]), client: MCPClientID(1), devTools: devTools,
            perform: { _, _ in .answer([:]) }))
        return try XCTUnwrap((response["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    }

    /// A tool's own description and every argument's.
    private func descriptions(_ tool: [String: Any]) -> [String] {
        var texts = [tool["description"] as? String ?? ""]
        let properties = (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        for (_, property) in properties {
            if let text = (property as? [String: Any])?["description"] as? String { texts.append(text) }
        }
        return texts
    }

    // [MCP-7] "window" for any window; "Phone Mirror" only where it means the
    // phone's own screen: press_key's home and recents.
    func testNoDescriptionCallsEveryWindowAPhoneMirror() async throws {
        let allowed = "home and recents act only in the Phone Mirror"
        let tools = try await listedTools(devTools: true)
        for tool in tools {
            let name = tool["name"] as? String ?? "?"
            for text in descriptions(tool) {
                let rest = name == "press_key" ? text.replacingOccurrences(of: allowed, with: "") : text
                XCTAssertFalse(rest.contains("Phone Mirror"), "\(name): \(text)")
            }
        }
        let press = try XCTUnwrap(tools.first { $0["name"] as? String == "press_key" })
        XCTAssertTrue((press["description"] as? String ?? "").contains(allowed))
    }

    /// The tools table of docs/design/mcp.md: name → description cell.
    private var designDocURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/design/mcp.md")
    }

    private func designDocDescriptions() throws -> [String: String] {
        let text = try String(contentsOf: designDocURL, encoding: .utf8)
        var rows: [String: String] = [:]
        var inTools = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") { inTools = line == "## Tools"; continue }
            guard inTools, line.hasPrefix("| `"), line.hasSuffix(" |") else { continue }
            let body = line.dropFirst(2).dropLast(2)
            guard let nameEnd = body.range(of: " | "),
                  let descriptionStart = body.range(of: " | ", options: .backwards) else { continue }
            let name = body[..<nameEnd.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            rows[name] = String(body[descriptionStart.upperBound...])
        }
        return rows
    }

    // [MCP-7] tools/list's descriptions are design/mcp.md's, byte for byte,
    // and the two name the same tools.
    func testDescriptionsMatchTheDesignDoc() async throws {
        let doc = try designDocDescriptions()
        XCTAssertFalse(doc.isEmpty, "no tools table in docs/design/mcp.md")
        var listed: [String: String] = [:]
        for tool in try await listedTools(devTools: true) {
            listed[tool["name"] as? String ?? "?"] = tool["description"] as? String ?? ""
        }
        XCTAssertEqual(Set(listed.keys), Set(doc.keys))
        for (name, description) in doc {
            XCTAssertEqual(listed[name], description, name)
        }
    }

    /// [MCP-5] What every session pays for before its first call: the list
    /// stays under 48 KB as a client is sent it, without the dev tools.
    func testToolsListStaysUnder48KB_MCP5() {
        let line = MCPDispatcher.list(id: .number(1), devTools: false)
        XCTAssertLessThanOrEqual(line.count, 48 * 1024)
    }

    /// [MCP-5] `wait`, `observe`, `shape` and `hidden` are explained on one tool;
    /// the others point at it and say the default they really have.
    func testASharedArgumentIsExplainedOnce_MCP5() throws {
        for (name, home) in [("wait", "tap"), ("observe", "tap"), ("target", "tap"), ("shape", "open_app"), ("hidden", "open_app")] {
            let source = try XCTUnwrap(MCPTools.tool(home)?.schema["properties"] as? [String: Any])
            let full = try XCTUnwrap((source[name] as? [String: Any])?["description"] as? String)
            for tool in MCPTools.all where tool.name.rawValue != home {
                guard let own = (tool.schema["properties"] as? [String: Any])?[name] as? [String: Any] else { continue }
                let short = try XCTUnwrap(own["description"] as? String, tool.name.rawValue)
                XCTAssertTrue(short.hasPrefix("As \(home)'s"), "\(tool.name.rawValue).\(name): \(short)")
                XCTAssertLessThan(short.count, full.count, tool.name.rawValue)
            }
        }
        func described(_ tool: String) -> String? {
            let properties = MCPTools.tool(tool)?.schema["properties"] as? [String: Any]
            return (properties?["wait"] as? [String: Any])?["description"] as? String
        }
        XCTAssertEqual(described("ui_tree")?.contains("none is the default"), true)
        XCTAssertEqual(described("screenshot")?.contains("none is the default"), true)
        XCTAssertEqual(described("swipe")?.contains("settle is the default"), true)
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "direction": "up"]),
                       .swipeDirection(window: 3, direction: .up, ref: nil, ms: 300, wait: .settle))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3]), .uiTree(window: 3, wait: .none))
    }

    /// [MCP-5] An observed `tree` is named, not spelled out; `ui_tree` spells it.
    func testTheObservedTreeIsDeclaredByName_MCP5() throws {
        for tool: MCPToolName in [.tap, .swipe, .typeText, .pressKey, .openApp, .sendLink, .wait] {
            let properties = try XCTUnwrap(MCPOutputSchemas.schema(for: tool)["properties"] as? [String: Any])
            XCTAssertEqual(properties["tree"] as? NSDictionary,
                           ["type": "object", "description": "With observe: tree: ui_tree's answer object."],
                           tool.rawValue)
        }
        let own = try XCTUnwrap(MCPOutputSchemas.schema(for: .uiTree)["properties"] as? [String: Any])
        let nested = try XCTUnwrap(MCPOutputSchemas.nestedTree["properties"] as? [String: Any])
        for (key, schema) in nested {
            XCTAssertEqual(schema as? NSDictionary, own[key] as? NSDictionary, key)
        }
    }

    /// [MCP-130] The instructions a client gets are the design doc's, word for word.
    func testInstructionsMatchTheDesignDoc_MCP130() async throws {
        let response = try decode(await MCPDispatcher.handle(
            line: request(1, "initialize", [:]), client: MCPClientID(1), perform: { _, _ in .answer([:]) }))
        let sent = try XCTUnwrap((response["result"] as? [String: Any])?["instructions"] as? String)
        let doc = try String(contentsOf: designDocURL, encoding: .utf8)
        let section = try XCTUnwrap(doc.components(separatedBy: "\n### Instructions\n").dropFirst().first)
        let fenced = section.components(separatedBy: "```")
        XCTAssertGreaterThan(fenced.count, 2)
        XCTAssertEqual(sent, fenced[1].trimmingCharacters(in: .newlines))
    }

    /// [MCP-130] Only the tools that change nothing say so.
    func testOnlyReadsAreMarkedReadOnly_MCP130() async throws {
        var marked: Set<String> = []
        for tool in try await listedTools(devTools: true) {
            guard let annotations = tool["annotations"] as? [String: Any] else { continue }
            XCTAssertEqual(annotations as NSDictionary, ["readOnlyHint": true] as NSDictionary)
            marked.insert(tool["name"] as? String ?? "?")
        }
        XCTAssertEqual(marked, ["phone_status", "list_apps", "list_windows", "ui_tree", "screenshot", "wait",
                                "list_notifications", "read_clipboard"])
    }

    /// [MCP-126] `ask_person`'s reason is one line of plain text of 1 to 120
    /// Unicode code points: longer, a line break of any kind, or spaces
    /// alone is `-32602`. The call names its window (MCP-14, MCP-22).
    func testMCP126_TheReasonIsOneLineOfAtMost120CodePoints() async throws {
        let longest = String(repeating: "é", count: 120)
        XCTAssertEqual(try MCPArguments.call("ask_person", ["window": 4, "reason": longest]),
                       .askPerson(window: 4, reason: longest))
        XCTAssertEqual(MCPCall.askPerson(window: 4, reason: "x").window, 4)
        let refused = [String(repeating: "a", count: 121), String(repeating: "👍🏽", count: 61),
                       "Log in\nthen press Done", "Log in\rthen", "Log in\u{2028}then", "Log in\u{2029}then",
                       "Log in\u{85}then", "Log in\u{0B}then", "", "   "]
        for reason in refused {
            XCTAssertThrowsError(try MCPArguments.call("ask_person", ["window": 4, "reason": reason]),
                                 reason.debugDescription) { XCTAssertTrue($0 is MCPArgumentError) }
            let data = await MCPDispatcher.handle(line: callRequest("ask_person", ["window": 4, "reason": reason]),
                                                  client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, reason.debugDescription)
        }
        XCTAssertThrowsError(try MCPArguments.call("ask_person", ["window": 4]))
        XCTAssertThrowsError(try MCPArguments.call("ask_person", ["reason": "Log in"]))
        let schema = try XCTUnwrap(MCPTools.tool("ask_person")?.schema["properties"] as? [String: Any])
        XCTAssertEqual((schema["reason"] as? [String: Any])?["maxLength"] as? Int, 120)
    }

    func testHiddenParsesOnOpenAppAndSendLink_MCP127() throws {
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Clock", "hidden": true]),
                       .openApp("Clock", newWindow: false, hidden: true), "[MCP-127]")
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Clock"]),
                       .openApp("Clock", newWindow: false, hidden: false), "[MCP-127] hidden defaults to false")
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com", "hidden": true]),
                       .sendLink("https://example.com", hidden: true), "[MCP-127]")
        XCTAssertThrowsError(try MCPArguments.call("send_link", ["url": "https://example.com", "window": 4,
                                                                 "hidden": true]),
                             "[MCP-127] hidden with window runs")
        XCTAssertThrowsError(try MCPArguments.call("open_app", ["app": "Clock", "hidden": "yes"]),
                             "[MCP-127] a hidden that is not a boolean runs")
        for name in ["open_app", "send_link"] {
            let properties = (MCPTools.tool(name)?.schema["properties"] as? [String: Any]) ?? [:]
            XCTAssertEqual((properties["hidden"] as? [String: Any])?["type"] as? String, "boolean",
                           "[MCP-127] \(name)'s schema has no hidden")
        }
    }

    /// [MCP-114] `send_link` takes an optional `window`, a window id like any
    /// other, and never with `shape` (`-32602`): the window keeps its own
    /// shape. The call names its window for the log line and the hold
    /// (MCP-14, MCP-22), and the schema declares `window` and `navigated`.
    func testSendLinkTakesAWindowButNotWithShape_MCP114() async throws {
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com", "window": 4]),
                       .sendLink("https://example.com", window: 4))
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com", "window": 4,
                                                           "wait": "none", "observe": "text"]),
                       .sendLink("https://example.com", window: 4, wait: .none, observe: .text))
        XCTAssertEqual(MCPCall.sendLink("https://example.com", window: 4).window, 4)
        XCTAssertNil(MCPCall.sendLink("https://example.com").window)
        for shape in ["phone", "tall", "window"] {
            XCTAssertThrowsError(try MCPArguments.call("send_link", ["url": "https://example.com", "window": 4,
                                                                     "shape": shape])) {
                XCTAssertTrue($0 is MCPArgumentError)
            }
            let data = await MCPDispatcher.handle(
                line: callRequest("send_link", ["url": "https://example.com", "window": 4, "shape": shape]),
                client: MCPClientID(1), perform: { _, _ in
                    XCTFail("a refused call ran")
                    return .answer([:])
                })
            XCTAssertEqual(try errorCode(data), -32602)
        }
        for bad: Any in [0, -1, 1.5, "4", true, 1_000_001] {
            XCTAssertThrowsError(try MCPArguments.call("send_link", ["url": "https://example.com", "window": bad]),
                                 "\(bad)")
        }
        let properties = try XCTUnwrap(MCPTools.tool("send_link")?.schema["properties"] as? [String: Any])
        let window = try XCTUnwrap(properties["window"] as? [String: Any])
        XCTAssertEqual(window["type"] as? String, "integer")
        XCTAssertEqual(window["minimum"] as? Int, 1)
        let output = MCPOutputSchemas.schema(for: .sendLink)["properties"] as? [String: Any]
        let opened = output?["opened"] as? [String: Any]
        XCTAssertEqual(opened?["enum"] as? [String], ["new", "raised", "navigated"])
        XCTAssertNotNil(opened?["description"])
    }

    // [MCP-88] holdMs on tap is the long press; long_press is gone.
    func testTapHoldReplacesLongPress() async throws {
        let names = try await listedTools(devTools: true).compactMap { $0["name"] as? String }
        XCTAssertFalse(names.contains("long_press"))
        let gone = await MCPDispatcher.handle(
            line: callRequest("long_press", ["window": 3, "x": 0.5, "y": 0.5, "ms": 800]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(gone), -32602)

        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5, "holdMs": 800]),
                       .tap(window: 3, x: 0.5, y: 0.5, holdMs: 800))
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "ref": "e4", "holdMs": 800]),
                       .tapRef(window: 3, ref: "e4", holdMs: 800))
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5]),
                       .tap(window: 3, x: 0.5, y: 0.5, holdMs: nil))
        for bad: Any in [3001, 0, 1.5, "800"] {
            let data = await MCPDispatcher.handle(
                line: callRequest("tap", ["window": 3, "x": 0.5, "y": 0.5, "holdMs": bad]),
                client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "holdMs \(bad)")
        }
    }

    // [MCP-90] The points form and the direction form are exclusive.
    func testSwipeTakesPointsOrADirectionNotBoth() async throws {
        let refused: [[String: Any]] = [
            ["window": 3, "direction": "up", "x1": 0.1],
            ["window": 3, "direction": "up", "x1": 0.1, "y1": 0.1, "x2": 0.9, "y2": 0.9],
            ["window": 3, "ref": "e1"],
            ["window": 3, "ref": "e1", "x1": 0.1, "y1": 0.1, "x2": 0.9, "y2": 0.9],
            ["window": 3],
            ["window": 3, "direction": "sideways"],
            ["window": 3, "x1": 0.1, "y1": 0.1, "x2": 0.9],
        ]
        for args in refused {
            let data = await MCPDispatcher.handle(line: callRequest("swipe", args), client: MCPClientID(1),
                                                  perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "\(args)")
        }
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "direction": "up"]),
                       .swipeDirection(window: 3, direction: .up, ref: nil, ms: 300))
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "direction": "left", "ref": "e1", "ms": 500]),
                       .swipeDirection(window: 3, direction: .left, ref: "e1", ms: 500))
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "x1": 0.1, "y1": 0.2, "x2": 0.9, "y2": 0.8]),
                       .swipe(window: 3, x1: 0.1, y1: 0.2, x2: 0.9, y2: 0.8, ms: 300))
    }

    // [MCP-118] mode page, toRef and until are closed forms of swipe.
    func testSwipePageToRefAndUntilAreClosedForms_MCP118() async throws {
        let refused: [[String: Any]] = [
            ["window": 3, "direction": "up", "maxSteps": 3],                       // maxSteps needs until
            ["window": 3, "direction": "up", "mode": "page"],                      // page needs ref
            ["window": 3, "mode": "page", "x1": 0.1, "y1": 0.1, "x2": 0.9, "y2": 0.9],
            ["window": 3, "direction": "up", "ref": "e1", "mode": "page", "ms": 300],
            ["window": 3, "direction": "up", "mode": "fling"],
            ["window": 3, "toRef": "e2", "direction": "up"],
            ["window": 3, "toRef": "e2", "ref": "e1"],
            ["window": 3, "toRef": "e2", "x1": 0.1],
            ["window": 3, "toRef": "e2", "mode": "page"],
            ["window": 3, "toRef": "e2", "ms": 300],
            ["window": 3, "toRef": "e2", "until": ["text": "a"]],
            ["window": 3, "toRef": "e2", "maxSteps": 2],
            ["window": 3, "toRef": "x2"],                                          // MCP-71's check
            ["window": 3, "direction": "up", "until": [:] as [String: Any]],
            ["window": 3, "direction": "up", "until": ["text": "a", "id": "b"]],
            ["window": 3, "direction": "up", "until": ["text": ""]],
            ["window": 3, "direction": "up", "until": ["text": String(repeating: "a", count: 201)]],
            ["window": 3, "direction": "up", "until": ["label": "a"]],
            ["window": 3, "direction": "up", "until": "a"],
            ["window": 3, "direction": "up", "until": ["text": "a"], "maxSteps": 0],
            ["window": 3, "direction": "up", "until": ["text": "a"], "maxSteps": 21],
        ]
        for args in refused {
            let data = await MCPDispatcher.handle(line: callRequest("swipe", args), client: MCPClientID(1),
                                                  perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "\(args)")
        }
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "direction": "up", "ref": "e1", "mode": "page"]),
                       .swipeDirection(window: 3, direction: .up, ref: "e1", ms: 300, mode: .page))
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "toRef": "e2", "wait": "none"]),
                       .swipeShow(window: 3, toRef: "e2", wait: .none))
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "direction": "down", "until": ["id": "row"]]),
                       .swipeDirection(window: 3, direction: .down, ref: nil, ms: 300,
                                       until: MCPSwipeUntil(.id("row"))))
        XCTAssertEqual(try MCPArguments.call("swipe", ["window": 3, "x1": 0.1, "y1": 0.2, "x2": 0.9, "y2": 0.8,
                                                       "until": ["text": "Row 8"], "maxSteps": 20]),
                       .swipe(window: 3, x1: 0.1, y1: 0.2, x2: 0.9, y2: 0.8, ms: 300,
                              until: MCPSwipeUntil(.text("Row 8"), maxSteps: 20)))
        // up and left page forward (further down the list); down and right backward.
        XCTAssertEqual(MCPSwipeDirection.allCases.map(\.scrollAction), ["forward", "backward", "forward", "backward"])
    }

    // [MCP-99] input_probe exists only while the app runs with --mcp-dev-tools.
    func testInputProbeIsListedOnlyWithDevTools() async throws {
        let without = try await listedTools(devTools: false).compactMap { $0["name"] as? String }
        XCTAssertEqual(without.count, 18, "\(without)")
        XCTAssertFalse(without.contains("input_probe"))
        let probe = ["window": 3, "x": 0.5, "y": 0.5] as [String: Any]
        let refused = await MCPDispatcher.handle(line: callRequest("input_probe", probe), client: MCPClientID(1),
                                                 perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(refused), -32602)
        let message = (try decode(refused)["error"] as? [String: Any])?["message"] as? String
        XCTAssertEqual(message, "Unknown tool: input_probe")

        let with = try await listedTools(devTools: true).compactMap { $0["name"] as? String }
        XCTAssertEqual(with.count, 19, "\(with)")
        XCTAssertTrue(with.contains("input_probe"))
        let recorder = Recorder()
        let accepted = try decode(await MCPDispatcher.handle(
            line: callRequest("input_probe", probe), client: MCPClientID(1), devTools: true,
            perform: { call, _ in recorder.add(call); return .answer(["ok": true]) }))
        XCTAssertNil(accepted["error"])
        XCTAssertEqual(recorder.calls, [.inputProbe(window: 3, x: 0.5, y: 0.5, width: nil, height: nil)])
    }

    // MARK: wait (plan T11)

    // [MCP-96]
    func testWaitNeedsMsOrText() async throws {
        let none = await MCPDispatcher.handle(line: callRequest("wait", ["window": 3]),
                                              client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(none), -32602)
        let error = try XCTUnwrap(try decode(none)["error"] as? [String: Any])
        XCTAssertEqual(error["message"] as? String, "wait needs ms, text, id, any or settle")
        let long = await MCPDispatcher.handle(line: callRequest("wait", ["window": 3, "ms": 30001]),
                                              client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(long), -32602)
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "ms": 5000]),
                       .wait(window: 3, mode: .clock(ms: 5000), timeoutMs: 10000, observe: .text))
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "text": "Continue", "gone": true,
                                                      "timeoutMs": 1500]),
                       .wait(window: 3, mode: .text("Continue", gone: true), timeoutMs: 1500, observe: .text))
        XCTAssertThrowsError(try MCPArguments.call("wait", ["window": 3, "text": "a", "timeoutMs": 30001]))
    }

    // [MCP-112] `id` and `any` parse, and the selectors stay exclusive.
    func testWaitTakesIdOrAnyAlone_MCP112() async throws {
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "id": "continue"]),
                       .wait(window: 3, mode: .id("continue", gone: false), timeoutMs: 10000, observe: .text))
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "id": "spinner", "gone": true,
                                                      "timeoutMs": 2500]),
                       .wait(window: 3, mode: .id("spinner", gone: true), timeoutMs: 2500, observe: .text))
        XCTAssertEqual(try MCPArguments.call(
            "wait", ["window": 3, "any": [["text": "Continue"], ["id": "continue"],
                                          ["id": "spinner", "gone": true]]]),
            .wait(window: 3,
                  mode: .any([MCPWaitCondition(text: "Continue"),
                              MCPWaitCondition(id: "continue"),
                              MCPWaitCondition(id: "spinner", gone: true)]),
                  timeoutMs: 10000, observe: .text))

        let refused: [[String: Any]] = [
            ["window": 3, "id": "a", "ms": 500],
            ["window": 3, "id": "a", "text": "b"],
            ["window": 3, "id": "a", "settle": true],
            ["window": 3, "id": "a", "any": [["text": "b"]]],
            ["window": 3, "any": [["text": "b"]], "ms": 500],
            ["window": 3, "any": [["text": "b"]], "text": "b"],
            ["window": 3, "any": [["text": "b"]], "id": "b"],
            ["window": 3, "any": [["text": "b"]], "settle": true],
            ["window": 3, "any": [["text": "b"]], "gone": true],
            ["window": 3, "gone": true],
            ["window": 3, "gone": true, "ms": 500],
        ]
        for args in refused {
            let data = await MCPDispatcher.handle(line: callRequest("wait", args),
                                                  client: MCPClientID(1), perform: { _, _ in .answer([:]) })
            XCTAssertEqual(try errorCode(data), -32602, "\(args)")
        }
    }

    // [MCP-112] `any` is 1–16 objects, each exactly one of text or id.
    func testWaitAnyRejectsMalformedConditions_MCP112() async throws {
        let refused: [Any] = [
            [],
            "continue",
            [["text": "a", "id": "b"]],
            [["gone": true]],
            [["text": ""]],
            [["id": ""]],
            [["text": String(repeating: "a", count: 201)]],
            [["id": String(repeating: "a", count: 201)]],
            [["text": 7]],
            [["id": 7]],
            [["text": "a", "gone": "yes"]],
            [["text": "a", "label": "b"]],
            ["not an object"],
        ]
        for any in refused {
            XCTAssertThrowsError(try MCPArguments.call("wait", ["window": 3, "any": any]), "\(any)") {
                XCTAssertTrue($0 is MCPArgumentError, "\(any)")
            }
        }
        let seventeen = (0..<17).map { ["text": "item \($0)"] }
        XCTAssertThrowsError(try MCPArguments.call("wait", ["window": 3, "any": seventeen]))
        let sixteen = (0..<16).map { ["text": "item \($0)"] }
        XCTAssertNoThrow(try MCPArguments.call("wait", ["window": 3, "any": sixteen]))
    }

    // [MCP-5] `wait` names `matchedIndex` and `match.id`, and the sample any
    // answer validates against its schema.
    func testWaitSchemaDeclaresIndexAndViewId_MCP112() throws {
        let schema = MCPOutputSchemas.schema(for: .wait)
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertNotNil(properties["matchedIndex"])
        let match = try XCTUnwrap(properties["match"] as? [String: Any])
        XCTAssertEqual(match["additionalProperties"] as? Bool, false)
        XCTAssertNotNil((match["properties"] as? [String: Any])?["id"])

        let answer: [String: Any] = [
            "window": 3, "waitedMs": 500, "until": "met", "matchedIndex": 1,
            "match": ["ref": "e2", "text": "Continue", "id": "continue"],
            "state": "live", "frame": FrameClock.object(seq: 1, ageMs: 5),
        ]
        XCTAssertEqual(MCPCoreTests.schemaProblems(answer, schema), [])
        let body = MCPDispatcher.resultBody(.answer(answer))
        XCTAssertEqual(body["isError"] as? Bool, false)
    }

    // [MCP-7] The wait description in tools/list equals design/mcp.md's, and
    // it names the view id and `any`.
    func testWaitDescriptionMatchesTheDesignDoc_MCP112() async throws {
        let doc = try designDocDescriptions()
        let listed = try await listedTools(devTools: true)
        let wait = try XCTUnwrap(listed.first { $0["name"] as? String == "wait" })
        let description = try XCTUnwrap(wait["description"] as? String)
        XCTAssertEqual(description, doc["wait"])
        XCTAssertTrue(description.contains("view id"), description)
        XCTAssertTrue(description.contains("any"), description)
    }

    // [MCP-111]
    func testSettleTakesNoMsOrText() async throws {
        let data = await MCPDispatcher.handle(
            line: callRequest("wait", ["window": 3, "settle": true, "ms": 500]),
            client: MCPClientID(1), perform: { _, _ in .answer([:]) })
        XCTAssertEqual(try errorCode(data), -32602)
        XCTAssertThrowsError(try MCPArguments.call("wait", ["window": 3, "settle": true, "text": "a"]))
        XCTAssertEqual(try MCPArguments.call("wait", ["window": 3, "settle": true]),
                       .wait(window: 3, mode: .settle, timeoutMs: 10000, observe: .text))
    }
}

// MARK: - T5: wait and observe on every action (MCP-64, MCP-80, MCP-82)

final class MCPActArgumentTests: XCTestCase {
    func testObserveDefaultsToText_MCP82() throws {
        XCTAssertEqual(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5]),
                       .tap(window: 3, x: 0.5, y: 0.5, wait: .settle, observe: .text))
        XCTAssertEqual(try MCPArguments.call("press_key", ["window": 3, "key": "back"]),
                       .pressKey(window: 3, key: .back, wait: .settle, observe: .text))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3]), .uiTree(window: 3, wait: .none, format: .text))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3]),
                       .screenshot(window: 3, ref: nil, wait: .none))
    }

    /// [MCP-100] [MCP-121] `shape` is `phone` (the default), `tall` or
    /// `window` on both `open_app` and `send_link`; anything else is refused.
    func testShapeIsPhoneTallOrWindow_MCP100_MCP121() throws {
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Shop"]),
                       .openApp("Shop", newWindow: false, shape: .phone))
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Shop", "shape": "window"]),
                       .openApp("Shop", newWindow: false, shape: .window))
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com"]),
                       .sendLink("https://example.com", shape: .phone))
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com", "shape": "window"]),
                       .sendLink("https://example.com", shape: .window))
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Shop", "shape": "tall"]),
                       .openApp("Shop", newWindow: false, shape: .tall))
        XCTAssertEqual(try MCPArguments.call("open_app", ["app": "Shop", "newWindow": true, "shape": "tall"]),
                       .openApp("Shop", newWindow: true, shape: .tall))
        XCTAssertEqual(try MCPArguments.call("send_link", ["url": "https://example.com", "shape": "tall"]),
                       .sendLink("https://example.com", shape: .tall))
        for tool in ["open_app", "send_link"] {
            let base: [String: Any] = tool == "open_app" ? ["app": "Shop"] : ["url": "https://example.com"]
            for bad: Any in ["tablet", "TALL", "", 2] {
                XCTAssertThrowsError(try MCPArguments.call(tool, base.merging(["shape": bad]) { _, new in new }),
                                     "\(tool) shape \(bad)") {
                    XCTAssertTrue($0 is MCPArgumentError)
                }
            }
            let schema = MCPTools.tool(tool)?.schema["properties"] as? [String: Any]
            let shape = schema?["shape"] as? [String: Any]
            XCTAssertEqual(shape?["enum"] as? [String], ["phone", "tall", "window"], tool)
            XCTAssertTrue((shape?["description"] as? String)?.contains("tall") == true, tool)
        }
    }

    func testWaitAndObserveAreTakenOnEveryAction_MCP81_MCP82() throws {
        let act: [String: Any] = ["wait": "none", "observe": "none"]
        func with(_ args: [String: Any]) -> [String: Any] { args.merging(act) { a, _ in a } }
        XCTAssertEqual(try MCPArguments.call("tap", with(["window": 3, "ref": "e2"])),
                       .tapRef(window: 3, ref: "e2", wait: .none, observe: .none))
        XCTAssertEqual(try MCPArguments.call("tap", with(["window": 3, "x": 0, "y": 1, "holdMs": 10])),
                       .tap(window: 3, x: 0, y: 1, holdMs: 10, wait: .none, observe: .none))
        XCTAssertEqual(try MCPArguments.call("swipe", with(["window": 3, "direction": "up"])),
                       .swipeDirection(window: 3, direction: .up, ref: nil, ms: 300, wait: .none, observe: .none))
        XCTAssertEqual(try MCPArguments.call("swipe", with(["window": 3, "x1": 0, "y1": 0, "x2": 1, "y2": 1, "ms": 10])),
                       .swipe(window: 3, x1: 0, y1: 0, x2: 1, y2: 1, ms: 10, wait: .none, observe: .none))
        XCTAssertEqual(try MCPArguments.call("type_text", with(["window": 3, "text": "a"])),
                       .typeText(window: 3, text: "a", wait: .none, observe: .none))
        XCTAssertEqual(try MCPArguments.call("screenshot", ["window": 3, "wait": "settle"]),
                       .screenshot(window: 3, ref: nil, wait: .settle))
        XCTAssertEqual(try MCPArguments.call("ui_tree", ["window": 3, "wait": "settle"]),
                       .uiTree(window: 3, wait: .settle))
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5, "wait": "forever"]))
        XCTAssertThrowsError(try MCPArguments.call("tap", ["window": 3, "x": 0.5, "y": 0.5, "observe": 1]))
        XCTAssertThrowsError(try MCPArguments.call("ui_tree", ["window": 3, "observe": "tree"]))
    }

    /// [MCP-84] `alsoActed` can name only the person: every agent input is
    /// sent by the call holding the window's turn, so no call can see another
    /// agent's input (#262).
    func testAlsoActedNamesOnlyThePerson_MCP84() {
        for tool: MCPToolName in [.tap, .swipe, .typeText, .pressKey] {
            let properties = MCPOutputSchemas.schema(for: tool)["properties"] as? [String: Any] ?? [:]
            let items = (properties["alsoActed"] as? [String: Any])?["items"] as? [String: Any]
            XCTAssertEqual(items?["enum"] as? [String], ["person"], "\(tool)")
        }
    }

    func testInputAnswersDeclareTheEnvelopeAndNoOk_MCP80() {
        for tool: MCPToolName in [.tap, .swipe, .typeText, .pressKey] {
            let schema = MCPOutputSchemas.schema(for: tool)
            let properties = schema["properties"] as? [String: Any] ?? [:]
            XCTAssertNil(properties["ok"], "\(tool)")
            XCTAssertEqual(Set(schema["required"] as? [String] ?? []),
                           ["window", "did", "on", "settle", "state", "frame"], "\(tool)")
            for key in ["alsoActed", "closed", "tree", "treeError"] {
                XCTAssertNotNil(properties[key], "\(tool) \(key)")
            }
        }
    }
}
