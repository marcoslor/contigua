// "Pick up <App>" in the Mac window (DECK-37): the app open on the phone, as
// one row that continues it in its own Mac window.
//
// To place it:
//   1. Put `PickUpRow()` where the row belongs, on a page in the connected
//      look. With nothing to offer it is no view at all, so a stack leaves no
//      gap for it.
//   2. Put `.pickUpWatch(visible:)` on the page around it, never on the row
//      itself: an absent row gets no appear events. `visible` is true only
//      while a person can see the page, so false while its window is
//      minimised, covered or closed. Leaving the view tree counts as hidden.
//
// The phone is asked only while a page says visible, through the panel's own
// poller and its 2 s budget (PANEL-26).

import AppKit
import ContiguaWindowHost
import SwiftUI

/// What the row offers, and the rule for when it offers anything.
struct PickUpOffer: Equatable {
    let pkg: String
    let label: String
    let icon: NSImage?

    var title: String { "Pick up \(label)" }

    /// Nil, so no row, unless the phone is online, a page is in view and the
    /// phone named an app this Mac can name too. An answer from before the page
    /// came into view counts only while it is fresh, so a page that comes back
    /// never shows the app of an hour ago.
    static func offer(online: Bool, pageSince: Date?, answer: FrontAppAnswer, answeredAt: Date?,
                      label: String?, icon: NSImage?) -> PickUpOffer? {
        guard online, let pageSince, FrontAppFreshness.isFresh(answeredAt, now: pageSince) else { return nil }
        switch answer {
        case .unanswered, .none:
            return nil
        case .pkg(let pkg):
            guard let label, !label.isEmpty else { return nil }
            return PickUpOffer(pkg: pkg, label: label, icon: icon)
        }
    }
}

extension ConnectionController {
    /// The row's offer now; nil hides it.
    var pickUpOffer: PickUpOffer? {
        let app = frontAppRow
        return PickUpOffer.offer(online: link.isOnline, pageSince: frontWatch.pageSince, answer: frontApp.answer,
                                 answeredAt: frontAppRepliedAt, label: app?.label, icon: app?.icon)
    }

    /// The row's button: the app's window when this Mac already has one, else
    /// the panel's own way to continue it (SHARE-10).
    func pickUp(_ offer: PickUpOffer) {
        guard link.isOnline, !windows.raiseWindow(showing: offer.pkg) else { return }
        continueOnMac()
    }
}

struct PickUpRow: View {
    var look: CoLook = .connected

    @Environment(ConnectionController.self) private var controller

    var body: some View {
        if let offer = controller.pickUpOffer {
            HStack(spacing: 14) {
                icon(offer)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                Text(offer.title)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Open") { controller.pickUp(offer) }
                    .buttonStyle(LookButtonStyle(look: look, small: true))
                    .accessibilityLabel("Open \(offer.label)")
            }
            .padding(12)
            .foregroundStyle(look.inkColor)
            .background(look.inkColor.opacity(0.1), in: .rect(cornerRadius: 24))
        }
    }

    @ViewBuilder
    private func icon(_ offer: PickUpOffer) -> some View {
        if let icon = offer.icon {
            // The Deck's render, already in its own shape.
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(look.groundColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(look.inkColor, in: LookShape(shape: .cookie))
        }
    }
}

extension View {
    /// Says whether the page that holds a `PickUpRow` can be seen now.
    func pickUpWatch(visible: Bool) -> some View { modifier(PickUpWatch(visible: visible)) }
}

private struct PickUpWatch: ViewModifier {
    /// Whether this page's begin still waits for its end.
    @MainActor
    private final class Lease {
        var held = false
    }

    let visible: Bool

    @Environment(ConnectionController.self) private var controller
    @State private var lease = Lease()

    func body(content: Content) -> some View {
        content
            .onAppear { hold(visible) }
            .onChange(of: visible) { _, visible in hold(visible) }
            .onDisappear { hold(false) }
    }

    private func hold(_ wanted: Bool) {
        guard wanted != lease.held else { return }
        lease.held = wanted
        if wanted { controller.beginPickUpWatch() } else { controller.endPickUpWatch() }
    }
}
