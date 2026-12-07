// How a stream window comes to the front (WIN-2, MCP-125). Every entry point
// a person uses (a Deck tile, Find Apps, the Dock, a link) raises the window,
// makes it key and activates Contigua. An MCP connection's `open_app` or
// `send_link`, whether it opens a window or raises one, only orders the window
// in front of every other: it never takes the keyboard from whatever the
// person is typing in, never activates Contigua, and a minimised window comes
// back without becoming key. The one exception is `ask_person` (MCP-126): the
// window is handed to the person, so it takes the keyboard and Contigua
// activates. Pure: the window manager runs the steps.

public enum WindowFront {
    /// Who is bringing the window front.
    public enum Asker: Equatable, CaseIterable {
        /// The person's own path (WIN-2), the app's own task included.
        case person
        /// An MCP connection's open or raise (MCP-125).
        case agent
        /// An agent's `ask_person` (MCP-126): MCP-125's one exception. The
        /// person is meant to type now, so the window takes the keyboard and
        /// Contigua activates, whatever the caller's own say.
        case handOver
    }

    /// One AppKit step, in order.
    public enum Step: Equatable {
        case deminiaturize
        case makeKeyAndOrderFront
        /// In front of every window, the app active or not, and not key.
        case orderFrontRegardless
        /// Give the keyboard back to the window that had it before the steps
        /// began, if a step (a deminiaturise) took it.
        case keepKey
        case activateApp
    }

    /// The steps for a window that is `miniaturized` now; `activate` is the
    /// caller's own say on activation for a person's path (a task the app
    /// started on its own does not activate, WIN-89).
    public static func steps(asker: Asker, miniaturized: Bool, activate: Bool) -> [Step] {
        switch asker {
        case .person:
            return (miniaturized ? [.deminiaturize] : []) + [.makeKeyAndOrderFront]
                + (activate ? [.activateApp] : [])
        case .agent:
            return (miniaturized ? [.deminiaturize, .keepKey] : []) + [.orderFrontRegardless]
        case .handOver:
            return (miniaturized ? [.deminiaturize] : []) + [.makeKeyAndOrderFront, .activateApp]
        }
    }
}
