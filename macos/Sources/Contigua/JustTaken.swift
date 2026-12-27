// "Just taken" on the Mac window's catch-up page (docs/specs/photos.md): each
// new photo in its own shape. A click opens the original; dragging one out
// gives the original too, and shows it as a square on the way.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI
import UniformTypeIdentifiers

extension NewPhoto {
    /// Each photo keeps one shape, never the circle: that one means at rest.
    var shape: CoShape {
        let alive = CoShape.allCases.filter { $0 != .circle }
        let sum = path.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 }
        return alive[sum % alive.count]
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

    static let columns = 2
    static let gap: CGFloat = 8

    var body: some View {
        if controller.link.isOnline {
            switch controller.newPhotos.state.phase {
            case .off, .offline, .loading, .empty:
                EmptyView()
            case .denied:
                section { Text("The phone won't show its photos.").font(.callout) }
            case .showing(let photos):
                section {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(PhotoTile.side), spacing: Self.gap),
                                                 count: Self.columns), spacing: Self.gap) {
                            ForEach(photos) { photo in
                                PhotoTile(photo: photo, look: look)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.never)
                }
            }
        }
    }

    private func section(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Just taken")
                .font(.system(size: 13, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(width: CGFloat(Self.columns) * PhotoTile.side + CGFloat(Self.columns - 1) * Self.gap,
               alignment: .leading)
    }
}

private struct PhotoTile: View {
    let photo: NewPhoto
    let look: CoLook

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false
    @State private var pressed = false

    static let side: CGFloat = 92

    var body: some View {
        let picture = controller.newPhotos.thumbs[photo.id]
        let opening = controller.newPhotos.opening.contains(photo.id)
        // The keyboard and VoiceOver press the button; the pointer's click and
        // drag belong to the AppKit view over it.
        Button { controller.newPhotos.open(photo) } label: {
            ZStack {
                look.inkColor
                if let picture {
                    Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(look.groundColor)
                }
                if opening {
                    Color.black.opacity(0.45)
                    ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(LookShape(shape: photo.shape))
        }
        .buttonStyle(.plain)
        .brightness(hovering ? 0.08 : 0)
        .scaleEffect(pressed ? 0.96 : 1)
        .overlay {
            PhotoPointer(picture: picture,
                         onClick: { controller.newPhotos.open(photo) },
                         onPress: { pressed = $0 },
                         onHover: { hovering = $0 },
                         promise: { PhotoPromise.provider(for: photo, from: controller.newPhotos) })
        }
        .animation(Motion.animation(.snappy(duration: 0.2), system: systemReduceMotion), value: pressed)
        .accessibilityLabel(photo.spokenKind)
        .accessibilityValue(opening ? "Opening" : photo.takenAt.formatted(date: .abbreviated, time: .shortened))
        .accessibilityHint("Opens the original on this Mac")
    }
}

/// The original as a file that is written only once it is dropped (PHOTOS-6).
@MainActor
final class PhotoPromise: NSObject, NSFilePromiseProviderDelegate {
    private let photo: NewPhoto
    private let shelf: NewPhotosShelf

    private init(photo: NewPhoto, shelf: NewPhotosShelf) {
        self.photo = photo
        self.shelf = shelf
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
    let promise: () -> NSFilePromiseProvider

    func makeNSView(context: Context) -> PhotoPointerView { PhotoPointerView() }

    func updateNSView(_ view: PhotoPointerView, context: Context) {
        view.picture = picture
        view.onClick = onClick
        view.onPress = onPress
        view.onHover = onHover
        view.promise = promise
    }
}

final class PhotoPointerView: NSView, NSDraggingSource {
    /// A click that moved less than this is still a click.
    static let dragThreshold: CGFloat = 4

    var picture: NSImage?
    var onClick: (() -> Void)?
    var onPress: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var promise: (() -> NSFilePromiseProvider)?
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
        guard let start = downPoint, let promise,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= Self.dragThreshold
        else { return }
        downPoint = nil
        onPress?(false)
        let item = NSDraggingItem(pasteboardWriter: promise())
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
