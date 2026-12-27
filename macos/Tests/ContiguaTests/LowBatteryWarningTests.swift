// The low-battery warning on the Mac (NOTIFY-26, SET-DEV-28): what is kept per
// phone, the notification's words and answers, and the controller against a
// fake phone. The share log stands in for Notification Center.

import AppKit
import UserNotifications
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class LowBatteryWarningTests: XCTestCase {
    // MARK: - The store

    func testTheSwitchIsOnByDefaultAndPerPhone() {
        let store = LowBatteryStore(defaults: makeIsolatedDefaults("low-battery"))
        XCTAssertTrue(store.isOn(deviceId: "a"), "[SET-DEV-28] on by default")
        store.setOn(false, deviceId: "a")
        XCTAssertFalse(store.isOn(deviceId: "a"), "[SET-DEV-28]")
        XCTAssertTrue(store.isOn(deviceId: "b"), "[SET-DEV-28] per phone")
        store.setOn(true, deviceId: "a")
        XCTAssertTrue(store.isOn(deviceId: "a"), "[SET-DEV-28]")
    }

    func testTheWarningIsRememberedPerPhoneAcrossARelaunch() {
        let defaults = makeIsolatedDefaults("low-battery")
        let low = LowBatteryMachine.Event.reported(level: 15, charging: false, enabled: true)
        XCTAssertEqual(LowBatteryStore(defaults: defaults).apply(low, deviceId: "a"), [.warn(level: 15)],
                       "[NOTIFY-26]")
        // A new store on the same defaults is what a relaunch reads.
        let relaunched = LowBatteryStore(defaults: defaults)
        XCTAssertEqual(relaunched.apply(low, deviceId: "a"), [], "[NOTIFY-26] a relaunch does not repeat it")
        XCTAssertEqual(relaunched.apply(low, deviceId: "b"), [.warn(level: 15)], "[NOTIFY-26] per phone")
        XCTAssertEqual(relaunched.apply(low, deviceId: ""), [], "[NOTIFY-26] a phone with no id has no state")
    }

    func testForgettingThePhoneLeavesNothingStored() {
        let defaults = makeIsolatedDefaults("low-battery")
        let store = LowBatteryStore(defaults: defaults)
        _ = store.apply(.reported(level: 5, charging: false, enabled: true), deviceId: "a")
        store.setOn(false, deviceId: "a")
        XCTAssertEqual(store.forget(deviceId: "a"), [.withdraw], "[NOTIFY-26]")
        XCTAssertNil(defaults.object(forKey: LowBatteryStore.switchKey("a")), "[SET-DEV-28]")
        XCTAssertNil(defaults.object(forKey: LowBatteryStore.warnedKey("a")), "[NOTIFY-26]")
    }

    // MARK: - The notification

    func testTheNotificationsWordsAndAnswers() {
        XCTAssertEqual(LowBatteryNotice.title(phoneName: "Pixel 9", level: 15), "Pixel 9 is at 15 %", "[NOTIFY-26]")
        XCTAssertEqual(LowBatteryNotice.answer(to: UNNotificationDefaultActionIdentifier), .open, "[NOTIFY-26]")
        XCTAssertEqual(LowBatteryNotice.answer(to: LowBatteryNotice.ringAction), .ring, "[NOTIFY-26]")
        XCTAssertNil(LowBatteryNotice.answer(to: UNNotificationDismissActionIdentifier), "[NOTIFY-26]")
        XCTAssertNotEqual(LowBatteryNotice.requestId(phoneId: "a"), LowBatteryNotice.requestId(phoneId: "b"),
                          "[NOTIFY-26] one per phone")
    }

    // MARK: - The controller against a fake phone

    private var server: FakeServer?
    private var received: [JSONMessage] = []
    private var log = URL(fileURLWithPath: "/dev/null")

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private var lines: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Sends one `state` and waits until the controller took it.
    private func state(_ level: Int, charging: Bool = false, to controller: ConnectionController) {
        server?.accepted.first?.sendJSON(["t": "state", "locked": true, "battery": level, "charging": charging])
        XCTAssertTrue(spin { controller.status?.battery == level && controller.status?.charging == charging },
                      "the state never arrived")
    }

    private func online() throws -> ConnectionController {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("low-battery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        log = folder.appendingPathComponent("share.log")
        let profile = try makeIsolatedProfile(prefix: "unit-battery")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.notifyCenter.log = log
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        let server = try FakeServer(trustingClientPem: controller.identity.certPem)
        let brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] _, frame in
            guard frame.messageType == .json,
                  let message = JSONFrame.decode(payload: frame.payload) else { return }
            self?.received.append(message)
        }
        self.server = server
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.shutdown()
                server.stop()
            }
        }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")
        return controller
    }

    func testOneWarningPerDischargeAndTheChargerTakesItBack() throws {
        let controller = try online()
        state(16, to: controller)
        XCTAssertEqual(lines, [], "[NOTIFY-26]")
        state(15, to: controller)
        XCTAssertEqual(lines, ["battery warn phone=phone-1 level=15"], "[NOTIFY-26]")
        state(14, to: controller)
        XCTAssertEqual(lines.count, 1, "[NOTIFY-26] 14 does not warn again")
        state(14, charging: true, to: controller)
        XCTAssertEqual(lines, ["battery warn phone=phone-1 level=15", "battery clear phone=phone-1"], "[NOTIFY-26]")
    }

    func testTheSwitchDecidesAndTurningItOnJudgesTheConnectedPhone() throws {
        let controller = try online()
        let phone = try XCTUnwrap(controller.link.phone)
        controller.setLowBatteryWarning(false, for: phone)
        XCTAssertFalse(controller.lowBatteryWarningOn(deviceId: phone.id), "[SET-DEV-28]")
        state(12, to: controller)
        XCTAssertEqual(lines, [], "[SET-DEV-28] off warns about nothing")
        controller.setLowBatteryWarning(true, for: phone)
        XCTAssertEqual(lines, ["battery warn phone=phone-1 level=12"], "[SET-DEV-28]")
        controller.setLowBatteryWarning(false, for: phone)
        XCTAssertEqual(lines.last, "battery clear phone=phone-1", "[SET-DEV-28] off takes the warning back")
        controller.setLowBatteryWarning(true, for: phone)
        XCTAssertEqual(lines.count, 2, "[NOTIFY-26] still one warning for this discharge")
    }

    func testAPhoneThatIsAwayIsNotWarnedAbout() throws {
        let controller = try online()
        state(12, charging: true, to: controller)
        // Another phone's switch says nothing about the connected phone's level.
        controller.setLowBatteryWarning(true, for: PhoneRef(id: "phone-2", name: "Other", model: ""))
        XCTAssertEqual(lines, [], "[NOTIFY-26] never from a stored value")
    }

    func testAClickOpensTheMacWindowAndRingRingsThatPhoneOnly() throws {
        let controller = try online()
        var opened = 0
        controller.notifyCenter.openDeck = { opened += 1 }
        let answer = try XCTUnwrap(controller.notifyCenter.onLowBattery, "[NOTIFY-26] nobody hears the answer")

        answer(.open, "phone-1")
        XCTAssertEqual(opened, 1, "[NOTIFY-26] a click opens the Mac window")

        answer(.ring, "phone-2")
        XCTAssertEqual(opened, 2, "[NOTIFY-26] a phone that is away: the window opens and says so")
        XCTAssertEqual(controller.transientBanner?.text, "Connect a phone to ring it.", "[NOTIFY-26]")

        answer(.ring, "phone-1")
        XCTAssertTrue(spin { self.received.contains { $0.t == "phone.ring" } }, "[NOTIFY-26] Ring rings the phone")
        XCTAssertEqual(received.filter { $0.t == "phone.ring" }.count, 1, "[NOTIFY-26] never another phone instead")
        XCTAssertEqual(opened, 2, "[NOTIFY-26] a ring that works opens nothing")
    }
}
