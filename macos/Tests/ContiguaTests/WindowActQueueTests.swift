// Input calls on one window run one at a time, and the person's input during a
// call reaches its answer (MCP-84); the runner owns the deadline (MCP-8).

import XCTest
@testable import Contigua
@testable import ContiguaCore

/// A window and phone the runner drives: it records what was sent, and holds
/// each settle until the test releases it.
@MainActor
final class FakeActEnvironment: MCPActEnvironment {
    var log: [String]
    let name: String
    var condition: MCPActMachine.Condition = .live
    var refusalCode: String?
    var settleGate: CheckedContinuation<Void, Never>?
    var holdSettle = false
    var settleNeverAnswers = false
    var settleStarted: (() -> Void)?
    var inputMs = 0
    var inputEnded: ContinuousClock.Instant?
    var settleStartedAt: ContinuousClock.Instant?

    init(name: String, log: [String] = []) {
        self.name = name
        self.log = log
    }

    func windowCondition() -> MCPActMachine.Condition { condition }
    func refusal() -> String? { refusalCode }
    func sendInput() async {
        log.append("\(name).input")
        shared?.lines.append("\(name).input")
        if inputMs > 0 { try? await Task.sleep(for: .milliseconds(inputMs)) } // real-time: an input that takes a while to send
        inputEnded = .now
    }
    var pressEvent: MCPActMachine.Event = .pressOK
    /// How long the phone takes to answer a press.
    var pressMs = 0
    /// One order across several environments, when a test needs it.
    var shared: SharedLog?
    func sendPress() async -> MCPActMachine.Event {
        log.append("\(name).press")
        shared?.lines.append("\(name).press")
        if pressMs > 0 { try? await Task.sleep(for: .milliseconds(pressMs)) } // real-time: a press the phone answers late
        shared?.lines.append("\(name).pressed")
        return pressEvent
    }
    func sendType() async -> MCPActMachine.Event {
        log.append("\(name).type")
        shared?.lines.append("\(name).type")
        return typeEvent
    }
    /// What the phone answers its `ui.type` with (MCP-113).
    var typeEvent: MCPActMachine.Event = .typeOK(entry: "inserted", via: "keys")
    var navigateEvent: MCPActMachine.Event = .navigateOK
    /// How long the phone takes to answer a `link.navigate` (MCP-114).
    var navigateMs = 0
    func sendNavigate() async -> MCPActMachine.Event {
        log.append("\(name).navigate")
        shared?.lines.append("\(name).navigate")
        if navigateMs > 0 { try? await Task.sleep(for: .milliseconds(navigateMs)) } // real-time: a navigation the phone answers late
        shared?.lines.append("\(name).navigated")
        return navigateEvent
    }

    func settle(quietMs: Int, timeoutMs: Int, until: ContinuousClock.Instant) async -> MCPSettleResult {
        log.append("\(name).settle")
        settleStartedAt = .now
        settleStarted?()
        if settleNeverAnswers {
            try? await Task.sleep(for: .seconds(30)) // real-time: a phone that never answers; the deadline ends the call
            return .failed("timeout")
        }
        if holdSettle {
            await withCheckedContinuation { settleGate = $0 }
        }
        return .reply(settled: true, waitedMs: 300, reason: nil)
    }

    /// The reads a loop sees, in order (MCP-118); `{}` once they run out.
    var trees: [String] = []
    var logReads = false
    func readTree(until: ContinuousClock.Instant) async -> MCPTreeResult {
        if logReads { log.append("\(name).read") }
        return .ok(trees.isEmpty ? "{}" : trees.removeFirst())
    }

    /// The phone's `ui.scroll` answers, in order (MCP-118); `moved: true` once they run out.
    var scrollEvents: [MCPActMachine.Event] = []
    func sendScroll() async -> MCPActMachine.Event {
        log.append("\(name).scroll")
        return scrollEvents.isEmpty ? .scrollOK(moved: true) : scrollEvents.removeFirst()
    }

    /// Opening (T6): the open's events, fed when the runner starts watching
    /// or later through `openFeed`.
    var openEvents: [MCPActMachine.Event] = []
    var openFeed: (@MainActor (MCPActMachine.Event) -> Void)?
    var stoppedWatching = false
    func watchOpen(_ feed: @escaping @MainActor (MCPActMachine.Event) -> Void) {
        log.append("\(name).watch")
        openFeed = feed
        for event in openEvents { feed(event) }
    }
    func stopWatchingOpen() { stoppedWatching = true }

