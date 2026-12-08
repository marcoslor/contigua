// The two WindowHostWire lifecycles, each a pure `(state, event) -> (state,
// actions)`:
//
// - WindowHostServerMachine is the host's side of one (deviceId, pkg) shim:
//   launch it, wait for its hello, keep its streams, ping it, pause a hung
//   shim and drain it when the host shuts down. A stream that leaves does not
//   end the shim: the shim owns the calm-desktop exit (WIN-88, A2 in
//   docs/design/window-host.md).
// - WindowHostShimMachine is the shim's side: connect, wait for welcome, host
//   windows, and leave the desktop calm when the last one closes (WIN-88); a
//   lost host never leaves a Dock icon behind (DOCK-19).
//
// Time arrives as events (`now` on ticks), never read inside. A pair the
// design table does not list leaves the state unchanged with no action.

import Foundation

public struct WindowHostServerMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case launching(since: TimeInterval, pendingStreams: [UInt32])
        case awaitingHello(pid: Int32, since: TimeInterval, pendingStreams: [UInt32])
        case connected(pid: Int32, streams: [UInt32], lastPongAt: TimeInterval, pausedForHang: Bool)
        case draining(pid: Int32, since: TimeInterval)
        case gone
    }

    public enum Event: Equatable, Sendable {
        case openStream(stream: UInt32, now: TimeInterval)
        case launched(pid: Int32, now: TimeInterval)
        /// The launch reported no process (the bundle could not be built or
        /// opened): there is no shim to wait for.
        case launchFailed
        /// A `hello` whose `pid`, `v` and `token` all matched.
        case hello(pid: Int32, now: TimeInterval)
        /// A `hello` that failed its token, version or pid check: the host
        /// answers the reason and closes, and its lifecycle does not change.
        case helloRejected(reason: WindowHostRejectReason)
        case detachStream(stream: UInt32, now: TimeInterval)
        case shimWindowClosed(stream: UInt32, now: TimeInterval)
        case shimExited
        case pingTick(now: TimeInterval)
        case pong(now: TimeInterval)
        case hostShutdown(now: TimeInterval)
    }

    public enum Action: Equatable, Sendable {
        /// Keep the stream's latest config and GOP in the host until a shim
        /// attaches; draining a buffer that `needsKeyframe` also asks the
        /// phone for one (WindowHostGopBuffer).
        case bufferStream(stream: UInt32)
        /// Launch the shim, or build its bundle with the best icon and launch.
        case ensureShim
        case sendWelcome
        /// Make the shim's window, then send it the config and the buffered GOP.
        case attach(stream: UInt32)
        case sendReject(reason: WindowHostRejectReason)
        case closeConnection
        /// The shim never came: the window opens in `Contigua.app` instead.
        case hostInProcess(streams: [UInt32])
        /// The stream ended phone-side: the shim closes that window.
        case detach(stream: UInt32)
        /// The phone's `window.close` for a window the shim closed.
        case closePhoneStream(stream: UInt32)
        case closePhoneStreams([UInt32])
        case ping
        /// No pong for `hangPauseAfter`: pause the shim's streams.
        case pauseStreams(streams: [UInt32])
        /// The first pong after a hang: resume the shim's streams.
        case resumeStreams(streams: [UInt32])
        case sendShutdown
        /// Stop a launch in flight: the host is quitting.
        case stopLaunch
    }

    /// A shim that has not launched by then is given up.
    public static let launchTimeout: TimeInterval = 15
    /// The host pings a connected shim at this interval.
    public static let pingInterval: TimeInterval = 1
    /// No pong for this long pauses the shim's streams until one arrives.
    public static let hangPauseAfter: TimeInterval = 5

    public private(set) var state: State

    public init(state: State = .idle) {
        self.state = state
    }

    @discardableResult
    public mutating func handle(_ event: Event) -> [Action] {
        let (next, actions) = Self.transition(state, event)
        state = next
        return actions
    }

    /// The one transition function: every state × event pair is written out.
    public static func transition(_ state: State, _ event: Event) -> (State, [Action]) {
        switch state {
        case .idle:
            switch event {
            case .openStream(let stream, let now):
                return (
                    .launching(since: now, pendingStreams: [stream]),
                    [.bufferStream(stream: stream), .ensureShim]
                )
            case .hello(let pid, let now):
                // A shim the person launched (Dock, Spotlight) or a late one:
                // welcome it with no stream yet; the app's window attaches
                // when the reopen reaches the host (WIN-2).
                return (
                    .connected(pid: pid, streams: [], lastPongAt: now, pausedForHang: false),
                    [.sendWelcome]
                )
            case .hostShutdown:
                return (.gone, [])
            case .launched, .launchFailed, .helloRejected, .detachStream, .shimWindowClosed,
                .shimExited, .pingTick, .pong:
                return (.idle, [])
            }

        case .launching(let since, let pending):
            switch event {
            case .openStream(let stream, _):
                guard !pending.contains(stream) else { return (state, []) }
                return (
                    .launching(since: since, pendingStreams: pending + [stream]),
                    [.bufferStream(stream: stream)]
                )
            case .launched(let pid, let now):
                // The handshake clock starts when the launch was reported; a
                // launch that never reports is timed out by `.launching`'s own
                // `since` above.
                return (.awaitingHello(pid: pid, since: now, pendingStreams: pending), [])
            case .launchFailed:
                // Never wait 15 s for a shim that will not come: the windows
                // open in Contigua.app at once.
                return (.idle, pending.isEmpty ? [] : [.hostInProcess(streams: pending)])
            case .hello(let pid, let now):
                // The shim connected before the launch notification arrived.
                return (
                    .connected(pid: pid, streams: pending, lastPongAt: now, pausedForHang: false),
                    welcomeAndAttach(pending)
                )
            case .detachStream(let stream, _):
                guard pending.contains(stream) else { return (state, []) }
                return (
                    .launching(since: since, pendingStreams: pending.filter { $0 != stream }), []
                )
            case .helloRejected, .shimWindowClosed, .pong:
                return (state, [])
            case .shimExited:
                // Quit ↔ close: the streams its windows stood for end with it.
                return (.gone, pending.isEmpty ? [] : [.closePhoneStreams(pending)])
            case .pingTick(let now):
                guard now - since >= launchTimeout else { return (state, []) }
                // Never fail the person's open because its shim did: the
                // window opens in Contigua.app.
                return (.idle, [.hostInProcess(streams: pending)])
            case .hostShutdown:
                // No pid is known yet, so there is no shim to ask.
                return (.gone, [.stopLaunch])
            }

        case .awaitingHello(let pid, let since, let pending):
            switch event {
            case .openStream(let stream, _):
                guard !pending.contains(stream) else { return (state, []) }
                return (
                    .awaitingHello(pid: pid, since: since, pendingStreams: pending + [stream]),
                    [.bufferStream(stream: stream)]
                )
            case .hello(let helloPid, let now):
                guard helloPid == pid else { return (state, []) }
                return (
                    .connected(pid: pid, streams: pending, lastPongAt: now, pausedForHang: false),
                    welcomeAndAttach(pending)
                )
            case .helloRejected(let reason):
                // The token or version check failed: refuse and close, and
                // keep waiting for the shim this launch asked for.
                return (state, [.sendReject(reason: reason), .closeConnection])
            case .launched, .launchFailed, .shimWindowClosed, .pong:
                return (state, [])
            case .detachStream(let stream, _):
                guard pending.contains(stream) else { return (state, []) }
                return (
                    .awaitingHello(pid: pid, since: since, pendingStreams: pending.filter { $0 != stream }),
                    []
                )
            case .shimExited:
                return (.gone, pending.isEmpty ? [] : [.closePhoneStreams(pending)])
            case .pingTick(let now):
                guard now - since >= launchTimeout else { return (state, []) }
                return (.idle, [.hostInProcess(streams: pending)])
            case .hostShutdown(let now):
                return (.draining(pid: pid, since: now), [.sendShutdown])
            }

        case .connected(let pid, let streams, let lastPongAt, let paused):
            switch event {
            case .openStream(let stream, _):
                guard !streams.contains(stream) else { return (state, []) }
                return (
                    .connected(
                        pid: pid, streams: streams + [stream], lastPongAt: lastPongAt,
                        pausedForHang: paused), [.attach(stream: stream)]
                )
            case .launched, .launchFailed, .hello, .helloRejected:
                return (state, [])
            case .detachStream(let stream, _):
                guard streams.contains(stream) else { return (state, []) }
                // A2: an empty shim stays connected and alive. The shim decides
                // when to quit (calm desktop for the person, at once when the
                // phone ended it), so the host never closes it here.
                return (
                    .connected(
                        pid: pid, streams: streams.filter { $0 != stream },
                        lastPongAt: lastPongAt, pausedForHang: paused), [.detach(stream: stream)]
                )
            case .shimWindowClosed(let stream, _):
                guard streams.contains(stream) else { return (state, []) }
                return (
                    .connected(
                        pid: pid, streams: streams.filter { $0 != stream },
                        lastPongAt: lastPongAt, pausedForHang: paused),
                    [.closePhoneStream(stream: stream)]
                )
            case .shimExited:
                return (.gone, streams.isEmpty ? [] : [.closePhoneStreams(streams)])
            case .pingTick(let now):
                var actions: [Action] = [.ping]
                if !paused, now - lastPongAt >= hangPauseAfter {
                    actions.append(.pauseStreams(streams: streams))
                    return (
                        .connected(
                            pid: pid, streams: streams, lastPongAt: lastPongAt,
                            pausedForHang: true), actions
                    )
                }
                return (state, actions)
            case .pong(let now):
                let next = State.connected(
                    pid: pid, streams: streams, lastPongAt: now, pausedForHang: false)
                return (next, paused ? [.resumeStreams(streams: streams)] : [])
            case .hostShutdown(let now):
                return (.draining(pid: pid, since: now), [.sendShutdown])
            }

        case .draining(_, let since):
            switch event {
            case .shimExited:
                return (.gone, [])
            case .pingTick(let now):
                guard now - since >= launchTimeout else { return (state, []) }
                return (.gone, [])
            case .openStream, .launched, .launchFailed, .hello, .helloRejected, .detachStream,
                .shimWindowClosed, .pong, .hostShutdown:
                return (state, [])
            }

        case .gone:
            return (.gone, [])
        }
    }

    private static func welcomeAndAttach(_ streams: [UInt32]) -> [Action] {
        [.sendWelcome] + streams.map { .attach(stream: $0) }
    }
}

