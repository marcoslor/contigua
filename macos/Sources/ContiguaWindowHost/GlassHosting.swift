// Small glass pieces that live inside the AppKit stream windows: the link pill
// (the hover header is in WindowChrome.swift). Each is an `NSGlassEffectView` whose
// content is plain AppKit, so the stream-window path links no SwiftUI
// (docs/DESIGN.md "AppKit-hosted bits", docs/design/window-host.md).

import AppKit

/// One optional action on a glass pill (the paste flow's "Share Instead").
public struct GlassPillButton {
    var title: String
    var help: String
    var action: () -> Void
}

/// The sending pill's one line (FILES-14): the file and its percentage, and,
/// while a refusal is riding it, that reason after an em dash.
public enum DropPillText: Sendable {
    public static func line(name: String, fraction: Double, notice: String?) -> String {
        let base = name.isEmpty
            ? "Sending…"
            : "Sending \(name)… \(Int((fraction * 100).rounded())) %"
        guard let notice else { return base }
        return "\(base) — \(notice)"
    }
}

/// What a stream window's drop pill shows (FILES-14): a line, its progress
/// spinner, and the one button that stops the transfer while it runs.
public struct DropPillState {
    var text: String
    var showsProgress: Bool
    var button: GlassPillButton?

    public static func sending(_ text: String, cancel: @escaping () -> Void) -> DropPillState {
        DropPillState(text: text, showsProgress: true,
                      button: GlassPillButton(title: "Cancel", help: "Stop sending this file.",
                                              action: cancel))
    }

    public static func outcome(_ text: String) -> DropPillState {
        DropPillState(text: text, showsProgress: false, button: nil)
    }

    /// The pill's line, for a shim's copy of it (`window.dropPill`).
    public var caption: String { text }
    /// A transfer runs: the spinner and its Cancel.
    public var isSending: Bool { showsProgress }
}

extension NSGlassEffectView {
    /// Glass under a control lights and gives with the pointer, from macOS 27.
    /// The release is built with the macOS 26 SDK, which cannot name the property.
    func setInteractive(_ on: Bool) {
        guard responds(to: Selector(("setEffectIsInteractive:"))) else { return }
        setValue(on, forKey: "effectIsInteractive")
    }
}

public final class GlassPillView: NSGlassEffectView {
    /// The pill's row: spinner, caption and the optional button, 8 pt
    /// apart, 14 pt in from each side, 36 pt tall.
    private let row = NSStackView()
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let linkButton = NSButton(title: "", target: nil, action: nil)
    private lazy var actionWidth = linkButton.widthAnchor.constraint(equalToConstant: 0)
    private var buttonAction: (() -> Void)?
    /// The words the pill shows. The e2e reads them to tell one pill from
    /// another ("Out of reach" from "Reaching…") in the same view tree.
    private(set) var text: String
    /// Where `fade(to:)` is taking the alpha; nil until the first fade, so the
    /// state never counts a pill whose fade-in was never started as shown.
    public private(set) var fadeTarget: CGFloat?

    /// The glass gives under the pointer: only while there is a button on it.
    private(set) var answersPointer = false

    static let height: CGFloat = 36
    static let horizontalPadding: CGFloat = 14
    static let spacing: CGFloat = 8
    /// A pill is only up over a picture, while the phone is in touch.
    private static let look = CoLook.connected
    private static let actionHeight: CGFloat = 24

    public init(text: String, showsProgress: Bool, button: GlassPillButton? = nil) {
        self.text = text
        super.init(frame: .zero)
        cornerRadius = 18
        // The flat colour over glass, as the main window's pill: what it says
        // reads over any picture.
        tintColor = Self.look.ground.withAlphaComponent(0.88)
        appearance = NSAppearance(named: .darkAqua)
        let caption = NSFont.systemFont(ofSize: 13, weight: .semibold)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        label.font = caption
        label.textColor = Self.look.ink
        label.lineBreakMode = .byTruncatingTail
        linkButton.isBordered = false
        linkButton.bezelStyle = .inline
        linkButton.setButtonType(.momentaryChange)
        linkButton.font = caption
        linkButton.wantsLayer = true
        linkButton.layer?.backgroundColor = Self.look.ink.cgColor
        linkButton.layer?.cornerRadius = Self.actionHeight / 2
        linkButton.heightAnchor.constraint(equalToConstant: Self.actionHeight).isActive = true
        linkButton.target = self
        linkButton.action = #selector(linkButtonPressed)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Self.spacing
        row.edgeInsets = NSEdgeInsets(top: 0, left: Self.horizontalPadding, bottom: 0,
                                      right: Self.horizontalPadding)
        row.detachesHiddenViews = true
        for view in [spinner, label, linkButton] as [NSView] { row.addArrangedSubview(view) }
        row.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        contentView = row
        apply(showsProgress: showsProgress, button: button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    func setText(_ text: String, showsProgress: Bool, button: GlassPillButton? = nil) {
        self.text = text
        apply(showsProgress: showsProgress, button: button)
    }

    public override var fittingSize: NSSize { row.fittingSize }

    /// Whether the spinner shows (a test reads it).
    var showsProgress: Bool { !spinner.isHidden }

    /// The link button, while the pill carries one (a test presses it).
    var actionButton: NSButton? { linkButton.isHidden ? nil : linkButton }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !spinner.isHidden {
            spinner.startAnimation(nil)
        } else if window == nil {
            spinner.stopAnimation(nil)
        }
    }

    private func apply(showsProgress: Bool, button: GlassPillButton?) {
        label.stringValue = text
        spinner.isHidden = !showsProgress
        if showsProgress { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        buttonAction = button?.action
        linkButton.isHidden = button == nil
        answersPointer = button != nil
        setInteractive(answersPointer)
        if let button {
            let font = linkButton.font ?? NSFont.systemFont(ofSize: 13, weight: .semibold)
            linkButton.attributedTitle = NSAttributedString(
                string: button.title,
                attributes: [.font: font, .foregroundColor: Self.look.ground])
            linkButton.attributedAlternateTitle = NSAttributedString(
                string: button.title,
                attributes: [
                    .font: font,
                    .foregroundColor: Self.look.ground.withAlphaComponent(0.55),
                ])
            actionWidth.constant = ceil(linkButton.attributedTitle.size().width) + 20
            actionWidth.isActive = true
            row.edgeInsets.right = (Self.height - Self.actionHeight) / 2
            linkButton.toolTip = button.help
            linkButton.setAccessibilityLabel(button.help)
        } else {
            actionWidth.isActive = false
            row.edgeInsets.right = Self.horizontalPadding
            linkButton.attributedTitle = NSAttributedString()
            linkButton.attributedAlternateTitle = NSAttributedString()
            linkButton.toolTip = nil
            linkButton.setAccessibilityLabel(nil)
        }
    }

    @objc private func linkButtonPressed() { buttonAction?() }

    public func fade(to alpha: CGFloat, reduceMotion: Bool = false, completion: (() -> Void)? = nil) {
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
