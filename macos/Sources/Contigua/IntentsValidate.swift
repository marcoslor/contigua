// An intent's link and file checks (docs/design/intents.md): apart from
// IntentsCore.swift because they use the Share extension's link policy and the
// drop's size cap.

import ContiguaCore
import ContiguaWindowHost
import Foundation

enum IntentLink {
    /// The trimmed URL when the phone may open it (the same policy as the
    /// Share extension and the phone itself), else `IntentFailure.badLink`.
    static func validate(_ raw: String) throws -> String {
        guard let url = LinkPolicy.validate(raw) else { throw IntentFailure.badLink }
        return url
    }
}

enum IntentFilePolicy {
    /// One file an intent may drop: it must exist, be readable, be a regular
    /// file and fit the drop cap. The drop itself goes through FileDrop.
    static func validate(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let name = url.lastPathComponent
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw IntentFailure.fileMissing(name)
        }
        guard !isDirectory.boolValue, manager.isReadableFile(atPath: url.path) else {
            throw IntentFailure.fileUnreadable(name)
        }
        let size = ((try? manager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= DropLimits.maxBytes else { throw IntentFailure.fileUnreadable(name) }
        return url
    }
}
