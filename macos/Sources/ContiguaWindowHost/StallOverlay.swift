// The window's picture state and its one presentation (docs/specs/app-windows.md
// WIN-39): a live picture, a stall (WIN-17), and the link's two down steps
// (WIN-16). The overlay is what a stalled picture or a dropped link looks like —
// the shared cover (WIN-65) with the mark and one short headline, over the last
// frame for a short drop and flat once offline — so there are no parallel flags: the
// machine's state is the truth, and the controller runs its actions. Time stays
// outside (the window's 0.25 s tick feeds it), so every edge is pinned by a test
// with a fake clock.

import AppKit

/// The picture's closed set of states.
struct PictureState: Equatable {
    enum State: Equatable {
        case live
        case stalled
        /// The first second of a dropped link: a blip says nothing.
        case linkBlip
        case reconnecting
        case offline
    }

    enum Event: Equatable {
        /// The watchdog's answer: silence long enough to call it, or a frame.
        case stall(Bool)
        case linkDown
        case linkUp
        case tick(TimeInterval)
    }

    /// What the presentation does. The transition performs none of them.
    enum Action: Equatable {
        case present(StallOverlayKind)
        case dismiss
    }

    /// WIN-16: "Reaching…" 1 s after the drop, "Out of reach" at 15 s.
    static let reconnectAfter: TimeInterval = 1
    static let offlineAfter: TimeInterval = 15

    private(set) var state: State = .live
    /// When the link dropped, so a late tick lands on the right step instead of
    /// restarting the clock.
    private(set) var downSince: TimeInterval?

    init() {}

    var isStalled: Bool { state == .stalled }

    var isLinkDown: Bool {
        switch state {
        case .linkBlip, .reconnecting, .offline: return true
        case .live, .stalled: return false
        }
    }

    /// What the overlay says, or nil while it is down.
    var overlay: StallOverlayKind? {
        switch state {
        case .stalled: return .stalled
        case .reconnecting: return .reconnecting
        case .offline: return .offline
        case .live, .linkBlip: return nil
        }
    }

    /// The machine's one transition. nil means the event is ignored in this
    /// state (the same state and no actions): the caller then logs nothing.
    mutating func handle(_ event: Event, at now: TimeInterval) -> [Action]? {
        let (next, downSince, actions) = Self.transition(state, event, downSince: downSince, now: now)
        guard next != state || downSince != self.downSince else { return nil }
        state = next
        self.downSince = downSince
        return actions
    }

    static func transition(_ state: State, _ event: Event, downSince: TimeInterval?,
                           now: TimeInterval) -> (State, TimeInterval?, [Action]) {
        switch state {
        case .live:
            switch event {
            case .stall(true):
                return (.stalled, nil, [.present(.stalled)])
            case .stall(false), .linkUp, .tick:
                return (state, downSince, [])
            case .linkDown:
                // Nothing on screen for the first second: a blip is not news.
                return (.linkBlip, now, [])
            }
        case .stalled:
            switch event {
            case .stall(false):
                return (.live, nil, [.dismiss])
            case .stall(true), .tick:
                return (state, downSince, [])
            case .linkDown:
                // The link is the reason now; the stall is not shown again
                // until the link is back.
                return (.linkBlip, now, [.dismiss])
            case .linkUp:
                return (state, downSince, [])
            }
        case .linkBlip:
            switch event {
            case .tick(let time):
                guard let downSince else { return (.reconnecting, now, [.present(.reconnecting)]) }
                if time - downSince >= offlineAfter {
                    return (.offline, downSince, [.present(.offline)])
                }
                if time - downSince >= reconnectAfter {
                    return (.reconnecting, downSince, [.present(.reconnecting)])
                }
                return (state, downSince, [])
            case .linkUp:
                return (.live, nil, [])
            case .linkDown:
                // Already down: the drop's clock does not restart.
                return (state, downSince, [])
            case .stall:
                return (state, downSince, [])
            }
        case .reconnecting:
            switch event {
            case .tick(let time):
                guard let downSince, time - downSince >= offlineAfter else {
                    return (state, downSince, [])
                }
                return (.offline, downSince, [.present(.offline)])
            case .linkUp:
                return (.live, nil, [.dismiss])
            case .stall, .linkDown:
                return (state, downSince, [])
            }
        case .offline:
            switch event {
            case .linkUp:
                return (.live, nil, [.dismiss])
            case .stall, .linkDown, .tick:
                return (state, downSince, [])
            }
        }
    }

    /// The state's name for the transition log.
    static func label(_ state: State) -> String {
        switch state {
        case .live: return "live"
        case .stalled: return "stalled"
        case .linkBlip: return "link-down"
        case .reconnecting: return "reconnecting"
        case .offline: return "offline"
        }
    }
}

/// What the overlay says, so the words live in one place.
enum StallOverlayKind: Equatable {
    case stalled
    case reconnecting
    case offline

    var title: String {
        switch self {
        case .stalled, .reconnecting: return "Reaching…"
        case .offline: return "Out of reach"
        }
    }

    /// Offline is flat; before that the last picture stays, blurred.
    var look: CoLook? { self == .offline ? .offline : nil }

    /// The phone's O wanders beside the C, and is gone once offline.
    var mark: CoMarkState { self == .offline ? .gone : .apart }
}

/// What the overlay draws, and the sentence VoiceOver reads for it.
struct StallOverlayDisplay: Equatable {
    let kind: StallOverlayKind
    let spoken: String

    var title: String { kind.title }

    init(kind: StallOverlayKind, phone: String) {
        self.kind = kind
        // The person's own name for the phone when it has one.
        let name = phone.isEmpty ? "your phone" : phone
        spoken = kind == .offline ? "\(name) is out of reach" : "Waiting for \(name)…"
    }
}

/// The disconnection screen (WIN-39) drawn by the shared cover: the mark and the
/// headline, over the blurred last frame or the offline colour. It takes every
/// click that is not the bar's and sends nothing to the phone; it offers no
/// buttons.
final class StallOverlayView: FrostedCoverView {
    /// Shows the screen for `display`.
    func show(_ display: StallOverlayDisplay, heldFrame: CVPixelBuffer? = nil) {
        super.show(FrostedCoverContent(title: display.title, look: display.kind.look, mark: display.kind.mark,
                                       spokenTitle: display.spoken, topInset: topInset),
                   heldFrame: heldFrame)
    }

    func hide() {
        super.show(nil)
    }
}
