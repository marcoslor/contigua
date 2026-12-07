// Who has a window: the agent or the person (MCP-126, docs/design/mcp.md
// "Handing a window to the person"). An agent's `ask_person` hands the window
// to the person with its own reason; while the person has it every agent is
// locked out of it (`person_has_it`), and only the person's Done or the
// window's close gives it back. Nothing else ends a hand-over: no bound, no
// cancel, no connection's end. A pure `(state, event) -> (state, actions)`
// machine per window; every pair is tested (MCPHandOverTests).

public enum MCPHandOver {
    public enum State: Equatable {
        /// Agents may read and act on the window (the default).
        case agent
        /// The person has the window: the band shows "Your turn" with the
        /// agent's `reason` and Done; agents are locked out.
        case person(reason: String)
        /// The window closed; nothing more happens to it.
        case closed
    }

    public enum Event: Equatable {
        /// An agent's `ask_person` with its reason.
        case ask(reason: String)
        /// The person pressed Done in the band.
        case done
        /// The window closed, whoever closed it.
        case windowClosed
    }

    /// What a waiting `ask_person` answers (`answer`).
    public enum Answer: String, Equatable, CaseIterable, Sendable {
        case done
        case closed
        /// The call's own 50 s bound passed; the hand-over goes on (MCP-8).
        case stillWaiting = "still_waiting"
    }

    public enum Action: Equatable {
        /// Bring the window front, make it key and activate Contigua (MCP-125's
        /// one exception), and show the band's "Your turn" with the reason.
        case giveToPerson(reason: String)
        /// Take the band's "Your turn" away: agents may use the window again.
        case giveBack
        /// Answer every `ask_person` waiting on the window.
        case answer(Answer)
    }

    public static func next(_ state: State, _ event: Event) -> (State, [Action]) {
        switch (state, event) {
        case (.agent, .ask(let reason)):
            return (.person(reason: reason), [.giveToPerson(reason: reason)])
        case (.person, .ask):
            // A further call keeps waiting on the same hand-over: the reason
            // the person reads does not change under them.
            return (state, [])
        case (.person, .done):
            return (.agent, [.giveBack, .answer(.done)])
        case (.person, .windowClosed):
            return (.closed, [.answer(.closed)])
        case (.agent, .done):
            // No band offers Done: nothing to do.
            return (state, [])
        case (.agent, .windowClosed):
            return (.closed, [])
        case (.closed, _):
            return (.closed, [])
        }
    }

    /// Whether every agent is locked out of the window (`person_has_it`).
    public static func isPersons(_ state: State) -> Bool {
        if case .person = state { return true }
        return false
    }

    /// The reason the band shows, while the person has the window.
    public static func reason(_ state: State) -> String? {
        if case .person(let reason) = state { return reason }
        return nil
    }

    /// The longest reason, in Unicode code points (MCP-126).
    public static let maxReason = 120

    /// How long one `ask_person` waits before it answers `still_waiting`
    /// (MCP-8): under an MCP client's 60 s timeout (#428).
    public static let waitBound: Duration = .seconds(50)
}
