// How this copy of Contigua is signed, and what macOS lets such a copy do
// (docs/specs/settings.md SET-WIN-10, docs/specs/files.md FILES-4). Every
// decision is a pure function of a few closed facts, so a test walks each
// signature and each bundle shape; the live inspector only gathers the facts.
//
// What the signature decides (verified on SIP-on macOS 27.3, issue #305):
// - An ad-hoc signature's designated requirement is its cdhash alone, so
//   System Settings can't keep a Local Network approval across an update and
//   refuses to add one by hand. A local certificate's requirement names the
//   identifier and the certificate, and the approval stays.
// - Finder files need a signature that carries an Apple Team ID: since
//   macOS 15 the bridge's App Group container opens only for a
//   Team-ID-prefixed claim, which an ad-hoc signature or a local certificate
//   never makes (#349). They also fail from an unsigned copy and while App
//   Translocation runs the app from a read-only quarantine copy.

import ContiguaCore
import Foundation
import Security

enum BundleSigning {
    /// The one guide for signing or building Contigua locally (docs/TRY-IT.md).
    static let guideAddress = "https://github.com/marcoslor/contigua/blob/main/docs/TRY-IT.md#download-and-local-signing"
    /// The guide as a URL. The address is a literal that always parses (a
    /// test pins it); the fallback only keeps this free of a force-unwrap.
    static let guideURL: URL = URL(string: guideAddress)
        ?? URL(fileURLWithPath: "/")

    /// The link's title wherever a restriction is explained.
    static let guideTitle = "How to sign or build Contigua…"
    /// Its help tag and VoiceOver hint.
    static let guideHelp = "Opens the guide to signing Contigua with a free local certificate (about 5 seconds, no Xcode) or building it with every extension."

    /// A sentence followed by the guide as an inline link: one line under a
    /// control instead of a second row (the page must fit SET-WIN-07).
    static func withGuide(_ sentence: String) -> AttributedString {
        var link = AttributedString(guideTitle)
        link.link = guideURL
        return AttributedString(sentence + " ") + link
    }

    /// `SecCodeSignatureFlags.adhoc`.
    static let adHocFlag = UInt32(SecCodeSignatureFlags.adhoc.rawValue)

    /// The kind of signature from what `SecCodeCopySigningInformation`
    /// reported. A failed read is "unsigned": nothing may be claimed about a
    /// signature the system could not read.
    static func classify(status: OSStatus,
                         flags: UInt32,
                         certificateCount: Int,
                         teamIdentifier: String?) -> BundleSigningKind {
        guard status == errSecSuccess else { return .unsigned }
        if flags & adHocFlag != 0 || certificateCount == 0 { return .adHoc }
        if let team = teamIdentifier, !team.isEmpty { return .developerID }
        return .localCertificate
    }

    /// App Translocation runs a quarantined app from a randomised read-only
    /// mount under `/AppTranslocation/` until the person moves it.
    static func isTranslocated(bundlePath: String) -> Bool {
        bundlePath.contains("/AppTranslocation/")
    }

    /// This copy's signature, read once per launch.
    static let current: BundleSigningKind = inspect()

    /// Whether this copy runs translocated, read once per launch.
    static let currentTranslocated: Bool = isTranslocated(bundlePath: Bundle.main.bundleURL.path)

    /// This copy's Team ID as its signature carries it, read once per launch
    /// (FILES-4). Nil for ad hoc, a local certificate or no signature.
    static let currentTeamIdentifier: String? = teamIdentifier(bundleURL: Bundle.main.bundleURL)

    /// The Team ID in what `SecCodeCopySigningInformation` reported
    /// (`kSecCodeInfoTeamIdentifier`). A missing or empty value is none.
    static func teamIdentifier(in information: [String: Any]) -> String? {
        guard let team = information[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        return team
    }

    /// Reads the Team ID off the bundle's static signature. Logs only whether
    /// there is one and the status code (R-PRIV-1), never the value.
    static func teamIdentifier(bundleURL: URL) -> String? {
        let (status, info) = signingInformation(bundleURL: bundleURL)
        let team = status == errSecSuccess ? teamIdentifier(in: info) : nil
        let hasTeam = team != nil
        Log.app.notice("bundle signing hasTeam=\(hasTeam, privacy: .public) status=\(Int(status), privacy: .public)")
        return team
    }

    /// Reads the bundle's static signature. Logs the kind and the status code
    /// only (R-PRIV-1): never the path, the identifier or a certificate.
    static func inspect(bundleURL: URL = Bundle.main.bundleURL) -> BundleSigningKind {
        let (status, info) = signingInformation(bundleURL: bundleURL)
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certificates = (info[kSecCodeInfoCertificates as String] as? [Any])?.count ?? 0
        return logged(classify(status: status, flags: flags, certificateCount: certificates,
                               teamIdentifier: teamIdentifier(in: info)),
                      status: status)
    }

    /// The static signature's information, with a status that is
    /// `errSecCSUnsigned` for code that answers without a cdhash.
    private static func signingInformation(bundleURL: URL) -> (OSStatus, [String: Any]) {
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode)
        guard created == errSecSuccess, let code = staticCode else { return (created, [:]) }
        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                                   &information)
        let info = (information as NSDictionary?) as? [String: Any] ?? [:]
        // Unsigned code still answers, but with no cdhash.
        let signed = info[kSecCodeInfoUnique as String] != nil
        return (status != errSecSuccess ? status : (signed ? errSecSuccess : errSecCSUnsigned), info)
    }

    private static func logged(_ kind: BundleSigningKind, status: OSStatus) -> BundleSigningKind {
        Log.app.notice("bundle signing kind=\(kind.rawValue, privacy: .public) status=\(Int(status), privacy: .public)")
        return kind
    }
}

