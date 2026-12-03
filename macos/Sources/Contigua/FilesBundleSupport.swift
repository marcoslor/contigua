// What this app bundle can do for Finder files (docs/design/files.md "Fixes
// 10-20", docs/specs/files.md FILES-4). `bundle.sh --with-files` adds two
// things: the App Group the bridge's socket lives in, and the File Provider
// extension that mounts it. A build with neither (`bundle.sh` default,
// `swift run`) must say so instead of offering a switch whose "Restart
// Contigua" could never help. A copy that carries both still can't serve
// Finder when it has no signature at all, or while App Translocation runs it
// from a read-only quarantine copy. On macOS 15 and later it also needs a
// signature with an Apple Team ID: the system opens the bridge's App Group
// container only for a Team-ID-prefixed claim, so the ad-hoc download and its
// local re-sign never can (#349, #351).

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
    /// Signed ad hoc: no Team ID, so macOS refuses the App Group.
    case noTeamAdHoc
    /// Signed with a certificate that has no Team ID (the local re-sign).
    case noTeamLocalCertificate

    /// Short status label shown on the trailing edge of the row in Settings ▸
    /// General ("Not available in this build", SET-WIN-10 / FILES-4); nil when
    /// available.
    var statusLabel: String? {
        switch self {
        case .available: return nil
        case .missingExtension: return "Not included"
        case .translocated: return "Move to Applications"
        case .unsigned: return "Not signed"
        case .noTeamAdHoc, .noTeamLocalCertificate: return "Needs Team ID"
        }
    }

    /// The sentence under the status row in Settings ▸ General (nil when
    /// available). Never suggests a restart: none of these states changes with
    /// one.
    var reason: String? {
        switch self {
        case .available: return nil
        case .missingExtension: return "This copy of Contigua was built without Finder files."
        case .translocated: return "macOS is running this copy from a temporary location, so Finder can't load its files extension."
        case .unsigned: return "This copy of Contigua isn't signed, so macOS won't load its Finder files extension."
        case .noTeamAdHoc:
            return "Finder files needs a copy signed by an Apple developer team; this copy is signed ad hoc. It's coming to downloaded copies in a later version."
        case .noTeamLocalCertificate:
            return "Finder files needs a copy signed by an Apple developer team; this copy is signed with a local certificate. It's coming to downloaded copies in a later version."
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
        case .noTeamAdHoc, .noTeamLocalCertificate:
            return "Since macOS 15, Finder files' shared container opens only for an app whose signature carries an Apple Team ID. An ad-hoc signature or a local certificate has none, so signing this copy again doesn't help. A build signed by an Apple developer team works today."
        }
    }
}

enum FilesBundleSupport {
    /// Settings ▸ General row title for Finder files (FILES-1, FILES-4).
    static let settingTitle = "Show phone files in Finder"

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
    /// translocation, then a signature without a Team ID. Only a copy whose
    /// signature carries a Team ID is available.
    static func availability(info: [String: Any]?,
                             extensionExists: Bool,
                             signing: BundleSigningKind,
                             isTranslocated: Bool,
                             hasTeamIdentifier: Bool) -> FilesBundleAvailability {
        guard supports(info: info, extensionExists: extensionExists) else { return .missingExtension }
        if signing == .unsigned { return .unsigned }
        if isTranslocated { return .translocated }
        guard hasTeamIdentifier else {
            return signing == .adHoc ? .noTeamAdHoc : .noTeamLocalCertificate
        }
        return .available
    }

    /// The e2e VM's ad-hoc bundle stands in for a Team-ID copy, through the
    /// gate that already lets it add a domain (`PD_E2E_IN_VM=1`, vm-e2e.sh).
    /// Never for a release bundle (the download) and never for a bundle
    /// without a variant, so no copy a person runs can be talked into it.
    static func waivesTeamRequirement(environment: [String: String], variant: String?) -> Bool {
        guard environment["PD_E2E_IN_VM"] == "1", let variant else { return false }
        return variant != "release"
    }
}
