// The mark in the window's header, to play with (DECK-42). The O comes along
// with the pointer, holding back more the farther it goes, and snaps home when
// it is let go; a click gives it its next shape. It means nothing and changes
// nothing: where the O rests is still the link's state.

import AppKit
import ContiguaWindowHost
import SwiftUI

enum MarkPlay {
    /// The shapes a click goes through, the mark's own first.
    static let shapes: [CoMark.Lobes] = [.own, .init(count: 4, depth: 0.17), .init(count: 6, depth: 0.12),
                                         .init(count: 11, depth: 0.08), .init(count: 3, depth: 0.15)]

    /// How far the O follows a pull of `distance`: all of it at first, never past `reach`.
    static func follow(_ pull: CGSize, reach: CGFloat) -> CGSize {
        let distance = hypot(pull.width, pull.height)
        guard distance > 0, reach > 0 else { return .zero }
        let along = reach * (1 - 1 / (distance / reach + 1)) / distance
        return CGSize(width: pull.width * along, height: pull.height * along)
    }
}

struct PlayMark: View {
    let state: CoMarkState
    let height: CGFloat
    var looks = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pull = CGSize.zero
    @State private var held = false
    @State private var shape = 0
    /// How much of its shape the O has: it goes through the circle to the next one.
    @State private var swell: CGFloat = 1
    @State private var turn = 0.0

    private var still: Bool { Motion.reduce(system: systemReduceMotion) }

    var body: some View {
        LiveMark(state: state, height: height, looks: looks && !held,
                 lobes: MarkPlay.shapes[shape].swelled(swell), pull: pull, turn: turn, squeeze: held ? 0.94 : 1)
            .contentShape(.rect.inset(by: -8))
            .gesture(drag)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if !held { withAnimation(animation(DeckMotion.touch)) { held = true } }
                guard distance >= DragSourceView.threshold else { return }
                pull = MarkPlay.follow(value.translation, reach: height * 1.4)
            }
            .onEnded { _ in
                if pull == .zero { nextShape() } else { letGo() }
            }
    }

    /// Home with no overshoot, and a tick in the trackpad as it lands.
    private func letGo() {
        withAnimation(animation(.spring(duration: 0.38, bounce: 0)), completionCriteria: .logicallyComplete) {
            held = false
            pull = .zero
        } completion: {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    private func nextShape() {
        guard state != .gone else { return withAnimation(animation(DeckMotion.touch)) { held = false } }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        withAnimation(animation(.smooth(duration: 0.13)), completionCriteria: .logicallyComplete) {
            swell = 0
            turn += 20
        } completion: {
            shape = (shape + 1) % MarkPlay.shapes.count
            withAnimation(animation(.smooth(duration: 0.3))) {
                swell = 1
                turn += 40
                held = false
            }
        }
    }

    private func animation(_ animation: Animation) -> Animation? { Motion.animation(animation, system: systemReduceMotion) }
}
