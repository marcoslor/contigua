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
    /// It also takes a photo of this window.
    var takesOwn = false

    func makeNSView(context: Context) -> DropView {
        let view = DropView(onDrop: onDrop, onHoverChanged: onHoverChanged)
        view.takesOwn = takesOwn
        return view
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
        /// An app's icon and a person's row take a photo from this window; the window around them does not.
        var takesOwn = false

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

        private func takes(_ sender: any NSDraggingInfo) -> Bool { DropDragReader.takes(sender, own: takesOwn) }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            // A drag this may not have must not light the target.
            let readable = takes(sender)
            setHover(readable)
            return readable ? .copy : []
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            takes(sender) ? .copy : []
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
            guard takes(sender), let drag = DropDragReader.read(sender) else { return false }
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
