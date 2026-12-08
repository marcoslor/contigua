// Whether a stream window is on screen or hidden (MCP-127, DECK-36). An agent's
// `open_app` or `send_link` with `hidden: true` opens a window that streams but
// is never ordered on screen until someone asks for that window: the Deck's
// Show (or Keep, which shows it first so a kept window is never out of sight),
// the agent's own raise without `hidden`, or the person's explicit raise (a
// Deck tile, Spotlight, an intent or `contigua://` link, the Dock, a pick of
// its row in a window menu), or an agent's `ask_person` handing it to the
// person (MCP-126), which brings it front with the keyboard. An implicit raise (a task the app started, the
// close-focus raise, ⌘`) leaves it hidden. `hidden` on a raise of a window
// already on screen changes nothing. A pure `(state, event) -> (state,
// actions)` machine; every pair is tested (AgentWindowVisibilityTests).

public enum AgentWindowVisibility {
    public enum State: Equatable, CaseIterable {
        case shown
        case hidden
    }

    public enum Event: Equatable {
        /// An MCP connection's `open_app` or `send_link` raising the window,
        /// with the call's `hidden`.
        case agentRaise(hidden: Bool)
        /// The person's explicit raise of this window (WIN-2): a Deck tile,
        /// Spotlight, an intent or `contigua://` link, a Dock click, a pick of
        /// its row in the app's window menu or the Dock shim's menu.
        case personRaise
        /// An implicit raise nobody asked for by this window: a task the app
        /// started (WIN-89), the close-focus raise of a sibling (WIN-88),
        /// Next Window ⌘` (WIN-30).
        case appRaise
        /// An agent's `ask_person` handing the window to the person (MCP-126),
        /// or the Deck's Show on a waiting row (DECK-36).
        case handOver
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
            // The agent's explicit call is the only way it brings its own
            // window up (a hand-over to the person needs it).
            return (.shown, [.front(.agent), .reevaluatePause])
        case (.shown, .personRaise), (.shown, .appRaise):
            return (.shown, [.front(.person)])
        case (.hidden, .personRaise):
            // The person's intent wins over the agent's: WIN-2's raise.
            return (.shown, [.front(.person), .reevaluatePause])
        case (.hidden, .appRaise):
            return (.hidden, [])
        case (.shown, .handOver):
            return (.shown, [.front(.handOver)])
        case (.hidden, .handOver):
            // The person is meant to act in it now (MCP-126): it comes on
            // screen with the keyboard.
            return (.shown, [.front(.handOver), .reevaluatePause])
        case (.shown, .show):
            return (.shown, [.front(.agent)])
        case (.hidden, .show), (.hidden, .keep):
            return (.shown, [.front(.agent), .reevaluatePause])
        case (.shown, .keep):
            return (.shown, [])
        }
    }
}
