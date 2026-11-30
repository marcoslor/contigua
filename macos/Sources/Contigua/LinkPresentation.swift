// The Link's presentation (R1), apart from Link.swift because it names the
// Deck, panel and Settings surfaces' own types.

import ContiguaCore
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