public struct WindowHostShimMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case starting
        case connecting(automatic: Bool, since: TimeInterval, hostSeen: Bool, isAppActive: Bool)
        case awaitingWelcome(
            automatic: Bool, since: TimeInterval, hostSeen: Bool, isAppActive: Bool)
        case active(streams: Set<UInt32>, isAppActive: Bool)
        case draining(isAppActive: Bool)
        case exiting
    }

    public enum Event: Equatable, Sendable {
        /// The shim is up. `hostSeen` is true when the host was already running
        /// (a Dock or Spotlight launch of a running app), so DOCK-19 applies
        /// from the first tick.
        case start(automatic: Bool, hostSeen: Bool, now: TimeInterval)
        case socketConnected(now: TimeInterval)
        case welcome(now: TimeInterval)
        case rejected(reason: WindowHostRejectReason)
        case attach(stream: UInt32)
        /// The person closed the window (⌘W, the close light, the cover's
        /// Close): the host sends the phone `window.close` (WIN-12).
        case localWindowClosed(stream: UInt32)
        /// The host's `window.detach`: the stream ended phone-side.
        case detach(stream: UInt32)
        case appBecameActive
        case appResignedActive
        case reopen
        case quitRequested
        case socketEOF
        case hostExited
        case tick(now: TimeInterval)
    }

    public enum Action: Equatable, Sendable {
        case connect
        case retryConnect
        case launchHost
        case sendHello
        case openWindow(stream: UInt32)
        case sendOpenedAck(stream: UInt32)
        /// The person closed it: the host sends the phone `window.close`.
        case notifyHostWindowClosed(stream: UInt32)
        /// The stream ended: close the window without asking the phone again.
        case closeWindow(stream: UInt32)
        /// A Dock click or manual launch with no window: WIN-2's open-or-raise.
        case notifyHostReopen
        case sendQuit
        /// Every stream window goes before the process leaves (DOCK-19).
        case closeAllWindows
        case exit(Int32)
    }

    /// An `open` with no host running starts the host after this.
    public static let launchHostAfter: TimeInterval = 2
    /// No answer for this long means no host: the shim quits.
    public static let noAnswerQuitAfter: TimeInterval = 30

    public private(set) var state: State

    public init(state: State = .starting) {
        self.state = state
    }

    @discardableResult
    public mutating func handle(_ event: Event) -> [Action] {
        let (next, actions) = Self.transition(state, event)
        state = next
        return actions
    }

    /// The one transition function: every state × event pair is written out.
    public static func transition(_ state: State, _ event: Event) -> (State, [Action]) {
        switch state {
        case .starting:
            switch event {
            case .start(let automatic, let hostSeen, let now):
                return (
                    .connecting(
                        automatic: automatic, since: now, hostSeen: hostSeen, isAppActive: false),
                    [.connect]
                )
            case .quitRequested:
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .socketConnected, .welcome, .rejected, .attach, .localWindowClosed, .detach,
                .appBecameActive, .appResignedActive, .reopen, .socketEOF, .hostExited, .tick:
                return (.starting, [])
            }

        case .connecting(let automatic, let since, let hostSeen, let isAppActive):
            switch event {
            case .socketConnected(let now):
                // The socket answered: the host exists from this point on.
                return (
                    .awaitingWelcome(
                        automatic: automatic, since: now, hostSeen: true,
                        isAppActive: isAppActive),
                    [.sendHello]
                )
            case .tick(let now):
                guard now - since < noAnswerQuitAfter else {
                    return (.exiting, [.exit(0)])
                }
                guard !automatic, !hostSeen, now - since >= launchHostAfter else {
                    return (state, [.retryConnect])
                }
                return (
                    .connecting(
                        automatic: automatic, since: since, hostSeen: true,
                        isAppActive: isAppActive),
                    [.launchHost, .retryConnect]
                )
            case .socketEOF, .hostExited:
                // DOCK-19: only a host this shim has seen is news.
                guard hostSeen else { return (state, []) }
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .appBecameActive:
                return (
                    .connecting(
                        automatic: automatic, since: since, hostSeen: hostSeen, isAppActive: true),
                    []
                )
            case .appResignedActive:
                return (
                    .connecting(
                        automatic: automatic, since: since, hostSeen: hostSeen, isAppActive: false),
                    []
                )
            case .quitRequested:
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .start, .welcome, .rejected, .attach, .localWindowClosed, .detach, .reopen:
                return (state, [])
            }

        case .awaitingWelcome(let automatic, let since, let hostSeen, let isAppActive):
            switch event {
            case .welcome:
                // A manual launch has no window yet, so the host reopens the
                // app (WIN-2); the host's own launch attaches its window.
                return (
                    .active(streams: [], isAppActive: isAppActive),
                    automatic ? [] : [.notifyHostReopen]
                )
            case .rejected:
                // A bad_version bundle is rebuilt by the next refresh (DOCK-18).
                return (.exiting, [.exit(0)])
            case .tick(let now):
                guard now - since < noAnswerQuitAfter else {
                    return (.exiting, [.exit(0)])
                }
                return (state, [])
            case .socketEOF, .hostExited:
                guard hostSeen else { return (state, []) }
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .appBecameActive:
                return (
                    .awaitingWelcome(
                        automatic: automatic, since: since, hostSeen: hostSeen, isAppActive: true),
                    []
                )
            case .appResignedActive:
                return (
                    .awaitingWelcome(
                        automatic: automatic, since: since, hostSeen: hostSeen, isAppActive: false),
                    []
                )
            case .quitRequested:
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .start, .socketConnected, .attach, .localWindowClosed, .detach, .reopen:
                return (state, [])
            }

        case .active(let streams, let isAppActive):
            switch event {
            case .attach(let stream):
                guard !streams.contains(stream) else { return (state, []) }
                return (
                    .active(streams: streams.union([stream]), isAppActive: isAppActive),
                    [.openWindow(stream: stream), .sendOpenedAck(stream: stream)]
                )
            case .localWindowClosed(let stream):
                guard streams.contains(stream) else { return (state, []) }
                return closing(
                    streams, isAppActive: isAppActive, after: stream,
                    actions: [.notifyHostWindowClosed(stream: stream)])
            case .detach(let stream):
                guard streams.contains(stream) else { return (state, []) }
                // The stream ended phone-side: close the window, and never echo
                // a close back to the host that just sent the detach.
                return closing(
                    streams, isAppActive: isAppActive, after: stream,
                    actions: [.closeWindow(stream: stream)])
            case .appBecameActive:
                return (.active(streams: streams, isAppActive: true), [])
            case .appResignedActive:
                return (.active(streams: streams, isAppActive: false), [])
            case .reopen:
                return (state, [.notifyHostReopen])
            case .quitRequested:
                return (.exiting, [.sendQuit, .closeAllWindows, .exit(0)])
            case .socketEOF, .hostExited:
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .start, .socketConnected, .welcome, .rejected, .tick:
                return (state, [])
            }

        case .draining(let isAppActive):
            switch event {
            case .attach(let stream):
                // A2: the calm drain ends and the window is back.
                return (
                    .active(streams: [stream], isAppActive: isAppActive),
                    [.openWindow(stream: stream), .sendOpenedAck(stream: stream)]
                )
            case .reopen:
                // A Dock click with no window: ask the host to open or raise
                // the app (WIN-2); the attach it answers brings the window back.
                return (state, [.notifyHostReopen])
            case .appBecameActive:
                return (.draining(isAppActive: true), [])
            case .appResignedActive:
                // A2: the person moved on, so the windowless shim quits.
                return (.exiting, [.exit(0)])
            case .quitRequested:
                return (.exiting, [.sendQuit, .exit(0)])
            case .socketEOF, .hostExited:
                return (.exiting, [.closeAllWindows, .exit(0)])
            case .start, .socketConnected, .welcome, .rejected, .localWindowClosed, .detach, .tick:
                return (state, [])
            }

        case .exiting:
            return (.exiting, [])
        }
    }

    /// The calm-desktop rule [WIN-88] [A2]: closing one of several windows
    /// leaves the app active; the last one leaves the app running windowless
    /// and active, or quits at once when it is not active.
    private static func closing(
        _ streams: Set<UInt32>, isAppActive: Bool, after stream: UInt32, actions: [Action]
    ) -> (State, [Action]) {
        let remaining = streams.subtracting([stream])
        guard remaining.isEmpty else {
            return (.active(streams: remaining, isAppActive: isAppActive), actions)
        }
        guard isAppActive else { return (.exiting, actions + [.exit(0)]) }
        return (.draining(isAppActive: true), actions)
    }
}
