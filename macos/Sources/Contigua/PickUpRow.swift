// "Pick up <App>" in the Mac window (DECK-37): the app open on the phone, as
// one button that continues it in its own Mac window.
//
// The page around it carries `.pickUpWatch(visible:)`, never the row itself: an
// absent row gets no appear events.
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
        guard link.isOnline else { return }
        noteOpened(offer.pkg)
        guard !windows.raiseWindow(showing: offer.pkg) else { return }
        continueOnMac()
    }
}

/// The app open on the phone, as one button at the end of the page's last line.
struct PickUpPill: View {
    var look: CoLook = .connected

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        if let offer = controller.pickUpOffer {
            Button { controller.pickUp(offer) } label: {
                HStack(spacing: 8) {
                    icon(offer).frame(width: 28, height: 28).accessibilityHidden(true)
                    Text(offer.title).lineLimit(1).truncationMode(.tail)
                }
                .padding(.leading, -18)
                .padding(.trailing, -8)
                .frame(maxWidth: 220)
                .fixedSize()
            }
            .buttonStyle(LookButtonStyle(look: look))
            .accessibilityLabel(offer.title)
            .id(offer.pkg)
            .transition(Motion.reduce(system: systemReduceMotion)
                ? .opacity : .scale(scale: 0.9, anchor: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func icon(_ offer: PickUpOffer) -> some View {
        if let icon = offer.icon {
            // The Deck's render, already in its own shape.
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(look.inkColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(look.groundColor, in: LookShape(shape: .cookie))
        }
    }
}

extension View {
    /// Says whether the page that holds a `PickUpPill` can be seen now.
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
