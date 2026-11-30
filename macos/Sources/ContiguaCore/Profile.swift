// The namespace for everything Contigua keeps on this Mac.
//
// `default` is the user's own app and keeps today's storage (standard
// defaults, the same folders), so existing
// pairings and caches stay where they are. Any other name is a separate copy
// of that state: the test harness runs under its own profile and can never
// read or delete the user's pairings, cached phones or icons.

import Foundation

public struct Profile: Equatable {
    public static let defaultName = "default"
    public static let bundleId = "app.contigua.mac"
    public static let `default` = Profile(validatedName: defaultName)

    /// The profile of this process. Set once at launch, before any state is
    /// touched; the process-wide singletons (icon cache, latency log) read it.
    public static var active: Profile = .default

    public let name: String

    /// Where this profile's defaults file lives instead of ~/Library/Preferences;
    /// nil for every profile the app runs under. The unit tests set it so a
    /// test profile's plist goes to a temp folder the test removes: cfprefsd
    /// writes an emptied ~/Library/Preferences domain back after the process
    /// exits, so removing the domain there left a file behind on every run.
    public let defaultsFolder: URL?

    private init(validatedName: String) {
        name = validatedName
        defaultsFolder = nil
    }

    /// nil when the name cannot be used in a defaults suite or a folder name:
    /// lowercase letters, digits and `-`, 1–32 chars.
    public init?(name: String, defaultsFolder: URL? = nil) {
        guard Self.isValidName(name) else { return nil }
        self.name = name
        self.defaultsFolder = defaultsFolder
    }

    public static func isValidName(_ name: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        return (1...32).contains(name.count) && name.allSatisfy { allowed.contains($0) }
    }

    public var isDefault: Bool { name == Self.defaultName }

    /// This profile's Application Support folder: identity.json, pins.json,
    /// files-ids.json and the rest live here.
    public var supportDirectoryUrl: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(supportDirectoryName, isDirectory: true)
    }

    /// The app-owned identifier ↔ path map for phone files in Finder (design
    /// §3, S4): one small JSON per profile, 0600.
    public var filesIdMapUrl: URL {
        supportDirectoryUrl.appendingPathComponent("files-ids.json")
    }

    /// Name of the UserDefaults suite; nil means the standard defaults.
    public var defaultsSuiteName: String? { isDefault ? nil : "\(Self.bundleId).\(name)" }

    /// The name the defaults are opened with: the suite name, or with a
    /// `defaultsFolder` an absolute path in it (a path-named suite's plist is
    /// written at that path).
    public var defaultsDomain: String? {
        guard let suite = defaultsSuiteName else { return nil }
        guard let defaultsFolder else { return suite }
        return defaultsFolder.appendingPathComponent(suite, isDirectory: false).path
    }

    public var defaults: UserDefaults {
        // The suite name always has a suffix, so it is never the app's own
        // bundle id (for which UserDefaults(suiteName:) returns nil).
        guard let domain = defaultsDomain else { return .standard }
        return UserDefaults(suiteName: domain)!
    }

    /// Prefixed to CoreSpotlight domain and item identifiers, so one profile's
    /// index entries never replace or delete another profile's.
    public var spotlightDomainPrefix: String { isDefault ? "" : "\(name)." }

    /// Folder name under ~/Library/Caches (icons), ~/Library/Logs (latency) and
    /// ~/Library/Application Support (pair keys).
    public var supportDirectoryName: String { isDefault ? "Contigua" : "Contigua-\(name)" }
}
