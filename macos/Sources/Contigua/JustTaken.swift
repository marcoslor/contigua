// "Just taken" on the Mac window's catch-up page (docs/specs/photos.md): each
// new photo in its own shape. A click opens the original; dragging one out
// gives the original too, and shows it as a square on the way.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI
import UniformTypeIdentifiers

extension NewPhoto {
    /// Each picture keeps one of the gentle shapes.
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
    @FocusState private var focused: Bool

    var body: some View {
        let picture = controller.newPhotos.thumbs[photo.id]
        let opening = controller.newPhotos.opening.contains(photo.id)
        // Half the swell: enough to be a shape, too little to hide a face.
        let shape = LookShape(shape: photo.shape, swell: 0.55, open: hovering || opening || focused ? 1 : 0,
                              turn: photo.shape == .clover ? .pi / 4 : 0)
        // The keyboard and VoiceOver press the button; the pointer's click and
        // drag belong to the AppKit view over it.
        Button { controller.newPhotos.run(.open, on: photo) } label: {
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
                .overlay { shape.stroke(look.inkColor, lineWidth: 2).padding(-4).opacity(focused ? 1 : 0) }
                .padding(1.5)
                // The picture reaches far outside its shape; what can be hit does not.
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The system's ring goes round the whole picture, cut-off parts included.
        .focusEffectDisabled()
        .focused($focused)
        .scaleEffect(pressed ? 0.95 : 1)
        .overlay {
            DragSource(onClick: { controller.newPhotos.run(.open, on: photo) },
                       onPress: { pressed = $0 },
                       onHover: hover,
                       drag: {
                           DragOut(item: PhotoPromise.writer(for: photo, from: controller.newPhotos),
                                   image: PhotoPromise.square(picture, side: 120), operations: .copy,
                                   inside: DropDrag(promises: [PhotoDrop(photo: photo, shelf: controller.newPhotos)]),
                                   began: { controller.deckPhotoDragging = true },
                                   ended: { _ in controller.deckPhotoDragging = false })
                       })
        }
        .contextMenu { PhotoMenu(photo: photo) { controller.newPhotos.run($0, on: photo, anchor: DeckWindow.window?.mouseLocationOutsideOfEventStream) } }
        .onChange(of: focused) { _, now in
            if now {
                controller.newPhotos.focused = photo
            } else if controller.newPhotos.focused == photo {
                controller.newPhotos.focused = nil
            }
        }
        .onDisappear { if controller.newPhotos.focused == photo { controller.newPhotos.focused = nil } }
        // A pointer that only passes by fetches nothing.
        .task(id: hovering) {
            guard hovering, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            controller.newPhotos.prepare(photo)
        }
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: pressed)
        .animation(Motion.animation(.smooth(duration: 0.28), system: systemReduceMotion), value: hovering || focused)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: picture == nil)
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: opening)
        .accessibilityLabel(photo.spokenKind)
        .accessibilityValue(opening ? "Opening" : photo.takenAt.formatted(date: .abbreviated, time: .shortened))
        .accessibilityHint("Opens the original on this Mac")
    }

    /// Space looks at the photo under the pointer, as it does in the Finder.
    private func hover(_ over: Bool) {
        hovering = over
        if over {
            controller.newPhotos.pointed = photo
        } else if controller.newPhotos.pointed == photo {
            controller.newPhotos.pointed = nil
        }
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

/// The same photo for an app's icon or window in Contigua (PHOTOS-13): the
/// drop fetches the original into its own folder.
@MainActor
final class PhotoDrop: DropPromiseSource {
    private let photo: NewPhoto
    private let shelf: NewPhotosShelf

    init(photo: NewPhoto, shelf: NewPhotosShelf) { (self.photo, self.shelf) = (photo, shelf) }

    func receive(into directory: URL, completion: @escaping (Result<[URL], Error>) -> Void) {
        let file = directory.appendingPathComponent(photo.fileName)
        shelf.fetch(photo, to: file) { error in
            completion(error == nil ? .success([file]) : .failure(CocoaError(.fileReadUnknown)))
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
