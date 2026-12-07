// A left click delivered through the window's own dispatch
// (NSWindow.sendEvent), the route a person's click takes, rather than to
// whichever view a test picks (#245). The test process is never active, so
// the window is never key: a down is AppKit's activation click, which reaches
// the view the window's hit test names only when that view accepts first
// mouse (the video does once its window is key, WIN-86: a test makes it key
// first through the controller's `windowDidBecomeKey`, or the video's
// `windowBecameKey`; the bar's own controls never do).

import AppKit
import XCTest

@MainActor
enum WindowClick {
    /// A left mouse event at a point in the window's base coordinates.
    static func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1,
                           pressure: type == .leftMouseDown ? 1 : 0)!
    }

    /// A click at `point` (in `view`) through its window's dispatch. The up is
    /// queued before the down is sent, so a view that tracks the mouse from
    /// its down (VisionKit's overlay) finds it and returns.
    static func click(_ point: NSPoint, in view: NSView, file: StaticString = #filePath, line: UInt = #line) {
        guard let window = view.window else { return XCTFail("no window", file: file, line: line) }
        let inWindow = view.convert(point, to: nil)
        NSApp.postEvent(event(.leftMouseUp, at: inWindow, in: window), atStart: false)
        window.sendEvent(event(.leftMouseDown, at: inWindow, in: window))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            window.sendEvent(up)
        }
    }
}
