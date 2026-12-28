// The Mac's Personal Hotspot trip (docs/specs/controls.md CTRL-23…CTRL-25):
// every state against every event, the network's parsing and its silence.

import XCTest
@testable import ContiguaCore

final class HotspotMachineTests: XCTestCase {
    private typealias Machine = HotspotMachine

    /// Drive a fresh machine to a state the way a person's click gets there.
    private func machine(in state: Machine.State) -> Machine {
        var machine = Machine()
        let path: [Machine.Event]
        switch state {
        case .idle: path = []
        case .asking: path = [.turnOn(.mobile)]
        case .joining: path = [.turnOn(.mobile), .network]
        case .returning: path = [.turnOn(.mobile), .network, .joined]
        case .stopping: path = [.turnOff]
        }
        for event in path { _ = machine.handle(event) }
        XCTAssertEqual(machine.state, state)
        return machine
    }

    /// The live timer's token: every entered state arms exactly one.
    private func liveToken(_ state: Machine.State) -> Int {
        [.idle: 0, .asking: 1, .joining: 2, .returning: 3, .stopping: 1][state]!
    }

    private func check(_ from: Machine.State, _ event: Machine.Event, _ to: Machine.State,
                       _ expected: [Machine.Action] = [], line: UInt = #line) {
        var machine = machine(in: from)
        XCTAssertEqual(machine.handle(event), expected, "[CTRL-24] \(from) \(event)", line: line)
        XCTAssertEqual(machine.state, to, "[CTRL-24] \(from) \(event)", line: line)
    }

    func testTheWholeTrip() {
        var machine = Machine()
        XCTAssertNil(machine.progress)
        XCTAssertEqual(machine.handle(.turnOn(.mobile)), [.askOn(.mobile), .arm(token: 1, seconds: 30)], "[CTRL-23]")
        XCTAssertEqual(machine.progress, "Turning on…")
        XCTAssertEqual(machine.handle(.network), [.join, .arm(token: 2, seconds: 60)], "[CTRL-23]")
        XCTAssertEqual(machine.progress, "Joining…")
        XCTAssertEqual(machine.handle(.offline), [], "[CTRL-24] the phone leaving the Wi-Fi is expected")
        XCTAssertEqual(machine.handle(.joined),
                       [.dropNetwork, .redial, .arm(token: 3, seconds: 60)], "[CTRL-23]")
        XCTAssertEqual(machine.progress, "Finding phone…")
        XCTAssertEqual(machine.handle(.online), [], "[CTRL-24]")
        XCTAssertFalse(machine.isBusy)
    }

    func testTurnOn() {
        check(.idle, .turnOn(.mobile), .asking, [.askOn(.mobile), .arm(token: 1, seconds: 30)])
        check(.stopping, .turnOn(.mobile), .asking, [.askOn(.mobile), .arm(token: 2, seconds: 30)])
        for state in [Machine.State.asking, .joining, .returning] { check(state, .turnOn(.mobile), state) }
    }

    /// A request the phone has not answered can still be on its way: the phone
    /// must not act on it once this Mac has given up.
    func testAnUnansweredRequestIsTakenBack() {
        check(.asking, .timeout(token: 1), .idle, [.takeBack, .show(.noAnswer)])
    }

    func testAChangeOfShareWhileJoinedOnlyAsksThePhone() {
        var machine = machine(in: .returning)
        _ = machine.handle(.online)
        XCTAssertTrue(machine.joined, "[CTRL-26]")
        XCTAssertEqual(machine.handle(.turnOn(.wifi)), [.askOn(.wifi)], "[CTRL-26] nothing to join again")
        XCTAssertEqual(machine.state, .idle, "[CTRL-26]")
        XCTAssertEqual(machine.handle(.network), [.dropNetwork], "[CTRL-22] the answer's password is not kept")
        _ = machine.handle(.phoneReportedOff)
        XCTAssertEqual(machine.handle(.turnOn(.wifi)), [.askOn(.wifi), .arm(token: 5, seconds: 30)], "[CTRL-26]")

        var dropped = self.machine(in: .returning)
        _ = dropped.handle(.online)
        _ = dropped.handle(.offline)
        XCTAssertFalse(dropped.joined, "[CTRL-26] a later drop may have moved the Mac")

        var failed = self.machine(in: .returning)
        _ = failed.handle(.timeout(token: 3))
        XCTAssertFalse(failed.joined, "[CTRL-26] a phone that never came back is a trip to make again")
    }