    /// The stages the runner named for this call's `timeout` (MCP-123).
    var stages: [MCPTimeoutStage] = []
    func timedOut(at stage: MCPTimeoutStage) { stages.append(stage) }

    func release() {
        settleGate?.resume()
        settleGate = nil
    }
}

/// A window whose settle and tree read go through the real phone queues:
/// the window's settle queue and the phone-wide read queue (MCP-9, MCP-115).
@MainActor
final class QueuedActEnvironment: MCPActEnvironment {
    let stream: UInt32
    let reads: PhoneReadQueue
    let settles: PhoneSettleQueues
    var holdSettle = false
    var settleGate: CheckedContinuation<Void, Never>?
    var log: [String] = []

    init(stream: UInt32, reads: PhoneReadQueue, settles: PhoneSettleQueues) {
        self.stream = stream
        self.reads = reads
        self.settles = settles
    }

    func windowCondition() -> MCPActMachine.Condition { .live }
    func refusal() -> String? { nil }
    func sendInput() async { log.append("input") }
    func sendPress() async -> MCPActMachine.Event { .pressOK }
    func sendType() async -> MCPActMachine.Event { .typeOK(entry: "inserted", via: "keys") }

    func settle(quietMs: Int, timeoutMs: Int, until: ContinuousClock.Instant) async -> MCPSettleResult {
        do {
            return try await settles.run(stream: stream, until: until) { [self] in
                log.append("settle")
                if holdSettle { await withCheckedContinuation { settleGate = $0 } }
                return MCPSettleResult.reply(settled: true, waitedMs: 300, reason: nil)
            }
        } catch {
            return .failed((error as? UITreeError) == .timedOut ? "timeout" : "not_connected")
        }
    }

    func readTree(until: ContinuousClock.Instant) async -> MCPTreeResult {
        do {
            return try await reads.run(until: until) { [self] in
                log.append("tree")
                return MCPTreeResult.ok("{}")
            }
        } catch {
            return .failed("timeout")
        }
    }

    func release() {
        settleGate?.resume()
        settleGate = nil
    }
}

/// Records every environment's steps in one order.
@MainActor
final class SharedLog {
    var lines: [String] = []
}

@MainActor
final class WindowActQueueTests: XCTestCase {

