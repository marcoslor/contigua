// A dropped file's name as the phone will store it (docs/design/dragdrop.md
// "Names"): the file drop's announcement and a stream window's drop sources
// both apply it.

import Foundation

/// The phone's own rules for `name` (docs/design/dragdrop.md "Names"), applied
/// before the announcement so the Mac and the phone agree on what arrives.
public enum DropName: Sendable {
    static let maxLength = 100

    public struct Name: Sendable, Equatable {
        var stem: String
        var ext: String
        public var file: String { ext.isEmpty ? stem : "\(stem).\(ext)" }
    }

    /// `[A-Za-z0-9 ._-]`, no leading dot, ≤ 100 chars, extension from the mime
    /// when the name has none — the share-in receiver's rules, Mac side.
    public static func sanitize(_ raw: String, mime: String) -> Name {
        func clean(_ part: String) -> String {
            let kept = part.filter {
                $0.isASCII && ($0.isLetter || $0.isNumber) || " ._-".contains($0)
            }.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return kept
        }
        let last = raw.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? "file"
        var stem = clean(last)
        var ext = ""
        if let dot = last.lastIndex(of: "."), last.distance(from: dot, to: last.endIndex) <= 7 {
            stem = clean(String(last[..<dot]))
            ext = clean(String(last[last.index(after: dot)...])).lowercased()
        }
        if ext.isEmpty, let fromMime = mimeAndExtension[mime.lowercased()] { ext = fromMime }
        if stem.isEmpty { stem = "file" }
        let room = maxLength - (ext.isEmpty ? 0 : ext.count + 1)
        stem = String(stem.prefix(room)).trimmingCharacters(in: .whitespaces)
        if stem.isEmpty { stem = "file" }
        return Name(stem: stem, ext: ext)
    }

    private static let mimeAndExtension: [String: String] = [
        "application/pdf": "pdf", "text/plain": "txt", "application/zip": "zip",
        "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp",
        "video/mp4": "mp4", "audio/mpeg": "mp3",
        "application/vnd.android.package-archive": "apk",
    ]
}
