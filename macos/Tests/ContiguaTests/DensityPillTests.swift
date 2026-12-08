// The density pill (WIN-10, WIN-37): every ⌘+ / ⌘− / ⌘0 press and View ▸
// Density pick answers on the window with "Density 125 %" for 1.5 s — also at
// the 75 % and 150 % clamps, where nothing is sent — and never on the Phone
// Mirror, whose dpi follows no density.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class DensityPillTests: XCTestCase {
    private static let pkg = "com.example.app"

    private func makeManager() -> WindowManager {
        let defaults = makeIsolatedDefaults("density-pill")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        return WindowManager(session: session, defaults: defaults)
    }

    private func pump(until done: () -> Bool, timeout: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !done(), Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    private func resizes(_ manager: WindowManager) -> Int { manager.session.sent("window.resize").count }

    // MARK: The rules

    func testTheWordsTheTimeAndWhoShowsIt_WIN10() {
        XCTAssertEqual(DensityPill.text(1.25), "Density 125 %")
        XCTAssertEqual(DensityPill.text(0.75), "Density 75 %")
        XCTAssertEqual(DensityPill.text(1.5), "Density 150 %")
        XCTAssertEqual(DensityPill.text(1.0), "Density 100 %")
        XCTAssertEqual(DensityPill.duration, 1.5)
        XCTAssertTrue(DensityPill.shows(usesDensity: true, package: Self.pkg))
        XCTAssertFalse(DensityPill.shows(usesDensity: false, package: Self.pkg), "the Phone Mirror")
        XCTAssertFalse(DensityPill.shows(usesDensity: true, package: nil), "a link window before its app")
        XCTAssertFalse(DensityPill.shows(usesDensity: true, package: ""))
    }

    // MARK: A press and a pick

    func testEachPressAndPickNamesTheValueTheWindowShowsNow_WIN10() {
        let manager = makeManager()
        let controller = manager.openOrRaise(pkg: Self.pkg)!
        defer { controller.window?.close() }
        XCTAssertNil(controller.densityPillText, "no pill before a press")
        controller.adjustDensity(DensityRules.step)
        XCTAssertEqual(controller.densityPillText, "Density 125 %", "[WIN-10] ⌘+")
        controller.adjustDensity(-DensityRules.step)
        XCTAssertEqual(controller.densityPillText, "Density 100 %", "[WIN-10] ⌘−")
        controller.setDensityOverride(1.5)
        XCTAssertEqual(controller.densityPillText, "Density 150 %", "[WIN-10] View ▸ Density ▸ 150 %")
        controller.resetDensity()
        XCTAssertEqual(controller.densityPillText, "Density 100 %", "[WIN-10] ⌘0 names the default it restored")
        XCTAssertNil(manager.densityStore.override(forKey: WindowDensityStore.key(forPackage: Self.pkg)))
    }

    /// The key never feels dead: at either clamp the press changes nothing and
    /// sends nothing, and the pill still says where the window is.
    func testAtTheClampsAPressSendsNothingAndStillShowsThePill_WIN37() {
        let manager = makeManager()
        let controller = manager.openOrRaise(pkg: Self.pkg)!
        defer { controller.window?.close() }
        let key = WindowDensityStore.key(forPackage: Self.pkg)

        manager.setDensity(1.5, forPackage: Self.pkg)
        controller.hideDensityPill()
        var sent = resizes(manager)
        controller.adjustDensity(DensityRules.step)
        XCTAssertEqual(resizes(manager), sent, "[WIN-37] ⌘+ at 150 % sends nothing")
        XCTAssertEqual(manager.densityStore.override(forKey: key), 1.5, "[WIN-37] and stores nothing new")
        XCTAssertEqual(controller.densityPillText, "Density 150 %", "[WIN-37] the pill answers at the clamp")

        manager.setDensity(0.75, forPackage: Self.pkg)
        controller.hideDensityPill()
        sent = resizes(manager)
        controller.adjustDensity(-DensityRules.step)
        XCTAssertEqual(resizes(manager), sent, "[WIN-37] ⌘− at 75 % sends nothing")
        XCTAssertEqual(manager.densityStore.override(forKey: key), 0.75)
        XCTAssertEqual(controller.densityPillText, "Density 75 %", "[WIN-37] the pill answers at the clamp")
    }

    // MARK: The windows with none

    func testThePhoneMirrorAndAnAppLessLinkWindowShowNone_WIN10() {
        let manager = makeManager()
        let phone = manager.openPhoneWindow()
        let link = manager.openLink("https://example.com/a")
        defer {
            phone.window?.close()
            link.window?.close()
        }
        phone.adjustDensity(DensityRules.step)
        phone.resetDensity()
        phone.showDensityPill()
        XCTAssertNil(phone.densityPillText, "[WIN-10] the Phone Mirror has no density (CONV-MAC-05)")
        link.adjustDensity(DensityRules.step)
        link.showDensityPill()
        XCTAssertNil(link.densityPillText, "a link window shows none before its app is known")
    }

    // MARK: Its time

    func testThePillGoesAfterItsTime_WIN10() {
        let manager = makeManager()
        let controller = manager.openOrRaise(pkg: Self.pkg)!
        defer { controller.window?.close() }
        let start = Date()
        controller.adjustDensity(DensityRules.step)
        XCTAssertNotNil(controller.densityPillText)
        pump(until: { controller.densityPillText == nil }, timeout: DensityPill.duration + 3)
        XCTAssertNil(controller.densityPillText, "[WIN-10] the pill goes by itself")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), DensityPill.duration - 0.05,
                                    "and not before its 1.5 s")
    }

    func testHidingIsIdempotent_WIN10() {
        let manager = makeManager()
        let controller = manager.openOrRaise(pkg: Self.pkg)!
        defer { controller.window?.close() }
        controller.hideDensityPill()
        XCTAssertNil(controller.densityPillText)
        controller.adjustDensity(DensityRules.step)
        controller.hideDensityPill()
        controller.hideDensityPill()
        XCTAssertNil(controller.densityPillText)
    }
}
