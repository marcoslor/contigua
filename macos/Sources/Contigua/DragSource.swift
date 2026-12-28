// The pointer's half of a thing that can be dragged out of the window: a photo
// (PHOTOS-6) or an app (DECK-41). A SwiftUI button swallows the press a drag
// starts with, so an AppKit view lies over it: the click, the press and the
// drag are its, and the keyboard and VoiceOver still press the button under it.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// What leaves with the pointer, made only once a drag starts.
struct DragOut {
    var item: NSPasteboardWriting
    var image: NSImage
    /// What another app may do with it.
    var operations: NSDragOperation
    /// What an app's icon or window in Contigua gets; nil when nothing here takes it.
    var inside: DropDrag?
    /// The drag is under way.
    var began: () -> Void = {}
    /// The drag is over; empty when nothing took it.
    var ended: (NSDragOperation) -> Void = { _ in }
}

struct DragSource: NSViewRepresentable {
    var help: String?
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
        target.takesOwn = true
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

final class DragSourceView: NSView, NSDraggingSource, DropDragSource {
    /// A click that moved less than this is still a click.
    static let threshold: CGFloat = 4

    var onClick: (() -> Void)?
    var onPress: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var drag: (() -> DragOut?)?
    /// Starts the drag; a test looks at what it starts with.
    lazy var begin: (NSDraggingItem, NSEvent) -> NSDraggingSession? = { [weak self] item, event in
        guard let self else { return nil }
        return self.beginDraggingSession(with: [item], event: event, source: self)
    }
    /// The press a click or a drag comes from.
    private var press: NSEvent?
    /// The press also brought the window forward: it is no click, but can drag.
    private var wakes = false
    /// The drag that began last. One that still ends must not end it.
    private var out: DragOut?
    private var current: ObjectIdentifier?

    var dropDrag: DropDrag? { out?.inside }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    override var mouseDownCanMoveWindow: Bool { false }

    /// After a drop in another app the next drag starts in a window behind it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        wakes = true
        return true
    }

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
        press = event
        if !wakes { onPress?(true) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press,
              hypot(event.locationInWindow.x - press.locationInWindow.x,
                    event.locationInWindow.y - press.locationInWindow.y) >= Self.threshold
        else { return }
        self.press = nil
        wakes = false
        onPress?(false)
        guard let out = drag?() else { return }
        (self.out, current) = (out, nil)
        let item = NSDraggingItem(pasteboardWriter: out.item)
        let size = out.image.size
        item.setDraggingFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                     width: size.width, height: size.height), contents: out.image)
        // From the press, not from here: a fast pointer is already far away, and
        // the picture would trail it by that much.
        guard let session = begin(item, press) else { return }
        current = ObjectIdentifier(session)
        Log.app.info("drag: began")
        // The way back holds the pointer's next press for as long as it plays.
        session.animatesToStartingPositionsOnCancelOrFail = false
        ends[ObjectIdentifier(session)] = out.ended
        out.began()
    }

    private var ends: [ObjectIdentifier: (NSDragOperation) -> Void] = [:]

    override func mouseUp(with event: NSEvent) {
        onPress?(false)
        let click = press != nil && !wakes
        (press, wakes) = (nil, false)
        if click { onClick?() }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.operations(out, for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Log.app.info("drag: ended op=\(operation.rawValue, privacy: .public)")
        let id = ObjectIdentifier(session)
        if current == id { (out, current) = (nil, nil) }
        ends.removeValue(forKey: id)?(operation)
    }

    static func operations(_ out: DragOut?, for context: NSDraggingContext) -> NSDragOperation {
        guard let out else { return [] }
        return context == .outsideApplication ? out.operations : out.inside == nil ? [] : .copy
    }
}
