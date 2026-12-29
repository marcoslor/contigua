// Focus core: wanted state from the filter, menu and intent commands, and the
// stored values. The connect rule (the edge rule) is the shared control
// machine's, tested in ControlIntentTests.

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class FocusCoreTests: XCTestCase {

    // MARK: Filter values

    func testNoFilterIsNotWanted() {
        XCTAssertNil(FocusFilterValues().wanted)
    }

    func testSilenceOffIsNotWanted() {
        var values = FocusFilterValues(enabled: true, silence: false, allow: .alarms)
        XCTAssertNil(values.wanted)
        values.silence = true
        XCTAssertEqual(values.wanted, .alarms)
    }

    func testAllowMapsToTheWireModes() {
        XCTAssertEqual(FocusAllow.priority.dnd, .priority)
        XCTAssertEqual(FocusAllow.alarms.dnd, .alarms)
        XCTAssertEqual(FocusAllow.nothing.dnd, .none)
    }

    func testEnabledFilterWithEachAllow() {
        for allow in FocusAllow.allCases {
            let values = FocusFilterValues(enabled: true, silence: true, allow: allow)
            XCTAssertEqual(values.wanted, allow.dnd)
        }
    }

    // MARK: Reconcile

    // The connect rule itself is the shared control machine's `connected`
    // transition (ControlIntentTests): it sends only what this phone has not
    // had, and a person's own change on the phone stands until the Mac intent
    // changes again. The old-phone skip is the controller's `phoneDnd` guard,
    // proved by the e2e `focus` check.

    // MARK: Menu and intent commands

    func testMenuTogglesBetweenPriorityAndOff() {
        XCTAssertEqual(FocusReconciler.menuCommand(current: .off), .priority)
        XCTAssertEqual(FocusReconciler.menuCommand(current: .priority), .off)
        XCTAssertEqual(FocusReconciler.menuCommand(current: .alarms), .off)
        XCTAssertEqual(FocusReconciler.menuCommand(current: PhoneDndMode.none), .off)
    }

    func testMenuWithoutDndDoesNothing() {
        XCTAssertNil(FocusReconciler.menuCommand(current: nil))
    }

    func testIntentCommand() {
        XCTAssertEqual(FocusReconciler.intentCommand(on: true, mode: .alarms), .alarms)
        XCTAssertEqual(FocusReconciler.intentCommand(on: true, mode: PhoneDndMode.none), PhoneDndMode.none)
        XCTAssertEqual(FocusReconciler.intentCommand(on: false, mode: .alarms), .off)
        // "on" with the off sentinel still asks for the default mode.
        XCTAssertEqual(FocusReconciler.intentCommand(on: true, mode: .off), .priority)
    }

    // MARK: Debug hooks

    func testDebugFilterParsing() {
        XCTAssertEqual(FocusDebugCommand.parseFilter("on"), FocusFilterValues(enabled: true))
        XCTAssertEqual(FocusDebugCommand.parseFilter("on priority"), FocusFilterValues(enabled: true))
        XCTAssertEqual(FocusDebugCommand.parseFilter("ON alarms"),
                       FocusFilterValues(enabled: true, silence: true, allow: .alarms))
        XCTAssertEqual(FocusDebugCommand.parseFilter("on none"),
                       FocusFilterValues(enabled: true, silence: true, allow: .nothing))
        XCTAssertEqual(FocusDebugCommand.parseFilter("off"),
                       FocusFilterValues(enabled: false, silence: true, allow: .priority))
    }

    func testDebugFilterRejectsGarbage() {
        XCTAssertNil(FocusDebugCommand.parseFilter(""))
        XCTAssertNil(FocusDebugCommand.parseFilter("on loud"))
        XCTAssertNil(FocusDebugCommand.parseFilter("off priority"))
        XCTAssertNil(FocusDebugCommand.parseFilter("maybe"))
    }

    func testDebugDndParsing() {
        XCTAssertEqual(FocusDebugCommand.parseDnd("on"), true)
        XCTAssertEqual(FocusDebugCommand.parseDnd(" OFF "), false)
        XCTAssertNil(FocusDebugCommand.parseDnd("toggle"))
    }

    // MARK: Store

    func testStoreRoundTrip() {
        let defaults = makeIsolatedDefaults("focus-tests")
        let store = FocusStore(defaults: defaults)
        XCTAssertEqual(store.load(), FocusFilterValues())

        let values = FocusFilterValues(enabled: true, silence: true, allow: .nothing)
        store.save(values)
        XCTAssertEqual(store.load(), values)

        store.clear()
        XCTAssertEqual(store.load(), FocusFilterValues())
    }

    // MARK: Sharing

    /// [CTRL-37] [NOTIFY-36] On for a phone nobody asked about, per phone.
    func testDndIsSharedUntilThePersonSaysOtherwise() {
        let defaults = makeIsolatedDefaults("dnd-share")
        XCTAssertTrue(DndSharing.isOn(deviceId: "p1", defaults: defaults), "[CTRL-37]")
        defaults.set(false, forKey: DndSharing.key(deviceId: "p1"))
        XCTAssertFalse(DndSharing.isOn(deviceId: "p1", defaults: defaults), "[CTRL-37]")
        XCTAssertTrue(DndSharing.isOn(deviceId: "p2", defaults: defaults), "[CTRL-37]")
    }

    /// [NOTIFY-36] Every case of alert, held and shared.
    func testOnlyAHeldPostOfASharedPhoneLosesItsBanner() {
        for (alert, held, shared, banner) in [
            (true, false, false, true), (true, false, true, true), (true, true, false, true), (true, true, true, false),
            (false, false, false, false), (false, false, true, false), (false, true, false, false), (false, true, true, false),
        ] {
            XCTAssertEqual(DndSharing.alerts(alert: alert, held: held, shared: shared), banner,
                           "[NOTIFY-36] \(alert) \(held) \(shared)")
        }
    }

    /// [CTRL-37] A Focus reaches a shared phone only, and the switch moves the
    /// phone only while a Focus is silencing.
    func testAFocusReachesASharedPhoneOnly() {
        let on = FocusFilterValues(enabled: true, silence: true, allow: .alarms)
        let leaves = FocusFilterValues(enabled: true, silence: false, allow: .alarms)
        XCTAssertEqual(DndSharing.wanted(on, shared: true), .alarms, "[CTRL-37]")
        XCTAssertEqual(DndSharing.wanted(on, shared: false), .off, "[CTRL-37]")
        XCTAssertEqual(DndSharing.wanted(leaves, shared: true), .off, "[CTRL-37]")
        XCTAssertEqual(DndSharing.onSwitch(on, shared: false), .off, "[CTRL-37] lets go")
        XCTAssertEqual(DndSharing.onSwitch(on, shared: true), .alarms, "[CTRL-37] takes up")
        XCTAssertNil(DndSharing.onSwitch(leaves, shared: false), "[CTRL-37]")
        XCTAssertNil(DndSharing.onSwitch(FocusFilterValues(), shared: true), "[CTRL-37]")
    }
}
