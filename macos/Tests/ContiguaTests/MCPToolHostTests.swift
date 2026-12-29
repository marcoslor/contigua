// MCPToolHost's pure decisions (docs/design/mcp.md), and `type_text` end to
// end through the dispatcher, a real ConnectionController and the fake phone
// server (plan T13).

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class MCPToolHostTests: XCTestCase {

    // [MCP-33]
    func testNoAppListYetIsNotReady() {
        XCTAssertThrowsError(try MCPToolHost.appsAnswer([])) { error in
            XCTAssertEqual((error as? MCPToolError)?.code, .notReady)
            XCTAssertEqual((error as? MCPToolError)?.message,
                           "The phone's app list has not arrived yet; try again in a few seconds.")
        }
        XCTAssertThrowsError(try MCPToolHost.chooseApp("Settings", in: [])) { error in
            XCTAssertEqual((error as? MCPToolError)?.code, .notReady)
        }
        let apps = [AppInfo(json: ["pkg": "com.android.settings", "label": "Settings"])!]
        XCTAssertEqual(try MCPToolHost.chooseApp("Settings", in: apps).pkg, "com.android.settings")
        let answer = try? MCPToolHost.appsAnswer(apps)
        XCTAssertEqual((answer?["apps"] as? [[String: String]])?.first?["package"], "com.android.settings")
    }

    // [MCP-34] A query keeps the apps whose label or package holds it,
    // label-prefix matches first, then the other label matches, then the
    // package-only ones; `total` counts them all, whatever `limit` keeps.
    func testListAppsFiltersAndRanksPrefixesFirst() throws {
        let apps = [
            AppInfo(json: ["pkg": "org.example.mycalc", "label": "My Calc"])!,
            AppInfo(json: ["pkg": "com.example.calc", "label": "Numbers"])!,
            AppInfo(json: ["pkg": "com.google.android.calendar", "label": "Calendar"])!,
            AppInfo(json: ["pkg": "com.google.android.calculator", "label": "Calculator"])!,
        ]
        func labels(_ answer: [String: Any]) -> [String] {
            (answer["apps"] as? [[String: String]] ?? []).compactMap { $0["label"] }
        }
        let calc = try MCPToolHost.appsAnswer(apps, query: "calc", limit: nil)
        XCTAssertEqual(labels(calc), ["Calculator", "My Calc", "Numbers"])
        XCTAssertEqual(calc["total"] as? Int, 3)
        let folded = try MCPToolHost.appsAnswer(apps, query: "C\u{C1}LC", limit: nil)
        XCTAssertEqual(labels(folded), ["Calculator", "My Calc", "Numbers"], "case and diacritics")

        let all = try MCPToolHost.appsAnswer(apps, query: nil, limit: nil)
        XCTAssertEqual(labels(all), ["Calculator", "Calendar", "My Calc", "Numbers"])
        XCTAssertEqual(all["total"] as? Int, 4)

        let one = try MCPToolHost.appsAnswer(apps, query: "calc", limit: 1)
        XCTAssertEqual(labels(one), ["Calculator"])
        XCTAssertEqual(one["total"] as? Int, 3)

        let many = (1...25).map { AppInfo(json: ["pkg": "com.example.tool\($0)", "label": "Tool \($0)"])! }
        let capped = try MCPToolHost.appsAnswer(many, query: "tool", limit: nil)
        XCTAssertEqual(labels(capped).count, 20, "a query answers at most 20 by default")
        XCTAssertEqual(capped["total"] as? Int, 25)
        XCTAssertEqual(labels(try MCPToolHost.appsAnswer(many, query: nil, limit: nil)).count, 25,
                       "no query answers every app")

        let nothing = try MCPToolHost.appsAnswer(apps, query: "zzz", limit: nil)
        XCTAssertEqual(labels(nothing), [])
        XCTAssertEqual(nothing["total"] as? Int, 0)
    }

    // MARK: phone_status (plan T8)

    private final class TestClock {
        var now = ContinuousClock.now
    }

    private func input(phone: MCPStatusPhone?, foreground: FrontRead?,
                       apps: [AppInfo] = []) -> MCPStatusInput {
        MCPStatusInput(connected: phone != nil, name: phone == nil ? nil : "My phone",
                       battery: phone == nil ? nil : 81, charging: false, windows: 2, maxWindows: 4,
                       phone: phone, foreground: foreground, apps: apps)
    }

    // [MCP-31]
    func testStatusSaysWhatLockedMeans() throws {
        let now = ContinuousClock.now
        let phone = MCPStatusPhone(locked: true, screen: .off, lockSource: .keyguardListener,
                                   lockChangedAt: now - .seconds(360))
        let answer = MCPToolHost.statusAnswer(input(phone: phone, foreground: FrontRead.none), now: now)
        XCTAssertEqual(answer["locked"] as? Bool, true)
        XCTAssertEqual(answer["screen"] as? String, "off")
        XCTAssertEqual(answer["lockSource"] as? String, "keyguard_listener")
        XCTAssertEqual(answer["lockChangedAgoMs"] as? Int, 360000)
        XCTAssertEqual(answer["maxWindows"] as? Int, 4)
        XCTAssertEqual(answer["input"] as? String,
                       "App windows take input whether or not the phone is locked; the Phone Mirror shows the lock screen until the person unlocks it.")

        let none = MCPToolHost.statusAnswer(input(phone: nil, foreground: nil), now: now)
        XCTAssertTrue(none["locked"] is NSNull, "no phone: locked must be null, got \(String(describing: none["locked"]))")
        XCTAssertTrue(none["screen"] is NSNull, "no phone: screen must be null")
        XCTAssertTrue(none["foreground"] is NSNull)
        XCTAssertNil(none["foregroundError"])
        XCTAssertEqual(none["connected"] as? Bool, false)
    }

    // [MCP-32]
    @MainActor
    func testStatusNamesTheForegroundApp() async throws {
        let clock = TestClock()
        let gate = FrontReadGate(now: { clock.now })
        var sent: [Int] = []
        gate.send = { sent.append($0) }
        let browser = AppInfo(json: ["pkg": "org.example.browser", "label": "Browser"])!
        let phone = MCPStatusPhone(locked: false, screen: .on, lockSource: .initialRead,
                                   lockChangedAt: clock.now)

        // A package the app list knows: its label.
        let first = Task { await gate.read() }
        await Task.yield()
        XCTAssertEqual(sent.count, 1, "one task.front per status call")
        gate.reply(seq: try XCTUnwrap(sent.last), pkg: "org.example.browser")
        let named = await first.value
        let answer = MCPToolHost.statusAnswer(input(phone: phone, foreground: named, apps: [browser]),
                                              now: clock.now)
        let foreground = try XCTUnwrap(answer["foreground"] as? [String: Any])
        XCTAssertEqual(foreground["package"] as? String, "org.example.browser")
        XCTAssertEqual(foreground["label"] as? String, "Browser")
        XCTAssertNil(answer["foregroundError"])

        // pkg: null → foreground null, no error.
        clock.now += .seconds(3)
        let second = Task { await gate.read() }
        await Task.yield()
        XCTAssertEqual(sent.count, 2)
        gate.reply(seq: sent[1], pkg: nil)
        let nothing = MCPToolHost.statusAnswer(input(phone: phone, foreground: await second.value),
                                               now: clock.now)
        XCTAssertTrue(nothing["foreground"] is NSNull)
        XCTAssertNil(nothing["foregroundError"])

        // not_available → not_supported.
        clock.now += .seconds(3)
        let third = Task { await gate.read() }
        await Task.yield()
        XCTAssertEqual(sent.count, 3)
        gate.unavailable()
        let refused = MCPToolHost.statusAnswer(input(phone: phone, foreground: await third.value),
                                               now: clock.now)
        XCTAssertTrue(refused["foreground"] is NSNull)
        XCTAssertEqual(refused["foregroundError"] as? String, "not_supported")

        // Silence → timeout at 1 s.
        clock.now += .seconds(3)
        let started = ContinuousClock.now
        let silent = await gate.read()
        let waited = ContinuousClock.now - started
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(silent, .timeout)
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(900))
        XCTAssertLessThan(waited, .milliseconds(1600))
        let late = MCPToolHost.statusAnswer(input(phone: phone, foreground: silent), now: clock.now)
        XCTAssertTrue(late["foreground"] is NSNull)
        XCTAssertEqual(late["foregroundError"] as? String, "timeout")

        // The panel's card read 1 s earlier: no new task.front, its answer reused.
        clock.now += .seconds(3)
        XCTAssertTrue(gate.ask(), "the card's read goes out")
        XCTAssertEqual(sent.count, 5)
        gate.reply(seq: sent[4], pkg: "org.example.browser")
        clock.now += .seconds(1)
        let reused = await gate.read()
        XCTAssertEqual(sent.count, 5, "a status call 1 s after the card's read sent another task.front")
        XCTAssertEqual(reused, .pkg("org.example.browser"))
    }

    // [MCP-32]
    @MainActor
    func testTwoStatusCallsInTwoSecondsShareOneRead() async throws {
        let clock = TestClock()
        let gate = FrontReadGate(now: { clock.now })
        var sent: [Int] = []
        gate.send = { sent.append($0) }

        // Two calls while the read is out: one request, both answered.
        let a = Task { await gate.read() }
        let b = Task { await gate.read() }
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(sent.count, 1)
        gate.reply(seq: sent[0], pkg: "org.example.browser")
        let first = await a.value
        let second = await b.value
        XCTAssertEqual(first, .pkg("org.example.browser"))
        XCTAssertEqual(second, .pkg("org.example.browser"))

        // A third call 1.9 s after the request reuses it; the panel's ask too.
        clock.now += .milliseconds(1900)
        let third = await gate.read()
        XCTAssertEqual(third, .pkg("org.example.browser"))
        XCTAssertFalse(gate.ask(), "the card asked again within 2 s of the status call")
        XCTAssertEqual(sent.count, 1)

        // 2 s after the request: a new one.
        clock.now += .milliseconds(100)
        let fourth = Task { await gate.read() }
        await Task.yield()
        XCTAssertEqual(sent.count, 2)
        gate.reply(seq: sent[1], pkg: nil)
        let refreshed = await fourth.value
        XCTAssertEqual(refreshed, FrontRead.none)
    }

    /// [MCP-5] [MCP-82] The tree an act, an open or a wait observes is the
    /// `ui_tree` answer object itself: `state` and `frame` describe the outer
    /// envelope only, so the nested tree validates against `nestedTree`
    /// (whose `additionalProperties` is false).
    @MainActor
    func testObservedTreeOmitsStateAndFrame_MCP5_MCP82() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        fixture.treeNodes = [["i": 0, "k": 1, "role": "Button", "text": "Continue",
                              "box": [0, 0, 100, 100], "at": [0.5, 0.5]]]
        let window = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"]])
        let id = Int(window.stream)
        let calls: [(String, [String: Any])] = [
            ("tap", ["window": id, "x": 0.5, "y": 0.5, "observe": "tree"]),
            ("open_app", ["app": "Settings", "observe": "tree"]),
            ("wait", ["window": id, "ms": 1, "observe": "tree"]),
        ]
        for (tool, arguments) in calls {
            let (answer, _) = await fixture.call(tool, arguments)
            XCTAssertEqual(answer["isError"] as? Bool, false, "\(tool) failed: \(answer)")
            let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(tool)")
            XCTAssertNotNil(structured["state"], "\(tool)'s outer envelope lost state")
            XCTAssertNotNil(structured["frame"], "\(tool)'s outer envelope lost frame")
            let tree = try XCTUnwrap(structured["tree"] as? [String: Any], "\(tool) carried no tree")
            XCTAssertNil(tree["state"], "\(tool)'s nested tree carries state: \(tree)")
            XCTAssertNil(tree["frame"], "\(tool)'s nested tree carries frame: \(tree)")
            let name = try XCTUnwrap(MCPToolName(rawValue: tool))
            XCTAssertEqual(MCPCoreTests.schemaProblems(structured, MCPOutputSchemas.schema(for: name)), [],
                           "\(tool) breaks its outputSchema")
        }
    }

    // MARK: T6: opens answer like actions

    @MainActor
    private func offlineController() -> (ConnectionController, Profile) {
        _ = NSApplication.shared
        let profile = TestDefaults.profile(prefix: "unit-mcpopen")!
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        return (controller, profile)
    }

    @MainActor
    private func dispose(_ controller: ConnectionController, _ profile: Profile) {
        controller.shutdown()
        TestDefaults.remove(profile)
    }

    private func code(_ result: MCPToolResult) -> MCPErrorCode? {
        if case .failure(let error) = result { return error.code }
        return nil
    }

    /// [MCP-42] An MCP open never leaves a pending open behind: with the phone
    /// paired but offline, each open fails `phone_offline` and nothing queues;
    /// with no phone paired it fails `no_phone`.
    @MainActor
    func testOfflineOpensQueueNothing_MCP42() async throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        let host = MCPToolHost(controller: controller)
        let client = MCPClientID(1)

        let unpaired = await host.perform(.openApp("Settings", newWindow: false), client: client)
        XCTAssertEqual(code(unpaired), .noPhone)

        controller.remembered.remember(PhoneRef(id: "mcp-open-1", name: "Pixel 9", model: "Pixel 9"))
        XCTAssertFalse(controller.link.isOnline)
        let open = await host.perform(.openApp("Settings", newWindow: false), client: client)
        XCTAssertEqual(code(open), .phoneOffline)
        XCTAssertNil(controller.pendingOpen, "open_app queued an open")
        let link = await host.perform(.sendLink("https://example.com"), client: client)
        XCTAssertEqual(code(link), .phoneOffline)
        XCTAssertNil(controller.pendingLink, "send_link queued a link")
        // [MCP-114] with a window, too: nothing is sent or queued.
        let navigate = await host.perform(.sendLink("https://example.com", window: 3), client: client)
        XCTAssertEqual(code(navigate), .phoneOffline)
        XCTAssertNil(controller.pendingLink, "send_link with window queued a link")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-open-\(UUID().uuidString).bin")
        try Data(repeating: 1, count: 64).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let drop = await host.perform(.sendFile(file.path), client: client)
        XCTAssertEqual(code(drop), .phoneOffline)
        XCTAssertNil(controller.pendingDrop, "send_file queued a drop")
        XCTAssertTrue(controller.windows.openStreams.isEmpty, "an offline open made a window")
    }

    /// [MCP-43] `send_link` answers the window `WindowManager.openLink`
    /// allocated, as a `link` window; the phone's `launch_failed` fails
    /// `failed` naming that window.
    @MainActor
    func testSendLinkAnswersTheWindowItOpened_MCP43() throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        let stream = try IntentsBridge.openLinkWindow("https://example.com", controller: controller)
        XCTAssertTrue(controller.windows.controller(for: stream) is LinkWindowController)
        XCTAssertEqual(controller.windows.openStreams, [stream])
        let rows = MCPToolHost(controller: controller, client: MCPClientID(1)).listWindows()["windows"]
            as? [[String: Any]] ?? []
        XCTAssertEqual(rows.first?["id"] as? Int, Int(stream))
        XCTAssertEqual(rows.first?["kind"] as? String, "link")
        XCTAssertThrowsError(try IntentsBridge.openLinkWindow("ftp://example.com", controller: controller)) { error in
            XCTAssertEqual(MCPToolError.mapping(error, phone: nil).code, .badURL)
        }
        XCTAssertEqual(controller.windows.openStreams, [stream], "a refused URL opens nothing")

        let failed = MCPOpenAnswer.failure(code: "launch_failed", window: Int(stream), maxWindows: 4)
        XCTAssertEqual(failed.code, .failed)
        XCTAssertEqual(failed.extra["window"] as? Int, Int(stream))
        XCTAssertTrue(failed.message.contains("window \(stream)"), failed.message)
    }

    /// [MCP-41] [MCP-100] A new window's `size` is the display the phone made
    /// (`window.opened`'s `w`×`h`), known as soon as the phone answers: an
    /// open whose first frame has not arrived answers that size with
    /// `state: "opening"`, never `[0, 0]`. A raised window answers the size
    /// its stream already has.
    @MainActor
    func testAnOpenWithNoFrameAnswersTheOpenedSize_MCP41_MCP100() throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        let window = controller.windows.openOrRaise(pkg: "com.android.settings")!
        let stream = window.stream
        let host = MCPToolHost(controller: controller, client: MCPClientID(1))
        controller.windows.handle(.windowOpened(stream: stream, displayId: 2, width: 576, height: 1280,
                                                started: .moved))
        XCTAssertEqual(host.stateToken(for: window), "opening", "the first frame has not arrived")

        let bound = MCPActMachine.Answer(settle: .init(state: "not_ready"), state: "opening")
        let answer = host.openAnswer(stream, kind: .app, opened: .new, result: bound, lastFrame: nil)
        XCTAssertEqual(answer["size"] as? [Int], [576, 1280])
        XCTAssertEqual(answer["state"] as? String, "opening")
        XCTAssertEqual((answer["settle"] as? [String: Any])?["state"] as? String, "not_ready")

        let raised = host.openAnswer(stream, kind: .app, opened: .raised, result: bound, lastFrame: nil)
        let has = host.pixelSize(of: window)
        XCTAssertEqual(raised["size"] as? [Int], [has.0, has.1], "a raise answers the stream it has")
    }

    /// [MCP-44] `send_file` waits for the phone's `drop.result` (30 s at most):
    /// delivered with its bytes, still `sending` at the bound, or `failed`
    /// with the phone's sentence; never the file's name or path.
    @MainActor
    func testSendFileWaitsForTheDropResult_MCP44() async throws {
        XCTAssertEqual(MCPDropWait.bound, .seconds(30))

        let delivered = MCPDropWait()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200)) // real-time: the phone's drop.result lands 200 ms after the wait starts
            delivered.ended(ok: true, sentence: nil)
        }
        let outcome = await delivered.wait(bound: .seconds(30))
        XCTAssertEqual(outcome, .delivered)
        let answer = try MCPToolHost.sendFileAnswer(bytes: 1_048_576, outcome)
        XCTAssertEqual(answer["bytes"] as? Int, 1_048_576)
        XCTAssertEqual(answer["state"] as? String, "delivered")
        XCTAssertEqual(Set(answer.keys), ["bytes", "state"], "no name or path")

        let silent = MCPDropWait()
        let late = await silent.wait(bound: .milliseconds(150))
        XCTAssertEqual(late, .sending)
        XCTAssertEqual(try MCPToolHost.sendFileAnswer(bytes: 10, late)["state"] as? String, "sending")

        let refused = MCPDropWait()
        refused.ended(ok: false, sentence: "Storage is full.")
        let no = await refused.wait(bound: .seconds(30))
        XCTAssertEqual(no, .failed("Storage is full."))
        XCTAssertThrowsError(try MCPToolHost.sendFileAnswer(bytes: 10, no)) { error in
            XCTAssertEqual((error as? MCPToolError)?.code, .failed)
            XCTAssertTrue((error as? MCPToolError)?.message.contains("Storage is full.") ?? false)
        }
    }

    /// #266 item 3: the link drops while `phone_status` waits for `task.front`.
    /// The answer reads `connected` and the lock after the wait, together, so
    /// it never says `connected: true` for a phone that is gone ([MCP-30], [MCP-31]).
    @MainActor
    func testALinkDropDuringTheForegroundWaitAnswersNotConnected_MCP31() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let host = MCPToolHost(controller: fixture.controller)
        let call = Task { await host.phoneStatus() }
        let asked = await fixture.wait { !fixture.sent("task.front").isEmpty }
        XCTAssertTrue(asked, "phone_status sent no task.front: \(fixture.sentTypes())")
        fixture.server.stop()
        let answer = await call.value
        XCTAssertFalse(fixture.controller.link.isOnline, "the link did not drop: \(fixture.controller.link)")
        XCTAssertEqual(answer["connected"] as? Bool, false, "a phone gone during the wait answered \(answer)")
        XCTAssertTrue(answer["locked"] is NSNull, "no phone: locked must be null, got \(String(describing: answer["locked"]))")
    }

    /// #266 item 5: a phone that answers a `wait`'s read `busy` reaches the
    /// runner through the real mapping as `failed`, which ends the wait at
    /// once with `failed`: no retry, no `busy` code ([MCP-97], MCP-6, MCP-70).
    @MainActor
    func testABusyPhoneEndsAWaitWithFailedThroughTheRealMapping_MCP97() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeFailure = "busy"
        let started = ContinuousClock.now
        let (answer, _) = await fixture.call("wait", ["window": Int(window.stream), "text": "Continue",
                                                      "timeoutMs": 3000])
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(2500), "the wait polled on after the failure")
        XCTAssertEqual(answer["isError"] as? Bool, true, "a busy read must end the wait: \(answer)")
        let text = try XCTUnwrap(((answer["content"] as? [[String: Any]])?.first)?["text"] as? String)
        let error = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["error"]
                                  as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "failed")
        XCTAssertEqual(fixture.sent("ui.tree").count, 1, "one read, no retry: \(fixture.sentTypes())")
    }

    /// #266 item 6: a timed `wait` whose window closes during the pause
    /// answers `state: "closed"` with the window's last frame, not seq 0 ([MCP-20]).
    @MainActor
    func testATimedWaitWhoseWindowClosesAnswersItsLastFrame_MCP20() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        for _ in 0..<3 { window.frameClock.note() }
        let id = Int(window.stream)
        let call = Task { await fixture.call("wait", ["window": id, "ms": 600, "observe": "none"]) }
        try await Task.sleep(for: .milliseconds(200))  // real-time: the wait is in its pause
        window.window?.close()
        XCTAssertNil(fixture.controller.windows.controller(for: window.stream), "the window did not close")
        let (answer, _) = await call.value
        XCTAssertEqual(answer["isError"] as? Bool, false, "wait failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["state"] as? String, "closed")
        let frame = try XCTUnwrap(structured["frame"] as? [String: Any])
        XCTAssertEqual(frame["seq"] as? Int, 3, "the closed window's last frame: \(frame)")
    }

    // MARK: type_text goes through ui.type (plan T13)

    /// `type_text {window, text: "café", clear: true, submit: true}` goes to
    /// the phone as one `ui.type` with the text, `clear` and `submit`, and no
    /// `text` message; `did` says how it typed and never the text; the tool's
    /// log line carries no text ([MCP-92], [MCP-109]).
    @MainActor
    func testTypeTextAnswersHowItTyped() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let text = "caf\u{E9}"
        let (answer, logLines) = await fixture.call("type_text", [
            "window": Int(window.stream), "text": text, "clear": true, "submit": true,
        ])

        let types = fixture.sent("ui.type")
        XCTAssertEqual(types.count, 1, "one ui.type: \(fixture.sentTypes())")
        let sent = try XCTUnwrap(types.first)
        XCTAssertEqual(sent.int("stream"), Int(window.stream))
        XCTAssertNotNil(sent.int("seq"))
        XCTAssertEqual(sent.string("text"), text)
        XCTAssertEqual(sent.bool("clear"), true)
        XCTAssertEqual(sent.bool("submit"), true)
        XCTAssertTrue(fixture.sent("text").isEmpty, "type_text sent a text message")

        XCTAssertEqual(answer["isError"] as? Bool, false, "type_text failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        let did = try XCTUnwrap(structured["did"] as? [String: Any])
        XCTAssertEqual(did as NSDictionary, [
            "action": "type", "characters": 4, "clear": true, "submit": true,
            "entry": "replaced", "via": "set_text",
        ] as NSDictionary)

        XCTAssertEqual(logLines.count, 1)
        for line in logLines {
            XCTAssertFalse(line.contains(text), "the log line carried the text: \(line)")
            XCTAssertFalse(line.contains("caf"), "the log line carried the text: \(line)")
        }
    }

    /// No tool reads or writes the Mac's pasteboard or the phone's clipboard:
    /// the general pasteboard's change count is the same after a `type_text`,
    /// and the call sent no `clip.set` and no `text` (the path that pastes
    /// through the phone's clipboard) ([MCP-110]).
    @MainActor
    func testTypeTextNeverTouchesThePasteboard() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let before = NSPasteboard.general.changeCount
        let (answer, _) = await fixture.call("type_text", ["window": Int(window.stream), "text": "t\u{E9}rmica"])
        XCTAssertEqual(NSPasteboard.general.changeCount, before, "type_text touched the Mac's pasteboard")
        XCTAssertEqual(answer["isError"] as? Bool, false, "type_text failed: \(answer)")
        XCTAssertEqual(fixture.sent("ui.type").count, 1, "type_text sent no ui.type: \(fixture.sentTypes())")
        XCTAssertTrue(fixture.sent("clip.set").isEmpty, "type_text sent a clip.set")
        XCTAssertTrue(fixture.sent("text").isEmpty, "type_text sent a text message")
    }

    /// [MCP-113] `type_text {window, text, ref}` presses the field first, then
    /// types into it: one `ui.press` with the ref's key, one `ui.type` with the
    /// text, and `did` carries the ref, the count and how it typed, never the
    /// text. `on.snapshot` is the tree the ref came from.
    @MainActor
    func testTypeTextWithRefPressesThenTypes_MCP113() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let id = Int(window.stream)
        let (tree, _) = await fixture.call("ui_tree", ["window": id])
        XCTAssertEqual(tree["isError"] as? Bool, false, "ui_tree failed: \(tree)")

        let text = "caf\u{E9}"
        let (answer, logLines) = await fixture.call("type_text", [
            "window": id, "text": text, "ref": "e9", "clear": true,
        ])
        XCTAssertEqual(answer["isError"] as? Bool, false, "type_text failed: \(answer)")
        let presses = fixture.sent("ui.press")
        XCTAssertEqual(presses.count, 1, "one ui.press: \(fixture.sentTypes())")
        XCTAssertEqual(presses.first?.int("k"), 9)
        let types = fixture.sent("ui.type")
        XCTAssertEqual(types.count, 1, "one ui.type: \(fixture.sentTypes())")
        XCTAssertEqual(types.first?.string("text"), text)
        XCTAssertTrue(fixture.sent("text").isEmpty, "type_text sent a text message")

        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        let did = try XCTUnwrap(structured["did"] as? [String: Any])
        XCTAssertEqual(did as NSDictionary, [
            "action": "type", "ref": "e9", "characters": 4, "clear": true, "submit": false,
            "entry": "replaced", "via": "set_text",
        ] as NSDictionary)
        let on = try XCTUnwrap(structured["on"] as? [String: Any])
        XCTAssertTrue(on["snapshot"] is Int, "on.snapshot is not the ref's tree: \(on)")
        for line in logLines {
            XCTAssertFalse(line.contains(text), "the log line carried the text: \(line)")
            XCTAssertFalse(line.contains("caf"), "the log line carried the text: \(line)")
        }
    }

    /// [MCP-113] A press the phone refuses types nothing: `stale_ref`,
    /// `off_screen` and `covered` each keep their code and send no `ui.type`.
    @MainActor
    func testTypeTextWithRefPressRefusalTypesNothing_MCP113() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        let (tree, _) = await fixture.call("ui_tree", ["window": id])
        XCTAssertEqual(tree["isError"] as? Bool, false, "ui_tree failed: \(tree)")
        for (phone, code) in [("gone", "stale_ref"), ("off_screen", "off_screen"),
                              ("covered", "covered")] {
            fixture.pressFailure = phone
            let (answer, _) = await fixture.call("type_text",
                                                 ["window": id, "text": "secret", "ref": "e9"])
            XCTAssertEqual(error(answer)?["code"] as? String, code, "\(phone): \(answer)")
            XCTAssertEqual(fixture.sent("ui.press").count, 1, phone)
            XCTAssertEqual(fixture.sent("ui.type").count, 0, "\(phone) typed something")
        }
    }

    /// [MCP-131] A refused ref answers with the screen as it is now, read once
    /// after the refusal, so the next call can act; the refs in it are the
    /// client's from then on. `observe: "none"` reads nothing.
    @MainActor
    func testARefusedRefCarriesTheScreen_MCP131() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        _ = await fixture.call("ui_tree", ["window": id])
        fixture.pressFailure = "gone"
        fixture.treeNodes = [["i": 0, "k": 12, "role": "Button", "text": "Next", "click": true,
                              "box": [0, 0, 100, 100], "at": [0.5, 0.5]]]
        let (answer, logLines) = await fixture.call("tap", ["window": id, "ref": "e9", "observe": "text"])
        let refusal = try XCTUnwrap(error(answer))
        XCTAssertEqual(refusal["code"] as? String, "stale_ref")
        XCTAssertEqual(refusal["text"] as? String, "Next [e12 Button]")
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") }, ["ui.press", "ui.tree"],
                       "one press, one read, no settle")
        for line in logLines { XCTAssertFalse(line.contains("Next"), "the log line carried the screen: \(line)") }

        let (blind, _) = await fixture.call("tap", ["window": id, "ref": "e9", "observe": "none"])
        XCTAssertNil(error(blind)?["text"])
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") }, ["ui.press"])

        fixture.treeFailure = "failed"
        let (unread, _) = await fixture.call("tap", ["window": id, "ref": "e9"])
        XCTAssertEqual(error(unread)?["code"] as? String, "stale_ref", "a failed read keeps the refusal")
        XCTAssertNil(error(unread)?["text"])
    }

    /// [MCP-133] A target is found in one read and pressed as its ref; no
    /// match and several press nothing, and no log line carries the words.
    @MainActor
    func testATargetIsPressedInOneCall_MCP133() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        func button(_ i: Int, _ text: String) -> [String: Any] {
            ["i": i, "k": 12 + i, "role": "Button", "text": text, "click": true,
             "box": [0, 100 * i, 100, 100 * i + 100], "at": [0.5, 0.5]]
        }
        fixture.treeNodes = [button(0, "Next"), button(1, "Skip"), button(2, "Skip")]
        let (answer, logLines) = await fixture.call("tap", ["window": id, "target": ["text": "next"],
                                                            "wait": "none", "observe": "none"])
        XCTAssertNil(error(answer))
        let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual((body["did"] as? [String: Any])?["ref"] as? String, "e12")
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") }, ["ui.tree", "ui.press"])
        for line in logLines { XCTAssertFalse(line.lowercased().contains("next"), line) }

        let (none, noneLog) = await fixture.call("tap", ["window": id, "target": ["text": "Buy"]])
        let missing = try XCTUnwrap(error(none))
        XCTAssertEqual(missing["code"] as? String, "not_found")
        XCTAssertEqual(missing["message"] as? String,
                       "Nothing on window \(id) matches \"Buy\", so nothing was pressed. Call ui_tree with find to look off screen, or screenshot with ocr: true if the screen has no labels.")
        for line in noneLog { XCTAssertFalse(line.contains("Buy"), line) }

        let (many, _) = await fixture.call("type_text", ["window": id, "text": "x", "target": ["text": "Skip"]])
        let several = try XCTUnwrap(error(many))
        XCTAssertEqual(several["code"] as? String, "ambiguous")
        XCTAssertEqual(several["matches"] as? NSArray,
                       [["ref": "e13", "label": "Skip"], ["ref": "e14", "label": "Skip"]] as NSArray)
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") }, ["ui.tree"],
                       "several matches press and type nothing")

        // The listed labels are what this agent was shown, so pressing one of
        // the refs carries its label for the phone to check (MCP-86).
        let (picked, _) = await fixture.call("tap", ["window": id, "ref": "e14", "wait": "none", "observe": "none"])
        XCTAssertNil(error(picked))
        XCTAssertEqual(fixture.sent("ui.press").map { $0.string("expect") }, ["Skip"])
    }

    private static func button(_ i: Int, _ text: String) -> [String: Any] {
        ["i": i, "k": 12 + i, "role": "Button", "text": text, "click": true,
         "box": [0, 100 * i, 100, 100 * i + 100], "at": [0.5, 0.5]]
    }

    /// [MCP-135] Steps run in order through their own tools, and the screen is
    /// read once, at the end.
    @MainActor
    func testStepsRunInOneCall_MCP135() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.treeNodes = [Self.button(0, "Next"), Self.button(1, "Skip")]
        let (answer, log) = await fixture.call("run_steps", ["window": id, "steps": [
            ["tool": "tap", "target": ["text": "Next"]], ["tool": "type_text", "text": "secret"],
        ]])
        XCTAssertNil(error(answer))
        let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(body["finished"] as? Int, 2)
        XCTAssertEqual(body["of"] as? Int, 2)
        XCTAssertNil(body["stopped"])
        let steps = try XCTUnwrap(body["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.map { $0["action"] as? String }, ["tap", "type"])
        XCTAssertEqual(steps.first?["ref"] as? String, "e12")
        XCTAssertTrue((body["text"] as? String)?.contains("Skip [e13 Button]") == true)
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") },
                       ["ui.tree", "ui.press", "ui.settle", "ui.type", "ui.settle", "ui.tree"])
        XCTAssertEqual(MCPCoreTests.schemaProblems(body, MCPOutputSchemas.schema(for: .runSteps)), [])
        XCTAssertEqual(log.count, 1, "one line per call")
        for line in log { XCTAssertFalse(line.contains("secret") || line.contains("Next"), line) }
    }

    /// [MCP-135] A step that fails ends the run: nothing after it is sent, and
    /// the answer says which step, why, and what the screen shows.
    @MainActor
    func testAFailedStepSendsNoLaterOne_MCP135() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.treeNodes = [Self.button(0, "Next")]
        let (answer, _) = await fixture.call("run_steps", ["window": id, "steps": [
            ["tool": "tap", "target": ["text": "Next"]], ["tool": "tap", "target": ["text": "Pay"]],
            ["tool": "type_text", "text": "x"],
        ]])
        let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(body["finished"] as? Int, 1)
        let stopped = try XCTUnwrap(body["stopped"] as? [String: Any])
        XCTAssertEqual(stopped["step"] as? Int, 2)
        XCTAssertEqual(stopped["reason"] as? String, "failed")
        XCTAssertEqual((stopped["error"] as? [String: Any])?["code"] as? String, "not_found")
        XCTAssertNotNil(body["text"])
        XCTAssertEqual(fixture.sent("ui.press").count, 1)
        XCTAssertTrue(fixture.sent("ui.type").isEmpty)
    }

    /// [MCP-135] A cancel between or during steps sends none after it.
    @MainActor
    func testACancelledRunSendsNoLaterStep_MCP135() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.treeNodes = [Self.button(0, "Next")]
        fixture.hold("ui.settle")
        fixture.clearSent()
        let host = MCPToolHost(controller: fixture.controller)
        let steps: [MCPCall] = [.tapTarget(window: id, target: .text("Next"), observe: .none),
                                .typeText(window: id, text: "x", observe: .none)]
        let run = Task { await host.perform(.runSteps(window: id, steps: steps), client: MCPClientID(1), id: MCPCallID(7)) }
        let settling = await fixture.wait { !fixture.sent("ui.settle").isEmpty }
        XCTAssertTrue(settling)
        fixture.controller.windowActs.cancel(MCPCallID(7))
        fixture.release("ui.settle")
        _ = await run.value
        XCTAssertTrue(fixture.sent("ui.type").isEmpty, "a cancelled call types nothing")
    }

    /// [MCP-136] `changes` compares with the last screen this connection was
    /// given; another connection, or none before, gets the text.
    @MainActor
    func testChangesAreAgainstTheLastScreenGiven_MCP136() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        let rows = ["Next", "Skip", "Another long row that stays"]
        fixture.treeNodes = rows.enumerated().map { Self.button($0, $1) }
        func key(_ client: Int) async throws -> [String: Any] {
            let (answer, _) = await fixture.call("press_key", ["window": id, "key": "down", "observe": "changes"],
                                                 client: MCPClientID(client))
            return try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
        }
        let first = try await key(1)
        XCTAssertNotNil(first["text"], "nothing to compare with yet")
        XCTAssertNil(first["changes"])
        fixture.treeNodes[1] = Self.button(1, "Continue")
        let second = try await key(1)
        XCTAssertNil(second["text"])
        XCTAssertEqual(second["changes"] as? String, "~ Continue [e13 Button]")
        XCTAssertEqual(second["since"] as? Int, first["snapshot"] as? Int)
        XCTAssertEqual(MCPCoreTests.schemaProblems(second, MCPOutputSchemas.schema(for: .pressKey)), [])
        let third = try await key(1)
        XCTAssertEqual(third["changes"] as? String, "")
        let other = try await key(2)
        XCTAssertNotNil(other["text"], "another connection was given no screen")
        // A `find` shows part of a screen: it is not what the next one is compared with.
        _ = await fixture.call("ui_tree", ["window": id, "find": "Next"])
        let afterFind = try await key(1)
        XCTAssertEqual(afterFind["changes"] as? String, "")
    }

    /// [MCP-132] A tap that changed nothing says so; one that changed the
    /// screen, or had no read before it, says nothing.
    @MainActor
    func testATapThatChangedNothingSaysSo_MCP132() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        func node(_ text: String) -> [[String: Any]] {
            [["i": 0, "k": 12, "role": "Button", "text": text, "click": true,
              "box": [0, 0, 100, 100], "at": [0.5, 0.5]]]
        }
        func treeChanged(_ arguments: [String: Any]) async throws -> Bool? {
            let (answer, _) = await fixture.call("tap", ["window": id, "x": 0.5, "y": 0.5]
                .merging(arguments) { _, new in new })
            let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
            return body["treeChanged"] as? Bool
        }
        fixture.treeNodes = node("Next")
        let first = try await treeChanged(["observe": "text"])
        XCTAssertNil(first, "nothing was read before the first tap")
        let same = try await treeChanged(["observe": "text"])
        XCTAssertEqual(same, false)
        let sameTree = try await treeChanged(["observe": "tree"])
        XCTAssertEqual(sameTree, false)
        let unwaited = try await treeChanged(["wait": "none"])
        XCTAssertNil(unwaited, "an unsettled screen may still change")
        let unread = try await treeChanged(["observe": "none"])
        XCTAssertNil(unread)
        fixture.treeNodes = node("Done")
        let changed = try await treeChanged([:])
        XCTAssertNil(changed)
    }

    /// [MCP-134] `did.field` says whether the field reads what was typed, and
    /// `did` still never carries the text.
    @MainActor
    func testTypeTextReadsTheFieldBack_MCP134() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        func field(_ text: String, _ extra: [String: Any] = [:]) async throws -> String? {
            let (answer, _) = await fixture.call("type_text", ["window": id, "text": text]
                .merging(extra) { _, new in new })
            let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
            let did = try XCTUnwrap(body["did"] as? [String: Any])
            XCTAssertFalse(MCPJSON.string(did).contains(text), "did carried the text")
            return did["field"] as? String
        }
        fixture.treeNodes = [["i": 0, "k": 9, "role": "EditText", "text": "(11) 98", "edit": true, "focus": true,
                              "box": [0, 0, 100, 100], "at": [0.5, 0.5]]]
        let matches = try await field("98")
        XCTAssertEqual(matches, "matches", "inserted text is in the field")
        let differs = try await field("1198", ["clear": true])
        XCTAssertEqual(differs, "differs", "the app formatted it")
        let submitted = try await field("98", ["submit": true])
        XCTAssertNil(submitted)
        let unread = try await field("98", ["observe": "none"])
        XCTAssertNil(unread)
    }

    /// [MCP-134] What cannot be read back is not guessed at.
    func testAFieldThatCannotBeReadBackSaysNothing_MCP134() {
        func nodes(_ extra: [String: Any]) -> [UITree.Node] {
            [UITree.Node.parse(["i": 0, "ref": "e1", "role": "EditText", "edit": true, "focus": true]
                .merging(extra) { _, new in new })].compactMap { $0 }
        }
        let long = String(repeating: "a", count: 200)
        XCTAssertEqual(MCPTypedField.read(typed: "milk ", clear: true, in: nodes(["text": "milk"])), .matches)
        XCTAssertNil(MCPTypedField.read(typed: "milk", clear: true, in: nodes(["text": "milk", "pwd": true])))
        XCTAssertNil(MCPTypedField.read(typed: "milk", clear: true, in: nodes(["hint": true, "hintText": "Item"])))
        XCTAssertNil(MCPTypedField.read(typed: "milk", clear: true, in: nodes(["text": "milk", "focus": false])))
        XCTAssertNil(MCPTypedField.read(typed: "milk", clear: true, in: nodes(["text": long])))
        XCTAssertNil(MCPTypedField.read(typed: long, clear: true, in: nodes(["text": "a"])))
        XCTAssertNil(MCPTypedField.read(typed: "  ", clear: true, in: nodes(["text": "a"])))
        XCTAssertNil(MCPTypedField.read(typed: "milk", clear: true, in: []))
    }

    // MARK: send_link into an open window (MCP-114)

    /// [MCP-114] `send_link {url, window}` sends one `link.navigate` for that
    /// window's stream with the checked URL, opens no window (no `link.open`,
    /// no `window.open`, the same open streams), then settles and reads, and
    /// answers the opened-window shape with `opened: "navigated"`. The log
    /// line names the window, never the URL (MCP-14).
    @MainActor
    func testSendLinkWithAWindowNavigatesIt_MCP114() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let id = Int(window.stream)
        let streams = fixture.controller.windows.openStreams
        let url = "https://secret.example.com/item?id=42"
        let (answer, logLines) = await fixture.call("send_link", ["url": " \(url) ", "window": id])

        XCTAssertEqual(answer["isError"] as? Bool, false, "send_link failed: \(answer)")
        let navigations = fixture.sent("link.navigate")
        XCTAssertEqual(navigations.count, 1, "one link.navigate: \(fixture.sentTypes())")
        let sent = try XCTUnwrap(navigations.first)
        XCTAssertEqual(sent.int("stream"), id)
        XCTAssertNotNil(sent.int("seq"))
        XCTAssertEqual(sent.string("url"), url, "the trimmed, checked URL")
        XCTAssertTrue(fixture.sent("link.open").isEmpty, "send_link with window opened a new window")
        XCTAssertTrue(fixture.sent("window.open").isEmpty, "send_link with window opened a new window")
        XCTAssertEqual(fixture.controller.windows.openStreams, streams, "no window was added")
        XCTAssertEqual(fixture.sentTypes().filter { $0.hasPrefix("ui.") }, ["ui.settle", "ui.tree"],
                       "the navigation settles, then reads")

        let body = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(body["window"] as? Int, id)
        XCTAssertEqual(body["opened"] as? String, "navigated")
        XCTAssertEqual(body["kind"] as? String, "link")
        XCTAssertEqual(body["package"] as? String, "com.android.settings")
        XCTAssertEqual((body["settle"] as? [String: Any])?["state"] as? String, "settled")
        XCTAssertNotNil(body["text"], "the screen after it, as text by default")
        XCTAssertEqual(body["state"] as? String, "live")
        // Every key the answer carries is one send_link's outputSchema names (MCP-5).
        let declared = MCPOutputSchemas.schema(for: .sendLink)["properties"] as? [String: Any] ?? [:]
        XCTAssertEqual(Set(body.keys).subtracting(declared.keys), [])

        XCTAssertEqual(logLines.count, 1)
        for line in logLines {
            XCTAssertFalse(line.contains("secret"), "the log line carried the URL: \(line)")
            XCTAssertTrue(line.contains("\(id)"), "the log line names the window: \(line)")
        }
    }

    /// [MCP-114] The refusals: a URL LinkPolicy refuses fails `bad_url` and
    /// sends nothing; an unknown window fails `no_window`; the phone's
    /// `launch_failed` fails `failed` naming the window; its `bad_url`
    /// keeps `bad_url`. None of them opens a window.
    @MainActor
    func testSendLinkWithAWindowRefusals_MCP114() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        let streams = fixture.controller.windows.openStreams

        var (answer, _) = await fixture.call("send_link", ["url": "javascript:alert(1)", "window": id])
        XCTAssertEqual(error(answer)?["code"] as? String, "bad_url", "\(answer)")
        XCTAssertTrue(fixture.sent("link.navigate").isEmpty, "a refused URL reached the phone")

        (answer, _) = await fixture.call("send_link", ["url": "https://example.com", "window": id + 50])
        XCTAssertEqual(error(answer)?["code"] as? String, "no_window", "\(answer)")
        XCTAssertTrue(fixture.sent("link.navigate").isEmpty, "an unknown window reached the phone")

        fixture.navigateFailure = "launch_failed"
        (answer, _) = await fixture.call("send_link", ["url": "geo:0,0?q=Lisbon", "window": id])
        let failed = try XCTUnwrap(error(answer), "\(answer)")
        XCTAssertEqual(failed["code"] as? String, "failed")
        XCTAssertEqual(failed["window"] as? Int, id)
        XCTAssertTrue((failed["message"] as? String ?? "").contains("window \(id)"), "\(failed)")
        XCTAssertEqual(fixture.sent("link.navigate").count, 1)
        XCTAssertTrue(fixture.sent("ui.settle").isEmpty, "a refused navigation settled")

        fixture.navigateFailure = "bad_url"
        (answer, _) = await fixture.call("send_link", ["url": "https://example.com", "window": id])
        XCTAssertEqual(error(answer)?["code"] as? String, "bad_url", "\(answer)")

        XCTAssertEqual(fixture.controller.windows.openStreams, streams, "a refusal opened a window")
        XCTAssertTrue(fixture.sent("link.open").isEmpty)
    }

    /// [MCP-114] [MCP-85] A window still opening takes no navigation:
    /// `not_ready` with its state, and nothing is sent.
    @MainActor
    func testSendLinkIntoAWindowStillOpeningIsNotReady_MCP114() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let opening = fixture.controller.windows.openOrRaise(pkg: "com.example.reader")!
        XCTAssertEqual(opening.mcpLifecycle, .opening)
        let (answer, _) = await fixture.call("send_link", ["url": "https://example.com",
                                                           "window": Int(opening.stream)])
        XCTAssertEqual(error(answer)?["code"] as? String, "not_ready", "\(answer)")
        XCTAssertEqual(error(answer)?["state"] as? String, "opening", "\(answer)")
        XCTAssertTrue(fixture.sent("link.navigate").isEmpty)
    }

    // MARK: swipe pages, toRef and until (MCP-118)

    private static let listRows: [[String: Any]] = [
        ["i": 0, "k": 5, "role": "RecyclerView", "scroll": true, "box": [0, 200, 1080, 2000], "at": [0.5, 0.47]],
        ["i": 1, "p": 0, "k": 6, "role": "TextView", "text": "Target row", "id": "target",
         "box": [0, 200, 1080, 400], "at": [0.5, 0.13]],
    ]

    /// [MCP-118] `toRef` sends one `ui.scroll` `show` with the ref's key and
    /// no TOUCH; `did` names the ref and `moved`.
    @MainActor
    func testSwipeToRefSendsShow_MCP118() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        fixture.treeNodes = Self.listRows
        let window = try await fixture.liveWindow()
        _ = await fixture.call("ui_tree", ["window": Int(window.stream)])
        let touchesBefore = fixture.touches
        let (answer, _) = await fixture.call("swipe", ["window": Int(window.stream), "toRef": "e6"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "swipe toRef failed: \(answer)")
        let scrolls = fixture.sent("ui.scroll")
        XCTAssertEqual(scrolls.count, 1, "\(fixture.sentTypes())")
        XCTAssertEqual(scrolls.first?.int("k"), 6)
        XCTAssertEqual(scrolls.first?.string("action"), "show")
        XCTAssertEqual(fixture.touches, touchesBefore, "toRef sent a TOUCH")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["did"] as? NSDictionary,
                       ["action": "swipe", "toRef": "e6", "moved": true] as NSDictionary)
        XCTAssertNil(structured["until"], "no until, no loop fields")
        XCTAssertNil(structured["steps"])
    }

    /// [MCP-118] A page: up is `forward`, right is `backward`; a key the
    /// phone does not know is `stale_ref` and scrolls nothing.
    @MainActor
    func testSwipePageSendsForwardForUp_MCP118() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        fixture.treeNodes = Self.listRows
        let window = try await fixture.liveWindow()
        _ = await fixture.call("ui_tree", ["window": Int(window.stream)])
        let quick: [String: Any] = ["window": Int(window.stream), "ref": "e5", "mode": "page",
                                    "wait": "none", "observe": "none"]
        for (direction, action) in [("up", "forward"), ("left", "forward"), ("down", "backward"), ("right", "backward")] {
            var arguments = quick
            arguments["direction"] = direction
            let (answer, _) = await fixture.call("swipe", arguments)
            XCTAssertEqual(answer["isError"] as? Bool, false, "\(direction): \(answer)")
            XCTAssertEqual(fixture.sent("ui.scroll").map { $0.string("action") }, [action], direction)
            let did = (answer["structuredContent"] as? [String: Any])?["did"] as? NSDictionary
            XCTAssertEqual(did, ["action": "swipe", "mode": "page", "direction": direction, "ref": "e5",
                                 "moved": true] as NSDictionary, direction)
        }
        var gone = quick
        gone["direction"] = "up"
        gone["ref"] = "e77"
        let (answer, _) = await fixture.call("swipe", gone)
        XCTAssertEqual(answer["isError"] as? Bool, true)
        let text = ((answer["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("stale_ref"), text)
    }

    /// [MCP-118] `until` runs its steps inside one call: met at once when the
    /// read shows the row, `limit` after `maxSteps` gestures otherwise.
    @MainActor
    func testSwipeUntilRunsInOneTurn_MCP118() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        fixture.treeNodes = Self.listRows
        let window = try await fixture.liveWindow()
        _ = await fixture.call("ui_tree", ["window": Int(window.stream)])
        var (answer, _) = await fixture.call("swipe", [
            "window": Int(window.stream), "direction": "up", "ref": "e5", "mode": "page",
            "until": ["text": "target ROW"], "observe": "none",
        ])
        var structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
        XCTAssertEqual(structured["until"] as? String, "met")
        XCTAssertEqual(structured["steps"] as? Int, 1)
        XCTAssertEqual(structured["match"] as? NSDictionary,
                       ["ref": "e6", "text": "Target row", "id": "target"] as NSDictionary)
        XCTAssertNil(structured["tree"], "observe none shows no tree, though the loop read one")
        XCTAssertEqual(fixture.sent("ui.scroll").count, 1)

        (answer, _) = await fixture.call("swipe", [
            "window": Int(window.stream), "x1": 0.5, "y1": 0.8, "x2": 0.5, "y2": 0.2, "ms": 50,
            "until": ["id": "nowhere"], "maxSteps": 2, "wait": "none",
        ])
        structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any], "\(answer)")
        XCTAssertEqual(structured["until"] as? String, "limit")
        XCTAssertEqual(structured["steps"] as? Int, 2)
        XCTAssertNil(structured["match"])
        XCTAssertEqual(fixture.sent("ui.tree").count, 2, "one read per step: \(fixture.sentTypes())")
        XCTAssertNotNil(structured["text"], "observe text (the default) shows the last read")
    }

    // MARK: press_key and close_window (plan T2)

    /// [MCP-94] home and recents act only in the Phone Mirror (WIN-47): in an
    /// app window they send nothing and `did` says so.
    @MainActor
    func testHomeInAnAppWindowIsIgnored() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        XCTAssertFalse(window is PhoneWindowController)
        for key in ["home", "recents"] {
            let (answer, _) = await fixture.call("press_key", ["window": Int(window.stream), "key": key])
            XCTAssertEqual(answer["isError"] as? Bool, false, "press_key \(key) failed: \(answer)")
            XCTAssertTrue(fixture.sent("nav").isEmpty, "press_key \(key) sent a nav: \(fixture.sentTypes())")
            let did = try XCTUnwrap((answer["structuredContent"] as? [String: Any])?["did"] as? [String: Any])
            XCTAssertEqual(did as NSDictionary,
                           ["action": "key", "key": key, "ignored": true] as NSDictionary)
        }
        // back is the app's own navigation: it goes.
        let (back, _) = await fixture.call("press_key", ["window": Int(window.stream), "key": "back"])
        XCTAssertEqual(back["isError"] as? Bool, false, "press_key back failed: \(back)")
        XCTAssertEqual(fixture.sent("nav").first?.string("action"), "back")
    }

    /// [MCP-54] A window the person opened closes only with `force: true`; an
    /// agent's window closes without it.
    @MainActor
    func testClosingThePersonsWindowNeedsForce() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let person = try await fixture.liveWindow()
        let windows = fixture.controller.windows
        let mine = windows.opening(by: .client(MCPClientID(1))) { windows.openOrRaise(pkg: "com.android.chrome")! }
        let theirs = windows.opening(by: .client(MCPClientID(2))) { windows.openOrRaise(pkg: "com.android.vending")! }
        let id = Int(person.stream)

        let (refused, _) = await fixture.call("close_window", ["window": id])
        XCTAssertEqual(refused["isError"] as? Bool, true, "closed the person's window: \(refused)")
        let text = ((refused["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let error = (try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["error"]
            as? [String: Any]
        XCTAssertEqual(error?["code"] as? String, "failed")
        XCTAssertEqual(error?["message"] as? String,
                       "Window \(id) was opened by the person. Pass force: true to close it anyway.")
        XCTAssertTrue(fixture.sent("window.close").isEmpty, "a refused close sent window.close")
        XCTAssertNotNil(windows.controller(for: person.stream), "a refused close closed the window")

        let (forced, _) = await fixture.call("close_window", ["window": id, "force": true])
        XCTAssertEqual(forced["isError"] as? Bool, false, "force did not close: \(forced)")
        XCTAssertNil(windows.controller(for: person.stream), "force: true left the window open")

        for window in [mine, theirs] {
            let (closed, _) = await fixture.call("close_window", ["window": Int(window.stream)])
            XCTAssertEqual(closed["isError"] as? Bool, false, "an agent's window needed force: \(closed)")
            XCTAssertNil(windows.controller(for: window.stream), "an agent's window stayed open")
        }
    }
    // MARK: Review follow-ups (#262)

    /// The `{"error": {...}}` object of a failed tool call.
    private func error(_ result: [String: Any]) -> [String: Any]? {
        guard result["isError"] as? Bool == true,
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return object["error"] as? [String: Any]
    }

    /// [MCP-20] [MCP-21] A `ui_tree` whose window closes while the phone reads
    /// it answers `state: "closed"` and the frame the window last had; the
    /// window is the one the call named, looked up before the read.
    @MainActor
    func testATreeWhoseWindowClosedDuringTheCallSaysClosed_MCP20() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let stream = window.stream
        fixture.hold("ui.tree")
        let call = Task { await fixture.call("ui_tree", ["window": Int(stream)]) }
        let asked = await fixture.wait { !fixture.sent("ui.tree").isEmpty }
        XCTAssertTrue(asked, "no ui.tree went out: \(fixture.sentTypes())")
        fixture.phoneSends(["t": "window.closed", "stream": Int(stream), "reason": "app_exited"])
        let gone = await fixture.wait { fixture.controller.windows.controller(for: stream) == nil }
        XCTAssertTrue(gone, "the window never closed")
        fixture.release("ui.tree")
        let (answer, _) = await call.value

        XCTAssertEqual(answer["isError"] as? Bool, false, "ui_tree failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["state"] as? String, "closed")
        let frame = try XCTUnwrap(structured["frame"] as? [String: Any], "no frame: \(structured)")
        XCTAssertNotNil(frame["seq"] as? Int)
    }

    /// [MCP-116] A `root` the fresh read does not name is `stale_ref`: the
    /// sentence names the ref, the window and the snapshot, and nothing is
    /// pressed.
    @MainActor
    func testARootTheReadDoesNotNameIsStale_MCP116() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        fixture.treeNodes = [
            ["i": 0, "k": 2, "role": "Button", "text": "Continue", "click": true,
             "box": [100, 1400, 980, 1600], "at": [0.5, 0.64]],
        ]
        let id = Int(window.stream)
        let (answer, _) = await fixture.call("ui_tree", ["window": id, "root": "e99"])
        XCTAssertEqual(answer["isError"] as? Bool, true, "\(answer)")
        let failure = try XCTUnwrap(error(answer))
        XCTAssertEqual(failure["code"] as? String, "stale_ref")
        let snapshot = try XCTUnwrap(fixture.controller.uiTreeLatestSnapshot(stream: window.stream))
        XCTAssertEqual(failure["snapshot"] as? Int, snapshot)
        XCTAssertEqual(failure["message"] as? String,
                       "e99 is not in window \(id)'s latest tree (snapshot \(snapshot)): root must name a row from this read. Call ui_tree and use a ref from it.")
        XCTAssertEqual(fixture.touches, 0, "a refused root pressed something")
    }

    /// [MCP-61] An offline phone fails `screenshot` with `phone_offline` before
    /// its ref is judged: a ref the window's tree never named is not `stale_ref`.
    @MainActor
    func testAnOfflinePhoneWinsOverAStaleRef_MCP61() async throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        controller.remembered.remember(PhoneRef(id: "mcp-shot-1", name: "Pixel 9", model: "Pixel 9"))
        let window = controller.windows.openOrRaise(pkg: "com.android.settings")!
        window.noteFirstFrame()
        XCTAssertFalse(controller.link.isOnline)
        let host = MCPToolHost(controller: controller)
        let shot = await host.perform(.screenshot(window: Int(window.stream), ref: "e5"), client: MCPClientID(1))
        XCTAssertEqual(code(shot), .phoneOffline)
    }

    /// [MCP-84] Two agents on one window: the second call waits for the
    /// first's turn, and neither answer names the other in `alsoActed`, since
    /// every agent input is sent by the call that holds the window's turn.
    @MainActor
    func testTwoAgentsOnOneWindowNeverReportEachOther_MCP84() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let id = Int(window.stream)
        fixture.hold("ui.type")
        let first = Task {
            await fixture.call("type_text", ["window": id, "text": "one", "observe": "none"],
                               client: MCPClientID(1))
        }
        let typed = await fixture.wait { fixture.sent("ui.type").count == 1 }
        XCTAssertTrue(typed, "the first call sent no ui.type: \(fixture.sentTypes())")
        let second = Task {
            await fixture.call("type_text", ["window": id, "text": "two", "observe": "none"],
                               client: MCPClientID(2), clearSent: false)
        }
        let tapped = Task {
            await fixture.call("tap", ["window": id, "x": 0.5, "y": 0.5, "observe": "none"],
                               client: MCPClientID(3), clearSent: false)
        }
        try await Task.sleep(for: .milliseconds(200))  // real-time: give the queued calls time to (wrongly) go out
        XCTAssertEqual(fixture.sent("ui.type").count, 1, "a second call typed during the first's turn")
        fixture.release("ui.type")
        let answers = [await first.value.0, await second.value.0, await tapped.value.0]
        XCTAssertEqual(fixture.sent("ui.type").count, 2)
        for answer in answers {
            XCTAssertEqual(answer["isError"] as? Bool, false, "\(answer)")
            let structured = answer["structuredContent"] as? [String: Any] ?? [:]
            XCTAssertNil(structured["alsoActed"], "an agent was reported: \(structured)")
        }
    }

    /// [MCP-52] [MCP-53] A live window the phone forgot (`no_stream`) closes
    /// with a close record, `phone_closed` by `phone`, and leaves the ledger's
    /// open windows.
    @MainActor
    func testAWindowThePhoneForgotKeepsItsClose_MCP52() throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        let window = controller.windows.openOrRaise(pkg: "com.android.settings")!
        window.noteFirstFrame()
        let stream = window.stream
        controller.windows.handle(.phoneError(code: "no_stream", message: nil, stream: stream))
        XCTAssertNil(controller.windows.controller(for: stream), "the forgotten window stayed open")

        let now = ProcessInfo.processInfo.systemUptime
        let ledger = controller.windows.ledger
        XCTAssertNil(ledger.row(stream, asker: MCPClientID(1), now: now), "its open entry stayed")
        let record = try XCTUnwrap(ledger.closeRecord(stream, asker: MCPClientID(1), now: now), "no close record")
        XCTAssertEqual(record.reason, "phone_closed")
        XCTAssertEqual(record.closedBy, "phone")
        let closed = MCPToolHost(controller: controller, client: MCPClientID(1)).noWindow(Int(stream))
        XCTAssertEqual((closed.extra["closed"] as? [String: Any])?["reason"] as? String, "phone_closed")
    }

    /// [MCP-52] [MCP-53] A handoff the phone refused (`nothing_to_continue`)
    /// closes with a close record, `open_failed` by `phone`, and leaves the
    /// ledger's open windows.
    @MainActor
    func testARefusedHandoffKeepsItsClose_MCP52() throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        let stream = controller.windows.openHandoffWindow().stream
        controller.windows.closeFailedHandoff(stream: stream)
        XCTAssertNil(controller.windows.controller(for: stream), "the refused handoff stayed open")

        let now = ProcessInfo.processInfo.systemUptime
        let ledger = controller.windows.ledger
        XCTAssertNil(ledger.row(stream, asker: MCPClientID(1), now: now), "its open entry stayed")
        let record = try XCTUnwrap(ledger.closeRecord(stream, asker: MCPClientID(1), now: now), "no close record")
        XCTAssertEqual(record.reason, "open_failed")
        XCTAssertEqual(record.closedBy, "phone")
        let rows = MCPToolHost(controller: controller, client: MCPClientID(1)).listWindows()["recentlyClosed"]
            as? [[String: Any]] ?? []
        XCTAssertEqual(rows.first?["id"] as? Int, Int(stream))
    }

    /// [MCP-52] A window dropped for a forgotten phone, a trust loss or a
    /// re-pairing keeps a close record: the person changed the phone
    /// (`phone_switched` by `person`) or the phone closed it (`phone_closed`
    /// by `phone`) (#194 item 1).
    @MainActor
    func testClosesWithNoRecordKeepTheirReason_MCP52() throws {
        let phone = PhoneRef(id: "phone-1", name: "Pixel 9", model: "Pixel 9")

        // A forgotten phone: the person changed which phone is used.
        do {
            let (controller, profile) = offlineController()
            defer { dispose(controller, profile) }
            controller.remembered.remember(phone)
            let stream = controller.windows.openOrRaise(pkg: "com.android.settings")!.stream
            let remembered = try XCTUnwrap(controller.remembered.phone(id: phone.id))
            controller.forget(remembered)
            XCTAssertNil(controller.windows.controller(for: stream), "the forgotten phone's window stayed open")
            let record = try XCTUnwrap(controller.windows.ledger.closeRecord(
                stream, asker: MCPClientID(1), now: ProcessInfo.processInfo.systemUptime), "no close record")
            XCTAssertEqual(record.reason, "phone_switched")
            XCTAssertEqual(record.closedBy, "person")
        }

        // A trust loss: the phone closed it, not the person.
        do {
            let (controller, profile) = offlineController()
            defer { dispose(controller, profile) }
            controller.remembered.remember(phone)
            let stream = controller.windows.openOrRaise(pkg: "com.android.settings")!.stream
            var machine = LinkMachine(link: .online(phone))
            machine.handle(.restoreTrustLost(phone, .told), at: Date())
            controller.machine = machine
            controller.apply(PhoneBookEventResult(affectsCurrent: true))
            XCTAssertNil(controller.windows.controller(for: stream), "the trust-lost phone's window stayed open")
            let record = try XCTUnwrap(controller.windows.ledger.closeRecord(
                stream, asker: MCPClientID(1), now: ProcessInfo.processInfo.systemUptime), "no close record")
            XCTAssertEqual(record.reason, "phone_closed")
            XCTAssertEqual(record.closedBy, "phone")
        }
    }

    /// [MCP-53] A window that closes while `screenshot` waits answers the
    /// ledger's close record, like `tap` does, never a bare `no_window`
    /// (#194 item 2).
    @MainActor
    func testAScreenshotOfAWindowThatClosedKeepsItsClose_MCP53() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        window.noteFirstFrame()
        // A real H.264 parameter set: the snapshot decoder is armed and the
        // call asks the phone for a keyframe, so it really waits.
        let sets: [UInt8] = [0, 0, 0, 1, 0x27, 0x64, 0x00, 0x0D, 0xAC, 0x56, 0x50, 0x50, 0x7E, 0x40,
                             0, 0, 0, 1, 0x28, 0xEE, 0x3C, 0xB0]
        window.videoView.configure(VideoConfig(width: 590, height: 1280, parameterSets: sets),
                                  picture: .full(width: 590, height: 1280))
        let host = MCPToolHost(controller: fixture.controller, client: MCPClientID(1))
        let call = Task { () -> MCPToolError? in
            do {
                _ = try await host.screenshot(Int(window.stream), ref: nil, wait: .none)
                return nil
            } catch let error as MCPToolError {
                return error
            } catch {
                return MCPToolError.failed("unexpected")
            }
        }
        let asked = await fixture.wait { !fixture.sent("window.keyframe").isEmpty }
        XCTAssertTrue(asked, "the screenshot asked for no keyframe: \(fixture.sentTypes())")
        window.window?.close()
        let failure = await call.value
        let error = try XCTUnwrap(failure, "a closed window answered a screenshot")
        XCTAssertEqual(error.code, .noWindow)
        let closed = try XCTUnwrap(error.extra["closed"] as? [String: Any], "no close record: \(error.extra)")
        XCTAssertEqual(closed["reason"] as? String, "closed")
        XCTAssertEqual(closed["closedBy"] as? String, "person")
        XCTAssertTrue(closed["closedAgoMs"] is Int)
    }

    /// [MCP-50] Every `list_windows` row carries `label` (the app's own label,
    /// null for the Phone Mirror and an app not yet named) and `title` (the
    /// phone's task title, null before one arrives) (#194 item 3).
    @MainActor
    func testListWindowsRowsCarryLabelAndTitle_MCP50() throws {
        let (controller, profile) = offlineController()
        defer { dispose(controller, profile) }
        controller.windows.appsByPkg = [
            "com.android.settings": AppInfo(json: ["pkg": "com.android.settings", "label": "Settings"])!,
        ]
        let window = controller.windows.openOrRaise(pkg: "com.android.settings")!
        window.noteFirstFrame()
        let host = MCPToolHost(controller: controller, client: MCPClientID(1))

        func row(_ id: UInt32) -> [String: Any]? {
            (host.listWindows()["windows"] as? [[String: Any]] ?? []).first { $0["id"] as? Int == Int(id) }
        }
        let app = try XCTUnwrap(row(window.stream))
        XCTAssertEqual(app["label"] as? String, "Settings", "the app's label")
        XCTAssertTrue(app["title"] is NSNull, "no task title has arrived: \(app)")

        controller.windows.setTaskLabel("Network & internet", stream: window.stream)
        XCTAssertEqual(row(window.stream)?["title"] as? String, "Network & internet")

        let mirror = controller.windows.openPhoneWindow()
        let mirrorRow = try XCTUnwrap(row(mirror.stream))
        XCTAssertEqual(mirrorRow["kind"] as? String, "mirror")
        XCTAssertTrue(mirrorRow["package"] is NSNull)
        XCTAssertTrue(mirrorRow["label"] is NSNull, "the Phone Mirror has no app label: \(mirrorRow)")
        XCTAssertTrue(mirrorRow["title"] is NSNull)

        // The schema says both, as nullable strings.
        let schema = MCPOutputSchemas.schema(for: .listWindows)
        let items = ((schema["properties"] as? [String: Any])?["windows"] as? [String: Any])?["items"]
            as? [String: Any]
        let properties = items?["properties"] as? [String: Any] ?? [:]
        for key in ["label", "title"] {
            let type = (properties[key] as? [String: Any])?["type"] as? [String]
            XCTAssertEqual(type, ["string", "null"], "\(key): \(String(describing: properties[key]))")
        }
    }

    private static let settingsMulti: [String: Any] = ["pkg": "com.android.settings", "label": "Settings",
                                                       "multi": true]
    private static let clockOne: [String: Any] = ["pkg": "com.android.deskclock", "label": "Clock",
                                                  "multi": false]

    /// [MCP-41] With two windows of one app, `open_app` raises the front one
    /// and answers that window, not the newest.
    @MainActor
    func testOpenAppAnswersTheWindowItRaised_MCP41() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let front = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti])
        let windows = fixture.controller.windows
        let newer = try XCTUnwrap(windows.openAdditional(pkg: "com.android.settings"), "no second window")
        newer.noteFirstFrame()
        XCTAssertGreaterThan(newer.stream, front.stream)
        windows.noteFront(front.stream)
        XCTAssertEqual(windows.appWindows(pkg: "com.android.settings").first?.stream, front.stream)

        let (answer, _) = await fixture.call("open_app", ["app": "Settings", "wait": "none", "observe": "none"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "open_app failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["window"] as? Int, Int(front.stream), "answered a window it did not raise")
        XCTAssertEqual(structured["opened"] as? String, "raised")
        XCTAssertEqual(windows.appWindows(pkg: "com.android.settings").first?.stream, front.stream)
    }

    // MARK: list_apps and open_app refresh on demand (MCP-33, MCP-40)

    /// [MCP-33] A phone online answers `list_apps` with its list as it is now,
    /// not as it was when the session came up: an app installed since (a store
    /// install, a sideload, `adb install`, never a Mac drag-and-drop) is found,
    /// because the call asks the phone once more and waits for that answer.
    @MainActor
    func testListAppsRefreshesFromTheOnlinePhone_MCP33() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let settings: [String: Any] = ["pkg": "com.android.settings", "label": "Settings"]
        await fixture.sendApps([settings])
        fixture.phoneApps = [settings, ["pkg": "com.example.newapp", "label": "New App"]]

        let (answer, _) = await fixture.call("list_apps", [:])
        XCTAssertEqual(answer["isError"] as? Bool, false, "list_apps failed: \(answer)")
        let lists = fixture.sent("apps.list")
        XCTAssertEqual(lists.count, 1, "list_apps sent \(lists.count) apps.list: \(fixture.sentTypes())")
        let labels = ((answer["structuredContent"] as? [String: Any])?["apps"] as? [[String: String]] ?? [])
            .compactMap { $0["label"] }
        XCTAssertEqual(labels, ["New App", "Settings"], "the list is the one the phone just answered: \(labels)")

        // A phone offline is never asked: the cached list answers as it did.
        fixture.server.stop()
        let offline = await fixture.wait { !fixture.controller.link.isOnline }
        XCTAssertTrue(offline, "the link did not drop")
        let before = fixture.sent("apps.list").count
        let cached = await fixture.call("list_apps", [:], clearSent: false)
        XCTAssertEqual(cached.0["isError"] as? Bool, false, "the cached list must still answer: \(cached.0)")
        XCTAssertEqual(fixture.sent("apps.list").count, before,
                       "an offline phone was asked: \(fixture.sentTypes())")
    }

    /// [MCP-33] A phone that never answers the refresh costs a call 5 s, never
    /// more, and two calls that arrive together share one `apps.list`: the
    /// bound is per caller, and one caller's expiry never resumes another's.
    @MainActor
    func testListAppsSharesOneRefreshAndAnswersTheCacheWhenThePhoneIsSilent_MCP33() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let settings: [String: Any] = ["pkg": "com.android.settings", "label": "Settings"]
        await fixture.sendApps([settings])
        fixture.hold("apps.list")

        let started = ContinuousClock.now
        let before = fixture.sent("apps.list").count
        let first = Task { await fixture.call("list_apps", [:], client: MCPClientID(1), clearSent: false) }
        let second = Task { await fixture.call("list_apps", [:], client: MCPClientID(2), clearSent: false) }
        let (a, _) = await first.value
        let (b, _) = await second.value
        let waited = ContinuousClock.now - started
        XCTAssertEqual(fixture.sent("apps.list").count - before, 1,
                       "two calls sent \(fixture.sent("apps.list").count - before) apps.list: \(fixture.sentTypes())")
        for answer in [a, b] {
            XCTAssertEqual(answer["isError"] as? Bool, false, "a silent phone failed the call: \(answer)")
            let labels = ((answer["structuredContent"] as? [String: Any])?["apps"] as? [[String: String]] ?? [])
                .compactMap { $0["label"] }
            XCTAssertEqual(labels, ["Settings"], "the cached list answered: \(labels)")
        }
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(4800), "the call did not wait for the answer")
        XCTAssertLessThan(waited, .milliseconds(6500), "the call waited past its 5 s bound: \(waited)")

        // The phone finally answers: the next call's refresh resolves at once.
        fixture.release("apps.list")
        let (next, _) = await fixture.call("list_apps", [:])
        XCTAssertEqual(next["isError"] as? Bool, false, "\(next)")
    }

    /// [MCP-40] `open_app` on a cache hit spends no round trip; on a miss it
    /// asks the phone once and retries, so an app installed since the session
    /// came up opens instead of failing `not_found`.
    @MainActor
    func testOpenAppRefreshesOnNotFoundForANewlyInstalledApp_MCP40() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let settings: [String: Any] = ["pkg": "com.android.settings", "label": "Settings"]
        await fixture.sendApps([settings])
        fixture.phoneApps = [settings, ["pkg": "com.example.newapp", "label": "New App"]]

        // A cache hit: the app the Mac already knows opens with no apps.list.
        let (hit, _) = await fixture.call("open_app", ["app": "Settings", "wait": "none",
                                                       "observe": "none"])
        XCTAssertEqual(hit["isError"] as? Bool, false, "open_app on a known app failed: \(hit)")
        XCTAssertEqual(fixture.sent("apps.list").count, 0,
                       "a cache hit asked the phone: \(fixture.sentTypes())")

        // A miss: one apps.list, then the open proceeds on the phone's answer.
        let (opened, _) = await fixture.call("open_app", ["app": "New App", "wait": "none",
                                                          "observe": "none"])
        XCTAssertEqual(opened["isError"] as? Bool, false, "open_app did not refresh: \(opened)")
        XCTAssertEqual(fixture.sent("apps.list").count, 1,
                       "a miss sent \(fixture.sent("apps.list").count) apps.list: \(fixture.sentTypes())")
        let structured = try XCTUnwrap(opened["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["package"] as? String, "com.example.newapp")
        XCTAssertEqual(structured["label"] as? String, "New App")
    }

    /// [MCP-42] `newWindow: true` at the window cap fails `too_many_windows`,
    /// as the phone's own refusal does, and opens nothing.
    @MainActor
    func testANewWindowAtTheCapFailsTooManyWindows_MCP42() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let first = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti])
        let windows = fixture.controller.windows
        let second = try XCTUnwrap(windows.openAdditional(pkg: "com.android.settings"))
        second.noteFirstFrame()
        windows.setMaxWindows(2)
        let before = windows.openStreams

        let (answer, _) = await fixture.call("open_app", ["app": "Settings", "newWindow": true,
                                                          "wait": "none", "observe": "none"])
        let failure = try XCTUnwrap(error(answer), "open_app at the cap did not fail: \(answer)")
        XCTAssertEqual(failure["code"] as? String, "too_many_windows")
        XCTAssertEqual(failure["maxWindows"] as? Int, 2)
        XCTAssertEqual(failure["message"] as? String,
                       "The phone allows 2 app windows at once. Close one with close_window, then try again.")
        XCTAssertEqual(windows.openStreams, before, "a window opened at the cap")
        XCTAssertNotEqual(first.stream, 0)
    }

    /// [MCP-42] The phone's own refusal at its window cap answers as the
    /// Mac's does: `too_many_windows` with `maxWindows` and the table's sentence.
    @MainActor
    func testThePhonesCapRefusalCarriesMaxWindows_MCP42() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti])
        let windows = fixture.controller.windows
        windows.setMaxWindows(3)
        let before = Set(windows.openStreams)

        let opening = Task {
            await fixture.call("open_app", ["app": "Settings", "newWindow": true,
                                            "wait": "none", "observe": "none"])
        }
        let asked = await fixture.wait { windows.openStreams.count == before.count + 1 }
        XCTAssertTrue(asked, "no second window was opened: \(fixture.sentTypes())")
        let stream = try XCTUnwrap(Set(windows.openStreams).subtracting(before).first)
        fixture.phoneSends(["t": "error", "code": "too_many_windows", "stream": Int(stream)])
        let (answer, _) = await opening.value
        let failure = try XCTUnwrap(error(answer), "the phone's refusal did not fail the call: \(answer)")
        XCTAssertEqual(failure["code"] as? String, "too_many_windows")
        XCTAssertEqual(failure["maxWindows"] as? Int, 3)
        XCTAssertEqual(failure["message"] as? String,
                       "The phone allows 3 app windows at once. Close one with close_window, then try again.")
    }

    /// [MCP-139] An agent's open never takes the app from another Mac: it
    /// says so to the phone, answers `in_use` with where the app is, and
    /// leaves no window behind.
    @MainActor
    func testAnOpenOfAnAppAnotherMacHasFailsInUse_MCP139() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        await fixture.sendApps([["pkg": "com.android.settings", "label": "Settings"],
                                ["pkg": "com.example.chat", "label": "Chat"]])
        let windows = fixture.controller.windows
        let before = Set(windows.openStreams)
        fixture.clearSent()  // the first window's own open
        let opening = Task {
            await fixture.call("open_app", ["app": "Chat", "wait": "none", "observe": "none"], clearSent: false)
        }
        let asked = await fixture.wait { !fixture.sent("window.open").isEmpty }
        XCTAssertTrue(asked, "the open never reached the phone: \(fixture.sentTypes())")
        let open = try XCTUnwrap(fixture.sent("window.open").first)
        XCTAssertEqual(open.bool("take"), false)
        let stream = try XCTUnwrap(open.int("stream"))
        fixture.phoneSends(["t": "error", "code": "in_use", "stream": stream, "name": "Studio"])
        let (answer, _) = await opening.value
        let failure = try XCTUnwrap(error(answer), "in_use did not fail the call: \(answer)")
        XCTAssertEqual(failure["code"] as? String, "in_use")
        XCTAssertEqual(failure["name"] as? String, "Studio")
        XCTAssertEqual(failure["message"] as? String,
                       "Chat is open on Studio. Ask the person to bring it here.")
        let closed = await fixture.wait { Set(windows.openStreams) == before }
        XCTAssertTrue(closed, "a window was left behind")
    }

    /// [MCP-139] The person's window whose app went to another Mac is listed
    /// as `moved`; a tool that names it, and `open_app` for its app, fail
    /// `in_use`, and the app is not brought back. It can be closed.
    @MainActor
    func testAMovedWindowIsListedAndRefusesEveryTool_MCP139() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let window = try await fixture.liveWindow()
        let id = Int(window.stream)
        await fixture.sendApps([Self.settingsMulti])
        fixture.phoneSends(["t": "window.closed", "stream": id, "reason": "moved_to_computer", "name": "Studio"])
        let moved = await fixture.wait { window.movedTo == "Studio" }
        XCTAssertTrue(moved)

        let (listed, _) = await fixture.call("list_windows", [:])
        let structured = try XCTUnwrap(listed["structuredContent"] as? [String: Any])
        let row = try XCTUnwrap((structured["windows"] as? [[String: Any]])?.first { $0["id"] as? Int == id })
        XCTAssertEqual(row["state"] as? String, "moved")
        XCTAssertEqual((structured["recentlyClosed"] as? [Any])?.count, 0, "it is still open")

        let calls: [(String, [String: Any])] = [
            ("ui_tree", ["window": id]), ("tap", ["window": id, "x": 0.5, "y": 0.5]),
            ("screenshot", ["window": id]), ("wait", ["window": id, "ms": 1]),
        ]
        for (tool, arguments) in calls {
            let (answer, _) = await fixture.call(tool, arguments)
            let failure = try XCTUnwrap(error(answer), "\(tool) did not fail: \(answer)")
            XCTAssertEqual(failure["code"] as? String, "in_use", tool)
            XCTAssertEqual(failure["window"] as? Int, id, tool)
        }
        let (opened, _) = await fixture.call("open_app", ["app": "Settings", "wait": "none", "observe": "none"])
        XCTAssertEqual(error(opened)?["code"] as? String, "in_use")
        XCTAssertEqual(fixture.sent("window.open").count, 0, "an agent brought the app back")
        XCTAssertEqual(window.movedTo, "Studio")
        let (closed, _) = await fixture.call("close_window", ["window": id, "force": true])
        XCTAssertNil(error(closed))
        XCTAssertEqual(fixture.sent("window.close").count, 0, "the phone has no such window")
    }

    /// [MCP-42] `newWindow: true` while a window of the app is still opening
    /// fails `not_ready` naming that window, and opens nothing.
    @MainActor
    func testANewWindowWhileOneIsOpeningFailsNotReady_MCP42() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti])
        let windows = fixture.controller.windows
        let opening = try XCTUnwrap(windows.openAdditional(pkg: "com.android.settings"))
        XCTAssertEqual(opening.mcpLifecycle, .opening)
        let before = windows.openStreams

        let (answer, _) = await fixture.call("open_app", ["app": "Settings", "newWindow": true,
                                                          "wait": "none", "observe": "none"])
        let failure = try XCTUnwrap(error(answer), "open_app while opening did not fail: \(answer)")
        XCTAssertEqual(failure["code"] as? String, "not_ready")
        XCTAssertEqual(failure["window"] as? Int, Int(opening.stream))
        XCTAssertEqual(failure["state"] as? String, "opening")
        XCTAssertEqual(windows.openStreams, before, "a window opened while one was opening")
    }

    /// [MCP-42] `newWindow: true` for an app that opens one window raises the
    /// window it has, and says `opened: "raised"` because it raised it.
    @MainActor
    func testANewWindowOfAOneWindowAppRaisesItsWindow_MCP42() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let other = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti, Self.clockOne])
        let windows = fixture.controller.windows
        let clock = windows.openOrRaise(pkg: "com.android.deskclock")!
        clock.noteFirstFrame()
        windows.noteFront(other.stream)
        XCTAssertEqual(windows.appWindows().first?.stream, other.stream)
        let before = windows.openStreams

        let (answer, _) = await fixture.call("open_app", ["app": "Clock", "newWindow": true,
                                                          "wait": "none", "observe": "none"])
        XCTAssertEqual(answer["isError"] as? Bool, false, "open_app failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["window"] as? Int, Int(clock.stream))
        XCTAssertEqual(structured["opened"] as? String, "raised")
        XCTAssertEqual(windows.appWindows().first?.stream, clock.stream, "it said raised but raised nothing")
        XCTAssertEqual(windows.openStreams, before)
    }

    /// [MCP-40] (#183, folded in from #185 and answered as #262 item 9
    /// decides): `newWindow: true` for an app with no window open opens its
    /// first window, as without the flag, even for an app that opens one
    /// window at a time; the answer is `opened: "new"` and no answer sends the
    /// client to list_windows and a retry.
    @MainActor
    func testMCP40NewWindowOnASingleWindowAppWithNoWindowOpensTheFirst() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti, Self.clockOne])
        let windows = fixture.controller.windows
        XCTAssertTrue(windows.appWindows(pkg: "com.android.deskclock").isEmpty)

        let (answer, _) = await fixture.call("open_app", ["app": "Clock", "newWindow": true,
                                                          "wait": "none", "observe": "none"])
        let clocks = windows.appWindows(pkg: "com.android.deskclock")
        XCTAssertEqual(clocks.count, 1, "the first window did not open: \(answer)")
        // The fake phone sends no video: the open answers at its 10 s bound, `opening`.
        XCTAssertEqual(answer["isError"] as? Bool, false, "open_app failed: \(answer)")
        let structured = answer["structuredContent"] as? [String: Any] ?? [:]
        XCTAssertEqual(structured["window"] as? Int, clocks.first.map { Int($0.stream) })
        XCTAssertEqual(structured["opened"] as? String, "new")
        let opens = fixture.sent("window.open")
        XCTAssertEqual(opens.count, 1)
        XCTAssertNil(opens.first?.bool("newInstance"), "the first window is a plain open")
    }

    /// [WIN-36] Shortcuts' (and the debug route's) explicit `newInstance` for
    /// an app with no window open opens its first window, as without the
    /// argument, even for an app that opens one window at a time.
    @MainActor
    func testShortcutsNewInstanceWithNoWindowOpensTheFirst_WIN36() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        await fixture.sendApps([Self.settingsMulti, Self.clockOne])
        let controller = fixture.controller
        let phone = try XCTUnwrap(controller.link.phone?.id)
        let before = controller.windows.openStreams.count

        controller.intentsOpenApp("com.android.deskclock", on: phone, newWindow: true)
        XCTAssertEqual(controller.windows.appWindows(pkg: "com.android.deskclock").count, 1,
                       "newInstance with no window open opened nothing")
        XCTAssertEqual(controller.windows.openStreams.count, before + 1)
        XCTAssertNil(controller.pendingOpen)
    }

    /// [MCP-44] A person's drag that fails while an agent's file is sending
    /// does not end the agent's `send_file`: the wait hears only its own
    /// drop's end, and the file still arrives.
    @MainActor
    func testAPersonsFailedDragDoesNotEndAnAgentsSendFile_MCP44() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-drop-\(UUID().uuidString).bin")
        try Data(repeating: 7, count: 4096).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let call = Task { await fixture.call("send_file", ["path": file.path]) }
        let started = await fixture.wait { !fixture.sent("drop.start").isEmpty }
        XCTAssertTrue(started, "no drop.start went out: \(fixture.sentTypes())")
        let id = try XCTUnwrap(fixture.sent("drop.start").first?.int("id"))
        // The person's earlier drag resolves to nothing while the agent's file sends.
        fixture.controller.dropSender.refuse("Couldn't read that image.", outcome: .phone("source_unreadable"))
        try await Task.sleep(for: .milliseconds(100))  // real-time: a wrongly ended wait would answer now
        fixture.phoneSends(["t": "drop.result", "id": id, "ok": true, "path": "Download/Contigua/x.bin"])
        let (answer, _) = await call.value

        XCTAssertEqual(answer["isError"] as? Bool, false, "send_file failed: \(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["state"] as? String, "delivered")
        XCTAssertEqual(structured["bytes"] as? Int, 4096)
    }

    /// [MCP-84] [MCP-109] (#262 item 14) A `ui.type` the phone answers only
    /// after the Mac's 5 s read deadline: the call still answers `timeout` on
    /// time, and the window's turn is held until the phone's late answer (here
    /// before the text's own bound, 5 s + 300 × 10 ms), so a tap queued behind
    /// it sends no TOUCH while the phone may still be typing.
    @MainActor
    func testATypeTextReplyTimeoutDrainsBeforeTheTurnIsFree_MCP84() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.hold("ui.type")
        let typed = Task {
            await fixture.call("type_text", ["window": id, "text": String(repeating: "a", count: 300),
                                             "wait": "none", "observe": "none"])
        }
        let asked = await fixture.wait { !fixture.sent("ui.type").isEmpty }
        XCTAssertTrue(asked, "no ui.type went out: \(fixture.sentTypes())")
        let sentAt = ContinuousClock.now
        let (answer, _) = await typed.value
        XCTAssertEqual(error(answer)?["code"] as? String, "timeout", "\(answer)")
        XCTAssertLessThan(ContinuousClock.now - sentAt, .milliseconds(5600), "the call did not answer on time")

        let tapped = Task {
            await fixture.call("tap", ["window": id, "x": 0.5, "y": 0.5, "wait": "none", "observe": "none"],
                               client: MCPClientID(2), clearSent: false)
        }
        try await Task.sleep(until: sentAt + .milliseconds(6500), clock: .continuous)  // real-time: past the 5 s read deadline
        XCTAssertEqual(fixture.touches, 0, "a tap went out while the phone may still be typing")
        fixture.release("ui.type")
        let (tap, _) = await tapped.value
        let tappedAt = ContinuousClock.now
        XCTAssertEqual(tap["isError"] as? Bool, false, "\(tap)")
        // The answer comes once both TOUCH frames are sent; the fake phone
        // counts them as they arrive on its own connection.
        let landed = await fixture.wait { fixture.touches == 2 }
        XCTAssertTrue(landed, "touches: \(fixture.touches)")
        XCTAssertLessThan(tappedAt - sentAt, .milliseconds(7800),
                          "the turn waited for the bound, not for the phone's answer")
    }

    /// [MCP-84] [MCP-109] (#262 item 14) A `ui.type` the phone never answers:
    /// the window's turn frees at the text's own bound, 5 s + 10 ms per code
    /// point from the send (8 s for 300), and not before.
    @MainActor
    func testATypeTextThePhoneNeverAnswersFreesTheTurnAtItsBound_MCP84() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.hold("ui.type")
        let typed = Task {
            await fixture.call("type_text", ["window": id, "text": String(repeating: "a", count: 300),
                                             "wait": "none", "observe": "none"])
        }
        let asked = await fixture.wait { !fixture.sent("ui.type").isEmpty }
        XCTAssertTrue(asked, "no ui.type went out: \(fixture.sentTypes())")
        let sentAt = ContinuousClock.now
        let (answer, _) = await typed.value
        XCTAssertEqual(error(answer)?["code"] as? String, "timeout", "\(answer)")

        let tapped = Task {
            await fixture.call("tap", ["window": id, "x": 0.5, "y": 0.5, "wait": "none", "observe": "none"],
                               client: MCPClientID(2), clearSent: false)
        }
        try await Task.sleep(until: sentAt + .milliseconds(7500), clock: .continuous)  // real-time: short of the 8 s bound
        XCTAssertEqual(fixture.touches, 0, "the turn freed before the text's bound")
        let (tap, _) = await tapped.value
        let tappedAt = ContinuousClock.now
        XCTAssertEqual(tap["isError"] as? Bool, false, "\(tap)")
        // The answer comes once both TOUCH frames are sent; the fake phone
        // counts them as they arrive on its own connection.
        let landed = await fixture.wait { fixture.touches == 2 }
        XCTAssertTrue(landed, "touches: \(fixture.touches)")
        XCTAssertGreaterThanOrEqual(tappedAt - sentAt, .milliseconds(7900))
    }

    private func settleState(_ answer: [String: Any]) -> String? {
        ((answer["structuredContent"] as? [String: Any])?["settle"] as? [String: Any])?["state"] as? String
    }

    // MARK: Calls on one connection, cancels and timeout stages (MCP-123)

    /// [MCP-123] [MCP-40] `open_app`'s list refresh counts inside its bound:
    /// a refresh the phone answers 1.5 s late leaves the open the rest of the
    /// bound (here 3 s, shortened from 20 s), not a whole bound of its own.
    @MainActor
    func testAnOpenAppRefreshCountsInsideItsBound_MCP123() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        _ = try await fixture.liveWindow()
        let settings: [String: Any] = ["pkg": "com.android.settings", "label": "Settings"]
        await fixture.sendApps([settings])
        fixture.phoneApps = [settings, ["pkg": "com.example.newapp", "label": "New App"]]
        fixture.hold("apps.list")
        var host = MCPToolHost(controller: fixture.controller)
        host.openBound = .seconds(3)
        let started = ContinuousClock.now
        let opening = Task {
            await fixture.call("open_app", ["app": "New App", "wait": "settle", "observe": "none"], host: host)
        }
        let asked = await fixture.wait { !fixture.sent("apps.list").isEmpty }
        XCTAssertTrue(asked, "the miss never asked the phone: \(fixture.sentTypes())")
        try await Task.sleep(until: started + .milliseconds(1500), clock: .continuous)  // real-time: the phone answers the list late
        fixture.release("apps.list")
        let (answer, _) = await opening.value
        let elapsed = ContinuousClock.now - started
        XCTAssertEqual(answer["isError"] as? Bool, false, "\(answer)")
        let structured = try XCTUnwrap(answer["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["package"] as? String, "com.example.newapp")
        XCTAssertLessThan(elapsed, .milliseconds(3500), "the refresh's 1.5 s did not count inside the 3 s bound")
    }

    /// [MCP-123] [MCP-9] A `timeout` names its stage through the real phone
    /// queue: a `type_text` whose `ui.type` the phone holds is `input`, and a
    /// `ui_tree` that never got its turn behind it is `queued`, with no
    /// `ui.tree` sent.
    @MainActor
    func testATypeTimeoutIsInputAndAReadBehindItIsQueued_MCP123() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.hold("ui.type")
        let typed = Task {
            await fixture.call("type_text", ["window": id, "text": String(repeating: "a", count: 300),
                                             "wait": "none", "observe": "none"])
        }
        let asked = await fixture.wait { !fixture.sent("ui.type").isEmpty }
        XCTAssertTrue(asked, "no ui.type went out: \(fixture.sentTypes())")
        let read = Task {
            await fixture.call("ui_tree", ["window": id], client: MCPClientID(2), clearSent: false)
        }
        let (typeAnswer, _) = await typed.value
        let (readAnswer, _) = await read.value
        fixture.release("ui.type")
        XCTAssertEqual(error(typeAnswer)?["code"] as? String, "timeout", "\(typeAnswer)")
        XCTAssertEqual(error(typeAnswer)?["stage"] as? String, "input", "\(typeAnswer)")
        XCTAssertEqual(error(readAnswer)?["code"] as? String, "timeout", "\(readAnswer)")
        XCTAssertEqual(error(readAnswer)?["stage"] as? String, "queued", "\(readAnswer)")
        XCTAssertEqual(fixture.sent("ui.tree").count, 0, "the queued read was sent")
    }

    /// [MCP-123] A `ui_tree` the phone never answers is a `timeout` at the
    /// `read` stage.
    @MainActor
    func testAReadThePhoneNeverAnswersIsTheReadStage_MCP123() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.hold("ui.tree")
        let (answer, _) = await fixture.call("ui_tree", ["window": id])
        fixture.release("ui.tree")
        XCTAssertEqual(error(answer)?["code"] as? String, "timeout", "\(answer)")
        XCTAssertEqual(error(answer)?["stage"] as? String, "read", "\(answer)")
    }

    /// [MCP-123] A `wait` with `settle: true` whose `ui.settle` the phone
    /// never answers is a `timeout` at the `settle` stage, by its bound
    /// (`timeoutMs` + 3 s).
    @MainActor
    func testASettleThePhoneNeverAnswersIsTheSettleStage_MCP123() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        fixture.hold("ui.settle")
        let started = ContinuousClock.now
        let (answer, _) = await fixture.call("wait", ["window": id, "settle": true, "timeoutMs": 200])
        fixture.release("ui.settle")
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(3700), "the wait ran past its bound")
        XCTAssertEqual(error(answer)?["code"] as? String, "timeout", "\(answer)")
        XCTAssertEqual(error(answer)?["stage"] as? String, "settle", "\(answer)")
    }

    /// [MCP-123] [MCP-41] The phone failing a window's open with `timeout`
    /// is the `opening` stage.
    func testAnOpenThePhoneTimedOutIsTheOpeningStage_MCP123() {
        let failure = MCPOpenAnswer.failure(code: "timeout", window: 4, maxWindows: 4).object["error"]
            as? [String: Any]
        XCTAssertEqual(failure?["code"] as? String, "timeout")
        XCTAssertEqual(failure?["stage"] as? String, "opening")
        XCTAssertEqual(failure?["window"] as? Int, 4)
    }

    /// [MCP-123] [MCP-84] Through the app's dispatch: `notifications/cancelled`
    /// naming a tap waiting for its window's turn ends it at once, and it
    /// sends no TOUCH.
    @MainActor
    func testACancelledTapWaitingForItsTurnSendsNothing_MCP123() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let id = Int(try await fixture.liveWindow().stream)
        let mcp = fixture.controller.mcp
        func tap(_ request: Int) -> Data {
            Data((#"{"jsonrpc":"2.0","id":"# + "\(request)"
                  + #","method":"tools/call","params":{"name":"tap","arguments":{"window":"# + "\(id)"
                  + #","x":0.5,"y":0.5,"wait":"settle","observe":"none"}}}"#).utf8)
        }
        fixture.hold("ui.settle")
        let first = Task { await mcp.handle(tap(1), client: MCPClientID(1)) }
        let settling = await fixture.wait { !fixture.sent("ui.settle").isEmpty }
        XCTAssertTrue(settling, "the first tap never settled: \(fixture.sentTypes())")
        let touched = await fixture.wait { fixture.touches == 2 }
        XCTAssertTrue(touched, "touches: \(fixture.touches)")
        let second = Task { await mcp.handle(tap(2), client: MCPClientID(2)) }
        try await Task.sleep(for: .milliseconds(200))  // real-time: the second tap reaches the window's queue
        let cancelledAt = ContinuousClock.now
        mcp.cancel(client: MCPClientID(2), id: .number(2))
        _ = await second.value
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, .milliseconds(1000), "the cancel did not end the tap")
        fixture.release("ui.settle")
        _ = await first.value
        try await Task.sleep(for: .milliseconds(200))  // real-time: any late TOUCH would reach the fake phone
        XCTAssertEqual(fixture.touches, 2, "the cancelled tap sent its TOUCH")
    }

    /// A second live app window beside the fixture's first.
    @MainActor
    private func secondWindow(_ fixture: TypeTextFixture) -> Int {
        let window = fixture.controller.windows.openOrRaise(pkg: "com.android.chrome")!
        window.noteFirstFrame()
        XCTAssertEqual(window.mcpLifecycle, .live)
        return Int(window.stream)
    }

    /// [MCP-115] [MCP-9] Through the real controller: while the phone holds
    /// window A's `ui.settle`, window B's `ui_tree` and a tap on B (its own
    /// `ui.settle` included) answer at once, and A's call then answers its
    /// own settle. No `busy` reaches either client.
    @MainActor
    func testWindowBReadsAndSettlesWhileWindowASettles_MCP115() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let a = Int(try await fixture.liveWindow().stream)
        let b = secondWindow(fixture)
        XCTAssertNotEqual(a, b)
        fixture.hold("ui.settle", stream: a)
        var aDone = false
        let tappedA = Task {
            let result = await fixture.call("tap", ["window": a, "x": 0.5, "y": 0.5, "observe": "none"])
            aDone = true
            return result
        }
        let asked = await fixture.wait { fixture.sent("ui.settle").contains { $0.int("stream") == a } }
        XCTAssertTrue(asked, "A sent no ui.settle: \(fixture.sentTypes())")
        let startedB = ContinuousClock.now
        let (tree, _) = await fixture.call("ui_tree", ["window": b], client: MCPClientID(2), clearSent: false)
        XCTAssertEqual(tree["isError"] as? Bool, false, "\(tree)")
        let (tapB, _) = await fixture.call("tap", ["window": b, "x": 0.5, "y": 0.5, "observe": "none"],
                                           client: MCPClientID(3), clearSent: false)
        XCTAssertEqual(tapB["isError"] as? Bool, false, "\(tapB)")
        XCTAssertEqual(settleState(tapB), "settled", "\(tapB)")
        XCTAssertLessThan(ContinuousClock.now - startedB, .seconds(2), "B waited on A's settle")
        XCTAssertFalse(aDone, "A's settle answered while the phone held it")
        XCTAssertTrue(fixture.sent("ui.settle").contains { $0.int("stream") == b })
        fixture.release("ui.settle")
        let (tapA, _) = await tappedA.value
        XCTAssertEqual(tapA["isError"] as? Bool, false, "\(tapA)")
        XCTAssertEqual(settleState(tapA), "settled", "\(tapA)")
    }

    /// [MCP-115] The session's end (the phone disconnected, which fails the
    /// pending requests as a link loss does) ends every window's pending
    /// settle at once: both calls answer `interrupted`, long before the
    /// settle's own bound.
    @MainActor
    func testALinkLossEndsEveryWindowsSettle_MCP115() async throws {
        let fixture = try TypeTextFixture()
        defer { fixture.close() }
        let a = Int(try await fixture.liveWindow().stream)
        let b = secondWindow(fixture)
        fixture.hold("ui.settle")
        let tappedA = Task {
            await fixture.call("tap", ["window": a, "x": 0.5, "y": 0.5, "observe": "none"])
        }
        let tappedB = Task {
            await fixture.call("tap", ["window": b, "x": 0.5, "y": 0.5, "observe": "none"],
                               client: MCPClientID(2), clearSent: false)
        }
        let both = await fixture.wait { Set(fixture.sent("ui.settle").compactMap { $0.int("stream") }) == [a, b] }
        XCTAssertTrue(both, "both windows' settles must be out at once: \(fixture.sentTypes())")
        let droppedAt = ContinuousClock.now
        fixture.controller.disconnect(deviceId: "phone-1")
        let (answerA, _) = await tappedA.value
        let (answerB, _) = await tappedB.value
        XCTAssertLessThan(ContinuousClock.now - droppedAt, .seconds(2), "a settle outlived the link")
        XCTAssertEqual(settleState(answerA), "interrupted", "\(answerA)")
        XCTAssertEqual(settleState(answerB), "interrupted", "\(answerB)")
    }
}

