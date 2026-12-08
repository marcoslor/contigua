// The server and shim lifecycles: every state × event, the launch and hello
// timeouts, the host's fallback to an in-process window, the ping/hang pause,
// the calm desktop [WIN-88] / A2 and a lost host [DOCK-19].

import XCTest
@testable import ContiguaCore

final class WindowHostMachinesTests: XCTestCase {
    // MARK: Server

    private func connectedServer(
        streams: [UInt32] = [1], lastPongAt: TimeInterval = 0,
        paused: Bool = false
    ) -> WindowHostServerMachine {
        WindowHostServerMachine(
            state: .connected(
                pid: 42, streams: streams, lastPongAt: lastPongAt,
                pausedForHang: paused))
    }

    func testOpenStreamBuffersTheStreamAndLaunchesTheShimOnce() {
        var machine = WindowHostServerMachine()
        XCTAssertEqual(
            machine.handle(.openStream(stream: 1, now: 0)),
            [.bufferStream(stream: 1), .ensureShim])
        XCTAssertEqual(machine.state, .launching(since: 0, pendingStreams: [1]))
        XCTAssertEqual(
            machine.handle(.openStream(stream: 2, now: 0.2)),
            [.bufferStream(stream: 2)])
        XCTAssertEqual(machine.state, .launching(since: 0, pendingStreams: [1, 2]))
        XCTAssertEqual(machine.handle(.openStream(stream: 1, now: 0.3)), [])
        XCTAssertEqual(machine.state, .launching(since: 0, pendingStreams: [1, 2]))
    }

