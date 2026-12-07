// Who owns a window (WIN-90, MCP-51, MCP-124; docs/design/mcp.md "Windows
// and who opened them"): the agent whose connection opened it, the person, or
// the app. A window an agent opens belongs to that agent's task: it closes
// when the agent's connection ends, unless the person took it with Keep. The
// person's input alone is no event here: it never changes the owner. A window
// handed to the person (`ask_person`, MCP-126) when its agent's connection ends
// becomes the person's instead of closing. A pure
// `(owner, event) -> (owner, actions)` machine; every pair is tested
// (MCPWindowOwnershipTests).

public enum MCPWindowOwnership {
    public typealias Owner = MCPWindowLedger.Opener

    public enum Event: Equatable {
        /// The person chose Keep in the window's agent marker (WIN-90).
        case keep
        /// An MCP connection ended: EOF, Disconnect agent, the setting off
        /// (MCP-124).
        case clientGone(MCPClientID)
        /// An MCP connection ended while the person had the window (an
        /// `ask_person` hand-over, MCP-126): like `keep`, the window becomes
        /// the person's, so it stays open.
        case handedOverAtEnd(MCPClientID)
    }

    public enum Action: Equatable {
        /// Close the window as `close_window` from that connection does
        /// (MCP-52's `closed`, MCP-54).
        case close(by: MCPClientID)
    }

    public static func next(_ owner: Owner, _ event: Event) -> (Owner, [Action]) {
        switch (owner, event) {
        case (.client, .keep):
            return (.person, [])
        case (.person, .keep), (.app, .keep):
            return (owner, [])
        case (.client(let opener), .clientGone(let gone)):
            // The window stays the agent's until it is gone; the close is
            // that connection's (MCP-124).
            return (owner, opener == gone ? [.close(by: gone)] : [])
        case (.person, .clientGone), (.app, .clientGone):
            return (owner, [])
        case (.client(let opener), .handedOverAtEnd(let gone)):
            // The owner left while the person had the window: it is the
            // person's now and nothing closes (MCP-126, MCP-124).
            return (opener == gone ? .person : owner, [])
        case (.person, .handedOverAtEnd), (.app, .handedOverAtEnd):
            return (owner, [])
        }
    }

    /// Whether the marker's Keep may act: only on an agent's window (WIN-90).
    public static func canKeep(_ owner: Owner) -> Bool {
        if case .client = owner { return true }
        return false
    }
}
