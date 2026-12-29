// list_notifications and read_clipboard (docs/specs/mcp.md MCP-137, MCP-138):
// the switches, the answers, and both calls end to end with the fake phone.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class MCPPersonalTests: XCTestCase {
    private func code(_ answer: [String: Any]) -> String? {
        let text = (answer["content"] as? [[String: Any]])?.first?["text"] as? String
        let object = text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return (object?["error"] as? [String: Any])?["code"] as? String
    }

    // MARK: The answers

    /// [MCP-137] The query reads app, package, title and text, folded; `total`
    /// counts every match whatever `limit` keeps, and an age is never negative.
    func testTheNotificationsAnswer_MCP137() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let rows = [
            AgentNotification(app: "Caf\u{E9}", pkg: "a.cafe", title: "Ready", text: "Table 4", when: now.addingTimeInterval(5)),
            AgentNotification(app: "Bank", pkg: "a.bank", title: "Code", text: "123456", when: now.addingTimeInterval(-2),
                              kind: "message", quiet: true),
            AgentNotification(app: nil, pkg: "a.other", title: nil, text: nil, when: nil),
        ]
        func answer(_ query: String?, _ limit: Int = 20) -> (rows: [[String: Any]], total: Int?) {
            let object = MCPToolHost.notificationsAnswer(rows, query: query, limit: limit, now: now)
            return (object["notifications"] as? [[String: Any]] ?? [], object["total"] as? Int)
        }
        XCTAssertEqual(answer(nil).rows.map { $0["package"] as? String }, ["a.cafe", "a.bank", "a.other"])
        XCTAssertEqual(answer(nil).rows[0]["agoMs"] as? Int, 0, "the phone's clock is ahead")
        XCTAssertEqual(answer(nil).rows[1]["agoMs"] as? Int, 2000)
        XCTAssertEqual(answer(nil).rows[1]["quiet"] as? Bool, true)
        XCTAssertNil(answer(nil).rows[0]["quiet"])
        XCTAssertTrue(answer(nil).rows[2]["title"] is NSNull)
        XCTAssertEqual(answer("CAFE").rows.count, 1, "case and accents")
        XCTAssertEqual(answer("1234").rows.map { $0["package"] as? String }, ["a.bank"])
        XCTAssertEqual(answer("a.", 1).rows.count, 1)
        XCTAssertEqual(answer("a.", 1).total, 3)
        XCTAssertEqual(answer("nothing").total, 0)
    }

    /// [MCP-138] What each end of a read answers.
    func testTheClipboardAnswer_MCP138() throws {
        func answer(_ outcome: ClipPullMachine.ReadOutcome) throws -> [String: Any] {
            try MCPToolHost.clipboardAnswer(outcome, phone: "Phone")
        }
        XCTAssertEqual(try answer(.text("hi")) as NSDictionary, ["kind": "text", "text": "hi"])
        let long = try answer(.text(String(repeating: "\u{1F600}", count: MCPTools.maxClipboard + 1)))
        XCTAssertEqual((long["text"] as? String)?.unicodeScalars.count, MCPTools.maxClipboard)
        XCTAssertEqual(long["truncated"] as? Bool, true)
        for kind in [ClipPullKind.sensitive, .none, .tooLarge] {
            XCTAssertEqual(try answer(.refused(kind)) as NSDictionary, ["kind": kind.rawValue])
        }
        let failures: [(ClipPullMachine.ReadOutcome, MCPErrorCode)] = [
            (.refused(.unavailable), .notSupported), (.timedOut, .timeout), (.disconnected, .phoneOffline),
        ]
        for (outcome, code) in failures {
            XCTAssertThrowsError(try answer(outcome)) { XCTAssertEqual(($0 as? MCPToolError)?.code, code) }
        }
    }

    // MARK: End to end

    /// [MCP-137] Nothing is read until the person turns the agents' switch on,
    /// and the phone's own sharing as well; then the rows the Mac holds answer.
    @MainActor
    func testNotificationsNeedBothSwitches_MCP137() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let controller = fixture.controller
        let phone = try XCTUnwrap(controller.link.phone?.id)
        fixture.profile.defaults.set(true, forKey: NotifyToggle.key(deviceId: phone))
        let (off, _) = await fixture.call("list_notifications", [:])
        XCTAssertEqual(code(off), "switched_off", "\(off)")

        controller.mcp.setReadsNotifications(true)
        fixture.profile.defaults.set(false, forKey: NotifyToggle.key(deviceId: phone))
        let (unshared, _) = await fixture.call("list_notifications", [:])
        XCTAssertEqual(code(unshared), "switched_off", "an empty list would be a lie: \(unshared)")

        fixture.profile.defaults.set(true, forKey: NotifyToggle.key(deviceId: phone))
        controller.notifyCenter.hold = 0
        // Written to a file, not handed to the system: a test has no app bundle.
        let posted = FileManager.default.temporaryDirectory.appendingPathComponent("personal-\(UUID().uuidString).log")
        controller.notifyCenter.log = posted
        defer { try? FileManager.default.removeItem(at: posted) }
        controller.notifyCenter.post(
            PhoneNotification(id: "1", pkg: "a.bank", when: Date(), title: "Code", text: "synthetic 42", kind: .message),
            phoneId: phone, phoneName: "Phone", phonesPaired: 1, labelFor: { _ in "Bank" })
        controller.notifyCenter.post(
            PhoneNotification(id: "2", pkg: "a.b", when: Date(), title: "Elsewhere", text: "x"),
            phoneId: "another-phone", phoneName: "Other", phonesPaired: 2, labelFor: { _ in "App" })
        let (answer, log) = await fixture.call("list_notifications", ["query": "bank"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "\(answer)")
        let content = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        let rows = try XCTUnwrap(content["notifications"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["text"] as? String }, ["synthetic 42"])
        XCTAssertEqual(rows.first?["app"] as? String, "Bank")
        XCTAssertFalse(log.joined().contains("synthetic"), "[MCP-14] a notification reached the log: \(log)")
        let (all, _) = await fixture.call("list_notifications", [:])
        XCTAssertEqual((all["structuredContent"] as? [String: Any])?["total"] as? Int, 1, "another phone's row was listed")
    }

    /// [MCP-138] [MCP-110] Off, nothing is asked of the phone; on, one text-only
    /// `clip.pull`, its text in the answer, and this Mac's pasteboard as it was.
    @MainActor
    func testTheClipboardIsReadOnceAndNothingIsWritten_MCP138() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let (off, _) = await fixture.call("read_clipboard", [:])
        XCTAssertEqual(code(off), "switched_off", "\(off)")
        XCTAssertTrue(fixture.sent("clip.pull").isEmpty, "the phone was asked while the switch is off")

        fixture.controller.mcp.setReadsClipboard(true)
        let before = NSPasteboard.general.changeCount
        fixture.clearSent()
        let call = Task { await fixture.call("read_clipboard", [:], clearSent: false) }
        let deadline = ContinuousClock.now + .seconds(4)
        while fixture.sent("clip.pull").isEmpty, .now < deadline {
            try await Task.sleep(for: .milliseconds(20)) // real-time: polls a real socket
        }
        let request = try XCTUnwrap(fixture.sent("clip.pull").first, "no clip.pull went out")
        XCTAssertEqual(request.bool("text"), true)
        XCTAssertEqual(request.bool("image"), false)
        fixture.server.accepted.first?.sendJSON([
            "t": "clip.pull.result", "seq": try XCTUnwrap(request.int("seq")), "kind": "text", "text": "synthetic",
        ])
        let (answer, log) = await call.value
        XCTAssertEqual((answer["structuredContent"] as? [String: Any])?["text"] as? String, "synthetic", "\(answer)")
        XCTAssertEqual(NSPasteboard.general.changeCount, before, "an agent's read touched the Mac's pasteboard")
        XCTAssertEqual(fixture.sent("clip.pull").count, 1)
        XCTAssertTrue(fixture.sent("clip.set").isEmpty)
        XCTAssertFalse(log.joined().contains("synthetic"), "[MCP-14] the clipboard reached the log: \(log)")
    }
}
