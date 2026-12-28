// The "Contigua" share extension (SHARE-30…32): files and folders from Finder's
// share sheet to an app or a chat on the phone. It hosts `ShareSheetView`, asks
// the containing app over its socket and passes it the open files. Built by
// scripts/bundle.sh with swiftc, with ShareSheetWire/Machine/View.swift.

import SwiftUI
import UniformTypeIdentifiers

@objc(ShareFileViewController)
final class ShareFileViewController: NSViewController {
    private var model: ShareSheetModel?
    private var files: [URL] = []

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: ShareSheetView.size))
        preferredContentSize = ShareSheetView.size
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { @MainActor in
            var files: [URL] = []
            for provider in providers.prefix(ShareSheetWire.maxFiles) {
                if let url = await Self.file(provider) { files.append(url) }
            }
            files.isEmpty ? stop() : show(files)
        }
    }

    private static func file(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url.flatMap { $0.isFileURL ? $0 : nil })
            }
        }
    }

    private func stop() { extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) }

    private func show(_ files: [URL]) {
        let model = ShareSheetModel(files: files)
        self.model = model
        self.files = files
        model.cancel = { [weak self] in self?.stop() }
        model.perform = { [weak self] in self?.perform($0) }
        model.askPicture = { id in
            guard let reply = await Self.ask(ShareSheetRequest(op: .picture, target: id)), let picture = reply.picture else { return nil }
            return ShareSheetModel.Picture(image: NSImage(data: picture), badge: reply.badge.flatMap(NSImage.init(data:)))
        }
        let host = NSHostingView(rootView: ShareSheetView(model: model))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        model.handle(.started)
    }

    private func perform(_ action: ShareSheetMachine.Action) {
        guard let model else { return }
        let files = files
        switch action {
        case .ask:
            Task {
                let reply = await Self.askStartingTheApp(ShareSheetRequest(op: .list, names: files.map(ShareSheetFile.name(of:))))
                if let targets = reply?.targets { model.handle(.listed(targets)) } else { model.handle(.refused(reply?.failure ?? .silent)) }
            }
        case .send(let target):
            Task {
                let names = files.map(ShareSheetFile.name(of:))
                let open = await Self.blocking { try? files.map(ShareSheetFile.open) }
                guard let open else { return model.handle(.refused(.unreadable)) }
                let reply = await Self.ask(ShareSheetRequest(op: .send, names: names, target: target.id), files: open)
                if let reply, reply.failure == nil { model.handle(.taken) } else { model.handle(.refused(reply?.failure ?? .silent)) }
            }
        case .finish:
            Task {
                try? await Task.sleep(for: .seconds(1))
                extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }

    // MARK: The app

    /// The app's socket. Inside the sandbox the home folder is the container's, so
    /// this asks for the person's own.
    nonisolated private static let socket: String? = {
        guard let folder = Bundle.main.object(forInfoDictionaryKey: "PDShareFolder") as? String,
              let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return "\(String(cString: home))/Library/Application Support/\(folder)/\(ShareSheetWire.socketName)"
    }()

    nonisolated private static func ask(_ request: ShareSheetRequest, files: [FileHandle] = []) async -> ShareSheetReply? {
        await blocking { socket.flatMap { try? ShareSheetWire.ask(request, files: files, path: $0) } }
    }

    /// A closed Contigua is started behind Finder and asked again until it is up.
    nonisolated private static func askStartingTheApp(_ request: ShareSheetRequest) async -> ShareSheetReply? {
        if let reply = await ask(request) { return reply }
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let how = NSWorkspace.OpenConfiguration()
        how.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: how)
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(200))
            if let reply = await ask(request) { return reply }
        }
        return nil
    }

    nonisolated private static func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}
