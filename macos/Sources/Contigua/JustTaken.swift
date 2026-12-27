// "Just taken" on the Mac window's catch-up page (docs/specs/photos.md): each
// new photo in its own shape. A click opens the original; dragging one out
// gives the original too, and shows it as a square on the way.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI
import UniformTypeIdentifiers

extension NewPhoto {
    /// Each photo keeps one of the gentle shapes. A screenshot has none: its
    /// words reach its edges.
    var shape: CoShape {
        let gentle: [CoShape] = [.cookie, .clover, .puff, .flower]
        let sum = path.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 }
        return gentle[sum % gentle.count]
    }

    /// What VoiceOver calls it: a file's name says less than its kind.
    var spokenKind: String {
        switch kind {
        case .photo: "Photo"
        case .screenshot: "Screenshot"
        }
    }

    var fileType: String {
        (UTType(filenameExtension: (fileName as NSString).pathExtension) ?? .image).identifier
    }
}

struct JustTaken: View {
    let look: CoLook

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// Large enough to know a photo by; the rest is in Finder.
    static let shown = 4
    static let gap: CGFloat = 10
    /// The title and the space under it.
    static let titleHeight: CGFloat = 24

    static func shows(_ controller: ConnectionController) -> Bool {
        guard controller.link.isOnline else { return false }
        switch controller.newPhotos.state.phase {
        case .off, .offline, .loading, .empty: return false
        case .denied, .showing: return true
        }
    }

    var body: some View {
        let photos = Array(controller.newPhotos.photos.prefix(Self.shown))
        VStack(alignment: .leading, spacing: 8) {
            CatchUpTitle("Just taken")
            if photos.isEmpty {
                Text("The phone won't show its photos.").font(.callout)
            } else {
                PhotoSquares(gap: Self.gap) {
                    ForEach(photos) { photo in
                        PhotoTile(photo: photo, look: look)
                            .transition(DeckMotion.arrival(reduce: Motion.reduce(system: systemReduceMotion)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: photos.map(\.id))
    }
}

/// One photo as large as the column, or squares two by two.
struct PhotoSquares: Layout {
    let gap: CGFloat

    static func side(count: Int, width: CGFloat, gap: CGFloat) -> CGFloat {
        count == 1 ? width : max((width - gap) / 2, 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 300)).width
        let side = Self.side(count: subviews.count, width: width, gap: gap)
        let rows = CGFloat((subviews.count + 1) / 2)
        return CGSize(width: width, height: rows * side + max(rows - 1, 0) * gap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let side = Self.side(count: subviews.count, width: bounds.width, gap: gap)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index % 2) * (side + gap),
                                   y: bounds.minY + CGFloat(index / 2) * (side + gap)),
                       anchor: .topLeading, proposal: ProposedViewSize(width: side, height: side))
        }
    }
}

/// A photo in its shape. Under the pointer it opens into a square, so all of
/// it shows before it is opened or dragged out.
private struct PhotoTile: View {
    let photo: NewPhoto
    let look: CoLook

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        let picture = controller.newPhotos.thumbs[photo.id]
        let opening = controller.newPhotos.opening.contains(photo.id)
        // Half the swell: enough to be a shape, too little to hide a face.
        let shape = LookShape(shape: photo.shape, swell: 0.55, open: hovering || opening || photo.kind == .screenshot ? 1 : 0,
                              turn: photo.shape == .clover ? .pi / 4 : 0)
        // The keyboard and VoiceOver press the button; the pointer's click and
        // drag belong to the AppKit view over it.
        Button { controller.newPhotos.open(photo) } label: {
            Color.clear
                .overlay {
                    if let picture {
                        Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
                            .transition(.opacity)
                    } else {
                        look.inkColor.opacity(0.18)
                        Image(systemName: "photo").font(.system(size: 26, weight: .medium))
                            .foregroundStyle(look.inkColor.opacity(0.6))
                            .transition(.opacity)
                    }
                }
                .overlay {
                    if opening {
                        Color.black.opacity(0.45)
                        ProgressView().controlSize(.regular).environment(\.colorScheme, .dark)
                    }
                }
                .clipShape(shape)
                // Our own screens are the window's colour: the edge keeps them apart.
                .overlay { shape.stroke(look.inkColor, lineWidth: 2.5) }
                .padding(1.5)
        }
        .buttonStyle(.plain)
        .scaleEffect(pressed ? 0.95 : 1)
        .overlay {
            PhotoPointer(picture: picture,
                         onClick: { controller.newPhotos.open(photo) },
                         onPress: { pressed = $0 },
                         onHover: { hovering = $0 },
                         writer: { PhotoPromise.writer(for: photo, from: controller.newPhotos) })
        }
        // A pointer that only passes by fetches nothing.
        .task(id: hovering) {
            guard hovering, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            controller.newPhotos.prepare(photo)
        }
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
        .animation(Motion.animation(.smooth(duration: 0.28), system: systemReduceMotion), value: hovering)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: picture == nil)
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: opening)
        .accessibilityLabel(photo.spokenKind)
        .accessibilityValue(opening ? "Opening" : photo.takenAt.formatted(date: .abbreviated, time: .shortened))
        .accessibilityHint("Opens the original on this Mac")
    }
}

