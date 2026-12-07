// Where the keyboard goes when a stream window closes (app-windows.md WIN-88).
//
// Every streamed app lives in one Mac process, so AppKit treats them as one
// app: closing the key window of one hands the keyboard (and the front) to the
// next Contigua window in z-order, which may be another streamed app or the
// Deck. Each streamed app should behave like its own Mac app instead: closing
// one of its windows moves to that app's next window, and closing its last
// window gives the keyboard back to the Mac app the person used before.
//
// Two pure pieces: the rule for one close (`CloseFocusPolicy`), and the
// machine (`CloseFocusMachine`, a pure `(state, event) -> (state, actions)`)
// that remembers the last other Mac app and brackets AppKit's close with a
// hold on key promotion. The app side performs the actions.

import Foundation

/// What the closing window shows, as far as the rule cares.
public enum CloseFocusSubject: Equatable, Sendable {
    /// One app on one phone; its siblings are the same package on the same phone.
    case app(pkg: String, deviceId: String)
    /// The Phone Mirror (one per phone, no siblings).
    case phone
    /// A handoff window (Open Current App on Mac).
    case handoff
    /// A link window.
    case link
}

/// How the close came about.
public enum CloseFocusCause: String, Equatable, Sendable {
    /// ⌘W, the close light, the cover's Close or Cancel.
    case person
    /// The phone closed the stream (`window.closed`, `no_stream`, a refusal).
    case remote
    /// Every window at once: a phone switch, the phone going away, quitting.
    case bulk
}

/// One closing window, read just before AppKit closes it.
public struct CloseFocusRequest: Equatable, Sendable {
    public var stream: UInt32
    public var subject: CloseFocusSubject
    /// The window had the keyboard when the close began.
    public var wasKey: Bool
    public var cause: CloseFocusCause
    /// The same app's other windows on the same phone that can take the
    /// keyboard (on screen, not minimised), front to back. Empty for any
    /// subject but `.app`.
    public var siblings: [UInt32]

    public init(stream: UInt32, subject: CloseFocusSubject, wasKey: Bool,
                cause: CloseFocusCause, siblings: [UInt32] = []) {
        self.stream = stream
        self.subject = subject
        self.wasKey = wasKey
        self.cause = cause
        self.siblings = siblings
    }
}

/// What one close does to the keyboard.
public enum CloseFocusDecision: Equatable, Sendable {
    /// Raise and focus the same app's next window.
    case focusSameApp(stream: UInt32)
    /// No other Contigua window takes the keyboard; the Mac app used before
    /// Contigua gets it back.
    case yieldToExternalApp
    /// Focus is left alone: the window was not key, or every window is closing.
    case none

    /// The log's token: a state, never a name (WIN-21).
    public var token: String {
        switch self {
        case .focusSameApp: return "same_app"
        case .yieldToExternalApp: return "yield"
        case .none: return "none"
        }
    }
}

/// WIN-88's rule for one close.
public enum CloseFocusPolicy {
    public static func decide(_ request: CloseFocusRequest) -> CloseFocusDecision {
        guard request.wasKey, request.cause != .bulk else { return .none }
        switch request.subject {
        case .app:
            if let next = request.siblings.first(where: { $0 != request.stream }) {
                return .focusSameApp(stream: next)
            }
            return .yieldToExternalApp
        case .phone, .handoff, .link:
            return .yieldToExternalApp
        }
    }
}

/// The close-focus machine (WIN-88). Two states: `idle`, and `holding` while
/// AppKit closes a key window that yields, so no other Contigua window may
/// become key. Its one fact is the last other Mac app that was active.
public struct CloseFocusMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        /// AppKit is closing this stream's window; key promotion is held.
        case holding(stream: UInt32)
    }

    public enum Event: Equatable, Sendable {
        /// Another Mac app became active (never Contigua itself).
        case externalAppActivated(pid: Int32)
        /// A Mac app quit.
        case externalAppTerminated(pid: Int32)
        /// A stream window is about to close (before AppKit orders it out).
        case willClose(CloseFocusRequest)
        /// AppKit finished closing that window.
        case didClose(stream: UInt32)
    }

    public enum Action: Equatable, Sendable {
        /// Make that window key and front, before the closing one goes, so
        /// AppKit has no key window to replace.
        case focus(stream: UInt32)
        /// No other Contigua window may become key or main until released.
        case holdKeyPromotion
        /// Give activation to that app (nil: no other app is known, so
        /// Contigua only steps back and the system picks).
        case yieldActivation(to: Int32?)
        /// Windows may become key again.
        case releaseKeyPromotion
    }

    public private(set) var state: State = .idle
    /// The last other Mac app that was active, by process id; nil when none
    /// is known or it quit.
    public private(set) var lastExternalApp: Int32?

    public init() {}

    public mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .externalAppActivated(let pid)):
            lastExternalApp = pid
            return []
        case (_, .externalAppTerminated(let pid)):
            if lastExternalApp == pid { lastExternalApp = nil }
            return []
        case (.idle, .willClose(let request)):
            switch CloseFocusPolicy.decide(request) {
            case .focusSameApp(let stream):
                return [.focus(stream: stream)]
            case .yieldToExternalApp:
                state = .holding(stream: request.stream)
                return [.holdKeyPromotion, .yieldActivation(to: lastExternalApp)]
            case .none:
                return []
            }
        case (.holding, .willClose):
            // A close inside the held one: the first close owns the keyboard.
            return []
        case (.idle, .didClose):
            return []
        case (.holding(let held), .didClose(let stream)):
            guard held == stream else { return [] }
            state = .idle
            return [.releaseKeyPromotion]
        }
    }
}
