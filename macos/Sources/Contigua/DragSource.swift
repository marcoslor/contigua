// The pointer's half of a thing that can be dragged out of the window: a photo
// (PHOTOS-6) or an app (DECK-41). A SwiftUI button swallows the press a drag
// starts with, so an AppKit view lies over it: the click, the press and the
// drag are its, and the keyboard and VoiceOver still press the button under it.

import AppKit
import ContiguaWindowHost
import SwiftUI

/// What leaves with the pointer, made only once a drag starts.
struct DragOut {
    var item: NSPasteboardWriting
    var image: NSImage
    /// What another app may do with it.
    var operations: NSDragOperation
    /// The drag is over; empty when nothing took it.
    var ended: (NSDragOperation) -> Void = { _ in }
}

struct DragSource: NSViewRepresentable {
    var help: String
    var onClick: () -> Void
    var onPress: (Bool) -> Void
    var onHover: (Bool) -> Void
    var drag: () -> DragOut?
    /// Set when the thing also takes a drop: the view over it must not hide it.
    var onDrop: ((DropDrag) -> Void)?
    var onDropHover: ((Bool) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let source = DragSourceView()
        guard let onDrop else { return source }
        // AppKit asks the view under a drag, then the ones around it.
        let target = DeckDropCatcher.DropView(onDrop: onDrop, onHoverChanged: onDropHover)
        source.frame = target.bounds
        source.autoresizingMask = [.width, .height]
        target.addSubview(source)
        return target
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let target = view as? DeckDropCatcher.DropView, let onDrop {
            target.onDrop = onDrop
            target.onHoverChanged = onDropHover
        }
        guard let source = view as? DragSourceView ?? view.subviews.first as? DragSourceView else { return }
        source.toolTip = help
        source.onClick = onClick
        source.onPress = onPress
        source.onHover = onHover
        source.drag = drag
    }
}

final class DragSourceView: NSView, NSDraggingSource {
    /// A click that moved less than this is still a click.
    static let threshold: CGFloat = 4

    var onClick: (() -> Void)?
    var onPress: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var drag: (() -> DragOut?)?
    private var downPoint: NSPoint?
    private var out: DragOut?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    override var mouseDownCanMoveWindow: Bool { false }

    /// A secondary click is the menu's, which is SwiftUI's, under this view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        Self.isSecondary(NSApp.currentEvent) ? nil : super.hitTest(point)
    }

    static func isSecondary(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        switch event.type {
        case .rightMouseDown, .rightMouseUp: return true
        case .leftMouseDown, .leftMouseUp: return event.modifierFlags.contains(.control)
        default: return false
        }
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }

    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        onPress?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= Self.threshold
        else { return }
        downPoint = nil
        onPress?(false)
        guard let out = drag?() else { return }
        self.out = out
        let item = NSDraggingItem(pasteboardWriter: out.item)
        let size = out.image.size
        item.setDraggingFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                     width: size.width, height: size.height), contents: out.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        onPress?(false)
        guard downPoint != nil else { return }
        downPoint = nil
        onClick?()
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.operations(out?.operations ?? [], for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let ended = out?.ended
        out = nil
        ended?(operation)
    }

    /// Nothing inside Contigua takes it: what came from the phone is there
    /// already, and a drop back would write a copy (PHOTOS-7).
    static func operations(_ outside: NSDragOperation, for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? outside : []
    }
}
