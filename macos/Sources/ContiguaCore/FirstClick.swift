// The first click on a stream window's picture (app-windows.md WIN-86, #436):
// a click on the picture of a window that is not key only activates the
// window; it is never a touch on the phone. The touch comes from the next
// click, as in a document window. A click meant to bring a window forward must
// never tap whatever is under the pointer on the phone (Send, Buy, Delete).
//
// AppKit asks the picture (`acceptsFirstMouse`) only about a click that would
// activate its window or the app; a key window's click in the active app goes
// straight to the picture. One pure machine answers it from the window's own
// key record, so the answer does not depend on the order in which AppKit asks
// and makes the window key.

import Foundation

public struct FirstClickMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The window is not key (or the app is not active: an app that
        /// resigns active resigns its key window too).
        case notKey
        /// The window is key since `since`, on the event clock (seconds since
        /// the system started, NSEvent's `timestamp`).
        case key(since: TimeInterval)
    }

    public enum Event: Equatable, Sendable {
        /// The window became key (AppKit's `windowDidBecomeKey`), at `at`.
        case becameKey(at: TimeInterval)
        /// The window resigned key (`windowDidResignKey`).
        case resignedKey
        /// AppKit asks whether a left click at `at` on the picture, one that
        /// would activate the window or the app, reaches the picture.
        case click(at: TimeInterval)
    }

    public enum Action: Equatable, Sendable {
        /// The click is the picture's: a touch on the phone.
        case touch
        /// Make the window key and the app active; the click sends nothing.
        case activate
    }

    public private(set) var state: State = .notKey

    public init() {}

    /// The state's name for a log line: a closed set, never a value.
    public var name: String {
        switch state {
        case .notKey: "notKey"
        case .key: "key"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.notKey, .becameKey(let at)):
            state = .key(since: at)
            return []
        case (.key, .becameKey):
            // Already key: the earlier time stands (AppKit's own report of a
            // key change this machine already took from the click).
            return []
        case (_, .resignedKey):
            state = .notKey
            return []
        case (.notKey, .click(let at)):
            // The click makes the window key; it is not a touch.
            state = .key(since: at)
            return [.activate]
        case (.key(let since), .click(let at)):
            // Key before the click: the picture's. Key only from this click
            // on (AppKit made the window key before it asked): activation.
            return since < at ? [.touch] : []
        }
    }
}
