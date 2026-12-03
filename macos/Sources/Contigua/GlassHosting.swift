// Small glass pieces that live inside the AppKit stream windows: the link pill
// (the hover header is in WindowChrome.swift). Each is an `NSGlassEffectView` whose
// content is SwiftUI (docs/DESIGN.md "AppKit-hosted bits").

import AppKit
import SwiftUI

/// One optional action on a glass pill (the paste flow's "Share Instead").
struct GlassPillButton {
    var title: String
    var help: String
    var action: () -> Void
}

/// The sending pill's one line (FILES-14): the file and its percentage, and,
/// while a refusal is riding it, that reason after an em dash.
enum DropPillText {
    static func line(name: String, fraction: Double, notice: String?) -> String {
        let base = name.isEmpty
            ? "Sending…"
            : "Sending \(name)… \(Int((fraction * 100).rounded())) %"
        guard let notice else { return base }
        return "\(base) — \(notice)"
    }
}

/// What a stream window's drop pill shows (FILES-14): a line, its progress
/// spinner, and the one button that stops the transfer while it runs.
struct DropPillState {
    var text: String
    var showsProgress: Bool
    var button: GlassPillButton?

    static func sending(_ text: String, cancel: @escaping () -> Void) -> DropPillState {
        DropPillState(text: text, showsProgress: true,
                      button: GlassPillButton(title: "Cancel", help: "Stop sending this file.",
                                              action: cancel))
    }

    static func outcome(_ text: String) -> DropPillState {
        DropPillState(text: text, showsProgress: false, button: nil)
    }
}

private struct PillContent: View {
    let text: String
    let showsProgress: Bool
    let button: GlassPillButton?

    var body: some View {
        HStack(spacing: 8) {
            if showsProgress { ProgressView().controlSize(.small) }
            Text(text).font(.caption)
            if let button {
                Button(button.title, action: button.action)
                    .font(.caption)
                    .buttonStyle(.link)
                    .help(button.help)
                    .accessibilityLabel(button.help)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }
}

final class GlassPillView: NSGlassEffectView {
    private let host = NSHostingView(rootView: PillContent(text: "", showsProgress: false,
                                                           button: nil))
    /// The words the pill shows. The e2e reads them to tell one pill from
    /// another ("Not responding" from "Reconnecting…") in the same view tree.
    private(set) var text: String
    /// Where `fade(to:)` is taking the alpha; nil until the first fade, so the
    /// state never counts a pill whose fade-in was never started as shown.
    private(set) var fadeTarget: CGFloat?

    init(text: String, showsProgress: Bool, button: GlassPillButton? = nil) {
        self.text = text
        super.init(frame: .zero)
        cornerRadius = 18
        host.rootView = PillContent(text: text, showsProgress: showsProgress, button: button)
        contentView = host
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setText(_ text: String, showsProgress: Bool, button: GlassPillButton? = nil) {
        self.text = text
        host.rootView = PillContent(text: text, showsProgress: showsProgress, button: button)
    }

    override var fittingSize: NSSize { host.fittingSize }

    func fade(to alpha: CGFloat, reduceMotion: Bool = false, completion: (() -> Void)? = nil) {
        fadeTarget = alpha
        guard !reduceMotion else {
            // Reduce Motion: the pill comes or goes at once (CONV-MAC-22).
            alphaValue = alpha
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = alpha > 0 ? 0.2 : 0.3
            animator().alphaValue = alpha
        }, completionHandler: completion)
    }
}
