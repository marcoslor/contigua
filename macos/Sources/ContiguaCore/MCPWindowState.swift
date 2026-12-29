// MCP-21: a window's lifecycle as a client reads it. Pure, so the stream window
// (ContiguaWindowHost) reports it and the MCP tools (Contigua) answer with it.

/// MCP-21: a window's closed set of state tokens. The three link-down steps
/// all read `offline` to a client.
public enum MCPWindowState {
    public enum Lifecycle: Equatable, Sendable {
        case opening, live, paused, stalled, linkDown, reconnecting, offline, closed
        /// The app went to another Mac; the window stays for the person (MCP-139).
        case moved
    }

    public static func token(_ state: Lifecycle) -> String {
        switch state {
        case .opening: return "opening"
        case .live: return "live"
        case .paused: return "paused"
        case .stalled: return "stalled"
        case .linkDown, .reconnecting, .offline: return "offline"
        case .closed: return "closed"
        case .moved: return "moved"
        }
    }
}
