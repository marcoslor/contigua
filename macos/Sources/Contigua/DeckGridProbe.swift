// The app list as drawn, for the e2e `deck` check (`--debug-deck-grid FILE`):
// one JSON line per change, with each app's id, its label and what its icon
// shows. Both entries of a repeated package are there, each with words. Ids,
// labels and icon states of the e2e fixtures only: the flag exists on the test
// launch line and nothing here runs otherwise.

import AppKit
import ContiguaCore
import Foundation

enum DeckGridProbe {
    @MainActor
    static func report(_ apps: [AppInfo], icons: [String: NSImage],
                       rendered: [String: NSImage], missing: Set<String>, online: Bool) {
        // The flat-icon check reads one pixel of each drawn tile, so the dump
        // must be rewritten when an icon lands, not only when the cells do
        // (the list's task id includes the drawn count for that).
        guard AppEnvironment.shared.options.debugDeckGrid != nil else { return }
        let items: [[String: String]] = apps.map { app in
            let pkg = app.pkg
            let icon: String
            if rendered[pkg] != nil {
                icon = "rendered"
            } else if icons[pkg] != nil {
                icon = "flat"
            } else if missing.contains(pkg) || !online {
                icon = "missing"
            } else {
                icon = "waiting"
            }
            var item = ["id": app.id, "label": app.displayLabel, "icon": icon]
            if let image = rendered[pkg], let ink = edgeInk(image) { item["ink"] = ink }
            return item
        }
        append(["count": apps.count, "items": items])
    }

    /// The colour the tile drew just inside the body's leading edge, at half
    /// height: a plated flat icon shows its plate there, a covered one its own
    /// pixels (docs/design/dock.md §Icons). The body starts at 10 % of the
    /// canvas and a plated icon reaches 18.6 %, so 12.5 % tells them apart.
    static func edgeInk(_ image: NSImage) -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let column = Int(Double(cg.width) * 0.125), row = cg.height / 2
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            // No colour management and no interpolation: the bytes the render
            // wrote. CG's y is up, the dump's rows are top down.
            context.interpolationQuality = .none
            context.draw(cg, in: CGRect(x: -Double(column), y: -Double(cg.height - 1 - row),
                                        width: Double(cg.width), height: Double(cg.height)))
        }
        return "\(pixel[0]),\(pixel[1]),\(pixel[2])"
    }

    private static func append(_ line: [String: Any]) {
        guard let path = AppEnvironment.shared.options.debugDeckGrid else { return }
        write(line, to: path)
    }

    private static func write(_ line: [String: Any], to path: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
              var text = String(data: data, encoding: .utf8) else { return }
        text += "\n"
        if !FileManager.default.fileExists(atPath: path) {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
            return
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
