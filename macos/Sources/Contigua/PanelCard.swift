// The menu bar panel's surface (PANEL-4): the card on glass tinted with the
// state's colour. The status item's panel and the e2e's host share it.

import AppKit
import ContiguaWindowHost

final class PanelCard: NSView {
    /// The glass shows on each side of the card.
    static let inset: CGFloat = 10
    static let cornerRadius: CGFloat = 26
    /// Enough of the colour for the words over any window behind.
    static let tint: CGFloat = 0.88

    /// The hosted card, inside the glass.
    let host: NSView
    private let glass = NSGlassEffectView()

    init(host: NSView) {
        self.host = host
        super.init(frame: .zero)
        // The glass leaves a faint square behind its round corners, and the
        // window's shadow draws its outline there (PANEL-22).
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        let content = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(host)
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = content
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.inset),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.inset),
            host.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.inset),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.inset),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    func show(_ look: CoLook) {
        glass.tintColor = look.ground.withAlphaComponent(Self.tint)
    }

    /// The hosted card's frame in the window.
    var hostFrame: NSRect { host.convert(host.bounds, to: nil) }
}
