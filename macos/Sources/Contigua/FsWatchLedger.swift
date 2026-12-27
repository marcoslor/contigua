// Who wants a phone folder watched. The phone keeps one set of watched folders
// per session (docs/PROTOCOL.md "Watching"), and the Finder bridge and the Mac
// window's new photos both use it: a folder is let go only by its last holder
// (docs/specs/photos.md PHOTOS-8).

import Foundation

@MainActor
final class FsWatchLedger {
    private var holders: [String: Set<ObjectIdentifier>] = [:]

    func hold(_ paths: [String], by holder: ObjectIdentifier) {
        for path in paths { holders[path, default: []].insert(holder) }
    }

    /// The folders nobody wants any more: the ones to stop watching.
    func release(_ paths: [String], by holder: ObjectIdentifier) -> [String] {
        paths.filter { path in
            holders[path]?.remove(holder)
            guard holders[path]?.isEmpty != false else { return false }
            holders[path] = nil
            return true
        }
    }

    /// False only for a folder that others hold and `holder` does not.
    func concerns(_ path: String, _ holder: ObjectIdentifier) -> Bool {
        holders[path]?.contains(holder) ?? true
    }
}
