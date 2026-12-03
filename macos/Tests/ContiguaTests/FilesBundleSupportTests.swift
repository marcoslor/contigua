// What a bundle can do for Finder files (FilesBundleSupport.swift, design
// "Fixes 10-20"): a fake Info dictionary and path stand in for the bundle.

import Foundation
import Security
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class FilesBundleSupportTests: XCTestCase {
    private let info: [String: Any] = [filesGroupInfoKey: "group.app.contigua.mac.files"]

    func testAGroupAndAnExtensionAreBothNeeded() {
        XCTAssertTrue(FilesBundleSupport.supports(info: info, extensionExists: true))
        XCTAssertFalse(FilesBundleSupport.supports(info: info, extensionExists: false))
        XCTAssertFalse(FilesBundleSupport.supports(info: nil, extensionExists: true))
        XCTAssertFalse(FilesBundleSupport.supports(info: [filesGroupInfoKey: ""],
                                                   extensionExists: true))
        XCTAssertFalse(FilesBundleSupport.supports(info: [filesGroupInfoKey: 7],
                                                   extensionExists: true))
    }

    // [FILES-4] Only a copy whose signature carries an Apple Team ID serves
    // Finder (#349: macOS 15+ opens the files App Group only for a
    // Team-ID-prefixed claim). A missing piece, no signature, App Translocation
    // and then a signature without a Team ID disable the switch, in that order.
    func testTheAvailabilityNamesTheOneReason() {
        func availability(info: [String: Any]? = self.info, appex: Bool = true,
                          signing: BundleSigningKind, translocated: Bool = false,
                          team: Bool = true) -> FilesBundleAvailability {
            FilesBundleSupport.availability(info: info, extensionExists: appex,
                                            signing: signing, isTranslocated: translocated,
                                            hasTeamIdentifier: team)
        }
        for signing in [BundleSigningKind.adHoc, .localCertificate, .developerID] {
            XCTAssertEqual(availability(signing: signing, translocated: true), .translocated, "\(signing)")
            XCTAssertEqual(availability(signing: signing, translocated: true, team: false), .translocated,
                           "\(signing): translocation is checked before the Team ID")
            XCTAssertEqual(availability(appex: false, signing: signing), .missingExtension, "\(signing)")
            XCTAssertEqual(availability(info: nil, signing: signing), .missingExtension, "\(signing)")
            XCTAssertEqual(availability(appex: false, signing: signing, team: false), .missingExtension,
                           "\(signing): a missing piece is checked first")
        }
        XCTAssertEqual(availability(signing: .developerID), .available)
        XCTAssertEqual(availability(signing: .unsigned), .unsigned)
        XCTAssertEqual(availability(signing: .unsigned, team: false), .unsigned)
        XCTAssertEqual(availability(signing: .unsigned, translocated: true), .unsigned,
                       "no signature is the deeper reason")
        XCTAssertEqual(availability(appex: false, signing: .unsigned, translocated: true), .missingExtension,
                       "no signing or move helps a build without the extension")
    }

    // [FILES-4] The download (ad hoc) and its local re-sign (a certificate
    // with no team) are unavailable; only the Team ID makes a copy available,
    // whatever kind the classifier named.
    func testOnlyASignatureWithATeamIDServesFinder() {
        func availability(_ signing: BundleSigningKind, team: Bool) -> FilesBundleAvailability {
            FilesBundleSupport.availability(info: info, extensionExists: true, signing: signing,
                                            isTranslocated: false, hasTeamIdentifier: team)
        }
        XCTAssertEqual(availability(.adHoc, team: false), .noTeamAdHoc)
        XCTAssertEqual(availability(.localCertificate, team: false), .noTeamLocalCertificate)
        XCTAssertEqual(availability(.developerID, team: true), .available)
        // The Team ID decides, not the classifier's kind.
        XCTAssertEqual(availability(.developerID, team: false), .noTeamLocalCertificate,
                       "a certificate without a Team ID is unavailable")
        XCTAssertEqual(availability(.localCertificate, team: true), .available)
        XCTAssertEqual(availability(.adHoc, team: true), .available)
    }

    // [FILES-4] The Team ID is read from the signature: a missing or empty
    // value is none.
    func testTheTeamIdentifierIsReadFromTheSigningInformation() {
        XCTAssertEqual(BundleSigning.teamIdentifier(in: [kSecCodeInfoTeamIdentifier as String: "ABCDE12345"]),
                       "ABCDE12345")
        XCTAssertNil(BundleSigning.teamIdentifier(in: [kSecCodeInfoTeamIdentifier as String: ""]))
        XCTAssertNil(BundleSigning.teamIdentifier(in: [kSecCodeInfoTeamIdentifier as String: 7]))
        XCTAssertNil(BundleSigning.teamIdentifier(in: [:]))
    }

    // [FILES-4] The e2e VM's ad-hoc bundle keeps exercising the Team-ID path
    // through the VM's existing gate (PD_E2E_IN_VM=1); a release bundle never
    // does, so the download can't be talked into it.
    func testOnlyTheE2EVMWaivesTheTeamIDAndNeverForARelease() {
        XCTAssertTrue(FilesBundleSupport.waivesTeamRequirement(environment: ["PD_E2E_IN_VM": "1"], variant: "e2e"))
        XCTAssertFalse(FilesBundleSupport.waivesTeamRequirement(environment: ["PD_E2E_IN_VM": "1"], variant: "release"))
        XCTAssertFalse(FilesBundleSupport.waivesTeamRequirement(environment: ["PD_E2E_IN_VM": "1"], variant: nil),
                       "a bundle without a variant (swift run) is no e2e bundle")
        XCTAssertFalse(FilesBundleSupport.waivesTeamRequirement(environment: ["PD_E2E_IN_VM": "0"], variant: "e2e"))
        XCTAssertFalse(FilesBundleSupport.waivesTeamRequirement(environment: [:], variant: "e2e"))
        XCTAssertFalse(FilesBundleSupport.waivesTeamRequirement(environment: [:], variant: "dev"))
    }

    // [FILES-4] [CONV-PD-02] Every unavailable state has a status label, a
    // reason and a help tag, neither suggests a restart, and the available state
    // has none.
    func testEveryUnavailableStateSaysWhyWithoutARestart() {
        XCTAssertNil(FilesBundleAvailability.available.statusLabel)
        XCTAssertNil(FilesBundleAvailability.available.reason)
        XCTAssertNil(FilesBundleAvailability.available.tooltip)
        for state in FilesBundleAvailability.allCases where state != .available {
            let status = state.statusLabel ?? ""
            let reason = state.reason ?? ""
            let tooltip = state.tooltip ?? ""
            XCTAssertFalse(status.isEmpty, "\(state)")
            XCTAssertFalse(reason.isEmpty, "\(state)")
            XCTAssertFalse(tooltip.isEmpty, "\(state)")
            XCTAssertFalse(status.lowercased().contains("restart"), status)
            XCTAssertFalse(reason.lowercased().contains("restart"), reason)
            XCTAssertFalse(tooltip.lowercased().contains("restart"), tooltip)
        }
        XCTAssertEqual(FilesBundleSupport.settingTitle, "Show phone files in Finder")
        XCTAssertEqual(FilesBundleAvailability.missingExtension.statusLabel, "Not included")
        XCTAssertEqual(FilesBundleAvailability.translocated.statusLabel, "Move to Applications")
        XCTAssertEqual(FilesBundleAvailability.unsigned.statusLabel, "Not signed")
        XCTAssertEqual(FilesBundleAvailability.noTeamAdHoc.statusLabel, "Needs Team ID")
        XCTAssertEqual(FilesBundleAvailability.noTeamLocalCertificate.statusLabel, "Needs Team ID")
        XCTAssertEqual(FilesBundleAvailability.missingExtension.reason,
                       "This copy of Contigua was built without Finder files.")
        XCTAssertTrue(FilesBundleAvailability.translocated.tooltip?.contains("Move Contigua to Applications") == true)
    }

    // [FILES-4] A copy without a Team ID says what Finder files needs, how
    // this copy is signed, and that downloaded copies get it later.
    func testACopyWithoutATeamIDSaysWhatFinderFilesNeeds() {
        XCTAssertEqual(FilesBundleAvailability.noTeamAdHoc.reason,
                       "Finder files needs a copy signed by an Apple developer team; this copy is signed ad hoc. It's coming to downloaded copies in a later version.")
        XCTAssertEqual(FilesBundleAvailability.noTeamLocalCertificate.reason,
                       "Finder files needs a copy signed by an Apple developer team; this copy is signed with a local certificate. It's coming to downloaded copies in a later version.")
        for state in [FilesBundleAvailability.noTeamAdHoc, .noTeamLocalCertificate] {
            let tooltip = state.tooltip ?? ""
            XCTAssertTrue(tooltip.contains("Team ID"), tooltip)
            XCTAssertTrue(tooltip.contains("macOS"), tooltip)
            XCTAssertFalse(tooltip.lowercased().contains("restart"), tooltip)
        }
    }

    // [FILES-4] The live read: an ad-hoc signed bundle that carries the group
    // and the extension (the download's shape) has no Team ID, so the check
    // that runs at launch calls it unavailable; stripping the signature makes
    // it unsigned.
    func testAnAdHocBundleWithTheExtensionReadsAsNoTeamID() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pd-files-team-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Probe.app", isDirectory: true)
        let macosDir = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macosDir, withIntermediateDirectories: true)
        let appex = app.appendingPathComponent(FilesBundleSupport.extensionPath, isDirectory: true)
        try FileManager.default.createDirectory(at: appex.appendingPathComponent("Contents/MacOS"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func plist(_ executable: String, _ identifier: String, _ type: String, _ extra: String = "") -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>CFBundleExecutable</key><string>\(executable)</string>
            <key>CFBundleIdentifier</key><string>\(identifier)</string>
            <key>CFBundlePackageType</key><string>\(type)</string>\(extra)
            </dict></plist>
            """.utf8)
        }
        try plist("Probe", "app.contigua.mac.teamprobe", "APPL",
                  "<key>\(filesGroupInfoKey)</key><string>group.app.contigua.mac.files</string>")
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try plist("Files", "app.contigua.mac.teamprobe.files", "XPC!")
            .write(to: appex.appendingPathComponent("Contents/Info.plist"))
        let bin = macosDir.appendingPathComponent("Probe")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: appex.appendingPathComponent("Contents/MacOS/Files"))

        func codesign(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = args
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "codesign \(args.joined(separator: " "))")
        }
        func availability() throws -> FilesBundleAvailability {
            let bundle = try XCTUnwrap(Bundle(url: app))
            return FilesBundleSupportCheck.availability(
                bundle: bundle,
                signing: BundleSigning.inspect(bundleURL: app),
                teamIdentifier: BundleSigning.teamIdentifier(bundleURL: app),
                waivesTeamRequirement: false)
        }

        try codesign(["--force", "--sign", "-", appex.path])
        try codesign(["--force", "--sign", "-", app.path])
        XCTAssertNil(BundleSigning.teamIdentifier(bundleURL: app))
        XCTAssertEqual(try availability(), .noTeamAdHoc)

        try codesign(["--remove-signature", bin.path])
        XCTAssertNil(BundleSigning.teamIdentifier(bundleURL: app))
        XCTAssertEqual(try availability(), .unsigned)
    }

    func testTheExtensionPathIsTheBundleShape() {
        XCTAssertEqual("Contents/PlugIns/Files.appex", FilesBundleSupport.extensionPath)
    }
}
