// The remote window host's switch (docs/design/window-host.md §Rollout PR 3):
// off by default, never on from an App-Translocated bundle or with a socket
// path `sun_path` cannot hold.

import XCTest
@testable import ContiguaCore

final class WindowHostFeatureTests: XCTestCase {
    private let fitting = WindowHostSocketPath.path(
        profileSupportDir: "/Users/person/Library/Application Support/Contigua")
    private let tooLong = "/" + String(repeating: "a", count: 200) + "/windowhost.sock"

    func testTheDefaultIsOff() {
        XCTAssertFalse(
            WindowHostFeature.isEnabled(
                launchFlag: false, profileEnabled: false, bundlePath: "/Applications/Contigua.app",
                socketPath: fitting))
    }

    func testTheLaunchFlagOrTheProfileTurnsItOn() {
        XCTAssertTrue(
            WindowHostFeature.isEnabled(
                launchFlag: true, profileEnabled: false, bundlePath: "/Applications/Contigua.app",
                socketPath: fitting))
        XCTAssertTrue(
            WindowHostFeature.isEnabled(
                launchFlag: false, profileEnabled: true, bundlePath: "/Applications/Contigua.app",
                socketPath: fitting))
    }

    func testAnAppTranslocatedBundleIsNeverRemote() {
        XCTAssertTrue(
            WindowHostFeature.isTranslocated(
                bundlePath: "/private/var/folders/x/AppTranslocation/ABC/Contigua.app"))
        XCTAssertFalse(
            WindowHostFeature.isEnabled(
                launchFlag: true, profileEnabled: true,
                bundlePath: "/private/var/folders/x/AppTranslocation/ABC/Contigua.app",
                socketPath: fitting))
    }

    func testASocketPathThatDoesNotFitKeepsTheHostInProcess() {
        XCTAssertFalse(WindowHostSocketPath.fits(tooLong))
        XCTAssertFalse(
            WindowHostFeature.isEnabled(
                launchFlag: true, profileEnabled: true, bundlePath: "/Applications/Contigua.app",
                socketPath: tooLong))
    }

    func testTheProfileSwitchIsOffUntilWritten() {
        let suite = "app.contigua.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!  // defaults-cleaned: a throwaway suite, removed below
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(WindowHostFeature.profileEnabled(in: defaults))
        defaults.set(true, forKey: WindowHostFeature.defaultsKey)
        XCTAssertTrue(WindowHostFeature.profileEnabled(in: defaults))
    }

    func testTheLibrarySitsInTheHostBundle() {
        XCTAssertEqual(
            WindowHostFeature.hostLibraryPath(bundlePath: "/Applications/Contigua.app"),
            "/Applications/Contigua.app/Contents/Frameworks/libContiguaWindowHost.dylib")
    }
}
