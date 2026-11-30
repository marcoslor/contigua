// How this copy of Contigua is signed: the plain value the Link banners and
// Settings read. Reading it off the running code is BundleSigning.swift.

import Foundation

/// The four kinds of signature a copy of Contigua can carry.
public enum BundleSigningKind: String, Equatable, CaseIterable, Sendable {
    /// Signed with a team-issued certificate (Developer ID).
    case developerID
    /// Signed with a certificate the person made on this Mac (no team).
    case localCertificate
    /// Signed ad hoc: no certificate, the requirement is the cdhash alone.
    case adHoc
    /// No code signature at all.
    case unsigned

    /// The row value in Settings ▸ General.
    public var label: String {
        switch self {
        case .developerID: return "Developer ID"
        case .localCertificate: return "Local certificate"
        case .adHoc: return "Ad hoc"
        case .unsigned: return "Not signed"
        }
    }

    /// Whether macOS gives this copy a stable designated requirement (one
    /// that names a certificate), which grants such as Local Network need.
    public var hasStableRequirement: Bool {
        switch self {
        case .developerID, .localCertificate: return true
        case .adHoc, .unsigned: return false
        }
    }
}