/// What a drag carries (PHOTOS-6): the original's own file when it is here,
/// which every app takes, else a promise that is written once it is dropped.
@MainActor
final class PhotoPromise: NSObject, NSFilePromiseProviderDelegate {
    private let photo: NewPhoto
    private let shelf: NewPhotosShelf

    private init(photo: NewPhoto, shelf: NewPhotosShelf) {
        self.photo = photo
        self.shelf = shelf
    }

    static func writer(for photo: NewPhoto, from shelf: NewPhotosShelf) -> NSPasteboardWriting {
        if let file = shelf.takeOriginal(photo) { return file as NSURL }
        return provider(for: photo, from: shelf)
    }

    /// The provider keeps the promise alive, because the tile can go first.
    static func provider(for photo: NewPhoto, from shelf: NewPhotosShelf) -> NSFilePromiseProvider {
        let promise = PhotoPromise(photo: photo, shelf: shelf)
        let provider = NSFilePromiseProvider(fileType: photo.fileType, delegate: promise)
        provider.userInfo = promise
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        photo.fileName
    }

    /// Called on the main queue: this delegate names no other one.
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        MainActor.assumeIsolated {
            shelf.fetch(photo, to: url) { error in
                completionHandler(error.map { _ in CocoaError(.fileReadUnknown) })
            }
        }
    }
}

/// The pointer's half of a tile: a click, or a drag out of the app.
private struct PhotoPointer: NSViewRepresentable {
    let picture: NSImage?
    let onClick: () -> Void
    let onPress: (Bool) -> Void
    let onHover: (Bool) -> Void
    let writer: () -> NSPasteboardWriting

    func makeNSView(context: Context) -> PhotoPointerView { PhotoPointerView() }

    func updateNSView(_ view: PhotoPointerView, context: Context) {
        view.picture = picture
        view.onClick = onClick
        view.onPress = onPress
        view.onHover = onHover
        view.writer = writer
    }
}

final class PhotoPointerView: NSView, NSDraggingSource {
    /// A click that moved less than this is still a click.
    static let dragThreshold: CGFloat = 4

    var picture: NSImage?
    var onClick: (() -> Void)?
    var onPress: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var writer: (() -> NSPasteboardWriting)?
    private var downPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = "Open the original, or drag it out"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }

    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        onPress?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, let writer,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= Self.dragThreshold
        else { return }
        downPoint = nil
        onPress?(false)
        let item = NSDraggingItem(pasteboardWriter: writer())
        item.setDraggingFrame(bounds, contents: Self.square(picture, side: bounds.width))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        onPress?(false)
        guard downPoint != nil else { return }
        downPoint = nil
        onClick?()
    }

    /// Nothing inside Contigua takes it: the photo is on the phone already, and
    /// dropping it there would write a copy (PHOTOS-7).
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.operations(for: context)
    }

    static func operations(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    /// The middle of the picture as a square, or the photo symbol without one.
    static func square(_ picture: NSImage?, side: CGFloat) -> NSImage {
        let image = picture ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage()
        let cut = min(image.size.width, image.size.height)
        let from = NSRect(x: (image.size.width - cut) / 2, y: (image.size.height - cut) / 2, width: cut, height: cut)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            image.draw(in: rect, from: from, operation: .sourceOver, fraction: 1)
            return true
        }
    }
}

extension View {
    /// Says whether the page that shows the new photos can be seen now.
    func newPhotosWatch(visible: Bool) -> some View { modifier(NewPhotosWatch(visible: visible)) }
}

private struct NewPhotosWatch: ViewModifier {
    /// This page's own identity among the pages that come and go.
    @MainActor
    private final class Viewer {}

    let visible: Bool

    @Environment(ConnectionController.self) private var controller
    @State private var viewer = Viewer()

    func body(content: Content) -> some View {
        content
            .onAppear { tell(visible) }
            .onChange(of: visible) { _, visible in tell(visible) }
            .onDisappear { tell(false) }
    }

    private func tell(_ seen: Bool) { controller.newPhotos.seen(seen, by: ObjectIdentifier(viewer)) }
}
