// The proof for TestDefaultsSupport.swift: a test's defaults and profiles put
// nothing in ~/Library/Preferences, and removing them leaves nothing behind.
// A ~/Library/Preferences suite cannot pass the first check: its plist is
// there as soon as it is synchronized, and an emptied domain is written back
// after the process exits.

import Foundation
import XCTest
@testable import Contigua
@testable import ContiguaCore

final class TestDefaultsSupportTests: XCTestCase {
    private let fm = FileManager.default

    private var preferences: URL {
        fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preferences", isDirectory: true)
    }

    /// The file a suite opened under this domain name would have in
    /// ~/Library/Preferences.
    private func preferencesFile(_ domain: String) -> URL {
        preferences.appendingPathComponent((domain as NSString).lastPathComponent + ".plist")
    }

    func testIsolatedDefaultsWriteNothingToLibraryPreferences() {
        let (defaults, domain) = makeIsolatedSuite("defaults-support")
        defaults.set(42, forKey: "answer")
        XCTAssertTrue(CFPreferencesAppSynchronize(domain as CFString))
        XCTAssertEqual(defaults.integer(forKey: "answer"), 42)
        XCTAssertFalse(fm.fileExists(atPath: preferencesFile(domain).path),
                       "a test suite's plist is not in ~/Library/Preferences")
    }

    func testRemovingASuiteLeavesNoFile() {
        let folder = TestDefaults.makeFolder("defaults-support-remove")
        let (defaults, domain) = TestDefaults.suite("defaults-support-remove", in: folder)
        defaults.set("value", forKey: "key")
        XCTAssertTrue(CFPreferencesAppSynchronize(domain as CFString))
        TestDefaults.remove(folder: folder, domain: domain)
        XCTAssertFalse(fm.fileExists(atPath: folder.path), "the suite's folder is gone")
        XCTAssertFalse(fm.fileExists(atPath: domain + ".plist"), "and its plist with it")
        XCTAssertFalse(fm.fileExists(atPath: preferencesFile(domain).path))
    }

    func testAnIsolatedProfileWritesNothingToLibraryPreferences() throws {
        let profile = try makeIsolatedProfile(prefix: "defaults-support")
        let suite = try XCTUnwrap(profile.defaultsSuiteName)
        let domain = try XCTUnwrap(profile.defaultsDomain)
        profile.defaults.set(true, forKey: "flag")
        XCTAssertTrue(CFPreferencesAppSynchronize(domain as CFString))
        XCTAssertTrue(profile.defaults.bool(forKey: "flag"))
        XCTAssertEqual(suite, "app.contigua.mac.\(profile.name)", "the suite name is unchanged")
        XCTAssertFalse(fm.fileExists(atPath: preferences.appendingPathComponent(suite + ".plist").path),
                       "a test profile's plist is not in ~/Library/Preferences")
    }

    func testRemovingAProfileLeavesNoFileOrFolder() throws {
        let profile = try XCTUnwrap(TestDefaults.profile(prefix: "defaults-support-remove"))
        let domain = try XCTUnwrap(profile.defaultsDomain)
        profile.defaults.set(1, forKey: "k")
        XCTAssertTrue(CFPreferencesAppSynchronize(domain as CFString))
        let folders = TestDefaults.libraryFolders(of: profile)
        XCTAssertEqual(folders.count, 3)
        for folder in folders {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("state.json"))
        }
        TestDefaults.remove(profile)
        for folder in folders {
            XCTAssertFalse(fm.fileExists(atPath: folder.path), folder.lastPathComponent)
        }
        XCTAssertFalse(fm.fileExists(atPath: domain + ".plist"))
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(profile.defaultsFolder).path))
    }

    func testTheDefaultProfileAndAHarnessProfileAreNeverRemoved() throws {
        XCTAssertTrue(TestDefaults.libraryFolders(of: .default).isEmpty)
        // A profile without a defaults folder is one someone runs by hand.
        let harness = try XCTUnwrap(Profile(name: "e2e"))  // defaults-cleaned: never opens its defaults
        XCTAssertNil(harness.defaultsFolder)
        XCTAssertEqual(harness.defaultsDomain, "app.contigua.mac.e2e")
        TestDefaults.remove(harness)  // a no-op: nothing to assert on disk but no crash
        TestDefaults.remove(.default)
    }
}
