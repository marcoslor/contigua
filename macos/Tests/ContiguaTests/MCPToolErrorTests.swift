// MCP-6 / MCP-70: every failure a tool can meet maps to exactly one of the
// closed codes, and its answer is JSON a program can switch on.

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class MCPToolErrorTests: XCTestCase {

    private func body(_ result: MCPToolResult) throws -> [String: Any] {
        let line = MCPDispatcher.resultBody(result)
        return line
    }

    // [MCP-6]
    func testEveryFailureMapsToOneClosedCode() {
        // MCP-119 and MCP-120 added `locked` and `secure` (#411, #410);
        // MCP-126 `person_has_it` (#459); MCP-139 `in_use` (#558).
        XCTAssertEqual(MCPErrorCode.allCases.count, 27)
        XCTAssertEqual(Set(MCPErrorCode.allCases.map(\.rawValue)), [
            "no_phone", "phone_offline", "no_window", "not_ready", "stale_ref", "off_screen",
            "covered", "no_field", "locked", "secure", "person_has_it", "not_found", "ambiguous", "too_many_windows",
            "in_use",
            "bad_url", "bad_file", "no_frame", "not_supported", "switched_off", "timeout", "failed",
            // The shim's own, for a call the app never answered (MCP-128).
            "automation_off", "app_not_running", "too_many_clients", "disconnected", "connection_lost",
        ])
        struct Other: Error {}
        let table: [(Error, MCPErrorCode)] = [
            (IntentFailure.phoneNotConnected, .phoneOffline),
            (IntentFailure.phoneNotReady, .phoneOffline),
            (IntentFailure.noPhone, .noPhone),
            (IntentFailure.unknownPhone("x"), .noPhone),
            (IntentFailure.appNotFound("Calc"), .notFound),
            (IntentFailure.severalApps("C"), .ambiguous),
            (IntentFailure.badLink, .badURL),
            (IntentFailure.fileMissing("a"), .badFile),
            (IntentFailure.fileUnreadable("a"), .badFile),
            (UITreeError.timedOut, .timeout),
            (UITreeError.notConnected, .phoneOffline),
            (MCPToolError.noWindow(9), .noWindow),
            (MCPToolError.noFrame(window: 3, state: "live"), .noFrame),
            (Other(), .failed),
        ]
        for (error, code) in table {
            XCTAssertEqual(MCPToolError.mapping(error, phone: "Pixel").code, code, "\(error)")
        }

        // Every sentence names the next step a model can take.
        let notInUse = MCPToolError.mapping(IntentFailure.choosePhone(["A", "B"]), phone: nil)
        XCTAssertEqual(notInUse.code, .noPhone)
        XCTAssertEqual(notInUse.message,
                       "No phone is in use: 2 phones are paired and none is connected. Connect one in Contigua, then call phone_status.")
        XCTAssertEqual(MCPToolError.mapping(IntentFailure.noPhone, phone: nil).message,
                       "No phone is paired with Contigua. Pair one in Contigua's Settings, then try again.")
        let several = MCPToolError.mapping(IntentFailure.severalApps("C"), phone: nil)
        // [MCP-34] list_apps takes a query since T9: the sentences point at it.
        XCTAssertEqual(several.message, "Several apps match \"C\". Call list_apps with a query to see them.")
        XCTAssertEqual(MCPToolError.mapping(IntentFailure.appNotFound("Calc"), phone: nil).message,
                       "No app on the phone matches \"Calc\". Call list_apps with a query to find it.")
        XCTAssertEqual(MCPToolError.mapping(Other(), phone: nil).message,
                       "Contigua could not do that. Try again; if it keeps failing, check phone_status.")

        // #162's ref refusals keep their sentences; all but the off-screen
        // one are stale_ref with the window's latest snapshot.
        let older = MCPToolError.tapRefusal(.stale(ref: "s1e4", snapshot: 1, latest: 2),
                                            ref: "s1e4", window: 3)
        XCTAssertEqual(older?.code, .staleRef)
        XCTAssertEqual(older?.message, UITreeRefusal.stale(ref: "s1e4", snapshot: 1, latest: 2))
        XCTAssertEqual(older?.extra["snapshot"] as? Int, 2)
        XCTAssertEqual(older?.extra["ref"] as? String, "s1e4")
        XCTAssertEqual(older?.extra["window"] as? Int, 3)
        let never = MCPToolError.tapRefusal(.stale(ref: "s2e99", snapshot: 2, latest: 2),
                                            ref: "s2e99", window: 3)
        XCTAssertEqual(never?.code, .staleRef)
        XCTAssertEqual(never?.message, UITreeRefusal.stale(ref: "s2e99", snapshot: 2, latest: 2))
        let none = MCPToolError.tapRefusal(.noTree, ref: "s1e1", window: 3)
        XCTAssertEqual(none?.code, .staleRef)
        XCTAssertEqual(none?.message, UITreeRefusal.noTree("s1e1"))
        let off = MCPToolError.tapRefusal(
            .placed(snapshot: 2, placed: .init(point: nil, box: [0, 0, 1, 1], off: true)),
            ref: "s2e5", window: 3)
        XCTAssertEqual(off?.code, .offScreen)
        XCTAssertEqual(off?.message, UITreeRefusal.offScreen("s2e5"))
        let on = MCPToolError.tapRefusal(
            .placed(snapshot: 2, placed: .init(point: .init(x: 0.5, y: 0.5), box: nil, off: false)),
            ref: "s2e6", window: 3)
        XCTAssertNil(on, "a ref that resolves is not a failure")

        let ambiguous = MCPToolError.ambiguous("C", matches: [
            AppInfo(json: ["pkg": "a.calc", "label": "Calc"])!, AppInfo(json: ["pkg": "a.cam", "label": "Camera"])!,
        ])
        XCTAssertEqual(ambiguous.code, .ambiguous)
        XCTAssertEqual((ambiguous.extra["matches"] as? [[String: String]])?.count, 2)
    }

    // [MCP-109] S3: a caller that already passed clear: true is not told to
    // pass it again — the way through is plain keyboard characters.
    func testTypeRefusalWithClearTrueDoesNotSuggestClear_MCP109() throws {
        let plain = try XCTUnwrap(MCPToolError.typeRefusal(code: "not_supported", window: 4, clear: false))
        XCTAssertEqual(plain.code, .notSupported)
        XCTAssertTrue(plain.message.contains("clear: true"), plain.message)
        XCTAssertEqual(plain.extra["window"] as? Int, 4)

        let cleared = try XCTUnwrap(MCPToolError.typeRefusal(code: "not_supported", window: 4, clear: true))
        XCTAssertEqual(cleared.code, .notSupported)
        XCTAssertFalse(cleared.message.contains("clear: true"),
                       "a call that cleared is told to clear again: \(cleared.message)")
        XCTAssertTrue(cleared.message.contains("keyboard"), cleared.message)
        XCTAssertTrue(cleared.message.lowercased().contains("no accents"), cleared.message)
        XCTAssertEqual(cleared.extra["window"] as? Int, 4)
        XCTAssertEqual(cleared.message,
                       "The focused field on window 4 can't take non-keyboard characters: type only plain letters, digits and symbols a keyboard has (no accents or emoji).")

        // no_field keeps its one sentence either way; an unknown code has none.
        XCTAssertEqual(MCPToolError.typeRefusal(code: "no_field", window: 4, clear: true)?.message,
                       "Window 4 has no focused text field. Tap the field first.")
        XCTAssertNil(MCPToolError.typeRefusal(code: "failed", window: 4, clear: true))
    }

    // [MCP-6]
    func testAFailureIsJSONWithCodeAndSentence() throws {
        let failure = MCPToolError(.noWindow, "No window 9. Call list_windows to see what is open.",
                                   ["window": 9])
        let result = try body(.failure(failure))
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertNil(result["structuredContent"])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["type"] as? String, "text")
        let text = try XCTUnwrap(content[0]["text"] as? String)
        XCTAssertEqual(text,
            #"{"error":{"code":"no_window","message":"No window 9. Call list_windows to see what is open.","window":9}}"#)
        XCTAssertEqual(MCPToolError.noWindow(9).message,
                       "No window 9. Call list_windows to see what is open.")
    }

    // [MCP-70]
    @MainActor
    func testTreeFailuresMapToClosedCodes() async throws {
        let table: [(String, MCPErrorCode)] = [
            ("no_window", .noWindow), ("not_available", .notSupported),
            ("no_a11y", .notSupported), ("no_display", .notReady),
            ("busy", .failed), ("failed", .failed),
        ]
        for (phoneCode, code) in table {
            let failure = MCPToolError.uiTreeFailed(code: phoneCode, message: "The phone said so.",
                                                    window: 3, phone: "Pixel")
            XCTAssertEqual(failure.code, code, phoneCode)
        }
        // The Mac has the window, but its display has nothing to read yet (an
        // app still opening, seen on the emulator right after open_app): that
        // is "try again", never "no window" (MCP-70).
        let empty = MCPToolError.uiTreeFailed(code: "no_display", message: nil, window: 3, phone: "Pixel")
        XCTAssertEqual(empty.message,
                       "Window 3 has nothing on screen to read yet: its app may still be opening. Try again in a moment.")
        XCTAssertEqual(empty.extra["window"] as? Int, 3)
        // A silent phone, through the read's real deadline.
        let broker = UITreeBroker()
        do {
            _ = try await broker.read(stream: 3, timeout: UITreeBroker.deadline, send: { _ in })
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(MCPToolError.mapping(error, phone: "Pixel").code, .timeout)
        }
        XCTAssertEqual(UITreeBroker.deadline, 5)
    }

    // [MCP-119] #411: the Phone Mirror of a locked phone is refused `locked`
    // for a read, a press by ref and typing, each with the one sentence.
    func testALockedRefusalNamesTheLock_MCP119() throws {
        let sentence = "The phone is locked: the Phone Mirror (window 1) shows only its lock screen, so nothing was read, pressed or typed there. Use an app window (open_app works while the phone is locked), or ask the person to unlock the phone."
        let tree = MCPToolError.uiTreeFailed(code: "locked", message: "The phone said so.", window: 1, phone: "Pixel")
        XCTAssertEqual(tree.code, .locked)
        XCTAssertEqual(tree.message, sentence)
        XCTAssertEqual(tree.extra["window"] as? Int, 1)
        let press = MCPToolError.pressRefusal(code: "locked", ref: "e4", window: 1, latestSnapshot: 2,
                                              expect: "OK", now: nil, coveredBy: nil)
        XCTAssertEqual(press.code, .locked)
        XCTAssertEqual(press.message, sentence)
        XCTAssertEqual(press.extra["ref"] as? String, "e4")
        let type = try XCTUnwrap(MCPToolError.typeRefusal(code: "locked", window: 1))
        XCTAssertEqual(type.code, .locked)
        XCTAssertEqual(type.message, sentence)
        // A `swipe` by ref (MCP-118) keeps its ref.
        let scroll = MCPToolError.scrollRefusal(code: "locked", ref: "e9", window: 1, latestSnapshot: 2,
                                                action: "forward")
        XCTAssertEqual(scroll.code, .locked)
        XCTAssertEqual(scroll.message, sentence)
        XCTAssertEqual(scroll.extra["ref"] as? String, "e9")
    }

    // [MCP-120] #410: a window whose display shows a secure screen is refused
    // `secure` for a read, a press by ref and typing, each with the one sentence.
    func testASecureRefusalNamesIt_MCP120() throws {
        let sentence = "Window 3 shows a secure screen the app hides from capture, so nothing was read, pressed or typed there. Ask the person to do this step on the phone."
        let tree = MCPToolError.uiTreeFailed(code: "secure", message: "The phone said so.", window: 3, phone: "Pixel")
        XCTAssertEqual(tree.code, .secure)
        XCTAssertEqual(tree.message, sentence)
        XCTAssertEqual(tree.extra["window"] as? Int, 3)
        let press = MCPToolError.pressRefusal(code: "secure", ref: "e7", window: 3, latestSnapshot: 2,
                                              expect: nil, now: nil, coveredBy: nil)
        XCTAssertEqual(press.code, .secure)
        XCTAssertEqual(press.message, sentence)
        XCTAssertEqual(press.extra["ref"] as? String, "e7")
        let type = try XCTUnwrap(MCPToolError.typeRefusal(code: "secure", window: 3))
        XCTAssertEqual(type.code, .secure)
        XCTAssertEqual(type.message, sentence)
        let scroll = MCPToolError.scrollRefusal(code: "secure", ref: "e5", window: 3, latestSnapshot: 2,
                                                action: "show")
        XCTAssertEqual(scroll.code, .secure)
        XCTAssertEqual(scroll.message, sentence)
        XCTAssertEqual(scroll.extra["ref"] as? String, "e5")
    }

    // [MCP-5] The text mirror is JSON: escapes, booleans apart from 1,
    // shortest numbers, and nil as null.
    func testMCPJSONWritesValidShortestJSON() throws {
        let missing: Int? = nil
        let value: [String: Any] = [
            "s": "a\u{1}\u{8}\"\\\n/",
            "flags": [true, 1, false, 0] as [Any],
            "x": 0.651,
            "whole": 3.0,
            "tiny": 1e-7,
            "null": NSNull(),
            "missing": missing as Any,
        ]
        let text = MCPJSON.string(value)
        XCTAssertEqual(text, #"{"flags":[true,1,false,0],"missing":null,"null":null,"s":"a\u0001\b\"\\\n/","tiny":1e-07,"whole":3,"x":0.651}"#)
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(back["tiny"] as? Double, 1e-7)
        XCTAssertEqual(back["s"] as? String, "a\u{1}\u{8}\"\\\n/")
    }

    // [MCP-71] T10: a ref the phone finds gone names the one next step, a new tree (#171's hand-run).
    func testAGoneRefSendsTheAgentToANewTree() {
        let error = MCPToolError.pressRefusal(code: "gone", ref: "e12", window: 3, latestSnapshot: 6,
                                              expect: "Item 3", now: nil, coveredBy: nil)
        XCTAssertEqual(error.code, .staleRef)
        XCTAssertEqual(error.message,
                       "e12 is no longer on window 3: the screen changed after its latest tree (snapshot 6). Call ui_tree and use a ref from it.")
    }
}

extension MCPToolErrorTests {
    // [MCP-53]
    func testAClosedWindowSaysWhyItClosed() {
        let closed = MCPWindowLedger.Closed(reason: "app_exited", closedBy: "phone", closedAgoMs: 3000)
        let error = MCPToolError.noWindow(4, closed: closed)
        XCTAssertEqual(error.code, .noWindow)
        let object = error.object["error"] as? [String: Any]
        XCTAssertEqual(object?["window"] as? Int, 4)
        let record = object?["closed"] as? [String: Any]
        XCTAssertEqual(record?["reason"] as? String, "app_exited")
        XCTAssertEqual(record?["closedBy"] as? String, "phone")
        XCTAssertEqual(record?["closedAgoMs"] as? Int, 3000)
        XCTAssertEqual(error.message,
                       "Window 4 closed 3 s ago: the app exited. Call list_windows to see what is open.")
    }
}