/// A real controller online with the fake phone server, which answers
/// `ui.type` (entry `replaced` with `clear`, else `inserted`; via `set_text`),
/// `ui.settle` (settled) and `ui.tree` ([treeNodes], none by default), and
/// records what the Mac sent from the moment a call starts.
@MainActor
final class TypeTextFixture {
    let server: FakeServer
    let brain: FakeV2PhoneBrain
    let controller: ConnectionController
    let profile: Profile
    private let lock = NSLock()
    nonisolated(unsafe) private var received: [JSONMessage] = []
    nonisolated(unsafe) private var nodes: [[String: Any]] = []

    /// The rows every `ui.tree` reply carries from now on (plan T9).
    nonisolated var treeNodes: [[String: Any]] {
        get { lock.lock(); defer { lock.unlock() }; return nodes }
        set { lock.lock(); nodes = newValue; lock.unlock() }
    }

    init() throws {
        // A window's open edits the main menu: the app object must exist.
        _ = NSApplication.shared
        profile = TestDefaults.profile(prefix: "unit-typetext")!
        controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        server = try FakeServer(trustingClientPem: controller.identity.certPem)
        brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] connection, frame in
            if frame.messageType == .touch { self?.recordTouch() }
            guard frame.messageType == .json,
                  let message = JSONFrame.decode(payload: frame.payload) else { return }
            guard let self else { return }
            self.record(message, from: connection)
            if !self.held(message, on: connection) {
                Self.answer(message, on: connection, treeFailure: self.treeFailure, nodes: self.treeNodes,
                            apps: self.phoneApps, pressFailure: self.pressFailure,
                            navigateFailure: self.navigateFailure)
            }
        }
    }

    /// When set, the fake answers every `link.navigate` with this failure code (MCP-114).
    nonisolated var navigateFailure: String? {
        get { lock.withLock { navFailure } }
        set { lock.withLock { navFailure = newValue } }
    }
    nonisolated(unsafe) private var navFailure: String?

    /// When set, the fake answers every `ui.tree` with this failure code.
    var treeFailure: String? {
        get { lock.lock(); defer { lock.unlock() }; return failure }
        set { lock.lock(); failure = newValue; lock.unlock() }
    }
    nonisolated(unsafe) private var failure: String?

    /// When set, the fake answers every `ui.press` with this failure code
    /// (MCP-113): a refused ref press types nothing.
    var pressFailure: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return pressCode
        }
        set {
            lock.lock()
            pressCode = newValue
            lock.unlock()
        }
    }
    nonisolated(unsafe) private var pressCode: String?

    nonisolated private func record(_ message: JSONMessage, from connection: FakeServer.Connection) {
        lock.lock(); received.append(message); phone = connection; lock.unlock()
    }

    nonisolated(unsafe) private var touchCount = 0
    nonisolated private func recordTouch() {
        lock.lock(); touchCount += 1; lock.unlock()
    }

    /// TOUCH frames the Mac has sent since the fixture started.
    var touches: Int {
        lock.lock(); defer { lock.unlock() }
        return touchCount
    }

    /// The phone's side of the link, once the Mac has sent anything.
    nonisolated(unsafe) private var phone: FakeServer.Connection?
    /// Message types the fake phone holds its answer to until `release`.
    nonisolated(unsafe) private var holding: Set<String> = []
    nonisolated(unsafe) private var heldMessages: [(JSONMessage, FakeServer.Connection)] = []

    /// Message types held only on one stream (`hold(_:stream:)`).
    nonisolated(unsafe) private var holdingStream: [String: Int] = [:]

    nonisolated private func held(_ message: JSONMessage, on connection: FakeServer.Connection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let onStream = holdingStream[message.t].map { $0 == message.int("stream") } ?? false
        guard holding.contains(message.t) || onStream else { return false }
        heldMessages.append((message, connection))
        return true
    }

    /// Hold the fake phone's answers to `type` until `release(type)`.
    func hold(_ type: String) {
        lock.lock(); holding.insert(type); lock.unlock()
    }

    /// Hold the fake phone's answers to `type` on `stream` only, until `release(type)`.
    func hold(_ type: String, stream: Int) {
        lock.withLock { holdingStream[type] = stream }
    }

    /// Answer every held `type` request, and stop holding it.
    func release(_ type: String) {
        lock.lock()
        holding.remove(type)
        holdingStream[type] = nil
        let due = heldMessages.filter { $0.0.t == type }
        heldMessages.removeAll { $0.0.t == type }
        lock.unlock()
        for (message, connection) in due {
            Self.answer(message, on: connection, treeFailure: treeFailure, nodes: treeNodes,
                        apps: phoneApps, pressFailure: pressFailure,
                        navigateFailure: navigateFailure)
        }
    }

    /// A message from the phone, unasked (`window.closed`, `apps`, `drop.result`).
    func phoneSends(_ object: [String: Any]) {
        lock.lock(); let connection = phone; lock.unlock()
        XCTAssertNotNil(connection, "the Mac has not spoken to the fake phone yet")
        connection?.sendJSON(object)
    }

    /// The app list the fake phone answers a `apps.list` with (MCP-33): the
    /// test changes it to the phone's new installs between calls.
    nonisolated var phoneApps: [[String: Any]] {
        get { lock.lock(); defer { lock.unlock() }; return appList }
        set { lock.lock(); appList = newValue; lock.unlock() }
    }
    nonisolated(unsafe) private var appList: [[String: Any]] = []

    /// The phone's app list (MCP-33); waits until the controller has it.
    func sendApps(_ apps: [[String: Any]]) async {
        phoneApps = apps
        phoneSends(["t": "apps", "apps": apps])
        let loaded = await wait { self.controller.appsLoaded && self.controller.apps.count == apps.count }
        XCTAssertTrue(loaded, "the app list never arrived")
    }

    nonisolated private static func answer(_ message: JSONMessage, on connection: FakeServer.Connection,
                                           treeFailure: String?, nodes: [[String: Any]],
                                           apps: [[String: Any]], pressFailure: String?,
                                           navigateFailure: String? = nil) {
        if message.t == "apps.list" {
            connection.sendJSON(["t": "apps", "apps": apps])
            return
        }
        guard let stream = message.int("stream"), let seq = message.int("seq") else { return }
        switch message.t {
        case "ui.press":
            if let pressFailure {
                connection.sendJSON(["t": "ui.press", "stream": stream, "seq": seq, "ok": false,
                                     "code": pressFailure])
            } else {
                connection.sendJSON(["t": "ui.press", "stream": stream, "seq": seq, "ok": true,
                                     "box": [0, 0, 100, 100], "at": [0.5, 0.5],
                                     "role": "EditText"])
            }
        case "ui.type":
            let clear = message.bool("clear") == true
            connection.sendJSON(["t": "ui.type", "stream": stream, "seq": seq, "ok": true,
                                 "entry": clear ? "replaced" : "inserted", "via": "set_text",
                                 "characters": message.string("text")?.unicodeScalars.count ?? 0])
        case "link.navigate" where navigateFailure != nil:
            connection.sendJSON(["t": "link.navigate", "stream": stream, "seq": seq, "ok": false,
                                 "code": navigateFailure ?? "failed", "message": "No app opens this link."])
        case "link.navigate":
            connection.sendJSON(["t": "link.navigate", "stream": stream, "seq": seq, "ok": true])
        case "ui.settle":
            connection.sendJSON(["t": "ui.settle", "stream": stream, "seq": seq, "ok": true,
                                 "settled": true, "waitedMs": 300, "events": 0])
        case "ui.scroll":
            // MCP-118: every scroll moves; a key no row carries is gone.
            let known = nodes.contains { $0["k"] as? Int == message.int("k") }
            connection.sendJSON(known
                ? ["t": "ui.scroll", "stream": stream, "seq": seq, "ok": true, "moved": true]
                : ["t": "ui.scroll", "stream": stream, "seq": seq, "ok": false, "code": "gone",
                   "message": "That element is no longer on the screen."])
        case "ui.tree" where treeFailure != nil:
            connection.sendJSON(["t": "ui.tree", "stream": stream, "seq": seq, "ok": false,
                                 "code": treeFailure ?? "failed", "message": "The display is busy."])
        case "ui.tree":
            connection.sendJSON(["t": "ui.tree", "stream": stream, "seq": seq, "ok": true,
                                 "displayId": 2, "size": [1080, 2340], "layers": [], "nodes": nodes])
        default:
            break
        }
    }

    func close() {
        controller.shutdown()
        server.stop()
        TestDefaults.remove(profile)
    }

    /// Polls while yielding the main actor, so the controller's own main-actor
    /// work runs (an async test cannot spin the run loop for it).
    func wait(until condition: () -> Bool, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }  // real-time: polls the live controller's pairing with the fake server, to the deadline
        return condition()
    }

    /// Online, with one app window that has had its first frame.
    func liveWindow() async throws -> StreamWindowController {
        controller.connectManually(host: "127.0.0.1", port: server.port)
        let asked = await wait { self.brain.sawPairRequest }
        XCTAssertTrue(asked, "never asked to pair: \(controller.link)")
        let online = await wait { self.controller.link.isOnline }
        XCTAssertTrue(online, "not online: \(controller.link)")
        let window = controller.windows.openOrRaise(pkg: "com.android.settings")!
        // The open reaches the phone on its own time: wait for it, so a test's
        // `call` that clears what was sent never sees this open land late.
        let opened = await wait { !self.sent("window.open").isEmpty }
        XCTAssertTrue(opened, "the window's own open never reached the phone")
        window.noteFirstFrame()
        // The fake phone sends no picture, so a window on screen would be called
        // stalled after a few seconds. A covered one is not (WIN-17); whether
        // something covers it here is the desktop's business, not the test's.
        window.setOcclusionVisible(false)
        XCTAssertEqual(window.mcpLifecycle, .live)
        return window
    }

    /// One `tools/call` through the dispatcher and the host: the JSON-RPC
    /// `result`, and the log lines the dispatcher's hook formatted.
    func call(_ name: String, _ arguments: [String: Any], client: MCPClientID = MCPClientID(1),
              clearSent: Bool = true, host: MCPToolHost? = nil) async -> ([String: Any], [String]) {
        if clearSent { lock.withLock { received.removeAll() } }
        let host = host ?? MCPToolHost(controller: controller)
        let lines = LogLines()
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                      "params": ["name": name, "arguments": arguments]]
        let line = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        let data = await MCPDispatcher.handle(line: line, client: client, perform: { call, client in
            await host.perform(call, client: client)
        }, log: { tool, seconds, code, window in
            lines.all.append(MCPLogLine.format(tool: tool, duration: seconds, code: code, window: window))
        })
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return ((object?["result"] as? [String: Any]) ?? object ?? [:], lines.all)
    }

    /// Forget what the Mac has sent so far.
    func clearSent() {
        lock.withLock { received.removeAll() }
    }

    func sent(_ type: String) -> [JSONMessage] {
        lock.lock(); defer { lock.unlock() }
        return received.filter { $0.t == type }
    }

    func sentTypes() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return received.map(\.t)
    }
}

/// The dispatcher's log hook's lines, in order.
private final class LogLines: @unchecked Sendable {
    var all: [String] = []
}
