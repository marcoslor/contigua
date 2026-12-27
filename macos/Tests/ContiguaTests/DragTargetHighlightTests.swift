// A drag over a target says so (SHARE-11, SHARE-18, CONV-MAC-16): a read-able
// drag lights a 2 pt accent border and "Drop to send to <phone>." on the
// window's picture and on the Deck, and every way out — hovering off, dropping,
// a lost link — takes it away again. The active transfer pill is never
// clobbered by the hint (FILES-14).

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// A dragging info built on a pasteboard the test fills, so the real
/// `DropDragReader.canRead` rule decides whether the target lights up.
private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let board: NSPasteboard

    let mask: NSDragOperation

    let source: Any?

    init(board: NSPasteboard, mask: NSDragOperation = .copy, source: Any? = nil) {
        (self.board, self.mask, self.source) = (board, mask, source)
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var namesOfPromisedFilesDroppedAtDestination: [String] { [] }
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// A photo dragged from this app's own window.
private final class OwnPhoto: DropDragSource {
    let dropDrag: DropDrag? = DropDrag(files: [URL(fileURLWithPath: "/tmp/IMG_1.jpg")])
}

@MainActor
final class DragTargetHighlightTests: XCTestCase {
    /// What a Finder drag carries: a file URL and nothing else.
    private func fileDrag() -> FakeDraggingInfo {
        let board = NSPasteboard.withUniqueName()
        board.declareTypes([.fileURL], owner: nil)
        board.setString("file:///tmp/report.pdf", forType: .fileURL)
        return FakeDraggingInfo(board: board)
    }

    /// A drag the target cannot read (a text drag with no file or link).
    private func unreadableDrag() -> FakeDraggingInfo {
        let board = NSPasteboard.withUniqueName()
        board.declareTypes([.string], owner: nil)
        board.setString("words", forType: .string)
        return FakeDraggingInfo(board: board)
    }

    /// [SHARE-11] [SHARE-18] The picture reports one enter and one exit, and a
    /// drag it cannot read never lights it.
    func testThePictureReportsOneEnterAndOneExit() {
        let view = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var hover: [Bool] = []
        view.onDragHoverChanged = { hover.append($0) }

        XCTAssertEqual([], view.draggingEntered(unreadableDrag()), "a text drag is not a drop")
        XCTAssertTrue(hover.isEmpty, "an unreadable drag lit the target")

        XCTAssertEqual(.copy, view.draggingEntered(fileDrag()))
        XCTAssertEqual([true], hover)
        view.draggingUpdated(fileDrag())
        XCTAssertEqual([true], hover, "an update inside the same hover says nothing new")

        view.draggingExited(fileDrag())
        XCTAssertEqual([true, false], hover)
        view.draggingEnded(fileDrag())
        XCTAssertEqual([true, false], hover, "the exit already cleared it")
    }

    /// [PHOTOS-7] A photo dragged from the window and let go over it, or over an
    /// app's picture, stays where it is: AppKit performs a drop the last update
    /// allowed, so every step refuses it.
    func testADragThatOffersNothingIsRefusedAtEveryStep() {
        let own = FakeDraggingInfo(board: fileDrag().board, mask: [])
        var drops = 0, hovers = 0
        let deck = DeckDropCatcher.DropView(onDrop: { _ in drops += 1 }, onHoverChanged: { _ in hovers += 1 })
        let picture = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        picture.onDragHoverChanged = { _ in hovers += 1 }
        for target in [deck, picture] as [NSView] {
            XCTAssertEqual(target.draggingEntered(own), [], "[PHOTOS-7]")
            XCTAssertEqual(target.draggingUpdated(own), [], "[PHOTOS-7]")
            XCTAssertFalse(target.performDragOperation(own), "[PHOTOS-7]")
        }
        XCTAssertEqual(drops, 0, "[PHOTOS-7]")
        XCTAssertEqual(hovers, 0, "[PHOTOS-7] and nothing lights")
        XCTAssertEqual(deck.draggingUpdated(fileDrag()), .copy, "[SHARE-11] a Finder file still lands")
    }

    /// [PHOTOS-7] [PHOTOS-13] A photo of the page goes to an app's icon and to an
    /// app's window; the window around them and the mirror refuse it unlit.
    func testAPhotoOfThePageGoesToAnAppOnly() {
        let photo = FakeDraggingInfo(board: fileDrag().board, source: OwnPhoto())
        var drops: [Int] = [], hovers: [Bool] = []
        func target(own: Bool) -> [NSView] {
            let deck = DeckDropCatcher.DropView(onDrop: { drops.append($0.files.count) }, onHoverChanged: { hovers.append($0) })
            deck.takesOwn = own
            let picture = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            picture.takesOwnDrags = { own }
            picture.onDroppedDrag = { drops.append($0.files.count) }
            picture.onDragHoverChanged = { hovers.append($0) }
            return [deck, picture]
        }
        for view in target(own: false) {
            XCTAssertEqual(view.draggingEntered(photo), [], "[PHOTOS-7]")
            XCTAssertEqual(view.draggingUpdated(photo), [], "[PHOTOS-7]")
            XCTAssertFalse(view.performDragOperation(photo), "[PHOTOS-7]")
        }
        XCTAssertEqual(drops, [], "[PHOTOS-7]")
        XCTAssertEqual(hovers, [], "[PHOTOS-7]")
        for view in target(own: true) {
            XCTAssertEqual(view.draggingEntered(photo), .copy, "[PHOTOS-13]")
            XCTAssertTrue(view.performDragOperation(photo), "[PHOTOS-13]")
        }
        XCTAssertEqual(drops, [1, 1], "[PHOTOS-13]")
        XCTAssertEqual(hovers, [true, false, true, false], "[PHOTOS-13]")
    }

    /// [SHARE-11] A drop ends the highlight on the window's picture.
    func testADropClearsThePicturesHighlight() {
        let view = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var hover: [Bool] = []
        view.onDragHoverChanged = { hover.append($0) }
        _ = view.draggingEntered(fileDrag())
        _ = view.performDragOperation(fileDrag())
        XCTAssertEqual([true, false], hover, "the target stayed lit after the drop")
    }

    /// [SHARE-11] [SHARE-18] The Deck's catcher reports the same enter and
    /// exit, so the Deck can draw its own border and pill.
    func testTheDeckCatcherReportsOneEnterAndOneExit() {
        var dropped = 0
        var hover: [Bool] = []
        let view = DeckDropCatcher.DropView(onDrop: { _ in dropped += 1 },
                                           onHoverChanged: { hover.append($0) })

        XCTAssertEqual([], view.draggingEntered(unreadableDrag()))
        XCTAssertTrue(hover.isEmpty, "an unreadable drag lit the Deck")

        XCTAssertEqual(.copy, view.draggingEntered(fileDrag()))
        XCTAssertEqual([true], hover)
        view.draggingUpdated(fileDrag())
        XCTAssertEqual([true], hover)
        _ = view.performDragOperation(fileDrag())
        XCTAssertEqual([true, false], hover, "the target stayed lit after the drop")
        XCTAssertEqual(1, dropped)
    }

    /// [SHARE-11] The window shows the hint while a read-able drag hovers, and
    /// names the phone it would send to.
    func testTheWindowShowsTheDropHintWhileHovering() {
        let manager = makeManager()
        manager.setPhoneName("Pixel 9")
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        defer { controller.window?.close() }

        XCTAssertFalse(controller.dragHintShown)
        controller.setDragHover(true)
        XCTAssertTrue(controller.dragHintShown)
        XCTAssertEqual("Drop to send to Pixel 9.", controller.dragHintText)
        controller.setDragHover(false)
        XCTAssertFalse(controller.dragHintShown)
    }

    /// [FILES-14] A transfer in flight keeps its own pill: the hint waits, and
    /// comes back when the transfer's pill goes.
    func testTheDropHintNeverReplacesATransferPill() {
        let manager = makeManager()
        manager.setPhoneName("Pixel 9")
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        defer { controller.window?.close() }

        controller.setDragHover(true)
        XCTAssertTrue(controller.dragHintShown)
        controller.setDropPill(.sending("Sending report.pdf… 43 %") {})
        XCTAssertFalse(controller.dragHintShown, "the hint clobbered the transfer pill")
        controller.setDropPill(nil)
        XCTAssertTrue(controller.dragHintShown, "the hint did not come back after the transfer")
    }

    /// [SHARE-11] A window whose phone went away promises nothing.
    func testALostLinkTakesTheDropHintAway() {
        let manager = makeManager()
        manager.setPhoneName("Pixel 9")
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        defer { controller.window?.close() }

        controller.setDragHover(true)
        XCTAssertTrue(controller.dragHintShown)
        XCTAssertTrue(controller.dragTargetBorderShown)
        controller.setLinkDown(true)
        XCTAssertFalse(controller.dragHintShown, "an offline window offered a drop")
        XCTAssertFalse(controller.dragTargetBorderShown, "an offline window kept its border")
        controller.setLinkDown(false)
        XCTAssertTrue(controller.dragHintShown, "the hover came back with the link")
        XCTAssertTrue(controller.dragTargetBorderShown)
        controller.setDragHover(false)
    }

    /// [SHARE-11] Removing the Deck's drop view from its window clears any
    /// active hover.
    func testTheDeckCatcherClearsHoverWhenRemovedFromWindow() {
        var hover: [Bool] = []
        let view = DeckDropCatcher.DropView(onDrop: { _ in }, onHoverChanged: { hover.append($0) })
        _ = view.draggingEntered(fileDrag())
        XCTAssertEqual([true], hover)
        view.viewWillMove(toWindow: nil)
        XCTAssertEqual([true, false], hover, "closing the Deck left its drop target lit")
    }

    /// [SHARE-11] The target's 2 pt border tracks the picture's outer edge
    /// (inset by 1 pt, half its stroke), even in Framed style.
    func testTheDropTargetBorderSitsFlushInsideThePicture() {
        let manager = makeManager()
        manager.styleStore.set(.framed, forKey: WindowStyleStore.key(forPackage: "com.example.app"))
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        defer { controller.window?.close() }

        XCTAssertEqual(controller.style, .framed)
        controller.setDragHover(true)
        let bounds = controller.dropTargetBorderBounds
        let picture = controller.videoView.bounds
        XCTAssertGreaterThan(picture.width, 40)
        XCTAssertEqual(bounds.minX, 1, accuracy: 0.5)
        XCTAssertEqual(bounds.minY, 1, accuracy: 0.5)
        XCTAssertEqual(bounds.width, picture.width - 2, accuracy: 0.5)
        XCTAssertEqual(bounds.height, picture.height - 2, accuracy: 0.5)
        controller.setDragHover(false)
    }

    /// [FILES-14] The one sentence a transfer's line adds: an action named
    /// Cancel, in the person's words; the outcome offers nothing to press.
    func testTheSendingPillCarriesOneCancel() {
        var cancels = 0
        let state = DropPillState.sending("Sending report.pdf… 43 %") { cancels += 1 }
        XCTAssertEqual("Sending report.pdf… 43 %", state.text)
        XCTAssertTrue(state.showsProgress)
        XCTAssertEqual("Cancel", state.button?.title)
        XCTAssertEqual("Stop sending this file.", state.button?.help)
        state.button?.action()
        XCTAssertEqual(1, cancels)
    }

    /// [FILES-14] A finished transfer has nothing left to stop.
    func testTheOutcomePillCarriesNoCancel() {
        let state = DropPillState.outcome("Saved on the phone: report.pdf")
        XCTAssertEqual("Saved on the phone: report.pdf", state.text)
        XCTAssertFalse(state.showsProgress)
        XCTAssertNil(state.button)
    }

    /// [FILES-14] The window keeps the drag hint away from the finished pill
    /// too, and brings it back when that pill's 5 s are over.
    func testTheFinishedPillAlsoHoldsTheHintBack() {
        let manager = makeManager()
        manager.setPhoneName("Pixel 9")
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        defer { controller.window?.close() }
        controller.setDragHover(true)
        controller.setDropPill(.outcome("Saved on the phone: report.pdf"))
        XCTAssertFalse(controller.dragHintShown)
        controller.setDropPill(nil)
        XCTAssertTrue(controller.dragHintShown)
    }

    private func makeManager() -> WindowManager {
        let defaults = makeIsolatedDefaults("drag-hover")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        return WindowManager(session: session, defaults: defaults)
    }
}
