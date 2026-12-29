// The mark while it looks for a phone (docs/specs/deck.md DECK-17).

import AppKit
import ContiguaWindowHost
import SwiftUI
import XCTest
@testable import Contigua

@MainActor
final class LiveMarkTests: XCTestCase {
    /// A page that settles as it appears, as Nearby does when it finds a phone.
    private struct Settling: View {
        @State private var top: CGFloat = 0

        var body: some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: top)
                LiveMark(state: .apart, height: 60, looks: true).foregroundStyle(.black)
                Spacer(minLength: 0)
            }
            .frame(width: 200, height: 400)
            .background(.white)
            .onAppear { top = 300 }
        }
    }

    /// The O once flew between where the page put it first and where it stands, for as long as it looked.
    func testTheOStaysWithTheCWhenThePageMoves() throws {
        let view = NSHostingView(rootView: Settling())
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 200, height: 400), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let highest = try XCTUnwrap(topOfInk(in: view))
            XCTAssertGreaterThan(highest, 285, "[DECK-17] the O left the C")
        }
    }

    /// From where it rests to halfway to the C and back, without a jump, every 1.8 s.
    func testTheDriftGoesHalfwayAndBack() {
        XCTAssertEqual(MarkDrift.nearness(0), 0, "[DECK-17]")
        XCTAssertEqual(MarkDrift.nearness(0.9), 0.5, accuracy: 0.001, "[DECK-17]")
        XCTAssertEqual(MarkDrift.nearness(1.8), 0, accuracy: 0.001, "[DECK-17]")
        for step in 1..<400 {
            let moved = abs(MarkDrift.nearness(Double(step) / 60) - MarkDrift.nearness(Double(step - 1) / 60))
            XCTAssertLessThan(moved, 0.02, "[DECK-17]")
        }
    }

    /// The first row from the top, in points, with something dark in it.
    private func topOfInk(in view: NSView) -> CGFloat? {
        guard let shot = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: shot)
        for y in 0..<shot.pixelsHigh {
            for x in stride(from: 0, to: shot.pixelsWide, by: 2)
            where (shot.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1) < 0.3 {
                return CGFloat(y) * view.bounds.height / CGFloat(shot.pixelsHigh)
            }
        }
        return nil
    }
}
