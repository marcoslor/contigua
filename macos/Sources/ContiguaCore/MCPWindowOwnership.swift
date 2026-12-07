// Who owns a window (WIN-90, MCP-51; docs/design/mcp.md "Windows and who
// opened them"): the agent whose connection opened it, the person, or the
// app. A window an agent opens belongs to that agent's task until the person
// takes it with Keep. A pure `(owner, event) -> (owner, actions)` machine;
// every pair is tested (MCPWindowOwnershipTests).

public enum MCPWindowOwnership {
    public typealias Owner = MCPWindowLedger.Opener

    public enum Event: Equatable {
        /// The person chose Keep in the window's agent marker (WIN-90).
        case keep
    }

    public enum Action: Equatable {}

    public static func next(_ owner: Owner, _ event: Event) -> (Owner, [Action]) {
        switch (owner, event) {
        case (.client, .keep):
            return (.person, [])
        case (.person, .keep), (.app, .keep):
            return (owner, [])
        }
    }

    /// Whether the marker's Keep may act: only on an agent's window (WIN-90).
    public static func canKeep(_ owner: Owner) -> Bool {
        if case .client = owner { return true }
        return false
    }
}
