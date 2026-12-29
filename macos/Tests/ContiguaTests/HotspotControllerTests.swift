// Personal Hotspot through the real controller, session and panel against a
// fake phone (docs/specs/controls.md CTRL-18…CTRL-25, panel.md PANEL-32,
// settings.md SET-DEV-32). A stand-in joins: no test touches this Mac's Wi-Fi.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class HotspotControllerTests: XCTestCase {
    private final class FakeJoiner: HotspotJoining, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [HotspotNetwork] = []
        let result: HotspotFailure?
        private var there: Bool

        init(_ result: HotspotFailure? = nil, there: Bool = false) {
            self.result = result
            self.there = there
        }

        func isOn(_ network: HotspotNetwork) -> Bool { lock.withLock { there } }

        func fallOff() { lock.withLock { there = false } }

        var networks: [HotspotNetwork] { lock.withLock { seen } }

        func join(_ network: HotspotNetwork) async -> HotspotFailure? {
            lock.withLock {
                seen.append(network)
                there = result == nil
            }
            return result
        }
    }

    private final class FakeLocation: HotspotLocating {
        var status: HotspotLocationStatus
        var answer: HotspotLocationStatus
        var requests = 0

        init(_ status: HotspotLocationStatus, answer: HotspotLocationStatus) {
            self.status = status
            self.answer = answer
        }

        func request() async -> HotspotLocationStatus {
            requests += 1
            await Task.yield()
            status = answer
            return answer
        }
    }

    private var server: FakeServer?
    private var received: [JSONMessage] = []

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 15) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func phone(_ json: [String: Any]) { server?.accepted.last?.sendJSON(json) }

    private func state(_ hotspot: String?, sharing share: String? = nil) {
        var message: [String: Any] = ["t": "state", "locked": true, "battery": 80, "charging": false]
        message["hotspot"] = hotspot
        message["hotspotShare"] = share
        if hotspot != nil { message["hotspotShares"] = ["wifi", "mobile"] }
        phone(message)
    }

    private var asks: [Bool?] { received.filter { $0.t == "phone.hotspot" }.map { $0.bool("on") } }

    private func online(joiner: FakeJoiner, allowed: Bool = true) throws -> ConnectionController {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-hotspot")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        XCTAssertTrue(controller.hotspotJoiner is StayingPutJoiner, "[CTRL-23] a test profile has no real joiner")
        controller.hotspotJoiner = joiner
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        let server = try FakeServer(trustingClientPem: controller.identity.certPem)
        let brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        brain.autoAllow = true
        server.brain = brain
        server.onFrame = { [weak self] connection, frame in
            guard frame.messageType == .json, let message = JSONFrame.decode(payload: frame.payload) else { return }
            // The phone takes its Mac back: a rejoin's welcome echoes the session (PATH-3).
            if message.t == "hello", let session = message.string("join") {
                connection.sendJSON(["t": "welcome", "session": session, "device": [
                    "id": "phone-1", "name": "Phone", "model": "Pixel", "sdk": 36,
                    "screen": ["w": 1080, "h": 2340, "dpi": 450], "locked": true]])
            }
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
        XCTAssertTrue(spin { controller.link.isOnline }, "not online")
        if allowed { controller.setHotspotAllowed(true, for: try XCTUnwrap(controller.link.phone?.id)) }
        state("off")
        XCTAssertTrue(spin { controller.status?.hotspot?.on == false }, "[CTRL-21] the state never arrived")
        return controller
    }

    private let join: [String: Any] = ["t": "hotspot.join", "ssid": "4d79", "passphrase": "correct horse"]

    func testTheMacAsksJoinsOnceAndFollowsThePhone() throws {
        let joiner = FakeJoiner()
        let controller = try online(joiner: joiner)
        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { self.asks == [true] }, "[CTRL-23] no phone.hotspot")
        XCTAssertEqual(received.last { $0.t == "phone.hotspot" }?.string("share"), "mobile", "[CTRL-26]")
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotTitle, "Turning on…", "[PANEL-32]")
        XCTAssertFalse(PhoneControlsState(controller: controller).hotspotOn, "[CTRL-21] no claim before the phone's")

        phone(join)
        XCTAssertTrue(spin { controller.hotspot.state == .returning }, "[CTRL-23] \(controller.hotspot.state)")
        XCTAssertEqual(joiner.networks.map(\.ssid), [Data("My".utf8)], "[CTRL-23]")
        XCTAssertEqual(joiner.networks.first?.passphrase, "correct horse", "[CTRL-23]")

        // The old connection never says it is dead: the Mac drops it by itself and
        // comes back on a new one.
        XCTAssertTrue(spin(until: { controller.link.isOnline && !controller.pathsDown
            && controller.hotspot.state == .idle }, timeout: 20), "[CTRL-24] \(controller.hotspot.state)")
        XCTAssertEqual(received.filter { $0.t == "hello" && $0.string("join") != nil }.count, 1, "[CTRL-32] a new path")
        state("on", sharing: "mobile")
        XCTAssertTrue(spin { PhoneControlsState(controller: controller).hotspotOn }, "[CTRL-21]")
        XCTAssertEqual(joiner.networks.count, 1, "[CTRL-23] one trip, one join")
        XCTAssertNil(controller.transientBanner, "[CTRL-25] a trip that worked says nothing")

        // On the hotspot, the other choice only changes what the phone shares.
        state("on", sharing: "mobile")
        XCTAssertTrue(spin { PhoneControlsState(controller: controller).hotspotTitle == "On, sharing mobile data" },
                      "[PANEL-32]")
        controller.pickHotspot(.wifi)
        XCTAssertTrue(spin { self.received.last { $0.t == "phone.hotspot" }?.string("share") == "wifi" }, "[CTRL-26]")
        phone(join)
        state("on", sharing: "wifi")
        XCTAssertTrue(spin { PhoneControlsState(controller: controller).hotspotTitle == "On, sharing Wi-Fi" },
                      "[CTRL-26]")
        XCTAssertEqual(joiner.networks.count, 1, "[CTRL-26] the Mac joined again")
    }

    /// The person turned it on and joined it by hand: a pick joins nothing again.
    func testAMacAlreadyOnTheHotspotIsLeftWhereItIs() throws {
        let joiner = FakeJoiner(there: true)
        let controller = try online(joiner: joiner)
        state("on", sharing: "wifi")
        XCTAssertTrue(spin { PhoneControlsState(controller: controller).hotspotTitle == "On, sharing Wi-Fi" }, "[CTRL-21]")
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotMenu.map(\.checked), [true, false, false],
                       "[PANEL-32]")
        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { self.asks == [true] }, "[CTRL-26]")
        phone(join)
        XCTAssertTrue(spin { controller.hotspot.state == .settling }, "[CTRL-23]")
        XCTAssertTrue(joiner.networks.isEmpty, "[CTRL-23]")
        XCTAssertTrue(controller.link.isOnline, "[CTRL-23] and the connection is kept")

        joiner.fallOff()
        XCTAssertTrue(spin { joiner.networks.count == 1 }, "[CTRL-34] back on it by itself")
        XCTAssertTrue(spin(until: { controller.hotspot.state == .idle }, timeout: 20), "[CTRL-34]")
        XCTAssertNil(controller.transientBanner, "[CTRL-34]")
    }

    func testOffWithoutTheSwitchAndOnAPhoneThatCannot() throws {
        let joiner = FakeJoiner()
        let controller = try online(joiner: joiner, allowed: false)
        var panel = PhoneControlsState(controller: controller)
        XCTAssertTrue(PhonePanelItem.hotspot.isEnabled(in: panel), "[PANEL-32] it says where the switch is")
        XCTAssertEqual(panel.hotspotMenu.map(\.pick), [.settings], "[PANEL-32]")
        controller.pickHotspot(.mobile)
        // A network nobody asked for is never joined.
        phone(join)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(asks, [], "[SET-DEV-32] nothing is sent while the switch is off")
        controller.pickHotspot(.settings)
        XCTAssertEqual(controller.settingsRevealRequest?.selection, try .phone(XCTUnwrap(controller.link.phone?.id)), "[PANEL-32]")
        XCTAssertTrue(joiner.networks.isEmpty, "[CTRL-23] an unasked network was joined")

        controller.setHotspotAllowed(true, for: try XCTUnwrap(controller.link.phone?.id))
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotMenu.map(\.pick), [.wifi, .mobile], "[PANEL-32]")
        state(nil)
        XCTAssertTrue(spin { controller.status?.hotspot == nil })
        panel = PhoneControlsState(controller: controller)
        XCTAssertEqual(PhonePanelItem.hotspot.reason(in: panel), "This phone can't share its connection.", "[CTRL-18]")
        controller.pickHotspot(.mobile)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(asks, [], "[CTRL-18]")
    }

    func testTheSwitchGoesOnOnlyOnceMacOSAllowsTheJoin() throws {
        let controller = try online(joiner: FakeJoiner(), allowed: false)
        XCTAssertTrue(controller.hotspotLocation is NoHotspotLocationNeeded, "[CTRL-31] a test profile never prompts")
        let id = try XCTUnwrap(controller.link.phone?.id)
        let refuses = FakeLocation(.notAsked, answer: .denied)
        controller.hotspotLocation = refuses
        controller.setHotspotAllowed(true, for: id)
        XCTAssertFalse(controller.hotspotAllowed(deviceId: id), "[CTRL-31] not before the answer")
        XCTAssertTrue(spin { controller.hotspotLocationDenied }, "[CTRL-31]")
        XCTAssertFalse(controller.hotspotAllowed(deviceId: id), "[CTRL-31] the switch stays off")

        controller.hotspotLocation = FakeLocation(.notAsked, answer: .allowed)
        controller.setHotspotAllowed(true, for: id)
        XCTAssertTrue(spin { controller.hotspotAllowed(deviceId: id) }, "[CTRL-31]")
        XCTAssertFalse(controller.hotspotLocationDenied, "[CTRL-31]")

        // Switched off again while the prompt is still up.
        controller.setHotspotAllowed(false, for: id)
        controller.hotspotLocation = FakeLocation(.notAsked, answer: .allowed)
        controller.setHotspotAllowed(true, for: id)
        controller.setHotspotAllowed(false, for: id)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(controller.hotspotAllowed(deviceId: id), "[CTRL-31] the last flip wins")
    }

    func testAPickWithTheAccessTakenAwayAsksThePhoneForNothing() throws {
        let controller = try online(joiner: FakeJoiner())
        controller.hotspotLocation = FakeLocation(.denied, answer: .denied)
        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { controller.transientBanner?.text == HotspotFailure.noLocation.line }, "[CTRL-31]")
        XCTAssertEqual(asks, [], "[CTRL-31] the phone's Wi-Fi stays as it is")

        // Just after launch macOS still says "not asked" for an app it allowed.
        controller.hotspotLocation = FakeLocation(.notAsked, answer: .allowed)
        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { self.asks == [true] }, "[CTRL-31]")
    }

    func testOnlyAPathWhoseOwnAddressIsGoneIsDropped() throws {
        XCTAssertTrue(LocalAddresses.current().contains("127.0.0.1"), "[CTRL-32]")
        let controller = try online(joiner: FakeJoiner())
        controller.macNetworkChanged(to: LocalAddresses.current())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(received.filter { $0.string("join") != nil }.count, 0, "[CTRL-32] the address is still here")
        XCTAssertNil(controller.hotspotMonitor)
        state("on")
        XCTAssertTrue(spin { controller.hotspotMonitor != nil }, "[CTRL-32] on before the app was opened")
        state("off")
        controller.macNetworkChanged(to: [])
        XCTAssertTrue(spin(until: { self.received.contains { $0.string("join") != nil } }, timeout: 20), "[CTRL-32]")
        XCTAssertTrue(spin(until: { !controller.pathsDown }, timeout: 20), "[CTRL-32] and the Mac is back")
        XCTAssertNotNil(controller.hotspotMonitor, "[CTRL-32] the Mac can move again before it settles")
    }

    func testARefusalAndAFailedJoinSayWhy() throws {
        let controller = try online(joiner: FakeJoiner(.wifiOff))
        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { self.asks.count == 1 })
        phone(["t": "error", "code": "hotspot_failed", "message": "no", "stream": 0])
        XCTAssertTrue(spin { controller.transientBanner?.text == HotspotFailure.refused.line }, "[CTRL-25]")
        XCTAssertEqual(PhoneControlsState(controller: controller).notice?.text, HotspotFailure.refused.line,
                       "[CTRL-25] the card says it too")
        XCTAssertEqual(controller.hotspot.state, .idle, "[CTRL-25]")

        controller.pickHotspot(.mobile)
        XCTAssertNil(PhoneControlsState(controller: controller).notice, "[CTRL-25] a new try clears it")
        XCTAssertTrue(spin { self.asks.count == 2 })
        phone(["t": "error", "code": "hotspot_no_internet", "message": "no", "stream": 0])
        XCTAssertTrue(spin { controller.transientBanner?.text == HotspotFailure.noInternet.line }, "[CTRL-30]")
        XCTAssertEqual(controller.hotspot.state, .idle, "[CTRL-30]")

        controller.pickHotspot(.mobile)
        XCTAssertTrue(spin { self.asks.count == 3 })
        phone(join)
        XCTAssertTrue(spin { controller.transientBanner?.text == HotspotFailure.wifiOff.line }, "[CTRL-25]")
        XCTAssertEqual(controller.hotspot.state, .idle, "[CTRL-25]")
    }

    func testTurningItOffFollowsThePhonesReport() throws {
        let controller = try online(joiner: FakeJoiner())
        state("on")
        XCTAssertTrue(spin { controller.status?.hotspot?.on == true })
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotTitle, "On", "[PANEL-32]")
        controller.pickHotspot(.off)
        XCTAssertTrue(spin { self.asks == [false] }, "[CTRL-24]")
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotTitle, "Turning off…", "[PANEL-32]")
        state("off")
        XCTAssertTrue(spin { controller.hotspot.state == .idle }, "[CTRL-24]")
        XCTAssertEqual(PhoneControlsState(controller: controller).hotspotTitle, "Off", "[PANEL-32]")
    }

    func testTheSettingIsOffByDefaultPerPhoneAndLeavesNothingWhenOff() throws {
        let defaults = makeIsolatedDefaults("hotspot")
        XCTAssertFalse(HotspotSetting.read(from: defaults, deviceId: "a"), "[SET-DEV-32]")
        HotspotSetting.write(true, for: "a", to: defaults)
        XCTAssertTrue(HotspotSetting.read(from: defaults, deviceId: "a"), "[SET-DEV-32]")
        XCTAssertFalse(HotspotSetting.read(from: defaults, deviceId: "b"), "[SET-DEV-32] per phone")
        HotspotSetting.write(false, for: "a", to: defaults)
        XCTAssertNil(defaults.object(forKey: HotspotSetting.key("a")), "[SET-DEV-32]")
        XCTAssertFalse(HotspotSetting.read(from: defaults, deviceId: ""), "[SET-DEV-32]")
    }

    /// On only from the phone's report; the trip's step is the word and the value.
    func testTheControlFollowsThePhoneAndNamesTheStep() {
        var state = PhoneControlsState()
        state.connection = .online
        state.hotspot = HotspotStatus(on: true, share: .mobile)
        state.hotspotAllowed = true
        XCTAssertTrue(PhonePanelItem.hotspot.isOn(in: state), "[PANEL-32]")
        XCTAssertEqual(PhonePanelItem.hotspot.help(in: state), "Personal Hotspot — On, sharing mobile data", "[PANEL-32]")
        state.hotspot = HotspotStatus(on: false)
        state.hotspotProgress = "Joining…"
        XCTAssertFalse(PhonePanelItem.hotspot.isOn(in: state), "[CTRL-21]")
        XCTAssertEqual(PhonePanelItem.hotspot.value(in: state), "Joining…", "[CTRL-24]")
    }
}
