// The Deck's Agents section (DECK-36): one row per window an agent's task
// owns (an MCP connection opened it and the person has not kept it, so the
// agent's end would close it; MCP-124, WIN-90), with Show, Keep and Close.
// The section is absent when no agent owns a window. Pure model here; the
// window manager answers the rows and runs the actions.

import AppKit
import ContiguaCore
import SwiftUI

/// [DECK-36] One window an agent owns, as its row shows it.
struct DeckAgentRow: Identifiable, Equatable {
    /// Where the window is, in the row's second line.
    enum State: Equatable {
        case onScreen
        /// An agent opened it with `hidden: true` and nobody showed it (MCP-127).
        case hidden
        // #459 seam: a hand-over waiting for the person will be one more
        // state here ("Waiting for you"), with its own action. Not built.

        var text: String {
            switch self {
            case .onScreen: return "On screen"
            case .hidden: return "Hidden"
            }
        }
    }

    let stream: UInt32
    let label: String
    let package: String?
    let state: State

    var id: UInt32 { stream }
}

/// [DECK-36] What a row's buttons do.
enum DeckAgentAction: CaseIterable, Equatable {
    /// In front without the keyboard (MCP-125's steps).
    case show
    /// The agent marker's Keep (WIN-90): the window becomes the person's.
    case keep
    /// The person's close (⌘W).
    case close

    var title: String {
        switch self {
        case .show: return "Show"
        case .keep: return "Keep"
        case .close: return "Close"
        }
    }

    var help: String {
        switch self {
        case .show: return "Bring this window to the front."
        case .keep: return "Keep this window open when the agent is done."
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
    }

    /// The windows agents own, in the order they opened (their stream ids).
    static func rows(_ windows: [Window]) -> [DeckAgentRow] {
        windows.filter(\.owned).sorted { $0.stream < $1.stream }.map {
            DeckAgentRow(stream: $0.stream, label: $0.label, package: $0.package,
                         state: $0.hidden ? .hidden : .onScreen)
        }
    }
}

/// [DECK-36] The section: the header at the page's edge, then one glass row
/// per window. Not dimmed with the start page while the link is down: the
/// buttons act on the Mac's windows.
struct DeckAgentsSection: View {
    let rows: [DeckAgentRow]
    let icons: [String: NSImage]
    let act: (DeckAgentAction, UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DeckPageLayout.headerGap) {
            DeckSectionHeader(title: DeckAgents.title)
                .frame(height: DeckPageLayout.headerHeight)
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 8) {
                    ForEach(rows) { row in
                        DeckAgentRowView(row: row, icon: row.package.flatMap { icons[$0] }, act: act)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DeckAgents.title)
        .accessibilityIdentifier("deck.agents")
    }
}

/// [DECK-36] One window an agent owns: its app's icon, its name and where it
/// is, then Show, Keep and Close. VoiceOver reads the row as one element
/// with the three buttons as its actions.
struct DeckAgentRowView: View {
    let row: DeckAgentRow
    let icon: NSImage?
    let act: (DeckAgentAction, UInt32) -> Void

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
                Text(row.state.text).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ForEach(DeckAgentAction.allCases, id: \.self) { action in
                Button(action.title) { act(action, row.stream) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help(action.help)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.state.text)")
        .accessibilityHint("Opened by an AI agent")
        .accessibilityAction(named: DeckAgentAction.show.title) { act(.show, row.stream) }
        .accessibilityAction(named: DeckAgentAction.keep.title) { act(.keep, row.stream) }
        .accessibilityAction(named: DeckAgentAction.close.title) { act(.close, row.stream) }
    }
}
