// The Deck's Agents section (DECK-36): one row per window an agent's task
// owns (an MCP connection opened it and the person has not kept it, so the
// agent's end would close it; MCP-124, WIN-90), with Show, Keep and Close,
// and one per window a hand-over waits on (MCP-126), with Show, Done and
// Close. The section is absent when there is none. Pure model here; the
// window manager answers the rows and runs the actions.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// [DECK-36] One window an agent owns, as its row shows it.
struct DeckAgentRow: Identifiable, Equatable {
    /// Where the window is, in the row's second line.
    enum State: Equatable {
        case onScreen
        /// An agent opened it with `hidden: true` and nobody showed it (MCP-127).
        case hidden
        /// An agent handed it to the person (`ask_person`, MCP-126) and waits
        /// for Done; listed even once its agent left and it became theirs.
        case waiting

        var text: String {
            switch self {
            case .onScreen: return "On screen"
            case .hidden: return "Hidden"
            case .waiting: return "Waiting for you"
            }
        }
    }

    let stream: UInt32
    let label: String
    let package: String?
    let state: State

    var id: UInt32 { stream }

    /// The row's buttons: Keep while an agent owns the window; Done instead
    /// while a hand-over waits (the person already has it).
    var actions: [DeckAgentAction] {
        state == .waiting ? [.show, .done, .close] : [.show, .keep, .close]
    }
}

/// [DECK-36] What a row's buttons do.
enum DeckAgentAction: CaseIterable, Equatable {
    /// In front without the keyboard (MCP-125's steps); with it, as the
    /// hand-over brings it, while a hand-over waits (MCP-126).
    case show
    /// The agent marker's Keep (WIN-90): the window becomes the person's.
    case keep
    /// The hand-over strip's Done (MCP-126): the window goes back to the agent.
    case done
    /// The person's close (⌘W).
    case close

    var title: String {
        switch self {
        case .show: return "Show"
        case .keep: return "Keep"
        case .done: return "Done"
        case .close: return "Close"
        }
    }

    var help: String {
        switch self {
        case .show: return "Bring this window to the front."
        case .keep: return "Keep this window open when the agent is done."
        case .done: return HandOverCopy.doneHelp + "."
        case .close: return "Close this window."
        }
    }
}

/// [DECK-36] The section's rows, pure.
enum DeckAgents {
    static let title = "Agents"
    /// A link window that has not learnt the app showing it yet.
    static let linkLabel = "Link"

    /// One open window as the manager sees it.
    struct Window: Equatable {
        let stream: UInt32
        /// An agent's task owns it (the ledger's `canKeep`).
        let owned: Bool
        let label: String
        let package: String?
        /// Off screen until Show (MCP-127).
        var hidden = false
        /// A hand-over waits on it (MCP-126).
        var waiting = false
    }

    /// What the window lists: a hand-over that waits for the person, and a
    /// window kept off screen, which nothing else could show them. One on
    /// screen carries its own marker (WIN-90), and the card counts the agents.
    static func needingYou(_ rows: [DeckAgentRow]) -> [DeckAgentRow] { rows.filter { $0.state != .onScreen } }

    /// The windows agents own, and those a hand-over waits on (even once
    /// their agent left), in the order they opened (their stream ids).
    static func rows(_ windows: [Window]) -> [DeckAgentRow] {
        windows.filter { $0.owned || $0.waiting }.sorted { $0.stream < $1.stream }.map {
            DeckAgentRow(stream: $0.stream, label: $0.label, package: $0.package,
                         state: $0.waiting ? .waiting : $0.hidden ? .hidden : .onScreen)
        }
    }
}

/// [DECK-36] The section: the header at the page's edge, then one row
/// per window. Not dimmed with the start page while the link is down: the
/// buttons act on the Mac's windows.
struct DeckAgentsSection: View {
    let rows: [DeckAgentRow]
    let icons: [String: NSImage]
    let act: (DeckAgentAction, UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CatchUpTitle(DeckAgents.title)
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    DeckAgentRowView(row: row, icon: row.package.flatMap { icons[$0] }, act: act)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DeckAgents.title)
        .accessibilityIdentifier("deck.agents")
    }
}

/// [DECK-36] One window an agent owns: its app's icon, its name and where it
/// is, then its buttons (Show, Keep and Close; Show, Done and Close while a
/// hand-over waits). VoiceOver reads the row as one element
/// with the three buttons as its actions.
struct DeckAgentRowView: View {
    let row: DeckAgentRow
    let icon: NSImage?
    let act: (DeckAgentAction, UInt32) -> Void
    @Environment(\.coLook) private var look

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "sparkles").foregroundStyle(.secondary)
                }
            }
            .frame(width: 22, height: 22)
            .clipShape(.rect(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.label).font(.body).lineLimit(1).truncationMode(.middle)
                Text(row.state.text).font(.subheadline).opacity(0.85)
            }
            Spacer(minLength: 8)
            ForEach(row.actions, id: \.self) { action in
                Button(action.title) { act(action, row.stream) }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .help(action.help)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .lookCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.state.text)")
        .accessibilityHint("Opened by an AI agent")
        .accessibilityActions {
            ForEach(row.actions, id: \.self) { action in
                Button(action.title) { act(action, row.stream) }
            }
        }
    }
}
