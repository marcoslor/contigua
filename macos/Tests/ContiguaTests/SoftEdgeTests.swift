// What stands over the window's colour stays readable: the toolbar's glass goes
// with the colour, and a list goes soft under what floats over it.

import AppKit
import ContiguaWindowHost
import SwiftUI
import XCTest

@testable import Contigua

@MainActor
final class SoftEdgeTests: XCTestCase {
    /// [DECK-13] A light colour takes light glass and a dark one dark glass,
    /// whatever the Mac is in.
    func testEveryLookTakesTheGlassItsColourNeeds() throws {
        for look in CoLook.allCases {
            let ground = try XCTUnwrap(look.ground.usingColorSpace(.sRGB))
            let light = 0.2126 * ground.redComponent + 0.7152 * ground.greenComponent + 0.0722 * ground.blueComponent
            XCTAssertEqual(look.scheme, light > 0.5 ? .light : .dark, look.rawValue)
        }
    }

    /// [DECK-13] [DECK-17] The window itself takes it, which is what the glass follows.
    func testTheWindowTakesTheLooksAppearance() {
        for (look, mac, own) in [(CoLook.looking, NSAppearance.Name.darkAqua, NSAppearance.Name.aqua),
                                 (.offline, .aqua, .darkAqua)] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: mac)
            window.contentViewController = NSHostingController(rootView: LookStage(look: look) { Text("Words") })
            window.layoutIfNeeded()
            let until = Date().addingTimeInterval(2)
            while window.effectiveAppearance.name != own, Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertEqual(window.effectiveAppearance.name, own, look.rawValue)
            window.close()
        }
    }

    /// [DECK-8] [DECK-43] [SHARE-29] A row is whole until its words touch the edge,
    /// goes little by little, and is gone before it is under the control.
    func testARowGoesByHowFarItHasPassed() {
        func gone(_ top: CGFloat, _ bottom: CGFloat = 400, at edges: VerticalEdge.Set = .all) -> CGFloat {
            SoftEdge.gone(height: 52, seen: CGRect(x: 0, y: top, width: 300, height: bottom - top), edges: edges)
        }
        XCTAssertEqual(gone(-60), 0)
        XCTAssertEqual(gone(0), 0)
        XCTAssertEqual(gone(SoftEdge.slack), 0, "a list a few points off its rest is still whole")
        XCTAssertEqual(gone(SoftEdge.slack + SoftEdge.span / 2), 0.5)
        XCTAssertEqual(gone(SoftEdge.slack + SoftEdge.span), 1)
        XCTAssertEqual(gone(300), 1)
        XCTAssertEqual(gone(-300, 52), 0)
        XCTAssertEqual(gone(-300, 52 - SoftEdge.slack - SoftEdge.span / 2), 0.5)
        XCTAssertEqual(gone(-300, 10), 1)
        XCTAssertLessThan(SoftEdge.slack + SoftEdge.span, 52)
        XCTAssertEqual(gone(-300, 10, at: .top), 0, "nothing floats at the list of apps' foot")
    }
}
