// Whether a stream window is on screen or hidden (MCP-127, DECK-36). An agent's
// `open_app` or `send_link` with `hidden: true` opens a window that streams but
// is never ordered on screen until the person chooses Show in the Deck's
// Agents section (or Keep there, which shows it first so a kept window is never
// out of sight). `hidden` on a raise of a window already on screen changes
// nothing. A pure `(state, event) -> (state, actions)` machine; every pair is
// tested (AgentWindowVisibilityTests).

public enum AgentWindowVisibility {
    public enum State: Equatable, CaseIterable {
        case shown
        case hidden
    }

    public enum Event: Equatable {
        /// An MCP connection's `open_app` or `send_link` raising the window,
        /// with the call's `hidden`.
        case agentRaise(hidden: Bool)
        /// The person's raise: a Deck tile, the Dock, the Window menu, ⌘`, a
        /// task the app started (WIN-2).
        case personRaise
        /// The Deck's Show (DECK-36).
        case show
        /// The Deck's Keep (DECK-36), before the ownership machine's `keep`.
        case keep
    }

    public enum Action: Equatable {
        /// Bring the window front by `WindowFront`'s steps for this asker.
        case front(WindowFront.Asker)
        /// The window came on screen: re-decide pause by WIN-18's rule, which
        /// no longer counts it as covered.
        case reevaluatePause
    }

    /// A new window's state: hidden only when an agent asked for it.
    public static func opened(hidden: Bool, asker: WindowFront.Asker) -> State {
        hidden && asker == .agent ? .hidden : .shown
    }

    public static func next(_ state: State, _ event: Event) -> (State, [Action]) {
        switch (state, event) {
        case (.shown, .agentRaise):
            // `hidden` on a raise of a window on screen changes nothing.
            return (.shown, [.front(.agent)])
        case (.hidden, .agentRaise(hidden: true)):
            return (.hidden, [])
        case (.hidden, .agentRaise(hidden: false)):
            // [NEEDS CLARIFICATION, MCP-127] for now the default raise shows it.
            return (.shown, [.front(.agent), .reevaluatePause])
        case (.shown, .personRaise):
            return (.shown, [.front(.person)])
        case (.hidden, .personRaise):
            // [NEEDS CLARIFICATION, MCP-127] for now the person's raise shows it.
            return (.shown, [.front(.person), .reevaluatePause])
        case (.shown, .show):
            return (.shown, [.front(.agent)])
        case (.hidden, .show), (.hidden, .keep):
            return (.shown, [.front(.agent), .reevaluatePause])
        case (.shown, .keep):
            return (.shown, [])
        }
    }
}