    func testTheMenuIsTheSameWhoeverTurnedItOn() {
        func rows(_ status: HotspotStatus, busy: Bool = false) -> [HotspotMenuRow] {
            HotspotMenuRow.rows(status, busy: busy)
        }
        let off = rows(HotspotStatus(on: false))
        XCTAssertEqual(off.map(\.title), ["Share Wi-Fi", "Share Mobile Data"], "[PANEL-32]")
        XCTAssertFalse(off.contains(where: \.checked), "[PANEL-32]")
        XCTAssertTrue(off.allSatisfy(\.enabled), "[PANEL-32]")
        let mobile = rows(HotspotStatus(on: true, share: .mobile))
        XCTAssertEqual(mobile.map(\.title), ["Share Wi-Fi", "Share Mobile Data", "Turn Off"], "[PANEL-32]")
        XCTAssertEqual(mobile.map(\.checked), [false, true, false], "[PANEL-32]")
        XCTAssertEqual(rows(HotspotStatus(on: false), busy: true).map(\.pick), [.wifi, .mobile, .off], "[CTRL-24]")
        XCTAssertEqual(HotspotMenuRow.rows(HotspotStatus(on: true), busy: false, allowed: false).map(\.pick), [.settings],
                       "[PANEL-32] the switch is off")
        let none = rows(HotspotStatus(on: false, shares: []))
        XCTAssertEqual(none.map(\.enabled), [false, false], "[CTRL-26]")
        XCTAssertEqual(none.map(\.reason), ["This phone can't share a Wi-Fi now.",
                                            "This phone can't share mobile data now."], "[CTRL-26]")
        for (issue, line) in [(HotspotMobileIssue.noSIM, "This phone has no SIM ready."),
                              (.off, "Mobile data is off on your phone."), (.noSignal, "Your phone has no signal.")] {
            let row = rows(HotspotStatus(on: false, shares: [.wifi], mobileIssue: issue))[1]
            XCTAssertFalse(row.enabled, "[CTRL-29]")
            XCTAssertEqual(row.reason, line, "[CTRL-29]")
        }
    }

    func testAMacAlreadyOnTheHotspotHasNothingToJoin() {
        var machine = machine(in: .joining)
        XCTAssertEqual(machine.handle(.alreadyJoined), [.dropNetwork], "[CTRL-23] no redial: the connection is good")
        XCTAssertEqual(machine.state, .idle, "[CTRL-23]")
        XCTAssertTrue(machine.joined, "[CTRL-26]")
        for state in Machine.State.allCases where state != .joining { check(state, .alreadyJoined, state) }
    }

    func testThePhonesReport() {
        XCTAssertNil(HotspotStatus(on: nil, share: nil, shares: []), "[CTRL-18]")
        XCTAssertEqual(HotspotStatus(on: "on", share: "mobile", shares: ["mobile", "satellite"]),
                       HotspotStatus(on: true, share: .mobile, shares: [.mobile]), "[CTRL-21]")
        XCTAssertEqual(HotspotStatus(on: "off", share: nil, shares: ["wifi"], mobile: "no_signal")?.mobileIssue, .noSignal,
                       "[CTRL-29]")
        XCTAssertEqual(HotspotStatus(on: true, share: .wifi).title, "On, sharing Wi-Fi", "[PANEL-32]")
    }

    func testTurnOffFromEveryState() {
        check(.idle, .turnOff, .stopping, [.askOff, .arm(token: 1, seconds: 30)])
        check(.asking, .turnOff, .stopping, [.askOff, .arm(token: 2, seconds: 30)])
        check(.joining, .turnOff, .stopping, [.dropNetwork, .askOff, .arm(token: 3, seconds: 30)])
        check(.returning, .turnOff, .stopping, [.askOff, .arm(token: 4, seconds: 30)])
        check(.stopping, .turnOff, .stopping)
    }

