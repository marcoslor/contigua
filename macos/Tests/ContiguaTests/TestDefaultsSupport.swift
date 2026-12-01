// Defaults and profiles for tests that leave nothing on the Mac (R-TEST-2 in
// scripts/check-rules.sh: a test opens its defaults and profiles only here).
//
// A plain `UserDefaults(suiteName: "x")` writes ~/Library/Preferences/x.plist,
// and `removePersistentDomain(forName:)` does not take the file away: cfprefsd
// writes the emptied domain back as a 42-byte plist a few seconds after the
// test process exits, whatever the test deletes first. That left one file per
// suite per run (56,833 of them on one Mac), and a test profile's Caches,
// Application Support and Logs folders piled up next to them.
//
// Here a suite's name is an absolute path inside its own temp folder, so the
// plist is written there; the teardown removes the folder, and nothing writes
// it back. A test profile's defaults go to such a folder too (Profile's
// `defaultsFolder`), and its ~/Library folders are removed with it.

import Foundation
import XCTest
@testable import Contigua
@testable import ContiguaCore

enum TestDefaults {
    /// Every folder this file makes starts with this, under the temp folder;
    /// `scripts/gc-machine.sh` removes the ones a killed run left.
    static let folderPrefix = "contigua-test-defaults-"

    /// A new, empty folder for one suite's or one profile's defaults.
    static func makeFolder(_ label: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "\(folderPrefix)\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Defaults whose plist lives in `folder`, and the domain name they were
    /// opened with (an absolute path; pass it to `removePersistentDomain`).
    static func suite(_ label: String, in folder: URL) -> (defaults: UserDefaults, domain: String) {
        let domain = folder.appendingPathComponent(label, isDirectory: false).path
        // A path is never the app's bundle id or the global domain, the only
        // names for which UserDefaults(suiteName:) is nil.
        return (UserDefaults(suiteName: domain)!, domain)
    }

    /// Removes one suite: its domain, then the folder that holds its plist.
    static func remove(folder: URL, domain: String) {
        UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A profile no other test or run shares: `<prefix>-<8 hex>`, its
    /// defaults in a temp folder. nil when the prefix makes an invalid name.
    static func profile(prefix: String) -> Profile? {
        let name = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())"
        guard Profile.isValidName(name) else { return nil }
        return Profile(name: name, defaultsFolder: makeFolder(name))
    }

    /// The ~/Library folders a profile's state lands in (Application Support,
    /// Caches, Logs), each `Contigua-<name>`. Empty for the default profile:
    /// its folders are the person's.
    static func libraryFolders(of profile: Profile) -> [URL] {
        guard !profile.isDefault else { return [] }
        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return [
            profile.supportDirectoryUrl,
            fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(profile.supportDirectoryName, isDirectory: true),
            library.appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent(profile.supportDirectoryName, isDirectory: true),
        ]
    }

    /// Removes everything a test profile made. Only for profiles from
    /// `profile(prefix:)`: the default profile and a profile without a
    /// defaults folder (a harness profile someone runs by hand) are left alone.
    static func remove(_ profile: Profile) {
        guard !profile.isDefault, let folder = profile.defaultsFolder else { return }
        if let domain = profile.defaultsDomain {
            remove(folder: folder, domain: domain)
        }
        for url in libraryFolders(of: profile) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension XCTestCase {
    /// Fresh defaults no other test shares, removed when this test ends.
    func makeIsolatedDefaults(_ label: String) -> UserDefaults {
        makeIsolatedSuite(label).defaults
    }

    /// `makeIsolatedDefaults` with the domain name, for a test that reads the
    /// persistent domain itself.
    func makeIsolatedSuite(_ label: String) -> (defaults: UserDefaults, domain: String) {
        let folder = TestDefaults.makeFolder(label)
        let suite = TestDefaults.suite(label, in: folder)
        let domain = suite.domain
        addTeardownBlock { TestDefaults.remove(folder: folder, domain: domain) }
        return suite
    }

    /// A fresh profile (`<prefix>-<8 hex>`) whose defaults and ~/Library
    /// folders are removed when this test ends.
    func makeIsolatedProfile(prefix: String) throws -> Profile {
        let profile = try XCTUnwrap(TestDefaults.profile(prefix: prefix), "bad test profile prefix \(prefix)")
        addTeardownBlock { TestDefaults.remove(profile) }
        return profile
    }
}

/// The same for a fixture that is not an XCTestCase: the owner calls
/// `remove()` when it is done (a deinit is fine).
final class IsolatedDefaults {
    let defaults: UserDefaults
    let domain: String
    private let folder: URL

    init(_ label: String) {
        folder = TestDefaults.makeFolder(label)
        (defaults, domain) = TestDefaults.suite(label, in: folder)
    }

    func remove() { TestDefaults.remove(folder: folder, domain: domain) }
}
