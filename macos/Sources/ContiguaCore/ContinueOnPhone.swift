// Phone ▸ Continue on Phone (app-windows.md WIN-83, menus.md MENU-20): the
// inverse of Open <App> on Mac. The key app, link or handoff window asks the
// phone to move its task back to the phone's own screen (`task.release`).
//
// Two pure pieces: when the item may act (`ContinueOnPhoneRule`), and one
// window's request lifecycle (`ContinueOnPhoneMachine`, a pure `(state,
// event) -> (state, actions)`). A verified move closes the window through the
// phone's existing `window.closed reason: "moved_to_phone"` (WIN-49); a refusal
// or a silent phone keeps the window open and shows one line in it.

import Foundation

/// The item's words, its help tag and VoiceOver hint, and the refusal line,
/// in one place (WIN-83, MENU-20).
public enum ContinueOnPhoneCopy {
    public static let title = "Continue on Phone"
    public static let help = "The app moves to your phone's screen. It stays behind the lock screen until you unlock."

    /// The window's one line when the phone could not take the app back
    /// (`cannot_return`, or no answer in time). The app's own name when the
    /// window knows it; never a package or a link.
    public static func refusal(app: String?) -> String {
        let name = app?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subject = name.isEmpty ? "the app" : name
        return "Couldn't move \(subject) to your phone. It's still open here."
    }
}

/// When Phone ▸ Continue on Phone may act on the key window (WIN-83, MENU-20).
public enum ContinueOnPhoneRule {
    /// What the key window is, as far as the rule cares.
    public enum Kind: String, Equatable, Sendable {
        /// An app, link or handoff window: one task on its own display.
        case appWindow
        /// The Phone Mirror shows display 0 already: there is nothing to move.
        case phoneMirror
    }

    /// Enabled only for a live app, link or handoff window on an online
    /// phone: its picture has arrived (the phone named the stream), nothing
    /// freezes it (Live Text, a stall, the opening cover, a dropped link), and
    /// no release of it is already in flight. The Deck, Settings, a sheet or
    /// no window never reach this rule: they carry no stream values.
    public static func enabled(kind: Kind, live: Bool, frozen: Bool, offline: Bool,
                               pending: Bool) -> Bool {
        kind == .appWindow && live && !frozen && !offline && !pending
    }
}

/// One stream window's release request (WIN-83). Three states; `closed`
/// absorbs every later event, so a late answer cannot act on a window that
/// has gone.
public struct ContinueOnPhoneMachine: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        /// No request in flight.
        case idle
        /// `task.release` went out; the phone's answer is awaited.
        case requested
        /// The window has gone (moved to the phone, or closed any other way).
        case closed
    }

    public enum Event: Equatable, Sendable {
        /// The person picked Continue on Phone; `eligible` is
        /// `ContinueOnPhoneRule.enabled` for the window at that moment.
        case request(eligible: Bool)
        /// The phone answered `error cannot_return` for this stream.
        case refused
        /// No answer before `timeout`.
        case timedOut
        /// The link dropped: the answer may never come, and the window's
        /// offline cover already says why. No refusal line.
        case linkDown
        /// The window is closing (`window.closed`, any reason, or the Mac's
        /// own close).
        case windowClosed
    }

    public enum Action: Equatable, Sendable {
        /// Send `{"t":"task.release","stream":N}`.
        case send
        /// Start the answer's deadline (`timeout`).
        case startTimeout
        /// Stop the deadline: an answer, a close or a dropped link came first.
        case cancelTimeout
        /// Show `ContinueOnPhoneCopy.refusal` in the window, which stays open.
        case showRefusal
    }

    /// How long the Mac waits for the phone's answer before it says the app
    /// is still here. A verified move takes well under a second on the
    /// fixtures; five seconds is the same patience as the other window lines.
    public static let timeout: Duration = .seconds(5)

    public private(set) var state: State = .idle

    public init() {}

    /// Whether a request is in flight: the menu item is disabled meanwhile.
    public var isPending: Bool { state == .requested }

    /// The state's name for the transition log: a closed set, never a value.
    public var name: String { state.rawValue }

    /// The event's name for the transition log.
    public static func name(of event: Event) -> String {
        switch event {
        case .request: "request"
        case .refused: "refused"
        case .timedOut: "timedOut"
        case .linkDown: "linkDown"
        case .windowClosed: "windowClosed"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.idle, .request(let eligible)):
            guard eligible else { return [] }
            state = .requested
            return [.send, .startTimeout]
        case (.requested, .request):
            // One request per window while one is in flight.
            return []
        case (.requested, .refused):
            state = .idle
            return [.cancelTimeout, .showRefusal]
        case (.requested, .timedOut):
            state = .idle
            return [.showRefusal]
        case (.requested, .linkDown):
            state = .idle
            return [.cancelTimeout]
        case (.requested, .windowClosed):
            state = .closed
            return [.cancelTimeout]
        case (.idle, .windowClosed):
            state = .closed
            return []
        case (.idle, .refused), (.idle, .timedOut), (.idle, .linkDown):
            // A late or stray answer with nothing in flight: nothing to say.
            return []
        case (.closed, _):
            return []
        }
    }
}
