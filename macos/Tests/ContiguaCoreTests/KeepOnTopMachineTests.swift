// Window ▸ Keep on Top's level machine (KeepOnTop.swift): every phase × event
// transition, the float hook, and full screen clearing and restoring the level
// [WIN-81].

import XCTest
@testable import ContiguaCore

final class KeepOnTopMachineTests: XCTestCase {
    private typealias Machine = KeepOnTopMachine

    /// A machine in `phase` with `keepOnTop`, its level settled.
    private func settled(keepOnTop: Bool = false, forced: Bool = false,
                         phase: Machine.Phase = .windowed) -> Machine {
        var machine = Machine(forced: forced)
        _ = machine.handle(.opened(keepOnTop: keepOnTop))
        if phase == .fullScreen { _ = machine.handle(.willEnterFullScreen) }
        XCTAssertEqual(machine.phase, phase)
        return machine
    }

    // MARK: Opening

    /// [WIN-81] A window with nothing stored opens at the normal level and
    /// writes nothing: a new window already is `.normal`.
    func testANewWindowWithNothingStoredStaysNormal() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.opened(keepOnTop: false)), [])
        XCTAssertEqual(machine.applied, .normal)
        XCTAssertFalse(machine.keepOnTop)
    }

    /// [WIN-81] A stored choice floats the window as it is made.
    func testAStoredChoiceFloatsTheWindowAtOpen() {
        var machine = Machine()
        XCTAssertEqual(machine.handle(.opened(keepOnTop: true)), [.applyLevel(.floating)])
        XCTAssertTrue(machine.keepOnTop)
        XCTAssertEqual(machine.applied, .floating)
    }

    // MARK: The person's toggle

    /// [WIN-81] In a normal Space the toggle writes the level each way, and a
    /// repeat writes nothing.
    func testTheToggleFloatsAndClearsTheWindow() {
        var machine = settled()
        XCTAssertEqual(machine.handle(.setKeepOnTop(true)), [.applyLevel(.floating)])
        XCTAssertEqual(machine.handle(.setKeepOnTop(true)), [], "the same choice again writes nothing")
        XCTAssertEqual(machine.handle(.setKeepOnTop(false)), [.applyLevel(.normal)])
        XCTAssertEqual(machine.handle(.setKeepOnTop(false)), [])
    }

    // MARK: Full screen

    /// [WIN-81] Entering full screen clears the level before the transition;
    /// leaving it restores the window's choice.
    func testFullScreenClearsTheLevelAndTheExitRestoresIt() {
        var machine = settled(keepOnTop: true)
        XCTAssertEqual(machine.handle(.willEnterFullScreen), [.applyLevel(.normal)])
        XCTAssertEqual(machine.phase, .fullScreen)
        XCTAssertTrue(machine.keepOnTop, "the choice is kept for the exit")
        XCTAssertEqual(machine.handle(.didExitFullScreen), [.applyLevel(.floating)])
        XCTAssertEqual(machine.phase, .windowed)
    }

    /// [WIN-81] A window that never floated goes in and out without a write.
    func testAWindowThatDoesNotFloatCrossesFullScreenWithoutAWrite() {
        var machine = settled()
        XCTAssertEqual(machine.handle(.willEnterFullScreen), [])
        XCTAssertEqual(machine.handle(.didExitFullScreen), [])
        XCTAssertEqual(machine.applied, .normal)
    }

    /// [WIN-81] A refused enter (AppKit's `didFailToEnterFullScreen`) puts the
    /// level back as if the window never left its Space.
    func testAFailedEnterRestoresTheLevel() {
        var machine = settled(keepOnTop: true)
        XCTAssertEqual(machine.handle(.willEnterFullScreen), [.applyLevel(.normal)])
        XCTAssertEqual(machine.handle(.didFailToEnterFullScreen), [.applyLevel(.floating)])
        XCTAssertEqual(machine.phase, .windowed)
    }

    /// [WIN-81] A pick in full screen is the window's choice, but the level
    /// stays normal until the exit, which then applies it.
    func testAChoiceMadeInFullScreenLandsOnTheExit() {
        var on = settled(phase: .fullScreen)
        XCTAssertEqual(on.handle(.setKeepOnTop(true)), [], "no floating window in a full-screen Space")
        XCTAssertTrue(on.keepOnTop)
        XCTAssertEqual(on.handle(.didExitFullScreen), [.applyLevel(.floating)])

        var off = settled(keepOnTop: true, phase: .fullScreen)
        XCTAssertEqual(off.handle(.setKeepOnTop(false)), [])
        XCTAssertEqual(off.handle(.didExitFullScreen), [], "off before the exit: it comes back normal")
        XCTAssertEqual(off.applied, .normal)
    }

    /// [WIN-81] A repeated enter, or an exit or failure with no enter before
    /// it, moves nothing.
    func testRepeatedOrStrayFullScreenEventsChangeNothing() {
        var full = settled(keepOnTop: true, phase: .fullScreen)
        let before = full
        XCTAssertEqual(full.handle(.willEnterFullScreen), [])
        XCTAssertEqual(full, before)

        var windowed = settled(keepOnTop: true)
        let unmoved = windowed
        XCTAssertEqual(windowed.handle(.didExitFullScreen), [])
        XCTAssertEqual(windowed.handle(.didFailToEnterFullScreen), [])
        XCTAssertEqual(windowed, unmoved)
    }

    // MARK: The float hook

    /// [WIN-81] `--float-windows` floats every window whatever its choice,
    /// the choice stays the window's own, and full screen still clears it.
    func testTheFloatHookFloatsEveryWindowButNotInFullScreen() {
        var machine = Machine(forced: true)
        XCTAssertEqual(machine.handle(.opened(keepOnTop: false)), [.applyLevel(.floating)])
        XCTAssertFalse(machine.keepOnTop, "the hook is not a stored choice")
        XCTAssertEqual(machine.handle(.setKeepOnTop(true)), [])
        XCTAssertEqual(machine.handle(.setKeepOnTop(false)), [], "the hook keeps it floating")
        XCTAssertEqual(machine.handle(.willEnterFullScreen), [.applyLevel(.normal)])
        XCTAssertEqual(machine.handle(.didExitFullScreen), [.applyLevel(.floating)])
    }

    // MARK: Every transition

    /// [WIN-81] Every phase × event × choice × hook: the next phase, the level
    /// the window ends at, and exactly one write when (and only when) it
    /// changed.
    func testEveryTransition() {
        let events: [Machine.Event] = [.opened(keepOnTop: false), .opened(keepOnTop: true),
                                       .setKeepOnTop(false), .setKeepOnTop(true),
                                       .willEnterFullScreen, .didFailToEnterFullScreen,
                                       .didExitFullScreen]
        for phase in [Machine.Phase.windowed, .fullScreen] {
            for keepOnTop in [false, true] {
                for forced in [false, true] {
                    for event in events {
                        var subject = settled(keepOnTop: keepOnTop, forced: forced, phase: phase)
                        let before = subject.applied
                        let actions = subject.handle(event)
                        let label = "\(phase) keep=\(keepOnTop) forced=\(forced) \(Machine.name(of: event))"

                        let nextPhase: Machine.Phase
                        switch (phase, event) {
                        case (.windowed, .willEnterFullScreen): nextPhase = .fullScreen
                        case (.fullScreen, .didExitFullScreen),
                             (.fullScreen, .didFailToEnterFullScreen): nextPhase = .windowed
                        default: nextPhase = phase
                        }
                        let nextChoice: Bool
                        switch event {
                        case .opened(let on), .setKeepOnTop(let on): nextChoice = on
                        default: nextChoice = keepOnTop
                        }
                        let level: KeepOnTopLevel =
                            nextPhase == .windowed && (nextChoice || forced) ? .floating : .normal

                        XCTAssertEqual(subject.phase, nextPhase, label)
                        XCTAssertEqual(subject.keepOnTop, nextChoice, label)
                        XCTAssertEqual(subject.applied, level, label)
                        XCTAssertEqual(actions, level == before ? [] : [.applyLevel(level)], label)
                    }
                }
            }
        }
    }

    /// The transition log names closed tokens only (R-PRIV-1).
    func testTheNamesAreClosedTokens() {
        XCTAssertEqual(settled().name, "windowed/normal")
        XCTAssertEqual(settled(keepOnTop: true).name, "windowed/floating")
        XCTAssertEqual(settled(keepOnTop: true, phase: .fullScreen).name, "fullScreen/normal")
        XCTAssertEqual(Machine.name(of: .setKeepOnTop(true)), "setKeepOnTop")
        XCTAssertEqual(Machine.name(of: .opened(keepOnTop: true)), "opened")
    }
}
