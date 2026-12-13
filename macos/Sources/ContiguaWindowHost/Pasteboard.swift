// The general pasteboard as the stream windows and the clipboard sync see it
// (ClipboardSync.swift): ⌘V's reader, what a paste found, and the real board.
// Injected everywhere, so the rules are tested with a fake pasteboard.
// `SystemPasteboard` lives in this module only so `StreamWindow`/`PasteFlow`
// share `ClipboardPasteboard` with `ClipboardSync`; a shim process must never
// read `NSPasteboard.general` (paste ⌘V and clipboard sync stay in
// `Contigua.app`, docs/design/window-host.md).

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The pasteboard as the sync sees it. `SystemPasteboard` is the real one.
public protocol ClipboardPasteboard: AnyObject {
    /// Grows with every change to the pasteboard.
    var changeCount: Int { get }
    /// The text of the current item and every pasteboard type its items carry.
    func currentItem() -> (text: String?, types: Set<String>)
    /// Replaces the contents with plain text.
    func write(text: String)
    /// The item's image (PNG bytes, or TIFF converted) when it holds one and no
    /// text; nil otherwise. Text items stay with the text path.
    func currentImage() -> (data: Data, mime: String)?
    /// The file URLs the current item carries (`public.file-url`), if any.
    func currentFileURLs() -> [URL]
    /// Replaces the contents with image bytes (PNG, plus TIFF for reading).
    func writeImage(data: Data, mime: String)
}

extension ClipboardPasteboard {
    /// Boards that never carry files (an image-only fake) have none.
    func currentFileURLs() -> [URL] { [] }
}

/// What ⌘V reads. A Finder copy also puts the file's name on the pasteboard as
/// text; that text must never be typed into the phone (SHARE-2).
public protocol PasteboardReader {
    func text() -> String?
    func isFileCopy() -> Bool
    /// The file URLs of a file copy (SHARE-17's drop path).
    func fileURLs() -> [URL]
    /// The image of an item with no text (SHARE-16's paste path).
    func image() -> (data: Data, mime: String)?
}

/// The general pasteboard. Only `Contigua.app` constructs one: a shim's
/// window asks the host instead (`StreamWindowHosting.handlesPasteRemotely`).
public struct SystemPasteboardReader: PasteboardReader {
    private let board = SystemPasteboard()

    public init() {}

    public func text() -> String? { NSPasteboard.general.string(forType: .string) }

    public func isFileCopy() -> Bool {
        !(NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) ?? []).isEmpty
    }

    public func fileURLs() -> [URL] { board.currentFileURLs() }

    public func image() -> (data: Data, mime: String)? { board.currentImage() }
}

/// What ⌘V found on the pasteboard: everything but plain text is the window's
/// flow (SHARE-16 for one image, SHARE-17 for files).
enum PasteboardPaste: Equatable {
    case files([URL])
    case image(Data, String)
}

/// A Finder file copy that D2 allows through: exactly one image file at or
/// under the clipboard image cap. The file is read only after this says so.
public struct FileCopyImage: Sendable {
    let url: URL
    public let type: UTType
    public let size: Int

    public static func describe(_ url: URL) -> FileCopyImage? {
        guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= ClipImagePolicy.maxBytes,
              let type = values.contentType, type.conforms(to: .image) else { return nil }
        return FileCopyImage(url: url, type: type, size: size)
    }

    /// PNG and JPEG go verbatim. Any other image type is re-encoded: PNG when it
    /// has alpha, JPEG at quality 0.9 when it is opaque, because a photo (HEIC
    /// above all) as PNG is several times its size and would miss the 8 MiB cap.
    /// The source's metadata, orientation included, is carried over. A result
    /// over the cap sends nothing.
    public static func encode(_ data: Data, type: UTType) -> (Data, String)? {
        guard !data.isEmpty, data.count <= ClipImagePolicy.maxBytes else { return nil }
        if type.conforms(to: .png) { return (data, "image/png") }
        if type.conforms(to: .jpeg) { return (data, "image/jpeg") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let (target, mime): (UTType, String) = hasAlpha(image) ? (.png, "image/png") : (.jpeg, "image/jpeg")
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
                out as CFMutableData, target.identifier as CFString, 1, nil) else { return nil }
        let options: [CFString: Any] = target == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.9] : [:]
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              out.length > 0, out.length <= ClipImagePolicy.maxBytes else { return nil }
        return (out as Data, mime)
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }
}

