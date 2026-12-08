// When a new menu value may reach a menu bar (MENU-17): a change waits while a
// menu tracks, only the latest one is kept, and a value equal to what the bar
// holds is no change at all. The host's SwiftUI commands (`MenuBarModel`) and a
// Dock shim's AppKit bar (`ShimMenuBar`) run this one rule, so neither rebuilds
// an open menu under the person's pointer.

import Foundation

public struct MenuValueGate<Value: Equatable> {
    public private(set) var applied: Value?
    public private(set) var deferred: Value?
    public private(set) var tracking = false

    public init() {}

    /// The value the bar is about to be built from, with no change to
    /// publish: the launch state, so the first build is the only one.
    public mutating func begin(from value: Value) {
        applied = value
        deferred = nil
    }

    /// A state change arrived. Returns the value to publish now, if any.
    public mutating func update(_ value: Value) -> Value? {
        guard value != applied else {
            // Back to what the bar holds: a value that was waiting is
            // pointless now, and must not land when the menu closes.
            deferred = nil
            return nil
        }
        guard !tracking else {
            deferred = value
            return nil
        }
        applied = value
        return value
    }

    /// A menu began or finished tracking. Ending publishes the change that
    /// waited, if it still differs from what the bar holds.
    public mutating func tracking(_ began: Bool) -> Value? {
        tracking = began
        guard !began, let waiting = deferred else { return nil }
        deferred = nil
        guard waiting != applied else { return nil }
        applied = waiting
        return waiting
    }
}
