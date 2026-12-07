// A Dock click on Contigua itself (DECK-10, DECK-18): the Deck is the app's one
// home window, so the reopen always opens it when it was closed, unminimises it
// and raises it — even while a streamed app window, the Phone Mirror or Settings
// is visible. AppKit's own answer would raise whichever window was last on
// screen, so the app takes the reopen itself and answers false. A phone app's
// shim keeps its own click: `DockApps.onOpen` raises that app's window
// (docs/design/dock.md).

/// The reopen's one decision, kept out of AppKit so K2 drives the same answer
/// the delegate applies.
enum DeckReopen {
    struct Outcome: Equatable {
        /// The Deck is opened when it was closed, unminimised and raised.
        let opensDeck: Bool
        /// What `applicationShouldHandleReopen` returns. True would also let
        /// AppKit raise another window over the Deck, so it is always false.
        let appKitRaisesAnotherWindow: Bool
    }

    /// `hasVisibleWindows` does not change the answer: a visible window may be
    /// a stream window, the Phone Mirror or Settings, and the docked icon the
    /// person clicked belongs to Contigua — the ask is for its Deck.
    static func outcome(hasVisibleWindows: Bool) -> Outcome {
        Outcome(opensDeck: true, appKitRaisesAnotherWindow: false)
    }
}
