// The band's "Your turn" strip (MCP-126, docs/UX.md "Handing a window to the
// person"): while an agent has handed a window to the person with
// `ask_person`, a glass strip hangs from the band over the top of the picture
// with "Your turn", the agent's reason in its own quotes and attributed to the
// agent (never as Contigua's own sentence), and Done. Done gives the window
// back; the strip is the hand-over's only way to end besides closing the
// window.

import AppKit

/// The strip's copy, in one place (UX.md).
public enum HandOverCopy: Sendable {
    static let title = "Your turn"
    static let done = "Done"
    public static let doneHelp = "Give this window back to the AI agent"
    /// The reason as the agent's words: attributed and in curly quotes, so an
    /// agent cannot make Contigua itself appear to ask for anything.
    static func quote(_ reason: String) -> String { "AI agent: \u{201C}\(reason)\u{201D}" }
    /// The bar's waiting marker (WIN-90's marker while a hand-over waits).
    public static let waitingSymbol = "hand.raised"
    static let waitingHelp = "An AI agent is waiting for you"
    static let waitingLabel = "AI agent, waiting for you"
    /// The marker menu's first line while a hand-over waits.
    static let waitingLine = "An AI agent is waiting for you to finish here and press Done."
}

public final class HandOverStripView: NSView {
    /// From the picture's sides and its top edge.
    static let inset: CGFloat = 8
    static let padding: CGFloat = 10
    static let maxWidth: CGFloat = 520
    static let cornerRadius: CGFloat = 12
    /// The reason wraps to at most this many lines (120 code points fit).
    static let maxQuoteLines = 3

    private let glass = NSGlassEffectView()
    private let title = NSTextField(labelWithString: HandOverCopy.title)
    private let quote = NSTextField(wrappingLabelWithString: "")
    public let doneButton = NSButton(title: HandOverCopy.done, target: nil, action: nil)

    /// The person pressed Done.
    var onDone: (() -> Void)?
    /// The reason shown; nil while no hand-over waits.
    private(set) var reason: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        glass.cornerRadius = Self.cornerRadius
        addSubview(glass)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)
        quote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        quote.textColor = .secondaryLabelColor
        quote.maximumNumberOfLines = Self.maxQuoteLines
        quote.lineBreakMode = .byWordWrapping
        quote.cell?.truncatesLastVisibleLine = true
        addSubview(quote)
        doneButton.bezelStyle = .push
        doneButton.keyEquivalent = ""  // Return belongs to the phone the person types in
        doneButton.toolTip = HandOverCopy.doneHelp
        doneButton.target = self
        doneButton.action = #selector(donePressed(_:))
        doneButton.setAccessibilityHelp(HandOverCopy.doneHelp)
        addSubview(doneButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: no nib or coder builds this view

    /// The strip for `reason`, or hidden for nil.
    func setReason(_ reason: String?) {
        self.reason = reason
        quote.stringValue = reason.map(HandOverCopy.quote) ?? ""
        setAccessibilityLabel(reason.map { "\(HandOverCopy.title). \(HandOverCopy.quote($0))" })
        isHidden = reason == nil
        needsLayout = true
    }

    /// The quote as the strip shows it (tests).
    var quoteText: String { quote.stringValue }

    @objc private func donePressed(_ sender: Any?) { onDone?() }

    private var doneSize: NSSize { doneButton.fittingSize }

    private func quoteWidth(_ width: CGFloat) -> CGFloat {
        max(40, width - Self.padding * 3 - doneSize.width)
    }

    /// The strip's height at `width`: the title, the wrapped quote, the padding.
    func height(forWidth width: CGFloat) -> CGFloat {
        quote.preferredMaxLayoutWidth = quoteWidth(width)
        let text = title.fittingSize.height + 2 + quote.fittingSize.height
        return ceil(max(text, doneSize.height) + Self.padding * 2)
    }

    public override func layout() {
        super.layout()
        glass.frame = bounds
        let done = doneSize
        doneButton.frame = NSRect(x: bounds.width - Self.padding - done.width,
                                  y: (bounds.height - done.height) / 2, width: done.width, height: done.height)
        let textWidth = quoteWidth(bounds.width)
        quote.preferredMaxLayoutWidth = textWidth
        let titleHeight = title.fittingSize.height
        let quoteHeight = quote.fittingSize.height
        let top = bounds.height - Self.padding
        title.frame = NSRect(x: Self.padding, y: top - titleHeight, width: textWidth, height: titleHeight)
        quote.frame = NSRect(x: Self.padding, y: top - titleHeight - 2 - quoteHeight,
                             width: textWidth, height: quoteHeight)
    }

    /// The strip is the window's own: a click on it never reaches the phone
    /// and never drags the window.
    public override func mouseDown(with event: NSEvent) {}
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
