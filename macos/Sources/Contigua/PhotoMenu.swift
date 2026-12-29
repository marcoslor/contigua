// What a new photo can do besides a click (docs/specs/photos.md PHOTOS-11): the
// Finder's own verbs, in the Finder's order. Each one fetches the original
// first, but for the last: the phone sends that one itself. Nothing here changes
// the phone (PHOTOS-7).

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI
import UniformTypeIdentifiers

enum PhotoVerb: Equatable {
    case open
    case openWith(URL)
    case quickLook
    case copy
    case save
    case share
    /// By an app of the phone, which has the picture (SHARE-37).
    case sendFromPhone
}

/// The apps that open a kind of picture, the Mac's own choice first.
@MainActor
enum PhotoApps {
    struct Choice: Identifiable, Equatable {
        let url: URL
        let name: String
        var id: URL { url }
    }

    private static var known: [UTType: [Choice]] = [:]

    static func choices(for type: UTType) -> [Choice] {
        if let choices = known[type] { return choices }
        let first = NSWorkspace.shared.urlForApplication(toOpen: type)
        let others = NSWorkspace.shared.urlsForApplications(toOpen: type).filter { $0 != first }
            .map(choice).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let choices = (first.map { [choice($0)] } ?? []) + others
        known[type] = choices
        return choices
    }

    private static func choice(_ url: URL) -> Choice {
        Choice(url: url, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
}

struct PhotoMenu: View {
    let photo: NewPhoto
    let act: (PhotoVerb) -> Void

    var body: some View {
        let apps = PhotoApps.choices(for: UTType(photo.fileType) ?? .image)
        Button("Open") { act(.open) }
        if !apps.isEmpty {
            Menu("Open With") {
                ForEach(apps) { app in
                    Button { act(.openWith(app.url)) } label: {
                        Label { Text(app.name) } icon: { Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)) }
                    }
                    if app == apps.first, apps.count > 1 { Divider() }
                }
            }
        }
        Divider()
        Button("Quick Look") { act(.quickLook) }
        Divider()
        Button("Copy") { act(.copy) }
        Button("Save to Downloads") { act(.save) }
        Button("Share…") { act(.share) }
        Divider()
        Button("Send from Phone…") { act(.sendFromPhone) }
    }
}

extension NewPhotosShelf {
    /// Fetches the original once and runs the verb on the file. `anchor` is
    /// where the share menu opens, in the window's own coordinates.
    func run(_ verb: PhotoVerb, on photo: NewPhoto, anchor: NSPoint? = nil) {
        // Nothing to fetch: the phone sends its own.
        if verb == .sendFromPhone { return onSendFromPhone(photo) }
        use(photo) { [weak self] file in
            guard let self else { return }
            switch verb {
            case .open:
                self.openFile(file)
            case .openWith(let app):
                NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            case .quickLook:
                self.preview = file
            case .copy:
                Self.copy(file, type: photo.fileType, to: .general)
            case .save:
                if Self.save(file, in: self.downloads()) != nil { self.onSaved() } else { self.onFailedOriginal() }
            case .share:
                guard let view = DeckWindow.window?.contentView else { return }
                let point = view.convert(anchor ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: nil)
                NSSharingServicePicker(items: [file])
                    .show(relativeTo: NSRect(origin: point, size: .zero), of: view, preferredEdge: .minY)
            case .sendFromPhone:
                break
            }
        }
    }

    /// The file for the Finder, the picture itself for an app that pastes pictures.
    static func copy(_ file: URL, type: String, to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        if let bytes = try? Data(contentsOf: file) { item.setData(bytes, forType: NSPasteboard.PasteboardType(type)) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Into `folder` under its own name, or the next free one; the Dock's
    /// Downloads stack bounces as it does for any download.
    static func save(_ file: URL, in folder: URL) -> URL? {
        let name = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
        for index in 1...999 {
            let target = folder.appendingPathComponent(index == 1 ? "\(name).\(ext)" : "\(name) \(index).\(ext)")
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            guard (try? FileManager.default.copyItem(at: file, to: target)) != nil else { return nil }
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: target.path)
            return target
        }
        return nil
    }
}
