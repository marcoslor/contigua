import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

/// [NOTIFY-1] [NOTIFY-27] [SET-DEV-09] the sharing switch against a fake phone
/// that owns it: what the Mac shows, what it sends, and what it never sends.
@MainActor
final class NotifySharingTests: XCTestCase {
    private var server: FakeServer?
    private var received: [JSONMessage] = []
    private let id = "phone-1"

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

    private func phone(_ json: [String: Any]) { server?.accepted.first?.sendJSON(json) }

    private var shares: [JSONMessage] { received.filter { $0.t == "notify.share" } }

    /// An online controller; the connection pairs, as a first one does.
    private func online() throws -> ConnectionController {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-sharing")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        let server = try FakeServer(trustingClientPem: controller.identity.certPem)
        let brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: id)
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

    func testTheSwitchShowsThePhonesWordAndAFlipAsksThePhone() throws {
        let controller = try online()
        XCTAssertFalse(controller.notificationsEnabled(deviceId: id), "[NOTIFY-1] off until the phone says otherwise")

        // The phone's own flip moves the Mac's switch and is never echoed.
        phone(["t": "notify.state", "on": true])
        XCTAssertTrue(spin { controller.notificationsEnabled(deviceId: id) }, "[NOTIFY-1] notify.state was not taken")
        settle()
        XCTAssertTrue(shares.isEmpty, "[NOTIFY-1] the phone's value is never sent back")

        // A flip here asks the phone; the switch waits for its answer.
        XCTAssertTrue(controller.canSetNotifySharing(deviceId: id), "[SET-DEV-09]")
        controller.notifySettingChanged(deviceId: id, on: false)
        XCTAssertTrue(spin { self.shares.count == 1 }, "[NOTIFY-1] no notify.share")
        XCTAssertEqual(shares.last?.bool("on"), false, "[NOTIFY-1]")
        XCTAssertNil(shares.last?.bool("ifUnset"), "[NOTIFY-27] a person's flip is not a hand-over")
        XCTAssertTrue(controller.notificationsEnabled(deviceId: id), "[SET-DEV-09] no claim before the phone answers")
        phone(["t": "notify.state", "on": false])
        XCTAssertTrue(spin { !controller.notificationsEnabled(deviceId: id) }, "[NOTIFY-1]")

        // Another phone's switch cannot be flipped: it is not the one connected.
        XCTAssertFalse(controller.canSetNotifySharing(deviceId: "other-phone"), "[SET-DEV-09]")
        controller.notifySettingChanged(deviceId: "other-phone", on: true)
        settle()
        XCTAssertEqual(shares.count, 1, "[SET-DEV-09]")
        XCTAssertFalse(controller.notificationsEnabled(deviceId: "other-phone"), "[SET-DEV-09]")
    }

    func testNoAccessIsASwitchThatIsOn() throws {
        let controller = try online()
        phone(["t": "notify.state", "on": false, "reason": "no_access"])
        XCTAssertTrue(spin { controller.notifyAccessMissing(deviceId: id) }, "[SET-DEV-09]")
        XCTAssertTrue(controller.notificationsEnabled(deviceId: id), "[SET-DEV-09] on, and the phone cannot read them")
        phone(["t": "notify.state", "on": false])
        XCTAssertTrue(spin { !controller.notificationsEnabled(deviceId: id) }, "[SET-DEV-09]")
        XCTAssertFalse(controller.notifyAccessMissing(deviceId: id), "[SET-DEV-09] off needs no access")
    }

    func testAnUnsetPhoneIsHandedTheOldChoiceOnce() throws {
        let controller = try online()
        let defaults = controller.profile.defaults
        // Stored by a version whose switch was the Mac's own.
        defaults.set(true, forKey: "notify.\(id)")
        XCTAssertTrue(controller.notificationsEnabled(deviceId: id), "[NOTIFY-27]")

        phone(["t": "notify.state", "on": false, "unset": true])
        XCTAssertTrue(spin { self.shares.count == 1 }, "[NOTIFY-27] the old choice was not handed over")
        XCTAssertEqual(shares.last?.bool("on"), true, "[NOTIFY-27]")
        XCTAssertEqual(shares.last?.bool("ifUnset"), true, "[NOTIFY-27] it counts only if nobody chose on the phone")

        phone(["t": "notify.state", "on": true])
        XCTAssertTrue(spin { defaults.object(forKey: "notify.\(id)") == nil }, "[NOTIFY-27] the old choice is gone")
        phone(["t": "notify.state", "on": false])
        XCTAssertTrue(spin { !controller.notificationsEnabled(deviceId: id) }, "[NOTIFY-27]")
        phone(["t": "notify.state", "on": false, "unset": true])
        settle()
        XCTAssertEqual(shares.count, 1, "[NOTIFY-27] never handed over again")
    }

    func testANewlyPairedPhoneIsHandedNothing() throws {
        let controller = try online()
        phone(["t": "notify.state", "on": false, "unset": true])
        settle()
        XCTAssertTrue(shares.isEmpty, "[NOTIFY-27] a newly paired Mac turned sharing on")
        XCTAssertFalse(controller.notificationsEnabled(deviceId: id), "[NOTIFY-27]")
    }
}
