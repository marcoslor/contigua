// Reduce Motion for SwiftUI (CONV-MAC-22): the animation rule and the bounce
// effect on top of `Motion.reduce` (MotionReduce.swift, Foundation only).

import ContiguaWindowHost
import SwiftUI

extension Motion {
    /// A SwiftUI animation, or nil under Reduce Motion: the change draws its
    /// end state instead of moving through it. The Deck's transitions, scrolls
    /// and symbol effects use this one rule, and so does every `withAnimation`.
    static func animation(_ animation: Animation, system: Bool) -> Animation? {
        reduce(system: system) ? nil : animation
    }

    /// A symbol that says something is done draws itself, stroke by stroke.
    static func drawn(system: Bool) -> AnyTransition {
        reduce(system: system) ? .opacity : AnyTransition(.symbolEffect(.drawOn))
    }
}

/// A discrete success effect (a pairing sheet's bounce), drawn only when the
/// person allows motion: Reduce Motion shows the glyph without it.
struct MotionBounce: ViewModifier {
    let value: Bool

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func body(content: Content) -> some View {
        if Motion.reduce(system: systemReduceMotion) {
            content
        } else {
            content.symbolEffect(.bounce, value: value)
        }
    }
}
