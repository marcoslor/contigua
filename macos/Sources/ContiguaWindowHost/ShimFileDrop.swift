// Files dropped on a phone app's Dock icon (SHARE-35): the shim has the person's
// leave to read them, so it opens them and hands them to the app over the share
// socket. The app answers only a shim it built itself.

import AppKit
import ContiguaCore
import os

enum ShimFileDrop {
    private static let log = Logger(subsystem: "app.contigua.mac", category: "shim")
    /// The drop can be what started Contigua: ten seconds until it listens.
    private static let tries = 50

    @MainActor
    static func send(_ urls: [URL], socket: String) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        let point = NSEvent.mouseLocation
        DispatchQueue.global(qos: .userInitiated).async {  // gcd: a zip and a blocking socket stay off main
            let names = files.map(ShareSheetFile.name(of:))
            // Too many, or one that can't be read: the names go alone and the app says why.
            let open = files.count > ShareSheetWire.maxFiles ? nil : try? files.map(ShareSheetFile.open)
            let request = ShareSheetRequest(op: .drop, names: names, point: [point.x, point.y])
            for _ in 0..<tries {
                if (try? ShareSheetWire.ask(request, files: open ?? [], path: socket)) != nil { return }
                Thread.sleep(forTimeInterval: 0.2)
            }
            log.error("dock drop: no answer, files=\(files.count, privacy: .public)")
        }
    }

    static func socket(profile name: String) -> String {
        (Profile(name: name) ?? .default).supportDirectoryUrl.appendingPathComponent(ShareSheetWire.socketName).path
    }
}