/// The general pasteboard.
public final class SystemPasteboard: ClipboardPasteboard {
    private let pasteboard = NSPasteboard.general

    public init() {}

    public var changeCount: Int { pasteboard.changeCount }

    public func currentItem() -> (text: String?, types: Set<String>) {
        let types = (pasteboard.pasteboardItems ?? []).reduce(into: Set<String>()) { set, item in
            set.formUnion(item.types.map(\.rawValue))
        }
        return (pasteboard.string(forType: .string), types)
    }

    public func write(text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public func currentFileURLs() -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self],
                                options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { ($0 as? NSURL).map { $0 as URL } }
    }

    public func currentImage() -> (data: Data, mime: String)? {
        var text = pasteboard.string(forType: .string)
        if text?.isEmpty == true { text = nil }
        if text != nil { return nil }
        if let png = pasteboard.data(forType: .png) { return (png, "image/png") }
        if let jpeg = pasteboard.data(forType: Self.jpegType) { return (jpeg, "image/jpeg") }
        guard let tiff = pasteboard.data(forType: .tiff),
              let image = NSImage(data: tiff), let png = image.pngData() else { return nil }
        return (png, "image/png")
    }

    /// PNG verbatim (the phone's PNG arrives unchanged and hashes the same);
    /// JPEG verbatim. Tiff representations round-trip as converted PNG.
    public func writeImage(data: Data, mime: String) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        switch mime.lowercased() {
        case "image/jpeg":
            item.setData(data, forType: Self.jpegType)
            item.setData(data, forType: .png) // readers that only take PNG still work
        default:
            item.setData(data, forType: .png)
            if let image = NSImage(data: data), let tiff = image.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
        }
        pasteboard.writeObjects([item])
    }

    private static let jpegType = NSPasteboard.PasteboardType(rawValue: "public.jpeg")
}

extension NSImage {
    /// The PNG form of this image, for bytes the sync can hash the same way later.
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - ⌘V read by the host for a shim's window

/// What one ⌘V (⇧⌘V with `share`) finds on the pasteboard: the same rule
/// `InputMapper`'s in-process ⌘V applies, so a shim's window pastes exactly as
/// an in-process one (SHARE-2, SHARE-16, SHARE-17).
public enum PasteIntentResolution: Equatable {
    /// Nothing to paste (an empty board, ⇧⌘V with no image).
    case none
    /// Text goes to the phone as typed text.
    case text(String)
    /// A Finder copy: the drop path, aimed at the window's app. Its file name,
    /// which the board also carries as text, is never typed (SHARE-2).
    case files([URL])
    /// ⌘V's image (SHARE-16): sent once, then the one paste key.
    case image(Data, mime: String)
    /// ⇧⌘V's image: shared through the drop path instead of pasted.
    case shareImage(Data, mime: String)

    public static func resolve(_ board: PasteboardReader, share: Bool) -> PasteIntentResolution {
        if board.isFileCopy() {
            let files = board.fileURLs()
            return files.isEmpty ? .none : .files(files)
        }
        if share {
            guard let image = board.image() else { return .none }
            return .shareImage(image.data, mime: image.mime)
        }
        if let text = board.text(), !text.isEmpty { return .text(text) }
        if let image = board.image(), !image.data.isEmpty, ClipImagePolicy.valid(mime: image.mime),
            image.data.count <= ClipImagePolicy.maxBytes
        {
            return .image(image.data, mime: image.mime)
        }
        return .none
    }
}
