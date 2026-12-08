// Reduce Motion for SwiftUI (CONV-MAC-22): the animation rule and the bounce
// effect on top of `Motion.reduce` (MotionReduce.swift, Foundation only).

import ContiguaWindowHost
import SwiftUI

extension Motion {
    /// A SwiftUI animation, or nil under Reduce Motion: the change draws its
    /// end state instead of moving through it. The Deck's transitions, scrolls
    /// and symbol effects use this one rule, and so does every `withAnimation`
    /// (the rail's emphasis duration already reaches 0 on its own).
    static func animation(_ animation: Animation, system: Bool) -> Animation? {
        reduce(system: system) ? nil : animation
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
