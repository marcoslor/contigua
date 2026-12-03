// The app's effective Reduce Motion (CONV-MAC-22): the system setting, with a
// test-hooks-only override so the e2e VM can prove the fisheye while its
// accessibility preference stays the guest's. One place, so the rail, its ease,
// every SwiftUI transition and the menu-bar card's fade all agree.

import Foundation
import SwiftUI

enum Motion {
    /// `--debug-motion full` (test hooks only; a release build ignores the
    /// flag, so this stays false there). Initialised from the command line on
    /// first use: a scene body can be evaluated before AppEnvironment exists,
    /// and a flag that is not observable would then never reach the rail.
    nonisolated(unsafe) static var overrideFull =
        LaunchOptions.parse(CommandLine.arguments).debugMotion == "full"

    /// Effective Reduce Motion: the system's, unless the hook overrides it.
    static func reduce(system: Bool) -> Bool {
        system && !overrideFull
    }

    /// A SwiftUI animation, or nil under Reduce Motion: the change draws its
    /// end state instead of moving through it. The Deck's transitions, scrolls
    /// and symbol effects use this one rule, and so does every `withAnimation`
    /// (the rail's emphasis duration already reaches 0 on its own).
    static func animation(_ animation: Animation, system: Bool) -> Animation? {
        reduce(system: system) ? nil : animation
    }

    /// An AppKit duration (the menu-bar card's open/close fade), 0 under
    /// Reduce Motion: the card appears or leaves at once (panel.md CONV-MAC-22).
    static func duration(_ duration: TimeInterval, system: Bool) -> TimeInterval {
        reduce(system: system) ? 0 : duration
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
