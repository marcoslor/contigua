// How a pairing code's digits move (PAIR-4): one after the other, each in the
// way of its shape, then all stand still. The numbers are the phone's
// (`PairingMoves.kt`) and the page's (`shapes.ts`); the tests of all three hold
// them to `protocol/vectors/pairing_code.json`.

import ContiguaWindowHost
import SwiftUI

/// Where a digit's tile stands: moved by parts of its side, scaled, and its
/// shape (never the digit) turned by degrees.
struct PairingPose: Equatable {
    var x = 0.0
    var y = 0.0
    var scaleX = 1.0
    var scaleY = 1.0
    var turn = 0.0
}

enum PairingMoves {
    static let arriveStep = 0.06
    static let arriveScale = 0.4
    static let first = 0.9
    static let step = 0.12
    static let move = 0.9
    static let cycle = 3.6
    /// The phone's default spatial spring: a circle opening into its shape.
    static let arrive = Animation.interpolatingSpring(mass: 1, stiffness: 380, damping: 31.2)

    struct Key: Equatable {
        let at, x, y, scaleX, scaleY, turn: Double
    }

    static let moves: [CoShape: [Key]] = [
        .circle: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.18, x: 0, y: 0.07, scaleX: 1.12, scaleY: 0.86, turn: 0),
            Key(at: 0.45, x: 0, y: -0.26, scaleX: 0.94, scaleY: 1.08, turn: 0),
            Key(at: 0.7, x: 0, y: 0.06, scaleX: 1.1, scaleY: 0.88, turn: 0),
            Key(at: 0.85, x: 0, y: -0.05, scaleX: 0.98, scaleY: 1.03, turn: 0),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
        ],
        .cookie: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.25, x: -0.08, y: 0, scaleX: 1, scaleY: 1, turn: -40),
            Key(at: 0.7, x: 0.06, y: 0, scaleX: 1, scaleY: 1, turn: 140),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 120),
        ],
        .clover: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.2, x: 0, y: 0, scaleX: 0.92, scaleY: 0.92, turn: -20),
            Key(at: 0.7, x: 0, y: 0, scaleX: 1.06, scaleY: 1.06, turn: 205),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 180),
        ],
        .burst: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.25, x: 0, y: 0, scaleX: 0.82, scaleY: 0.82, turn: -12),
            Key(at: 0.5, x: 0, y: 0, scaleX: 1.16, scaleY: 1.16, turn: 44),
            Key(at: 0.75, x: 0, y: 0, scaleX: 0.97, scaleY: 0.97, turn: 34),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 36),
        ],
        .flower: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.2, x: -0.06, y: 0, scaleX: 1, scaleY: 1, turn: -24),
            Key(at: 0.45, x: 0.06, y: 0, scaleX: 1, scaleY: 1, turn: 22),
            Key(at: 0.7, x: -0.03, y: 0, scaleX: 1, scaleY: 1, turn: -10),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
        ],
        .puff: [
            Key(at: 0, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
            Key(at: 0.2, x: 0, y: 0, scaleX: 1.14, scaleY: 0.86, turn: 0),
            Key(at: 0.42, x: 0, y: 0, scaleX: 0.9, scaleY: 1.12, turn: 0),
            Key(at: 0.64, x: 0, y: 0, scaleX: 1.06, scaleY: 0.95, turn: 0),
            Key(at: 0.82, x: 0, y: 0, scaleX: 0.98, scaleY: 1.02, turn: 0),
            Key(at: 1, x: 0, y: 0, scaleX: 1, scaleY: 1, turn: 0),
        ],
    ]

    /// The pose of the digit in `shape` at place `index`, `time` seconds after the code appeared.
    static func pose(_ shape: CoShape, index: Int, time: Double) -> PairingPose {
        let at = (time.truncatingRemainder(dividingBy: cycle) - first - Double(index) * step) / move
        guard at > 0, at < 1, let keys = moves[shape], let next = keys.firstIndex(where: { at <= $0.at }), next > 0
        else { return PairingPose() }
        let (from, to) = (keys[next - 1], keys[next])
        let part = UnitCurve.easeInOut.value(at: (at - from.at) / (to.at - from.at))
        func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * part }
        return PairingPose(x: between(from.x, to.x), y: between(from.y, to.y),
                           scaleX: between(from.scaleX, to.scaleX), scaleY: between(from.scaleY, to.scaleY),
                           turn: between(from.turn, to.turn))
    }
}
