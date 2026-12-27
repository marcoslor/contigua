// [DECK-37] The phone is asked for its front app only while a person can see
// the Mac window.

import AppKit
import SwiftUI
import XCTest
@testable import Contigua

@MainActor
final class WindowInViewTests: XCTestCase {
    func testOnlyAWindowAPersonCanSeeCounts() {
        for bits in 0..<16 {
            let visible = bits & 1 != 0, minimised = bits & 2 != 0
            let uncovered = bits & 4 != 0, key = bits & 8 != 0
            let expected = visible && !minimised && (uncovered || key)
            XCTAssertEqual(WindowInView.isSeen(visible: visible, minimised: minimised, uncovered: uncovered, key: key),
                           expected, "[DECK-37] visible=\(visible) minimised=\(minimised) uncovered=\(uncovered) key=\(key)")
        }
    }

    func testAWindowThatClosesIsNoLongerSeen() {
        var reports: [Bool] = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WindowInView { reports.append($0) })
        window.orderFrontRegardless()
        XCTAssertTrue(spin { reports.last == true }, "[DECK-37] an open window does not count as seen")
        window.close()
        XCTAssertTrue(spin { reports.last == false }, "[DECK-37] a closed window still counts as seen")
    }

    /// A covered or minimised window keeps the new photos; a closed one drops them.
    func testAClosingWindowSaysSoOnce() {
        var closed = 0
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var seen = false
        window.contentView = NSHostingView(rootView: WindowInView(onChange: { seen = $0 }, onClose: { closed += 1 }))
        window.orderFrontRegardless()
        XCTAssertTrue(spin { seen }, "[PHOTOS-4] an open window does not count as seen")
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertEqual(closed, 0, "[PHOTOS-4]")
        window.close()
        XCTAssertEqual(closed, 1, "[PHOTOS-4]")
    }

    private func spin(_ done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return done()
    }
}
