// A slow runner finishes the Dock's animation, a window's ordering or a timer
// when it can. A test waits for the state it needs, bounded, never for a fixed
// time; the assertion that follows still fails when the state never comes.

import AppKit

func settles(within timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    return condition()
}
