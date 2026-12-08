// The remote window host's switch (docs/design/window-host.md §Rollout PR 3):
// off unless the person or the launch asked for it, and never on where the
// design says a host cannot host remotely — an App-Translocated bundle (a
// downloaded copy macOS runs from a read-only random path) or a profile folder
// whose `windowhost.sock` does not fit `sun_path`.
//
// One pure function, `isEnabled`, so the app's decision and its tests are the
// same code.

import Foundation

public enum WindowHostFeature: Sendable {
    /// The profile's UserDefaults key; absent means off.
    public static let defaultsKey = "remoteWindowHost"

    public static func isEnabled(
        launchFlag: Bool, profileEnabled: Bool, bundlePath: String, socketPath: String
    ) -> Bool {
        guard launchFlag || profileEnabled else { return false }
        guard !isTranslocated(bundlePath: bundlePath) else { return false }
        return WindowHostSocketPath.fits(socketPath)
    }

    /// `isEnabled` from the profile's own support folder.
    public static func isEnabled(
        launchFlag: Bool, profileEnabled: Bool, bundlePath: String, profileSupportDir: String
    ) -> Bool {
        isEnabled(
            launchFlag: launchFlag, profileEnabled: profileEnabled, bundlePath: bundlePath,
            socketPath: WindowHostSocketPath.path(profileSupportDir: profileSupportDir))
    }

    /// A copy macOS runs from `/AppTranslocation/…`: no bundle to build shims
    /// against, and a different path every launch.
    public static func isTranslocated(bundlePath: String) -> Bool {
        bundlePath.contains("/AppTranslocation/")
    }

    /// The profile's stored switch, off when absent.
    public static func profileEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? false
    }

    /// Where the library sits inside a host bundle.
    public static func hostLibraryPath(bundlePath: String) -> String {
        (bundlePath as NSString).appendingPathComponent("Contents/Frameworks/libContiguaWindowHost.dylib")
    }
}
