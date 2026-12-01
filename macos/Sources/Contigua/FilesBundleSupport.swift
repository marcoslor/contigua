// What this app bundle can do for Finder files (docs/design/files.md "Fixes
// 10-20", docs/specs/files.md FILES-4). `bundle.sh --with-files` adds two
// things: the App Group the bridge's socket lives in, and the File Provider
// extension that mounts it. A build with neither (`bundle.sh` default,
// `swift run`) must say so instead of offering a switch whose "Restart
// Contigua" could never help. A copy that carries both still can't serve
// Finder when it has no signature at all, or while App Translocation runs it
// from a read-only quarantine copy; an ad-hoc signature is enough (#305).

import ContiguaCore
import Foundation

/// Whether this copy can serve Finder files, and if not, the one reason.
enum FilesBundleAvailability: String, Equatable, CaseIterable, Sendable {
    case available
    /// No App Group or no `Files.appex` in the bundle.
    case missingExtension
    /// Running from App Translocation's read-only copy.
    case translocated
    /// The bundle carries no code signature.
    case unsigned

    /// The sentence under the disabled switch (nil when available). Never
    /// suggests a restart: none of these states changes with one.
    var reason: String? {
        switch self {
        case .available: return nil
        case .missingExtension: return "This copy of Contigua was built without Finder files."
        case .translocated: return "macOS is running this copy from a temporary location, so Finder can't load its files extension."
        case .unsigned: return "This copy of Contigua isn't signed, so macOS won't load its Finder files extension."
        }
    }

    /// The switch's help tag: what macOS needs and what to do.
    var tooltip: String? {
        switch self {
        case .available: return nil
        case .missingExtension:
            return "Finder files need the File Provider extension and its App Group, which only some builds carry. Build Contigua with Finder files, or download a copy that includes them."
        case .translocated:
            return "Contigua was opened straight from the download, so macOS runs it from a read-only quarantine copy. Move Contigua to Applications, then open it from there."
        case .unsigned:
            return "macOS loads a File Provider extension only from a signed app. Sign this copy (a free local certificate, or even an ad-hoc signature) or download a signed build."
        }
    }
}

enum FilesBundleSupport {
    /// Where `bundle.sh --with-files` puts the extension.
    static let extensionPath = "Contents/PlugIns/Files.appex"

    static func group(_ info: [String: Any]?) -> String? {
        guard let value = info?[filesGroupInfoKey] as? String, !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Whether the bundle carries what Finder files need (the group and the
    /// extension), whatever its signature.
    static func supports(info: [String: Any]?, extensionExists: Bool) -> Bool {
        group(info) != nil && extensionExists
    }

    /// The bundle's Finder-files state: a missing piece first (no signing
    /// helps a build without the extension), then no signature, then
    /// translocation. An ad-hoc or certificate signature is available.
    static func availability(info: [String: Any]?,
                             extensionExists: Bool,
                             signing: BundleSigningKind,
                             isTranslocated: Bool) -> FilesBundleAvailability {
        guard supports(info: info, extensionExists: extensionExists) else { return .missingExtension }
        if signing == .unsigned { return .unsigned }
        if isTranslocated { return .translocated }
        return .available
    }
}
