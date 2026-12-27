// The mark to play with in the Mac window's header (docs/specs/deck.md DECK-42).

import ContiguaWindowHost
import XCTest
@testable import Contigua

final class PlayMarkTests: XCTestCase {
    /// The O goes the pointer's way, less and less, and never past its reach.
    func testTheOFollowsWithResistanceAndStopsAtItsReach() {
        let reach: CGFloat = 70
        XCTAssertEqual(MarkPlay.follow(.zero, reach: reach), .zero, "[DECK-42]")
        var last: CGFloat = 0, step = CGFloat.infinity
        for pull in stride(from: CGFloat(10), through: 400, by: 10) {
            let at = MarkPlay.follow(CGSize(width: pull, height: 0), reach: reach).width
            XCTAssertGreaterThan(at, last, "[DECK-42]")
            XCTAssertLessThan(at, reach, "[DECK-42]")
            XCTAssertLessThan(at - last, step, "[DECK-42] each point pulled moves it less")
            (step, last) = (at - last, at)
        }
        let back = MarkPlay.follow(CGSize(width: -30, height: 40), reach: reach)
        XCTAssertLessThan(back.width, 0, "[DECK-42]")
        XCTAssertEqual(back.height / back.width, 40 / -30, accuracy: 0.001, "[DECK-42] the same direction")
    }

    /// Clicks go round through distinct shapes and come back to the mark's own.
    func testTheShapesStartAtTheMarksOwn() {
        XCTAssertEqual(MarkPlay.shapes.first, .own, "[DECK-42]")
        XCTAssertEqual(Set(MarkPlay.shapes.map(\.count)).count, MarkPlay.shapes.count, "[DECK-42]")
        for shape in MarkPlay.shapes { XCTAssertEqual(shape.swelled(0).depth, 0, "[DECK-42] through the plain circle") }
    }
}
