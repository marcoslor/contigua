// What this copy's signature allows (BundleSigning.swift, docs/specs/settings.md
// SET-WIN-10, docs/specs/deck.md DECK-16): the classifier, the translocation
// check, the guide, every restricted feature for every signature, and the
// Local Network denial banner's signing advice.

import Foundation
import Security
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class BundleSigningTests: XCTestCase {
    // MARK: Classifier

    // [SET-WIN-10]
    func testTheClassifierNamesEachSignature() {
        let adhoc = BundleSigning.adHocFlag
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: 0, certificateCount: 3,
                                              teamIdentifier: "ABCDE12345"), .developerID)
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: 0, certificateCount: 1,
                                              teamIdentifier: nil), .localCertificate)
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: 0, certificateCount: 1,
                                              teamIdentifier: ""), .localCertificate,
                       "an empty team is no team")
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: adhoc, certificateCount: 0,
                                              teamIdentifier: nil), .adHoc)
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: 0, certificateCount: 0,
                                              teamIdentifier: nil), .adHoc,
                       "a signature with no certificate is ad hoc")
        XCTAssertEqual(BundleSigning.classify(status: errSecSuccess, flags: adhoc, certificateCount: 2,
                                              teamIdentifier: "ABCDE12345"), .adHoc,
                       "the ad-hoc flag wins over anything else reported")
        XCTAssertEqual(BundleSigning.classify(status: errSecCSUnsigned, flags: 0, certificateCount: 0,
                                              teamIdentifier: nil), .unsigned)
        XCTAssertEqual(BundleSigning.classify(status: errSecCSStaticCodeNotFound, flags: 0,
                                              certificateCount: 3, teamIdentifier: "ABCDE12345"),
                       .unsigned, "a signature the system could not read claims nothing")
    }

    // [SET-WIN-10]
    func testOnlyACertificateGivesAStableRequirement() {
        XCTAssertTrue(BundleSigningKind.developerID.hasStableRequirement)
        XCTAssertTrue(BundleSigningKind.localCertificate.hasStableRequirement)
        XCTAssertFalse(BundleSigningKind.adHoc.hasStableRequirement)
        XCTAssertFalse(BundleSigningKind.unsigned.hasStableRequirement)
        XCTAssertEqual(BundleSigningKind.allCases.map(\.label),
                       ["Developer ID", "Local certificate", "Ad hoc", "Not signed"])
    }

    /// A path that is no code at all reads as unsigned, and the live read
    /// never crashes on it.
    // [SET-WIN-10]
    func testTheInspectorCallsAnUnreadablePathUnsigned() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("pd-signing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(BundleSigning.inspect(bundleURL: folder), .unsigned)
        XCTAssertEqual(BundleSigning.inspect(bundleURL: folder.appendingPathComponent("missing.app")), .unsigned)
    }

    /// The live Security.framework path against a real bundle on disk: an
    /// ad-hoc signed bundle reads as `.adHoc`, and stripping its signature
    /// reads as `.unsigned`.
    // [SET-WIN-10]
    func testTheInspectorReadsARealAdHocAndUnsignedBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pd-signing-live-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Probe.app", isDirectory: true)
        let macosDir = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macosDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>Probe</string>
        <key>CFBundleIdentifier</key><string>app.contigua.mac.sigprobe</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        try Data(plist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let bin = macosDir.appendingPathComponent("Probe")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin)

        func runCodesign(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = args
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "codesign \(args.joined(separator: " "))")
        }

        try runCodesign(["--force", "--sign", "-", app.path])
        XCTAssertEqual(BundleSigning.inspect(bundleURL: app), .adHoc)

        try runCodesign(["--remove-signature", bin.path])
        XCTAssertEqual(BundleSigning.inspect(bundleURL: app), .unsigned)
    }

    // MARK: Translocation and the guide

    // [FILES-4]
    func testTranslocationIsTheQuarantineMount() {
        XCTAssertTrue(BundleSigning.isTranslocated(
            bundlePath: "/private/var/folders/xy/abc/T/AppTranslocation/1F2E3D4C/d/Contigua.app"))
        XCTAssertFalse(BundleSigning.isTranslocated(bundlePath: "/Applications/Contigua.app"))
        XCTAssertFalse(BundleSigning.isTranslocated(bundlePath: "/Users/someone/Downloads/Contigua.app"))
        XCTAssertFalse(BundleSigning.isTranslocated(bundlePath: "/Applications/AppTranslocationNotes.app"))
    }

    // [SET-WIN-10]
    func testTheGuideIsTheTryItSigningSection() {
        XCTAssertEqual(BundleSigning.guideURL.absoluteString,
                       "https://github.com/marcoslor/contigua/blob/main/docs/TRY-IT.md#download-and-local-signing")
        XCTAssertEqual(BundleSigning.guideURL.fragment, "download-and-local-signing")
        XCTAssertTrue(BundleSigning.guideHelp.contains("5 seconds"))
    }

    // MARK: Restricted features (CONV-PD-02, CONV-MAC-25)

    private func capabilities(_ signing: BundleSigningKind) -> SigningFeatureCapabilities {
        SigningFeatureCapabilities(signing: signing)
    }

    // [SET-WIN-10]
    func testLocalNetworkPersistenceNeedsACertificate() {
        for signing in BundleSigningKind.allCases {
            let state = capabilities(signing).availability(of: .localNetworkPersistence)
            XCTAssertEqual(state.available, signing.hasStableRequirement, "\(signing)")
            if state.available {
                XCTAssertNil(state.reason)
                XCTAssertNil(state.tooltip)
                XCTAssertNil(state.statusLabel)
            } else {
                XCTAssertNotNil(state.reason)
                XCTAssertEqual(state.tooltip, SigningFeatureCapabilities.localNetworkTooltip)
                XCTAssertNotNil(state.statusLabel)
            }
        }
        XCTAssertEqual(capabilities(.adHoc).availability(of: .localNetworkPersistence).reason,
                       "This copy is signed ad hoc, so macOS asks for Local Network access again after every update.")
        XCTAssertEqual(capabilities(.unsigned).availability(of: .localNetworkPersistence).reason,
                       "This copy isn't signed, so macOS asks for Local Network access again after every update.")
        XCTAssertTrue(SigningFeatureCapabilities.localNetworkTooltip.contains("about 5 seconds, no Xcode"))
    }

    /// Only shipped signing-restricted features appear in RestrictedFeature
    /// (unshipped Control Center controls and camera are omitted), and the
    /// guide shows whenever signing or Finder files is restricted.
    // [CONV-PD-02] [SET-WIN-10]
    func testEveryRestrictionIsListedWithItsGuide() {
        XCTAssertEqual(capabilities(.adHoc).restricted, [.localNetworkPersistence])
        XCTAssertEqual(capabilities(.unsigned).restricted, [.localNetworkPersistence])
        XCTAssertEqual(capabilities(.localCertificate).restricted, [])
        XCTAssertEqual(capabilities(.developerID).restricted, [])
        XCTAssertTrue(capabilities(.adHoc).showsGuide)
        XCTAssertTrue(capabilities(.unsigned).showsGuide)
        XCTAssertFalse(capabilities(.localCertificate).showsGuide)
        XCTAssertFalse(capabilities(.developerID).showsGuide)
        XCTAssertEqual(RestrictedFeature.allCases.map(\.title),
                       ["Keep Local Network access after updates"])
    }

    // [SET-WIN-10] [FILES-4] [SPOT-2] Unavailable shipped features (Finder
    // files and refused Spotlight) unify into one list with short status
    // labels, unshipped features never appear, and `showsGuide(filesAvailability:)`
    // turns on if either signing or Finder needs explanation.
    func testUnavailableItemsUnifyFinderAndSpotlightWithoutUnshippedFeatures() {
        let adHoc = capabilities(.adHoc)
        let adHocItems = adHoc.unavailableItems(
            filesAvailability: .noTeamAdHoc,
            spotlightGuidance: SpotlightIndexer.unavailableGuidance)
        XCTAssertEqual(adHocItems.map(\.title), [
            "Show phone files in Finder",
            "Spotlight for phone apps",
        ])
        XCTAssertEqual(adHocItems.map(\.status), [
            "Needs Team ID",
            "Unavailable",
        ])
        XCTAssertEqual(adHocItems[0].reason, FilesBundleAvailability.noTeamAdHoc.reason)
        XCTAssertEqual(adHocItems[0].tooltip, FilesBundleAvailability.noTeamAdHoc.tooltip)
        XCTAssertEqual(adHocItems[1].reason, SpotlightIndexer.unavailableGuidance)
        XCTAssertNil(adHocItems[1].tooltip)
        XCTAssertTrue(adHoc.showsGuide(filesAvailability: .noTeamAdHoc))
        XCTAssertTrue(adHoc.showsGuide(filesAvailability: .available))

        // Local certificate with no Team ID shows only Finder files in the
        // unavailable list, and still shows the guide because Finder is restricted.
        let localCert = capabilities(.localCertificate)
        XCTAssertEqual(localCert.unavailableItems(filesAvailability: .noTeamLocalCertificate).map(\.title), [
            "Show phone files in Finder",
        ])
        XCTAssertTrue(localCert.showsGuide(filesAvailability: .noTeamLocalCertificate))

        // Developer ID with Finder missing shows Finder + guide; with Finder
        // available and Spotlight healthy, nothing is unavailable and no guide shows.
        let fullDev = capabilities(.developerID)
        XCTAssertTrue(fullDev.showsGuide(filesAvailability: .missingExtension))
        XCTAssertTrue(fullDev.unavailableItems(filesAvailability: .available).isEmpty)
        XCTAssertFalse(fullDev.showsGuide(filesAvailability: .available))

        // Status labels never suggest a restart.
        for signing in BundleSigningKind.allCases {
            let status = capabilities(signing).availability(of: .localNetworkPersistence).statusLabel
            if let status {
                XCTAssertFalse(status.lowercased().contains("restart"), status)
            }
        }
    }

    // [SET-WIN-10] The section's sentence names the signature and what it
    // means for Local Network access, in either position; the guide is an
    // inline link to docs/TRY-IT.md.
    func testTheSummaryNamesTheSignatureAndTheGuideIsInline() {
        XCTAssertEqual(capabilities(.adHoc).summary,
                       "This copy is signed ad hoc, so macOS asks for Local Network access again after every update.")
        XCTAssertEqual(capabilities(.localCertificate).summary,
                       "This copy is signed with a local certificate, so macOS keeps its Local Network access after updates.")
        XCTAssertEqual(capabilities(.developerID).summary,
                       "This copy is signed with a Developer ID, so macOS keeps its Local Network access after updates.")
        let line = BundleSigning.withGuide("Sentence.")
        XCTAssertEqual(String(line.characters), "Sentence. " + BundleSigning.guideTitle)
        let links = line.runs.compactMap(\.link)
        XCTAssertEqual(links, [BundleSigning.guideURL], "only the guide's title is the link")
    }

    /// No reason or help tag suggests a restart: no signing state changes
    /// with one (HonestSettingsTests' rule, applied to the model's copy).
    // [CONV-PD-02]
    func testNoRestrictionCopySuggestsARestart() {
        for signing in BundleSigningKind.allCases {
            let model = capabilities(signing)
            for feature in RestrictedFeature.allCases {
                let state = model.availability(of: feature)
                for copy in [state.reason, state.tooltip].compactMap({ $0 }) {
                    XCTAssertFalse(copy.lowercased().contains("restart"), copy)
                }
            }
        }
    }

    // MARK: The Local Network denial banner (DECK-16)

    private let phone = PhoneRef(id: "aaa", name: "Pixel 9", model: "Pixel 9")

    // [DECK-16]
    func testADeniedAdHocCopyLinksTheSigningGuide() throws {
        let link = Link.offline(phone, .localNetworkDenied)
        for signing in [BundleSigningKind.adHoc, .unsigned] {
            let banner = try XCTUnwrap(link.banner(signing: signing))
            XCTAssertEqual(banner.action, .openSettings, "the Local Network pane stays the banner's button")
            XCTAssertTrue(banner.showsSigningGuide, "\(signing)")
            let detail = try XCTUnwrap(banner.detail)
            XCTAssertTrue(detail.contains("about 5 seconds"), detail)
            XCTAssertFalse(detail.lowercased().contains("restart"))
        }
        XCTAssertEqual(try XCTUnwrap(link.banner(signing: .unsigned)).detail,
                       "macOS doesn't keep this approval for an unsigned copy. Sign Contigua locally (about 5 seconds) so it stays.")
        for signing in [BundleSigningKind.localCertificate, .developerID] {
            let banner = try XCTUnwrap(link.banner(signing: signing))
            XCTAssertFalse(banner.showsSigningGuide, "\(signing)")
            XCTAssertNil(banner.detail, "\(signing)")
        }
        XCTAssertFalse(try XCTUnwrap(link.banner).showsSigningGuide, "an unknown signature claims nothing")
        // Only the Local Network denial carries the guide.
        XCTAssertFalse(try XCTUnwrap(Link.offline(phone, .unreachable).banner(signing: .adHoc)).showsSigningGuide)
        XCTAssertFalse(try XCTUnwrap(Link.needsPairing(phone).banner(signing: .adHoc)).showsSigningGuide)
    }
}
