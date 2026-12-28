// An app window names its app from the phone's last app list before the live
// one arrives (WIN-85, #293): the opening cover and the title say the label
// ("AliExpress"), never the package's last part ("aliexpresshd"), whenever the
// cache knows it, and every place that still has to stand in for a missing or
// blank label uses one rule.

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class CachedAppLabelTests: XCTestCase {
    private static let aliexpress = AppInfo(json: ["pkg": "com.alibaba.aliexpresshd", "label": "AliExpress"])!
    private static let chrome = AppInfo(json: ["pkg": "com.android.chrome", "label": "Chrome",
                                               "activity": "com.android.chrome/com.android.chrome.Main",
                                               "multi": true, "browser": true])!

    private var profile: Profile!
    private var controller: ConnectionController?

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = NSApplication.shared
        profile = try XCTUnwrap(TestDefaults.profile(prefix: "unit-cached-label"))
    }

    override func tearDown() {
        if let controller {
            for stream in controller.windows.openStreams {
                controller.windows.controller(for: stream)?.window?.close()
            }
            controller.shutdown()
        }
        controller = nil
        TestDefaults.remove(profile)
        profile = nil
        super.tearDown()
    }

    /// A relaunch with the phone remembered: the window opened before the
    /// phone's `apps` reply names the app from the cache, on the cover and in
    /// the title.
    func testWIN85_TheOpeningCoverNamesTheCachedLabelBeforeTheAppListArrives() throws {
        RememberedPhones(profile: profile).remember(PhoneRef(id: "p1", name: "Pixel 9", model: "pixel"))
        AppsCache(profile: profile).store([Self.aliexpress], deviceId: "p1")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        self.controller = controller

        let window = controller.windows.openOrRaise(pkg: Self.aliexpress.pkg)!

        XCTAssertEqual(window.appLabel, "AliExpress")
        XCTAssertEqual(window.chrome.openingCover.spokenTitle, "AliExpress — opening on Pixel 9")
        XCTAssertEqual(window.window?.title, "AliExpress (Pixel 9)")
    }

    /// The app makes the controller before `NSApp` exists when an older Xcode
    /// builds it, as the release does: reading `NSApp` there ended every launch
    /// that remembered a phone.
    func testWIN85_ALaunchWithARememberedPhoneNeedsNoNSApp() {
        RememberedPhones(profile: profile).remember(PhoneRef(id: "p1", name: "Pixel 9", model: "pixel"))
        AppsCache(profile: profile).store([Self.aliexpress], deviceId: "p1")
        let app = NSApp
        NSApp = nil
        defer { NSApp = app }

        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        self.controller = controller

        XCTAssertEqual(controller.windows.appLabel(for: Self.aliexpress.pkg), "AliExpress")
    }

    /// Switching the phone in use seeds that phone's cached labels, not the
    /// previous phone's.
    func testWIN85_UsingAnotherPhoneSeedsItsCachedLabels() throws {
        let phones = RememberedPhones(profile: profile)
        phones.remember(PhoneRef(id: "p2", name: "Galaxy", model: "s25"))
        phones.remember(PhoneRef(id: "p1", name: "Pixel 9", model: "pixel"))
        let renamed = AppInfo(json: ["pkg": "com.alibaba.aliexpresshd", "label": "AliExpress Beta"])!
        AppsCache(profile: profile).store([Self.aliexpress], deviceId: "p1")
        AppsCache(profile: profile).store([renamed], deviceId: "p2")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        self.controller = controller
        XCTAssertEqual(controller.windows.appLabel(for: Self.aliexpress.pkg), "AliExpress")

        controller.usePhone(id: "p2")

        let window = controller.windows.openOrRaise(pkg: Self.aliexpress.pkg)!
        XCTAssertEqual(window.appLabel, "AliExpress Beta")
        XCTAssertEqual(window.chrome.openingCover.spokenTitle, "AliExpress Beta — opening on Galaxy")
    }

    /// The cache keeps whether the app runs more than once and whether it is a
    /// browser, so a cached entry does not turn ⌘N into "opens one window at a
    /// time" (WIN-24, WIN-27) or hide Open Page on Mac (WIN-84).
    func testWIN85_TheCacheKeepsMultiInstance() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cached-label-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppsCache(directory: directory)
        cache.store([Self.chrome, Self.aliexpress], deviceId: "p1")

        let loaded = cache.load(deviceId: "p1")

        XCTAssertEqual(loaded, [Self.chrome, Self.aliexpress])
        XCTAssertEqual(loaded.first?.multi, true)
        XCTAssertEqual(loaded.first?.browser, true)
        XCTAssertEqual(loaded.last?.multi, false)
    }

    /// Every stand-in for a missing or blank label is the one rule the Deck
    /// uses (`AppInfo.fallbackLabel`): the package's last part, never a blank.
    func testWIN85_EveryFallbackIsThePackagesLastPart() {
        XCTAssertEqual(AppInfo.fallbackLabel(pkg: "com.alibaba.aliexpresshd"), "aliexpresshd")
        XCTAssertEqual(AppInfo.fallbackLabel(pkg: "nodots"), "nodots")
        XCTAssertEqual(AppInfo(json: ["pkg": "com.example.blank", "label": "  "])!.displayLabel, "blank")
        XCTAssertEqual(FallbackIcon.initial(label: "", pkg: "com.example.zeta"), "Z")

        let fixture = MultiWindowFixture(apps: [
            AppInfo(json: ["pkg": "com.example.blank", "label": " ", "multi": true])!,
        ])
        defer { fixture.closeAll() }
        // Unknown: the package's last part.
        XCTAssertEqual(fixture.manager.appLabel(for: "com.alibaba.aliexpresshd"), "aliexpresshd")
        let unknown = fixture.manager.openOrRaise(pkg: "com.alibaba.aliexpresshd")!
        XCTAssertEqual(unknown.chrome.openingCover.spokenTitle, "aliexpresshd — opening on Pixel 9")
        // Known with a blank label: the same stand-in, never an empty name.
        let blank = fixture.manager.openOrRaise(pkg: "com.example.blank")!
        XCTAssertEqual(blank.appLabel, "blank")
        XCTAssertEqual(blank.window?.title, "blank (Pixel 9)")
        blank.noteFirstFrame()
        let added = fixture.manager.openAdditional(pkg: "com.example.blank")
        XCTAssertEqual(added?.appLabel, "blank")
        let rows = fixture.manager.windowMenuRows(pkg: "com.example.blank")
        XCTAssertEqual(rows.map(\.title), ["New blank Window", "blank — blank", "blank — blank"])
    }
}