    func testANetworkNobodyAskedForIsDroppedNotJoined() {
        check(.joining, .network, .joining)
        for state in [Machine.State.idle, .returning, .stopping] {
            check(state, .network, state, [.dropNetwork])
        }
    }

    func testTheJoinsResult() {
        // The old connection can look alive for most of a minute, so nobody asks it.
        check(.joining, .joined, .returning, [.dropNetwork, .redial, .arm(token: 3, seconds: 60)])
        check(.joining, .joinFailed(.wifiOff), .idle, [.dropNetwork, .show(.wifiOff)])
        for state in Machine.State.allCases where state != .joining {
            check(state, .joined, state)
            check(state, .joinFailed(.joinFailed), state)
        }
    }

    func testThePhonesAnswers() {
        for failure in [HotspotFailure.refused, .noInternet] {
            check(.asking, .phoneRefused(failure), .idle, [.show(failure)])
            check(.joining, .phoneRefused(failure), .idle, [.dropNetwork, .show(failure)])
            for state in [Machine.State.idle, .returning, .stopping] {
                check(state, .phoneRefused(failure), state)
            }
        }
        var joined = machine(in: .returning)
        _ = joined.handle(.online)
        XCTAssertEqual(joined.handle(.phoneRefused(.noInternet)), [.show(.noInternet)],
                       "[CTRL-30] a refused change of share says why")
        XCTAssertTrue(joined.joined, "[CTRL-30] and the Mac is still on the hotspot")
        check(.stopping, .phoneReportedOff, .idle)
        for state in Machine.State.allCases where state != .stopping { check(state, .phoneReportedOff, state) }
    }

    func testTheLink() {
        for state in Machine.State.allCases { check(state, .offline, state) }
        check(.returning, .online, .idle)
        check(.stopping, .online, .idle)
        for state in [Machine.State.idle, .asking, .joining] { check(state, .online, state) }
    }

    func testEveryTimeoutEndsTheTripAndAStaleOneIsIgnored() {
        let ends: [Machine.State: [Machine.Action]] = [
            .idle: [], .asking: [.takeBack, .show(.noAnswer)], .joining: [.dropNetwork, .show(.notFound)],
            .returning: [.show(.phoneNotBack)], .stopping: [],
        ]
        for state in Machine.State.allCases {
            check(state, .timeout(token: liveToken(state)), .idle, ends[state]!)
            check(state, .timeout(token: 99), state)
        }
    }

    func testCancelForgetsTheNetworkFromEveryState() {
        check(.idle, .cancel, .idle)
        for state in Machine.State.allCases where state != .idle { check(state, .cancel, .idle, [.dropNetwork]) }
    }

    func testTheNetworkIsRawBytesAndRefusesGarbage() {
        XCTAssertEqual(HotspotNetwork(ssidHex: "4d79C3a9", passphrase: "p")?.ssid, Data([0x4d, 0x79, 0xc3, 0xa9]))
        XCTAssertNil(HotspotNetwork(ssidHex: "00ff", passphrase: nil)?.passphrase)
        for bad in [nil, "", "abc", "zz", "+1", String(repeating: "61", count: 33)] {
            XCTAssertNil(HotspotNetwork(ssidHex: bad, passphrase: nil), "[CTRL-23] \(bad ?? "nil")")
        }
    }

    func testTheNetworkNeverPrintsItself() throws {
        let network = try XCTUnwrap(HotspotNetwork(ssidHex: "6d79", passphrase: "secret-words"))
        var dumped = ""
        dump(network, to: &dumped)
        for text in ["\(network)", String(reflecting: network), dumped, "\([network])"] {
            XCTAssertFalse(text.contains("secret") || text.contains("6d79"), "[CTRL-22]")
        }
    }

    func testEveryFailureHasItsOwnLine() {
        XCTAssertEqual(Set(HotspotFailure.allCases.map(\.line)).count, HotspotFailure.allCases.count, "[CTRL-25]")
    }
}
