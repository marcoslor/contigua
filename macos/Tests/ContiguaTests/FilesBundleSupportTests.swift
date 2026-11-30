// What a bundle can do for Finder files (FilesBundleSupport.swift, design
// "Fixes 10-20"): a fake Info dictionary and path stand in for the bundle.

import Foundation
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

    // [FILES-4] An ad-hoc copy with the extension and the group serves Finder
    // (#305, SIP on); a missing piece, no signature or App Translocation
    // disables the switch, a missing piece first.
    func testTheAvailabilityNamesTheOneReason() {
        func availability(info: [String: Any]? = self.info, appex: Bool = true,
                          signing: BundleSigningKind, translocated: Bool = false) -> FilesBundleAvailability {
            FilesBundleSupport.availability(info: info, extensionExists: appex,
                                            signing: signing, isTranslocated: translocated)
        }
        for signing in [BundleSigningKind.adHoc, .localCertificate, .developerID] {
            XCTAssertEqual(availability(signing: signing), .available, "\(signing)")
            XCTAssertEqual(availability(signing: signing, translocated: true), .translocated, "\(signing)")
            XCTAssertEqual(availability(appex: false, signing: signing), .missingExtension, "\(signing)")
            XCTAssertEqual(availability(info: nil, signing: signing), .missingExtension, "\(signing)")
        }
        XCTAssertEqual(availability(signing: .unsigned), .unsigned)
        XCTAssertEqual(availability(signing: .unsigned, translocated: true), .unsigned,
                       "no signature is the deeper reason")
        XCTAssertEqual(availability(appex: false, signing: .unsigned, translocated: true), .missingExtension,
                       "no signing or move helps a build without the extension")
    }

    // [FILES-4] [CONV-PD-02] Every unavailable state has a reason and a help
    // tag, neither suggests a restart, and the available state has neither.
    func testEveryUnavailableStateSaysWhyWithoutARestart() {
        XCTAssertNil(FilesBundleAvailability.available.reason)
        XCTAssertNil(FilesBundleAvailability.available.tooltip)
        for state in FilesBundleAvailability.allCases where state != .available {
            let reason = state.reason ?? ""
            let tooltip = state.tooltip ?? ""
            XCTAssertFalse(reason.isEmpty, "\(state)")
            XCTAssertFalse(tooltip.isEmpty, "\(state)")
            XCTAssertFalse(reason.lowercased().contains("restart"), reason)
            XCTAssertFalse(tooltip.lowercased().contains("restart"), tooltip)
        }
        XCTAssertEqual(FilesBundleAvailability.missingExtension.reason,
                       "This copy of Contigua was built without Finder files.")
        XCTAssertTrue(FilesBundleAvailability.translocated.tooltip?.contains("Move Contigua to Applications") == true)
    }

    func testTheExtensionPathIsTheBundleShape() {
        XCTAssertEqual("Contents/PlugIns/Files.appex", FilesBundleSupport.extensionPath)
    }
}
