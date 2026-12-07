// The first click on a stream window's picture (FirstClick.swift): every
// transition of the window's key record and the answer to AppKit's first-mouse
// question [WIN-86].

import XCTest
@testable import ContiguaCore

final class FirstClickMachineTests: XCTestCase {
    private func notKey() -> FirstClickMachine { FirstClickMachine() }

    private func key(since: TimeInterval) -> FirstClickMachine {
        var machine = FirstClickMachine()
        _ = machine.handle(.becameKey(at: since))
        return machine
    }

    func testWIN86_ANotKeyWindowsClickOnlyActivatesAndMakesItKey() {
        var machine = notKey()
        XCTAssertEqual(machine.name, "notKey")
        XCTAssertEqual(machine.handle(.click(at: 10)), [.activate], "[WIN-86] the first click is no touch")
        XCTAssertEqual(machine.state, .key(since: 10))
        XCTAssertEqual(machine.handle(.click(at: 11)), [.touch], "[WIN-86] the next click is a touch")
        XCTAssertEqual(machine.state, .key(since: 10))
    }

    func testWIN86_AskedTwiceAboutTheActivatingClickItStaysNoTouch() {
        var machine = notKey()
        _ = machine.handle(.click(at: 10))
        XCTAssertEqual(machine.handle(.click(at: 10)), [], "[WIN-86] the same click is not a touch the second time")
        XCTAssertEqual(machine.state, .key(since: 10))
    }

    func testWIN86_NotKeyBecomingKeyRecordsWhen() {
        var machine = notKey()
        XCTAssertEqual(machine.handle(.becameKey(at: 5)), [])
        XCTAssertEqual(machine.state, .key(since: 5))
        XCTAssertEqual(machine.name, "key")
    }

    func testWIN86_NotKeyResigningStaysNotKey() {
        var machine = notKey()
        XCTAssertEqual(machine.handle(.resignedKey), [])
        XCTAssertEqual(machine.state, .notKey)
    }

    func testWIN86_KeyBeforeTheClickIsATouch() {
        var machine = key(since: 5)
        XCTAssertEqual(machine.handle(.click(at: 6)), [.touch])
        XCTAssertEqual(machine.state, .key(since: 5))
    }

    /// AppKit may make the window key before it asks: the click that did it is
    /// still only activation, and nothing is asked of the window again.
    func testWIN86_KeyOnlyFromThisClickIsNoTouch() {
        var machine = key(since: 7)
        XCTAssertEqual(machine.handle(.click(at: 6)), [], "[WIN-86] key after the click: activation only")
        XCTAssertEqual(machine.handle(.click(at: 7)), [], "[WIN-86] key at the click: activation only")
        XCTAssertEqual(machine.state, .key(since: 7))
    }

    func testWIN86_KeyBecomingKeyAgainKeepsTheEarlierTime() {
        var machine = notKey()
        _ = machine.handle(.click(at: 10))
        XCTAssertEqual(machine.handle(.becameKey(at: 12)), [], "AppKit's own report after the click")
        XCTAssertEqual(machine.state, .key(since: 10))
        XCTAssertEqual(machine.handle(.click(at: 13)), [.touch])
    }

    func testWIN86_KeyResigningMakesTheNextClickActivationAgain() {
        var machine = key(since: 5)
        XCTAssertEqual(machine.handle(.resignedKey), [])
        XCTAssertEqual(machine.state, .notKey)
        XCTAssertEqual(machine.handle(.click(at: 9)), [.activate],
                       "[WIN-86] a window that lost the keyboard (or an app that went inactive) activates first")
    }
}
