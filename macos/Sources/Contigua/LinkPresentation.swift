// The Link's presentation (R1), apart from Link.swift because it names the
// Deck, panel and Settings surfaces' own types.

import ContiguaCore
import ContiguaWindowHost
import Foundation

// MARK: - One presentation for every surface (R1)

/// What the Deck, the menu-bar panel and the Settings row show for one Link
/// value. Pure, so the table test can walk every state and prove the three
/// surfaces never disagree (AGENTS.md: one truth, one derivation).
struct LinkPresentation: Equatable {
    var banner: Banner?
    /// The Deck's app grid and its Phone button are live only online.
    var deckInteractive: Bool
    var panelNotice: Banner?
    var settingsPresence: DevicePresence
    var chip: Chip?

    init(link: Link, naming: @escaping (PhoneRef) -> String = { $0.name },
         lastSeen: Date? = nil) {
        banner = link.banner(naming: naming, lastSeen: lastSeen)
        deckInteractive = link.isOnline
        panelNotice = PhonePanelNotice.banner(for: link, naming: naming, lastSeen: lastSeen)
        settingsPresence = DevicePresence(link)
        chip = link.chip
    }
}

extension CoLook {
    var mark: CoMarkState {
        switch self {
        case .connected: .joined
        case .offline: .gone
        case .looking, .needsYou, .paused: .apart
        }
    }
}

extension Link {
    /// The state's colour (docs/design/one-look.md).
    var look: CoLook {
        switch self {
        case .online: .connected
        case .idle, .connecting, .reconnecting, .pairing: .looking
        case .settingUp(_, let needs): needs == .starting ? .looking : .needsYou
        case .needsPairing: .needsYou
        case .offline(_, let cause):
            switch cause {
            case .connectionsOff: .paused
            case .localNetworkDenied, .versionMismatch, .pairingsOff: .needsYou
            case .unreachable, .full, .notFound: .offline
            }
        }
    }

    var mark: CoMarkState { look.mark }
}