// MARK: - Signing-restricted features

/// A feature macOS allows only for some signatures or bundle shapes.
enum RestrictedFeature: String, CaseIterable, Sendable {
    /// Local Network approval that survives an update.
    case localNetworkPersistence

    /// The row's title in Settings ▸ General.
    var title: String {
        switch self {
        case .localNetworkPersistence: return "Keep Local Network access after updates"
        }
    }
}

/// Whether one restricted feature can work in this copy, and if not, why.
struct FeatureAvailability: Equatable, Sendable {
    var available: Bool
    /// One short sentence under the row (nil when available).
    var reason: String?
    /// The help tag: what macOS needs and what to do (nil when available).
    var tooltip: String?
    /// Short trailing status shown when unavailable (nil when available).
    var statusLabel: String? = nil

    static let ok = FeatureAvailability(available: true, reason: nil, tooltip: nil, statusLabel: nil)
}

/// One unavailable capability row in Settings ▸ General ("Not available in this build").
struct UnavailableFeatureItem: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var status: String
    var reason: String
    var tooltip: String?
}

/// What this copy's signature allows (SET-WIN-10). Pure: the inputs are closed
/// facts, the outputs are the rows' states and copy.
struct SigningFeatureCapabilities: Equatable, Sendable {
    var signing: BundleSigningKind

    static let localNetworkTooltip = "macOS ties Local Network approval to the app's signature. An ad-hoc signature changes with every build, so System Settings forgets the approval after an update and can't add it by hand. Sign Contigua with a free local certificate (about 5 seconds, no Xcode) and the approval stays."

    func availability(of feature: RestrictedFeature) -> FeatureAvailability {
        switch feature {
        case .localNetworkPersistence:
            guard !signing.hasStableRequirement else { return .ok }
            return FeatureAvailability(
                available: false,
                reason: signing == .unsigned
                    ? "This copy isn't signed, so macOS asks for Local Network access again after every update."
                    : "This copy is signed ad hoc, so macOS asks for Local Network access again after every update.",
                tooltip: Self.localNetworkTooltip,
                statusLabel: signing == .unsigned ? "Not signed" : "Signed ad hoc")
        }
    }

    /// Every shipped capability unavailable in this copy or launch, rendered
    /// uniformly under Settings ▸ General ▸ "Not available in this build"
    /// (SET-WIN-10).
    func unavailableItems(filesAvailability: FilesBundleAvailability,
                          spotlightGuidance: String? = nil) -> [UnavailableFeatureItem] {
        var items: [UnavailableFeatureItem] = []
        if filesAvailability != .available,
           let status = filesAvailability.statusLabel,
           let reason = filesAvailability.reason {
            items.append(UnavailableFeatureItem(
                id: "files.\(filesAvailability.rawValue)",
                title: FilesBundleSupport.settingTitle,
                status: status,
                reason: reason,
                tooltip: filesAvailability.tooltip))
        }
        if let guidance = spotlightGuidance {
            items.append(UnavailableFeatureItem(
                id: "spotlight",
                title: "Spotlight for phone apps",
                status: "Unavailable",
                reason: guidance,
                tooltip: nil))
        }
        return items
    }

    /// Whether the guide link belongs in the section: something in signing or
    /// Finder files is restricted that signing or building differently would
    /// clarify.
    func showsGuide(filesAvailability: FilesBundleAvailability) -> Bool {
        showsGuide || filesAvailability != .available
    }

    /// The section's sentence: the signature and what it means for Local
    /// Network access, in either position.
    var summary: String {
        if let reason = availability(of: .localNetworkPersistence).reason { return reason }
        return signing == .developerID
            ? "This copy is signed with a Developer ID, so macOS keeps its Local Network access after updates."
            : "This copy is signed with a local certificate, so macOS keeps its Local Network access after updates."
    }

    /// The features this copy can't offer, in the rows' order.
    var restricted: [RestrictedFeature] {
        RestrictedFeature.allCases.filter { !availability(of: $0).available }
    }

    /// Whether the guide link belongs in the section: something in the
    /// signature is restricted that signing differently would change.
    var showsGuide: Bool { !restricted.isEmpty }

    /// This copy's capabilities, read once per launch.
    static let current = SigningFeatureCapabilities(signing: BundleSigning.current)
}