    private func untilTrue(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<500 where !condition() {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2)) // real-time: let the runner reach its held settle
        }
    }

    func testCallsOnOneWindowRunInOrder_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        let b = FakeActEnvironment(name: "B")
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        let second = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: b)
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(b.log, [], "B must not send while A's call runs")
        a.release()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(a.log, ["A.input", "A.settle"])
        XCTAssertEqual(b.log, ["B.input", "B.settle"])
    }

    func testAnotherWindowDoesNotWait_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        let b = FakeActEnvironment(name: "B")
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                             window: 4, queue: queue, deadline: .seconds(5), env: b)
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300))))
        a.release()
        _ = await first.value
    }

    /// [MCP-115] Window A's settle waits on the phone; window B's call,
    /// through the same phone's real queues, acts, settles and reads its tree
    /// in the meantime, and A's call then finishes with its own answer.
    func testWindowBSettlesAndReadsWhileWindowASettles_MCP115() async {
        let queue = WindowActQueue()
        let reads = PhoneReadQueue()
        let settles = PhoneSettleQueues()
        let a = QueuedActEnvironment(stream: 3, reads: reads, settles: settles)
        let b = QueuedActEnvironment(stream: 4, reads: reads, settles: settles)
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .tree),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .tree),
                                             window: 4, queue: queue, deadline: .seconds(5), env: b)
        guard case .answer(let answer) = outcome else { return XCTFail("B failed: \(outcome)") }
        XCTAssertEqual(answer.settle, MCPActMachine.Settle(state: "settled", waitedMs: 300))
        XCTAssertEqual(b.log, ["input", "settle", "tree"])
        XCTAssertEqual(a.log, ["input", "settle"], "A is still settling")
        a.release()
        guard case .answer(let aAnswer) = await first.value else { return XCTFail("A failed") }
        XCTAssertEqual(aAnswer.settle, MCPActMachine.Settle(state: "settled", waitedMs: 300))
        XCTAssertEqual(a.log, ["input", "settle", "tree"])
    }

    func testThePersonsInputDuringASettleIsReported_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let call = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        queue.report(window: 3, source: "person")
        queue.report(window: 4, source: "person")  // another window's input is not this call's
        a.release()
        let outcome = await call.value
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300), alsoActed: ["person"])))
    }

    func testInputBeforeTheCallIsNotReported_MCP84() async {
        let queue = WindowActQueue()
        queue.report(window: 3, source: "person")
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                             window: 3, queue: queue, deadline: .seconds(5),
                                             env: FakeActEnvironment(name: "A"))
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300))))
    }

    func testTheDeadlineAnswersStillChanging_MCP8() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.settleNeverAnswers = true
        let started = Date()
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                             window: 3, queue: queue, deadline: .milliseconds(200), env: a)
        guard case .answer(let answer) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(answer.settle.state, "still_changing")
        XCTAssertEqual(answer.settle.reason, "deadline")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        // The window's queue moves on after a call the deadline ended.
        let b = FakeActEnvironment(name: "B")
        _ = await MCPActRunner.run(MCPActMachine(path: .input, wait: .none, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(1), env: b)
        XCTAssertEqual(b.log, ["B.input"])
    }

    func testARefusedRefSendsNothing_MCP108() async {
        let a = FakeActEnvironment(name: "A")
        a.refusalCode = "stale_ref"
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .tree),
                                             window: 3, queue: WindowActQueue(), deadline: .seconds(5),
                                             env: a, ref: true)
        XCTAssertEqual(outcome, .refused("stale_ref", tree: "{}"))
        XCTAssertEqual(a.log, [])
    }

    /// [MCP-113] A type by ref presses the field and only then types, once,
    /// before the one settle.
    func testTypeByRefPressesThenTypes_MCP113() async {
        let a = FakeActEnvironment(name: "A")
        let outcome = await MCPActRunner.run(
            MCPActMachine(path: .pressThenType, wait: .settle, observe: .none),
            window: 3, queue: WindowActQueue(), deadline: .seconds(5), env: a, ref: true)
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300),
            entry: "inserted", via: "keys")))
        XCTAssertEqual(a.log, ["A.press", "A.type", "A.settle"])
    }

    /// [MCP-113] A refused ref press types nothing and sends no settle.
    func testTypeByRefPressRefusalSendsNoType_MCP113() async {
        let a = FakeActEnvironment(name: "A")
        a.pressEvent = .pressFailed("covered")
        let outcome = await MCPActRunner.run(
            MCPActMachine(path: .pressThenType, wait: .settle, observe: .tree),
            window: 3, queue: WindowActQueue(), deadline: .seconds(5), env: a, ref: true)
        XCTAssertEqual(outcome, .refused("covered", tree: "{}"))
        XCTAssertEqual(a.log, ["A.press"])
    }

    func testAWindowNotLiveSendsNothing_MCP85() async {
        let a = FakeActEnvironment(name: "A")
        a.condition = .notReady
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .tree),
                                             window: 3, queue: WindowActQueue(), deadline: .seconds(5), env: a)
        XCTAssertEqual(outcome, .fail("not_ready"))
        XCTAssertEqual(a.log, [])
    }

    // MARK: Review fixes (T5)

    /// MCP-84: A's deadline ends its call while its input is still going out;
    /// B's input waits until A's has finished.
    func testTheNextCallWaitsForAnInputInFlight_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.inputMs = 300
        let b = FakeActEnvironment(name: "B")
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .milliseconds(100), env: a)
        }
        await untilTrue { !a.log.isEmpty }
        let second = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .none, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: b)
        }
        let outcome = await first.value
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "not_waited", reason: "deadline"))))
        _ = await second.value
        XCTAssertEqual(b.log, ["B.input"])
        let aEnded = try? XCTUnwrap(a.inputEnded)
        let bEnded = try? XCTUnwrap(b.inputEnded)
        if let aEnded, let bEnded { XCTAssertLessThan(aEnded, bEnded) }
        XCTAssertEqual(a.log, ["A.input"], "A never settles after its deadline")
    }

    /// [MCP-114] [MCP-84] `send_link` with `window` takes the window's turn
    /// like an input tool: it waits for the call ahead of it, sends
    /// `link.navigate`, then settles; a tap behind it waits for its answer.
    func testANavigationTakesTheWindowsTurn_MCP114() async {
        let queue = WindowActQueue()
        let order = SharedLog()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let nav = FakeActEnvironment(name: "N")
        nav.shared = order
        nav.navigateMs = 200
        let c = FakeActEnvironment(name: "C")
        c.shared = order
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        let navigation = Task {
            await MCPActRunner.run(MCPActMachine(path: .navigate, wait: .settle, observe: .tree),
                                   window: 3, queue: queue, deadline: .seconds(5), env: nav)
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(nav.log, [], "the navigation must wait for A's turn")
        a.release()
        _ = await first.value
        await untilTrue { !nav.log.isEmpty }
        let third = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .none, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: c)
        }
        let outcome = await navigation.value
        _ = await third.value
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300), tree: "{}")))
        XCTAssertEqual(nav.log, ["N.navigate", "N.settle"])
        XCTAssertEqual(order.lines, ["N.navigate", "N.navigated", "C.input"])
    }

    /// [MCP-114] [MCP-84] A deadline while `link.navigate` is out answers
    /// `timeout`, and the next call's input waits for the phone's answer.
    func testADeadlineWhileNavigatingHoldsTheTurn_MCP114() async {
        let queue = WindowActQueue()
        let order = SharedLog()
        let nav = FakeActEnvironment(name: "N")
        nav.shared = order
        nav.navigateMs = 400
        let c = FakeActEnvironment(name: "C")
        c.shared = order
        let navigation = Task {
            await MCPActRunner.run(MCPActMachine(path: .navigate, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .milliseconds(100), env: nav)
        }
        await untilTrue { !nav.log.isEmpty }
        let next = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .none, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: c)
        }
        let outcome = await navigation.value
        XCTAssertEqual(outcome, .fail("timeout"))
        _ = await next.value
        XCTAssertEqual(order.lines, ["N.navigate", "N.navigated", "C.input"])
        XCTAssertEqual(nav.log, ["N.navigate"], "a timed-out navigation never settles")
    }

    /// [MCP-114] [MCP-85] A window that is not live sends no `link.navigate`.
    func testANavigationOnAWindowNotLiveSendsNothing_MCP114() async {
        for (condition, code) in [(MCPActMachine.Condition.notReady, "not_ready"), (.gone, "no_window"),
                                  (.phoneOffline, "phone_offline")] {
            let nav = FakeActEnvironment(name: "N")
            nav.condition = condition
            let outcome = await MCPActRunner.run(MCPActMachine(path: .navigate, wait: .settle, observe: .tree),
                                                 window: 3, queue: WindowActQueue(), deadline: .seconds(5),
                                                 env: nav)
            XCTAssertEqual(outcome, .fail(code))
            XCTAssertEqual(nav.log, [], code)
        }
    }

    /// MCP-8: `waitedMs` counts from the settle's send, not from the call's start.
    func testTheDeadlineCountsOnlyTheSettlesWait_MCP8() async {
        let a = FakeActEnvironment(name: "A")
        a.inputMs = 150
        a.settleNeverAnswers = true
        let began = ContinuousClock.now
        let outcome = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                             window: 3, queue: WindowActQueue(),
                                             deadline: .milliseconds(300), env: a)
        let total = ContinuousClock.now - began
        guard case .answer(let answer) = outcome, let waited = answer.settle.waitedMs else {
            return XCTFail("\(outcome)")
        }
        XCTAssertEqual(answer.settle.reason, "deadline")
        // Against the call's own length, so a late timer cannot fail it.
        XCTAssertGreaterThanOrEqual(total - .milliseconds(waited), .milliseconds(145),
                                    "the 150 ms of input is not the settle's wait")
    }

    /// MCP-84: a connection that closes takes its queued calls with it:
    /// nothing is sent for them.
    func testAClientThatLeftSendsNothing_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let b = FakeActEnvironment(name: "B")
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a,
                                   client: MCPClientID(1))
        }
        await untilTrue { a.settleGate != nil }
        let second = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: b,
                                   client: MCPClientID(2))
        }
        for _ in 0..<20 { await Task.yield() }
        queue.clientGone(MCPClientID(2))
        let gone = await second.value
        XCTAssertEqual(gone, .fail("cancelled"))
        a.release()
        _ = await first.value
        XCTAssertEqual(b.log, [])
    }

    /// MCP-84: input_probe holds the window's turn like an input call.
    func testAProbeWaitsForTheWindowsTurn_MCP84() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        var probed = false
        let probe = Task { await queue.exclusive(window: 3, client: nil) { probed = true } }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(probed)
        a.release()
        _ = await first.value
        _ = await probe.value
        XCTAssertTrue(probed)
    }

    // MARK: Opening (T6, MCP-41)

    func testAnOpenThatIsAlreadyLiveSettlesAndReads_MCP41() async {
        let env = FakeActEnvironment(name: "O")
        env.openEvents = [.windowOpened, .firstFrame]
        let outcome = await MCPActRunner.run(MCPActMachine(opening: .settle, observe: .tree), window: 5,
                                             queue: nil, deadline: .seconds(5), env: env)
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(
            settle: MCPActMachine.Settle(state: "settled", waitedMs: 300), tree: "{}")))
        XCTAssertEqual(env.log, ["O.watch", "O.settle"])
        XCTAssertTrue(env.stoppedWatching)
    }

    func testAnOpenWaitsForItsFirstFrame_MCP41() async {
        let env = FakeActEnvironment(name: "O")
        env.openEvents = [.windowOpened]
        let call = Task { await MCPActRunner.run(MCPActMachine(opening: .settle, observe: .none), window: 5,
                                                 queue: nil, deadline: .seconds(5), env: env) }
        await untilTrue { env.openFeed != nil }
        XCTAssertEqual(env.log, ["O.watch"], "no settle before the first frame")
        env.openFeed?(.firstFrame)
        let outcome = await call.value
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(settle: MCPActMachine.Settle(state: "settled", waitedMs: 300))))
        XCTAssertEqual(env.log, ["O.watch", "O.settle"])
    }

    func testAnOpenThePhoneRefusedFails_MCP43() async {
        let env = FakeActEnvironment(name: "O")
        env.openEvents = [.openFailed("launch_failed")]
        let outcome = await MCPActRunner.run(MCPActMachine(opening: .settle, observe: .tree), window: 5,
                                             queue: nil, deadline: .seconds(5), env: env)
        XCTAssertEqual(outcome, .fail("launch_failed"))
        XCTAssertEqual(env.log, ["O.watch"])
    }

    func testAnOpenWhoseWindowClosesFailsNoWindow_MCP41() async {
        let env = FakeActEnvironment(name: "O")
        env.openEvents = [.windowOpened, .windowClosed(reason: "app_exited", by: "phone")]
        let outcome = await MCPActRunner.run(MCPActMachine(opening: .settle, observe: .tree), window: 5,
                                             queue: nil, deadline: .seconds(5), env: env)
        XCTAssertEqual(outcome, .fail("no_window"))
    }

    func testTheDeadlineInOpeningAnswersNotReady_MCP41() async {
        let env = FakeActEnvironment(name: "O")
        let outcome = await MCPActRunner.run(MCPActMachine(opening: .settle, observe: .tree), window: 5,
                                             queue: nil, deadline: .milliseconds(100), env: env)
        XCTAssertEqual(outcome, .answer(MCPActMachine.Answer(settle: MCPActMachine.Settle(state: "not_ready"),
                                                             state: "opening")))
        XCTAssertTrue(env.stoppedWatching)
    }

    // MARK: Cancelling one call, and timeout stages (MCP-123)

    /// [MCP-123] [MCP-84] `notifications/cancelled` for a call waiting for the
    /// window's turn: it leaves without sending, as a closed connection's call
    /// does, and the same connection's next call still runs.
    func testACancelledQueuedCallSendsNothing_MCP123() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let b = FakeActEnvironment(name: "B")
        let c = FakeActEnvironment(name: "C")
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a,
                                   client: MCPClientID(1), call: MCPCallID(1))
        }
        await untilTrue { a.settleGate != nil }
        let second = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: b,
                                   client: MCPClientID(2), call: MCPCallID(2))
        }
        for _ in 0..<20 { await Task.yield() }
        let third = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: c,
                                   client: MCPClientID(2), call: MCPCallID(3))
        }
        for _ in 0..<20 { await Task.yield() }
        let cancelledAt = ContinuousClock.now
        queue.cancel(MCPCallID(2))
        let cancelled = await second.value
        XCTAssertEqual(cancelled, .fail("cancelled"))
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, .milliseconds(500), "the cancel waited for the turn")
        a.release()
        _ = await first.value
        _ = await third.value
        XCTAssertEqual(b.log, [], "a cancelled call sent its input")
        XCTAssertEqual(c.log, ["C.input", "C.settle"], "the connection's other call did not run")
    }

    /// [MCP-123] [MCP-84] A cancelled call whose `ui.press` is out ends at
    /// once with no answer, and holds the window's turn until the phone has
    /// answered the press, as a closed connection's call does.
    func testACancelledRunningCallDrainsBeforeTheTurnIsFree_MCP123() async {
        let queue = WindowActQueue()
        let order = SharedLog()
        let a = FakeActEnvironment(name: "A")
        a.shared = order
        a.pressMs = 400
        let b = FakeActEnvironment(name: "B")
        b.shared = order
        let pressing = Task {
            await MCPActRunner.run(MCPActMachine(path: .press, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a,
                                   client: MCPClientID(1), call: MCPCallID(1))
        }
        await untilTrue { a.log == ["A.press"] }
        let next = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .none, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: b,
                                   client: MCPClientID(1), call: MCPCallID(2))
        }
        for _ in 0..<20 { await Task.yield() }
        let cancelledAt = ContinuousClock.now
        queue.cancel(MCPCallID(1))
        let outcome = await pressing.value
        XCTAssertEqual(outcome, .fail("cancelled"))
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, .milliseconds(200), "the cancel waited for the press")
        _ = await next.value
        XCTAssertEqual(order.lines, ["A.press", "A.pressed", "B.input"])
        XCTAssertEqual(a.log, ["A.press"], "a cancelled call settled")
    }

    /// [MCP-123] A `timeout` names where its bound ended the call: `queued`
    /// waiting for the window's turn, `input` with the press out or refused
    /// by the phone's own `timeout`; an answer names none.
    func testATimeoutNamesTheStageItEndedIn_MCP123() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        let b = FakeActEnvironment(name: "B")
        let queued = await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                            window: 3, queue: queue, deadline: .milliseconds(100), env: b)
        XCTAssertEqual(queued, .fail("timeout"))
        XCTAssertEqual(b.stages, [.queued])
        a.release()
        _ = await first.value
        XCTAssertEqual(a.stages, [], "an answer named a stage")

        let c = FakeActEnvironment(name: "C")
        c.pressMs = 400
        let late = await MCPActRunner.run(MCPActMachine(path: .press, wait: .settle, observe: .none),
                                          window: 4, queue: WindowActQueue(), deadline: .milliseconds(100), env: c)
        XCTAssertEqual(late, .fail("timeout"))
        XCTAssertEqual(c.stages, [.input])

        let d = FakeActEnvironment(name: "D")
        d.pressEvent = .pressFailed("timeout")
        let refused = await MCPActRunner.run(MCPActMachine(path: .press, wait: .settle, observe: .none),
                                             window: 5, queue: WindowActQueue(), deadline: .seconds(5), env: d)
        XCTAssertEqual(refused, .fail("timeout"))
        XCTAssertEqual(d.stages, [.input])
    }

    /// [MCP-123] [MCP-84] `input_probe`'s wait for the window's turn has a
    /// bound: past it nothing runs and the turn passes on as before.
    func testAProbeGivesUpAtItsBound_MCP123() async {
        let queue = WindowActQueue()
        let a = FakeActEnvironment(name: "A")
        a.holdSettle = true
        let first = Task {
            await MCPActRunner.run(MCPActMachine(path: .input, wait: .settle, observe: .none),
                                   window: 3, queue: queue, deadline: .seconds(5), env: a)
        }
        await untilTrue { a.settleGate != nil }
        var probed = false
        let started = ContinuousClock.now
        let result = await queue.exclusive(window: 3, client: nil, until: .now + .milliseconds(150)) {
            probed = true
        }
        guard case .timedOut = result else { return XCTFail("the probe ran or left: \(result)") }
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(1000), "the probe waited past its bound")
        XCTAssertFalse(probed)
        a.release()
        _ = await first.value
        let after = await queue.exclusive(window: 3, client: nil, until: .now + .seconds(1)) { true }
        guard case .ran(true) = after else { return XCTFail("the turn did not pass on: \(after)") }
    }
}
