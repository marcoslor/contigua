// The join itself, against a scripted radio (docs/specs/controls.md CTRL-23,
// CTRL-28): no test touches this Mac's Wi-Fi.

import XCTest
@testable import Contigua
@testable import ContiguaCore

final class HotspotJoinerTests: XCTestCase {
    /// The phone is on channel 6 and shows up at scan `phoneFrom`; every other
    /// channel is a router with the same name that refuses the phone's password.
    private final class ScriptedRadio: WiFiRadio, @unchecked Sendable {
        private let lock = NSLock()
        private var scans = 0
        private var tried: [Int] = []
        let routers: [WiFiCandidate]
        let phoneFrom: Int
        let phoneTakes: Bool

        init(routers: [WiFiCandidate], phoneFrom: Int = 0, phoneTakes: Bool = true) {
            self.routers = routers
            self.phoneFrom = phoneFrom
            self.phoneTakes = phoneTakes
        }

        var channels: [Int] { lock.withLock { tried } }
        var current: Data?

        func visible(_ ssid: Data) -> [WiFiCandidate]? {
            lock.withLock {
                defer { scans += 1 }
                return routers + (scans >= phoneFrom ? [WiFiCandidate(channel: 6, rssi: -60, isOpen: false)] : [])
            }
        }

        func join(_ candidate: WiFiCandidate, passphrase: String?) -> Bool {
            lock.withLock { tried.append(candidate.channel) }
            return candidate.isOpen || (candidate.channel == 6 && phoneTakes)
        }
    }

    private let router = WiFiCandidate(channel: 1, rssi: -30, isOpen: false)

    private func network(_ passphrase: String? = "test-only-passphrase") throws -> HotspotNetwork {
        try XCTUnwrap(HotspotNetwork(ssidHex: "436166c3a9", passphrase: passphrase))
    }

    private func joiner(_ radio: WiFiRadio, grace: Duration = .seconds(5)) -> WiFiHotspotJoiner {
        WiFiHotspotJoiner(radio: radio, pause: .milliseconds(1), grace: grace, headStart: .zero)
    }

    func testTheMacIsOnTheHotspotByItsName() throws {
        let radio = ScriptedRadio(routers: [])
        XCTAssertFalse(joiner(radio).isOn(try network()), "[CTRL-23]")
        radio.current = try network().ssid
        XCTAssertTrue(joiner(radio).isOn(try network()), "[CTRL-23]")
        radio.current = Data("other".utf8)
        XCTAssertFalse(joiner(radio).isOn(try network()), "[CTRL-23]")
        XCTAssertTrue(radio.channels.isEmpty, "[CTRL-23] looking joins nothing")
    }

    func testTheFirstScanWaitsForThePhonesNetwork() async throws {
        // macOS allows one real scan in about 10 s: one sent too early costs the next.
        let clock = ContinuousClock()
        let start = clock.now
        let joiner = WiFiHotspotJoiner(radio: ScriptedRadio(routers: []), pause: .milliseconds(1),
                                       headStart: .milliseconds(150))
        let failure = await joiner.join(try network())
        XCTAssertNil(failure)
        XCTAssertGreaterThanOrEqual(clock.now - start, .milliseconds(150), "[CTRL-23]")
        XCTAssertEqual(WiFiHotspotJoiner().headStart, .seconds(3), "[CTRL-23]")
    }

    func testAStrongerRouterWithTheSameNameDoesNotHideThePhone() async throws {
        let radio = ScriptedRadio(routers: [router])
        let failure = await joiner(radio).join(try network())
        XCTAssertNil(failure, "[CTRL-28]")
        XCTAssertEqual(radio.channels, [1, 6], "[CTRL-28] the one that refused waits its turn")
    }

    func testARouterThatRefusesBeforeThePhoneIsUpIsNotTheEnd() async throws {
        let radio = ScriptedRadio(routers: [router], phoneFrom: 6)
        let failure = await joiner(radio).join(try network())
        XCTAssertNil(failure, "[CTRL-28]")
        XCTAssertEqual(radio.channels.last, 6)
    }

    func testAnOpenNetworkIsNeverTakenForAHotspotWithAPassword() async throws {
        let radio = ScriptedRadio(routers: [WiFiCandidate(channel: 1, rssi: -30, isOpen: true)], phoneFrom: 2)
        let failure = await joiner(radio).join(try network())
        XCTAssertNil(failure)
        XCTAssertEqual(radio.channels, [6], "[CTRL-28]")
    }

    func testANetworkWithNoNameIsNeverTried() async throws {
        let radio = ScriptedRadio(routers: [WiFiCandidate(channel: 1, rssi: -30, isOpen: false, isNamed: false)])
        let failure = await joiner(radio).join(try network())
        XCTAssertEqual(failure, .noLocation, "[CTRL-31]")
        XCTAssertEqual(radio.channels, [], "[CTRL-31] a try drops the Mac's Wi-Fi")
    }

    func testARefusalThatLastsPastTheGraceIsAFailedJoin() async throws {
        let radio = ScriptedRadio(routers: [], phoneTakes: false)
        let failure = await joiner(radio, grace: .milliseconds(20)).join(try network())
        XCTAssertEqual(failure, .joinFailed, "[CTRL-25]")
        XCTAssertGreaterThanOrEqual(radio.channels.count, 3)
    }
}
