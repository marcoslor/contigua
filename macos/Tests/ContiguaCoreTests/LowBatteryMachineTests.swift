// The low-battery warning's machine (LowBattery.swift): every state × event
// transition, the two thresholds, and the levels that are no level [NOTIFY-26].

import XCTest
@testable import ContiguaCore

final class LowBatteryMachineTests: XCTestCase {
    private typealias Machine = LowBatteryMachine

    private func check(_ state: Machine.State, _ event: Machine.Event,
                       _ next: Machine.State, _ actions: [Machine.Action],
                       line: UInt = #line) {
        let result = Machine.handle(state, event)
        XCTAssertEqual(result.state, next, "[NOTIFY-26] \(state) \(event)", line: line)
        XCTAssertEqual(result.actions, actions, "[NOTIFY-26] \(state) \(event)", line: line)
    }

    private func report(_ level: Int, charging: Bool = false, enabled: Bool = true) -> Machine.Event {
        .reported(level: level, charging: charging, enabled: enabled)
    }

    /// [NOTIFY-26] Armed: 15 % and under warns with the level it was seen at.
    func testArmedWarnsAtFifteenAndUnder() {
        check(.armed, report(16), .armed, [])
        check(.armed, report(15), .warned, [.warn(level: 15)])
        check(.armed, report(9), .warned, [.warn(level: 9)])
        check(.armed, report(1), .warned, [.warn(level: 1)])
        check(.armed, report(100), .armed, [])
    }

    /// [NOTIFY-26] A charging phone, a phone whose switch is off and a phone
    /// with no battery reading yet (0) are never warned about, and stay armed.
    func testArmedStaysArmedWithoutAWarningToGive() {
        check(.armed, report(10, charging: true), .armed, [])
        check(.armed, report(10, enabled: false), .armed, [])
        check(.armed, report(0), .armed, [])
        check(.armed, report(-1), .armed, [])
    }

    /// [NOTIFY-26] Warned: nothing up to 25 % says it again or takes it back.
    func testWarnedIsQuietUntilItPassesTwentyFive() {
        for level in [0, 1, 14, 15, 16, 25] { check(.warned, report(level), .warned, []) }
        check(.warned, report(14, enabled: false), .warned, [])
        check(.warned, report(26), .armed, [.withdraw])
    }

    /// [NOTIFY-26] The charger takes the warning back at any level.
    func testChargingWithdrawsAndArms() {
        for level in [0, 5, 15, 80] { check(.warned, report(level, charging: true), .armed, [.withdraw]) }
        check(.warned, report(5, charging: true, enabled: false), .armed, [.withdraw])
    }

    /// [NOTIFY-26] [SET-DEV-28] The switch takes a warning back and does not
    /// buy a second one for the same discharge.
    func testTheSwitchWithdrawsWithoutArming() {
        check(.warned, .switchedOff, .warned, [.withdraw])
        check(.armed, .switchedOff, .armed, [])
    }

    /// [NOTIFY-26] A forgotten phone leaves nothing behind.
    func testForgettingThePhoneWithdrawsAndArms() {
        check(.warned, .forgotten, .armed, [.withdraw])
        check(.armed, .forgotten, .armed, [])
    }
}
