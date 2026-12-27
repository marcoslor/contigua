// The Deck's AppKit drop destination (SHARE-18): SwiftUI's URL-only
// `dropDestination` cannot see image data or file promises, so one transparent
// background view reads the same D1 order the stream windows use.

import AppKit
import ContiguaWindowHost
import SwiftUI

struct DeckDropCatcher: NSViewRepresentable {
    let onDrop: (DropDrag) -> Void
    /// A read-able drag is over the Deck, or left it (SHARE-11): the Deck draws
    /// its own drop target. One call per change, so the caller can render it.
    var onHoverChanged: ((Bool) -> Void)?

    func makeNSView(context: Context) -> DropView {
        DropView(onDrop: onDrop, onHoverChanged: onHoverChanged)
    }

    func updateNSView(_ view: DropView, context: Context) {
        view.onDrop = onDrop
        view.onHoverChanged = onHoverChanged
    }

    final class DropView: NSView {
        var onDrop: (DropDrag) -> Void
        var onHoverChanged: ((Bool) -> Void)?
        /// The Deck is lit right now, so an exit repeats nothing.
        private(set) var isHovering = false

        init(onDrop: @escaping (DropDrag) -> Void, onHoverChanged: ((Bool) -> Void)? = nil) {
            self.onDrop = onDrop
            self.onHoverChanged = onHoverChanged
            super.init(frame: .zero)
            registerForDraggedTypes([.fileURL] + DropDragReader.imageTypes
                                    + DropDragReader.promiseTypes + [.URL])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: the view is never decoded

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { setHover(false) }
            super.viewWillMove(toWindow: newWindow)
        }

        /// Asked at every step: AppKit performs a drop the last update allowed,
        /// whatever the first answer was.
        private static func takes(_ sender: any NSDraggingInfo) -> Bool {
            !sender.draggingSourceOperationMask.isEmpty && DropDragReader.canRead(sender.draggingPasteboard)
        }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            // A drag that offers this app nothing, as a phone's own photo does
            // (PHOTOS-6), must not light the target.
            let readable = Self.takes(sender)
            setHover(readable)
            return readable ? .copy : []
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            Self.takes(sender) ? .copy : []
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            setHover(false)
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) {
            setHover(false)
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            // The drop is the end of the hover, success or not.
            setHover(false)
            guard Self.takes(sender), let drag = DropDragReader.read(sender.draggingPasteboard) else { return false }
            onDrop(drag)
            return true
        }

        /// The target's state changes once per enter or exit, whoever asks.
        func setHover(_ hovering: Bool) {
            guard hovering != isHovering else { return }
            isHovering = hovering
            onHoverChanged?(hovering)
        }
    }
}