    func testLaunchedThenHelloSendsWelcomeAndAttachesEveryPendingStream() {
        var machine = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: [1, 2]))
        XCTAssertEqual(machine.handle(.launched(pid: 42, now: 0.5)), [])
        XCTAssertEqual(machine.state, .awaitingHello(pid: 42, since: 0.5, pendingStreams: [1, 2]))
        XCTAssertEqual(
            machine.handle(.hello(pid: 42, now: 1)),
            [.sendWelcome, .attach(stream: 1), .attach(stream: 2)])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1, 2], lastPongAt: 1,
                pausedForHang: false))
    }

    func testHelloMayArriveBeforeTheLaunchNotification() {
        var machine = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: [3]))
        XCTAssertEqual(
            machine.handle(.hello(pid: 42, now: 1)),
            [.sendWelcome, .attach(stream: 3)])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [3], lastPongAt: 1,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.launched(pid: 42, now: 1.1)), [])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [3], lastPongAt: 1,
                pausedForHang: false))
    }

    func testAHelloFromAnotherPIDDoesNotBind() {
        var machine = WindowHostServerMachine(
            state: .awaitingHello(
                pid: 42, since: 0,
                pendingStreams: [1]))
        XCTAssertEqual(machine.handle(.hello(pid: 43, now: 1)), [])
        XCTAssertEqual(machine.state, .awaitingHello(pid: 42, since: 0, pendingStreams: [1]))
        XCTAssertEqual(
            machine.handle(.hello(pid: 42, now: 2)),
            [.sendWelcome, .attach(stream: 1)])
    }

    /// An idle host welcomes a shim the person launched (Dock, Spotlight) with
    /// no stream yet; the reopen's window attaches next (WIN-2).
    func testAnIdleHostWelcomesAManuallyLaunchedShim() {
        var machine = WindowHostServerMachine()
        XCTAssertEqual(machine.handle(.hello(pid: 77, now: 3)), [.sendWelcome])
        XCTAssertEqual(
            machine.state,
            .connected(pid: 77, streams: [], lastPongAt: 3, pausedForHang: false))
        XCTAssertEqual(
            machine.handle(.openStream(stream: 5, now: 3.5)),
            [.attach(stream: 5)])
        XCTAssertEqual(
            machine.state,
            .connected(pid: 77, streams: [5], lastPongAt: 3, pausedForHang: false))
    }

    /// A hello that fails its token, version or pid check is refused and its
    /// connection closed, and the launch keeps waiting for the right shim.
    func testARejectedHelloAnswersTheReasonAndClosesTheConnection() {
        var machine = WindowHostServerMachine(
            state: .awaitingHello(pid: 42, since: 0, pendingStreams: [1]))
        for reason in WindowHostRejectReason.allCases {
            XCTAssertEqual(
                machine.handle(.helloRejected(reason: reason)),
                [.sendReject(reason: reason), .closeConnection], "\(reason)")
            XCTAssertEqual(
                machine.state, .awaitingHello(pid: 42, since: 0, pendingStreams: [1]),
                "\(reason)")
        }
        // The right shim still binds afterwards.
        XCTAssertEqual(
            machine.handle(.hello(pid: 42, now: 2)),
            [.sendWelcome, .attach(stream: 1)])
    }

    /// The window never fails because its shim did: past the timeout the host
    /// hosts it in Contigua.app and forgets the launch.
    func testTheLaunchAndHelloTimeoutFallBackToHostingInProcess() {
        var launching = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: [1, 2]))
        XCTAssertEqual(launching.handle(.pingTick(now: 14.9)), [])
        XCTAssertEqual(launching.state, .launching(since: 0, pendingStreams: [1, 2]))
        XCTAssertEqual(
            launching.handle(.pingTick(now: 15)), [.hostInProcess(streams: [1, 2])])
        XCTAssertEqual(launching.state, .idle)
        // A later open starts a new launch.
        XCTAssertEqual(
            launching.handle(.openStream(stream: 3, now: 20)),
            [.bufferStream(stream: 3), .ensureShim])

        // The handshake clock starts when the launch is reported.
        var awaiting = WindowHostServerMachine(
            state: .launching(since: 0, pendingStreams: [1]))
        XCTAssertEqual(awaiting.handle(.launched(pid: 42, now: 10)), [])
        XCTAssertEqual(awaiting.handle(.pingTick(now: 24.9)), [])
        XCTAssertEqual(awaiting.handle(.pingTick(now: 25)), [.hostInProcess(streams: [1])])
        XCTAssertEqual(awaiting.state, .idle)
    }

    /// A launch that reports no process opens the windows in Contigua.app at
    /// once instead of waiting out the 15 s timeout; anywhere else it is
    /// stale and changes nothing.
    func testAFailedLaunchHostsInProcessAtOnce() {
        var launching = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: [1, 2]))
        XCTAssertEqual(launching.handle(.launchFailed), [.hostInProcess(streams: [1, 2])])
        XCTAssertEqual(launching.state, .idle)

        var empty = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: []))
        XCTAssertEqual(empty.handle(.launchFailed), [])
        XCTAssertEqual(empty.state, .idle)

        for state in [
            WindowHostServerMachine.State.idle,
            .awaitingHello(pid: 42, since: 0, pendingStreams: [1]),
            .connected(pid: 42, streams: [1], lastPongAt: 0, pausedForHang: false),
            .draining(pid: 42, since: 0),
            .gone,
        ] {
            var machine = WindowHostServerMachine(state: state)
            XCTAssertEqual(machine.handle(.launchFailed), [], "\(state)")
            XCTAssertEqual(machine.state, state, "\(state)")
        }
    }

    func testConnectedOpenStreamAttachesAndDuplicateIsIgnored() {
        var machine = connectedServer(streams: [1])
        XCTAssertEqual(machine.handle(.openStream(stream: 2, now: 3)), [.attach(stream: 2)])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1, 2], lastPongAt: 0,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.openStream(stream: 2, now: 4)), [])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1, 2], lastPongAt: 0,
                pausedForHang: false))
    }

    /// A2: a stream the phone ended detaches its window, and an empty shim
    /// stays connected — the shim owns when it quits, never the host.
    func testDetachingTheLastStreamKeepsTheShimConnected() {
        var machine = connectedServer(streams: [1, 2])
        XCTAssertEqual(machine.handle(.detachStream(stream: 1, now: 3)), [.detach(stream: 1)])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [2], lastPongAt: 0,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.detachStream(stream: 2, now: 4)), [.detach(stream: 2)])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [], lastPongAt: 0,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.detachStream(stream: 2, now: 5)), [])
    }

    /// A2: the person's ⌘W is the phone's `window.close`, and an empty shim
    /// stays connected for its calm-desktop exit.
    func testAShimWindowClosedClosesThePhoneStreamAndKeepsTheShim() {
        var machine = connectedServer(streams: [7])
        XCTAssertEqual(
            machine.handle(.shimWindowClosed(stream: 7, now: 3)), [.closePhoneStream(stream: 7)])
        XCTAssertEqual(
            machine.state,
            .connected(pid: 42, streams: [], lastPongAt: 0, pausedForHang: false))
        XCTAssertEqual(machine.handle(.shimWindowClosed(stream: 7, now: 4)), [])

        var several = connectedServer(streams: [7, 8])
        XCTAssertEqual(
            several.handle(.shimWindowClosed(stream: 7, now: 3)), [.closePhoneStream(stream: 7)])
        XCTAssertEqual(
            several.state,
            .connected(
                pid: 42, streams: [8], lastPongAt: 0,
                pausedForHang: false))
    }

    func testPingTicksPauseAHangOnceAndTheNextPongResumes() {
        var machine = connectedServer(lastPongAt: 0)
        XCTAssertEqual(machine.handle(.pingTick(now: 1)), [.ping])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1], lastPongAt: 0,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.pingTick(now: 5)), [.ping, .pauseStreams(streams: [1])])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1], lastPongAt: 0,
                pausedForHang: true))
        XCTAssertEqual(machine.handle(.pingTick(now: 6)), [.ping])
        XCTAssertEqual(machine.handle(.pong(now: 6.5)), [.resumeStreams(streams: [1])])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1], lastPongAt: 6.5,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.pingTick(now: 7.5)), [.ping])
    }

    func testAPongBeforeTheHangOnlyRefreshesTheClock() {
        var machine = connectedServer(lastPongAt: 0)
        XCTAssertEqual(machine.handle(.pong(now: 4)), [])
        XCTAssertEqual(
            machine.state,
            .connected(
                pid: 42, streams: [1], lastPongAt: 4,
                pausedForHang: false))
        XCTAssertEqual(machine.handle(.pingTick(now: 8)), [.ping])
        XCTAssertEqual(machine.handle(.pingTick(now: 9)), [.ping, .pauseStreams(streams: [1])])
    }

    /// [DOCK-19] A shim that exits ends every live state, and the phone is told
    /// which streams its windows stood for (quit ↔ close).
    func testDOCK19_AShimExitEndsEveryLiveStateAndClosesItsStreams() {
        let live: [(WindowHostServerMachine.State, [WindowHostServerMachine.Action])] = [
            (.launching(since: 0, pendingStreams: [1]), [.closePhoneStreams([1])]),
            (
                .awaitingHello(pid: 42, since: 0, pendingStreams: [1]),
                [.closePhoneStreams([1])]
            ),
            (
                .connected(pid: 42, streams: [1, 2], lastPongAt: 0, pausedForHang: false),
                [.closePhoneStreams([1, 2])]
            ),
            (.draining(pid: 42, since: 0), []),
        ]
        for (state, actions) in live {
            var machine = WindowHostServerMachine(state: state)
            XCTAssertEqual(machine.handle(.shimExited), actions, "\(state)")
            XCTAssertEqual(machine.state, .gone, "\(state)")
        }

        var empty = connectedServer(streams: [])
        XCTAssertEqual(empty.handle(.shimExited), [])
        XCTAssertEqual(empty.state, .gone)

        var idle = WindowHostServerMachine()
        XCTAssertEqual(idle.handle(.shimExited), [])
        XCTAssertEqual(idle.state, .idle)
        var gone = WindowHostServerMachine(state: .gone)
        XCTAssertEqual(gone.handle(.shimExited), [])
        XCTAssertEqual(gone.state, .gone)
    }

    func testHostShutdownDrainsAKnownShimStopsALaunchAndForgetsAnIdleOne() {
        for state in [
            WindowHostServerMachine.State.awaitingHello(pid: 42, since: 0, pendingStreams: []),
            .connected(pid: 42, streams: [1], lastPongAt: 0, pausedForHang: false),
        ] {
            var machine = WindowHostServerMachine(state: state)
            XCTAssertEqual(machine.handle(.hostShutdown(now: 9)), [.sendShutdown], "\(state)")
            XCTAssertEqual(machine.state, .draining(pid: 42, since: 9), "\(state)")
        }

        var launching = WindowHostServerMachine(state: .launching(since: 0, pendingStreams: [1]))
        XCTAssertEqual(launching.handle(.hostShutdown(now: 9)), [.stopLaunch])
        XCTAssertEqual(launching.state, .gone)

        var idle = WindowHostServerMachine()
        XCTAssertEqual(idle.handle(.hostShutdown(now: 9)), [])
        XCTAssertEqual(idle.state, .gone)
    }

    /// A draining machine waits for the shim's exit; a shim that never exits
    /// is forgotten after the launch timeout.
    func testDrainingEndsOnTheShimExitOrTheTimeout() {
        var exited = WindowHostServerMachine(state: .draining(pid: 42, since: 0))
        XCTAssertEqual(exited.handle(.shimExited), [])
        XCTAssertEqual(exited.state, .gone)

        var timedOut = WindowHostServerMachine(state: .draining(pid: 42, since: 0))
        XCTAssertEqual(timedOut.handle(.pingTick(now: 14.9)), [])
        XCTAssertEqual(timedOut.state, .draining(pid: 42, since: 0))
        XCTAssertEqual(timedOut.handle(.pingTick(now: 15)), [])
        XCTAssertEqual(timedOut.state, .gone)

        var opened = WindowHostServerMachine(state: .draining(pid: 42, since: 0))
        XCTAssertEqual(opened.handle(.openStream(stream: 5, now: 1)), [])
        XCTAssertEqual(opened.state, .draining(pid: 42, since: 0))
    }

    func testEveryServerStateAndEventIsCovered() {
        let states: [WindowHostServerMachine.State] = [
            .idle,
            .launching(since: 0, pendingStreams: [5]),
            .awaitingHello(pid: 42, since: 0, pendingStreams: [5]),
            .connected(pid: 42, streams: [5], lastPongAt: 0, pausedForHang: false),
            .draining(pid: 42, since: 0),
            .gone,
        ]
        let events: [WindowHostServerMachine.Event] = [
            .openStream(stream: 5, now: 10),
            .launched(pid: 42, now: 10),
            .launchFailed,
            .hello(pid: 42, now: 10),
            .helloRejected(reason: .badToken),
            .detachStream(stream: 5, now: 10),
            .shimWindowClosed(stream: 5, now: 10),
            .shimExited,
            .pingTick(now: 10),
            .pong(now: 10),
            .hostShutdown(now: 10),
        ]
        for state in states {
            for event in events {
                let (next, actions) = WindowHostServerMachine.transition(state, event)
                var machine = WindowHostServerMachine(state: state)
                XCTAssertEqual(machine.handle(event), actions, "\(state) \(event)")
                XCTAssertEqual(machine.state, next, "\(state) \(event)")
                if state == .gone {
                    XCTAssertEqual(next, .gone, "\(event)")
                    XCTAssertEqual(actions, [], "\(event)")
                }
            }
        }
    }

    // MARK: Shim

    func testStartConnects() {
        var machine = WindowHostShimMachine()
        XCTAssertEqual(machine.handle(.start(automatic: false, hostSeen: false, now: 0)), [.connect])
        XCTAssertEqual(
            machine.state,
            .connecting(automatic: false, since: 0, hostSeen: false, isAppActive: false))
    }

    /// A Dock launch of an app whose host already runs starts seen: [DOCK-19]
    /// applies from the first tick.
    func testDOCK19_ADockLaunchOfARunningHostStartsSeen() {
        var machine = WindowHostShimMachine()
        XCTAssertEqual(machine.handle(.start(automatic: false, hostSeen: true, now: 0)), [.connect])
        XCTAssertEqual(
            machine.state,
            .connecting(automatic: false, since: 0, hostSeen: true, isAppActive: false))
        XCTAssertEqual(machine.handle(.socketEOF), [.closeAllWindows, .exit(0)])
        XCTAssertEqual(machine.state, .exiting)
    }

    func testAnAutomaticLaunchNeverStartsTheHost() {
        var machine = WindowHostShimMachine(
            state: .connecting(
                automatic: true, since: 0,
                hostSeen: false, isAppActive: false))
        XCTAssertEqual(machine.handle(.tick(now: 10)), [.retryConnect])
        XCTAssertEqual(
            machine.state,
            .connecting(automatic: true, since: 0, hostSeen: false, isAppActive: false))
    }

    func testAManualLaunchStartsTheHostAfterTwoSeconds() {
        var machine = WindowHostShimMachine(
            state: .connecting(
                automatic: false, since: 0,
                hostSeen: false, isAppActive: false))
        XCTAssertEqual(machine.handle(.tick(now: 1.9)), [.retryConnect])
        XCTAssertEqual(machine.handle(.tick(now: 2)), [.launchHost, .retryConnect])
        XCTAssertEqual(
            machine.state,
            .connecting(automatic: false, since: 0, hostSeen: true, isAppActive: false))
        XCTAssertEqual(machine.handle(.tick(now: 3)), [.retryConnect])
    }

    func testNoAnswerQuitsAfterThirtySeconds() {
        var connecting = WindowHostShimMachine(
            state: .connecting(
                automatic: false, since: 0,
                hostSeen: true, isAppActive: false))
        XCTAssertEqual(connecting.handle(.tick(now: 29.9)), [.retryConnect])
        XCTAssertEqual(connecting.handle(.tick(now: 30)), [.exit(0)])
        XCTAssertEqual(connecting.state, .exiting)

        var awaiting = WindowHostShimMachine(
            state: .awaitingWelcome(
                automatic: false, since: 0,
                hostSeen: true, isAppActive: false))
        XCTAssertEqual(awaiting.handle(.tick(now: 29.9)), [])
        XCTAssertEqual(awaiting.handle(.tick(now: 30)), [.exit(0)])
        XCTAssertEqual(awaiting.state, .exiting)
    }

    func testSocketConnectedSendsHelloAndAnAutomaticWelcomeActivates() {
        var machine = WindowHostShimMachine(
            state: .connecting(
                automatic: true, since: 0,
                hostSeen: false, isAppActive: false))
        XCTAssertEqual(machine.handle(.socketConnected(now: 1)), [.sendHello])
        XCTAssertEqual(
            machine.state,
            .awaitingWelcome(automatic: true, since: 1, hostSeen: true, isAppActive: false))
        XCTAssertEqual(machine.handle(.welcome(now: 1.2)), [])
        XCTAssertEqual(machine.state, .active(streams: [], isAppActive: false))
    }

    /// A manual (Dock, Spotlight) launch has no window: the shim asks the host
    /// to reopen the app (WIN-2). An automatic launch already has one.
    func testAManualLaunchAsksTheHostToReopenOnWelcome() {
        var machine = WindowHostShimMachine(
            state: .awaitingWelcome(
                automatic: false, since: 0,
                hostSeen: true, isAppActive: true))
        XCTAssertEqual(machine.handle(.welcome(now: 1)), [.notifyHostReopen])
        XCTAssertEqual(machine.state, .active(streams: [], isAppActive: true))
    }

    /// The app's active state before `welcome` is not lost: A2's calm desktop
    /// must not quit a window whose app is active.
    func testTheActiveStateBeforeWelcomeIsCarried() {
        var machine = WindowHostShimMachine(
            state: .connecting(
                automatic: true, since: 0,
                hostSeen: true, isAppActive: false))
        XCTAssertEqual(machine.handle(.appBecameActive), [])
        XCTAssertEqual(
            machine.state,
            .connecting(automatic: true, since: 0, hostSeen: true, isAppActive: true))
        XCTAssertEqual(machine.handle(.socketConnected(now: 1)), [.sendHello])
        XCTAssertEqual(
            machine.state,
            .awaitingWelcome(automatic: true, since: 1, hostSeen: true, isAppActive: true))
        XCTAssertEqual(machine.handle(.appResignedActive), [])
        XCTAssertEqual(
            machine.state,
            .awaitingWelcome(automatic: true, since: 1, hostSeen: true, isAppActive: false))
        XCTAssertEqual(machine.handle(.appBecameActive), [])
        XCTAssertEqual(machine.handle(.welcome(now: 2)), [])
        XCTAssertEqual(machine.state, .active(streams: [], isAppActive: true))
    }

    /// A `reject` ends the shim at once: a bad_version bundle is rebuilt by the
    /// next refresh (DOCK-18).
    func testARejectInAwaitingWelcomeQuits() {
        for reason in WindowHostRejectReason.allCases {
            var rejected = WindowHostShimMachine(
                state: .awaitingWelcome(
                    automatic: true, since: 0,
                    hostSeen: true, isAppActive: false))
            XCTAssertEqual(rejected.handle(.rejected(reason: reason)), [.exit(0)], "\(reason)")
            XCTAssertEqual(rejected.state, .exiting, "\(reason)")
        }
    }

    func testAttachAndCloseOneOfTwoKeepsTheShimActive() {
        var machine = WindowHostShimMachine(state: .active(streams: [1, 2], isAppActive: false))
        XCTAssertEqual(
            machine.handle(.attach(stream: 3)),
            [.openWindow(stream: 3), .sendOpenedAck(stream: 3)])
        XCTAssertEqual(machine.state, .active(streams: [1, 2, 3], isAppActive: false))
        XCTAssertEqual(machine.handle(.attach(stream: 2)), [])
        XCTAssertEqual(machine.state, .active(streams: [1, 2, 3], isAppActive: false))
        XCTAssertEqual(
            machine.handle(.localWindowClosed(stream: 2)),
            [.notifyHostWindowClosed(stream: 2)])
        XCTAssertEqual(machine.state, .active(streams: [1, 3], isAppActive: false))
    }

    /// [WIN-88] An active app's last window leaves the desktop calm: the shim
    /// stays in draining, windowless, and exits on resignation or a lost host.
    func testWIN88_TheLastWindowOfAnActiveAppDrainsWithoutExiting() {
        var machine = WindowHostShimMachine(state: .active(streams: [1], isAppActive: true))
        XCTAssertEqual(
            machine.handle(.localWindowClosed(stream: 1)),
            [.notifyHostWindowClosed(stream: 1)])
        XCTAssertEqual(machine.state, .draining(isAppActive: true))
        XCTAssertEqual(machine.handle(.appResignedActive), [.exit(0)])
        XCTAssertEqual(machine.state, .exiting)
    }

    /// [WIN-88] An inactive app's last window has nothing to show and exits.
    func testWIN88_TheLastWindowOfAnInactiveAppExitsImmediately() {
        var machine = WindowHostShimMachine(state: .active(streams: [1], isAppActive: false))
        XCTAssertEqual(
            machine.handle(.localWindowClosed(stream: 1)),
            [.notifyHostWindowClosed(stream: 1), .exit(0)])
        XCTAssertEqual(machine.state, .exiting)
    }

    /// A host detach closes the window locally and never echoes a close back.
    func testDetachClosesTheWindowWithoutTellingTheHostAgain() {
        var machine = WindowHostShimMachine(state: .active(streams: [1, 2], isAppActive: true))
        XCTAssertEqual(machine.handle(.detach(stream: 1)), [.closeWindow(stream: 1)])
        XCTAssertEqual(machine.state, .active(streams: [2], isAppActive: true))
        XCTAssertEqual(
            machine.handle(.detach(stream: 2)), [.closeWindow(stream: 2)])
        XCTAssertEqual(machine.state, .draining(isAppActive: true))

        var inactive = WindowHostShimMachine(state: .active(streams: [1], isAppActive: false))
        XCTAssertEqual(
            inactive.handle(.detach(stream: 1)), [.closeWindow(stream: 1), .exit(0)])
        XCTAssertEqual(inactive.state, .exiting)

        var unknown = WindowHostShimMachine(state: .active(streams: [1], isAppActive: true))
        XCTAssertEqual(unknown.handle(.detach(stream: 9)), [])
        XCTAssertEqual(unknown.state, .active(streams: [1], isAppActive: true))
    }

    /// [WIN-88] A drained shim comes back when the host attaches a window; a
    /// Dock click only asks the host to open or raise (WIN-2).
    func testWIN88_ADrainedShimComesBackOnAttachAndReopenStaysDraining() {
        var attached = WindowHostShimMachine(state: .draining(isAppActive: true))
        XCTAssertEqual(
            attached.handle(.attach(stream: 3)),
            [.openWindow(stream: 3), .sendOpenedAck(stream: 3)])
        XCTAssertEqual(attached.state, .active(streams: [3], isAppActive: true))

        var reopened = WindowHostShimMachine(state: .draining(isAppActive: true))
        XCTAssertEqual(reopened.handle(.reopen), [.notifyHostReopen])
        XCTAssertEqual(reopened.state, .draining(isAppActive: true))
    }

    func testADrainedShimKeepsItsActiveFlag() {
        var machine = WindowHostShimMachine(state: .draining(isAppActive: false))
        XCTAssertEqual(machine.handle(.appBecameActive), [])
        XCTAssertEqual(machine.state, .draining(isAppActive: true))
        XCTAssertEqual(machine.handle(.localWindowClosed(stream: 9)), [])
        XCTAssertEqual(machine.state, .draining(isAppActive: true))
    }

    /// [DOCK-19] A lost host takes every shim window with it, and a host the
    /// shim never saw is not news.
    func testDOCK19_ALostHostQuitsWithEveryWindowClosed() {
        let live: [WindowHostShimMachine.State] = [
            .connecting(automatic: false, since: 0, hostSeen: true, isAppActive: false),
            .awaitingWelcome(automatic: true, since: 0, hostSeen: true, isAppActive: true),
            .active(streams: [1], isAppActive: true),
            .active(streams: [1], isAppActive: false),
            .draining(isAppActive: true),
            .draining(isAppActive: false),
        ]
        for state in live {
            for event in [WindowHostShimMachine.Event.socketEOF, .hostExited] {
                var machine = WindowHostShimMachine(state: state)
                XCTAssertEqual(machine.handle(event), [.closeAllWindows, .exit(0)], "\(state) \(event)")
                XCTAssertEqual(machine.state, .exiting, "\(state) \(event)")
            }
        }

        var unseen = WindowHostShimMachine(
            state: .connecting(
                automatic: false, since: 0,
                hostSeen: false, isAppActive: false))
        for event in [WindowHostShimMachine.Event.socketEOF, .hostExited] {
            XCTAssertEqual(unseen.handle(event), [], "\(event)")
            XCTAssertEqual(
                unseen.state,
                .connecting(automatic: false, since: 0, hostSeen: false, isAppActive: false),
                "\(event)")
        }
    }

    func testAQuitRequestClosesEveryWindow() {
        var active = WindowHostShimMachine(state: .active(streams: [1, 2], isAppActive: true))
        XCTAssertEqual(active.handle(.quitRequested), [.sendQuit, .closeAllWindows, .exit(0)])
        XCTAssertEqual(active.state, .exiting)

        // A windowless shim has no window to close, but still tells the host.
        var draining = WindowHostShimMachine(state: .draining(isAppActive: true))
        XCTAssertEqual(draining.handle(.quitRequested), [.sendQuit, .exit(0)])
        XCTAssertEqual(draining.state, .exiting)

        var starting = WindowHostShimMachine()
        XCTAssertEqual(starting.handle(.quitRequested), [.closeAllWindows, .exit(0)])
        XCTAssertEqual(starting.state, .exiting)
    }

    func testEveryShimStateAndEventIsCovered() {
        let states: [WindowHostShimMachine.State] = [
            .starting,
            .connecting(automatic: false, since: 0, hostSeen: false, isAppActive: false),
            .connecting(automatic: true, since: 0, hostSeen: true, isAppActive: true),
            .awaitingWelcome(automatic: false, since: 0, hostSeen: true, isAppActive: true),
            .active(streams: [5], isAppActive: true),
            .active(streams: [5], isAppActive: false),
            .draining(isAppActive: true),
            .draining(isAppActive: false),
            .exiting,
        ]
        let events: [WindowHostShimMachine.Event] = [
            .start(automatic: false, hostSeen: false, now: 10),
            .socketConnected(now: 10),
            .welcome(now: 10),
            .rejected(reason: .badVersion),
            .attach(stream: 5),
            .localWindowClosed(stream: 5),
            .detach(stream: 5),
            .appBecameActive,
            .appResignedActive,
            .reopen,
            .quitRequested,
            .socketEOF,
            .hostExited,
            .tick(now: 10),
        ]
        for state in states {
            for event in events {
                let (next, actions) = WindowHostShimMachine.transition(state, event)
                var machine = WindowHostShimMachine(state: state)
                XCTAssertEqual(machine.handle(event), actions, "\(state) \(event)")
                XCTAssertEqual(machine.state, next, "\(state) \(event)")
                if state == .exiting {
                    XCTAssertEqual(next, .exiting, "\(event)")
                    XCTAssertEqual(actions, [], "\(event)")
                }
            }
        }
    }

    func testTheLifecycleConstantsAreTheV1Values() {
        XCTAssertEqual(WindowHostServerMachine.launchTimeout, 15)
        XCTAssertEqual(WindowHostServerMachine.pingInterval, 1)
        XCTAssertEqual(WindowHostServerMachine.hangPauseAfter, 5)
        XCTAssertEqual(WindowHostShimMachine.launchHostAfter, 2)
        XCTAssertEqual(WindowHostShimMachine.noAnswerQuitAfter, 30)
    }
}
