import XCTest
@testable import ContiguaCore

/// [NOTIFY-1] [NOTIFY-27] the Mac's copy of a switch the phone owns: every
/// state and event, and the orders that matter.
final class SharedSwitchTests: XCTestCase {
    private typealias Mirror = SharedSwitchMirror

    private let states: [Mirror] = [
        Mirror(reported: nil, oldOn: false),
        Mirror(reported: true, oldOn: false),
        Mirror(reported: nil, oldOn: true),
        Mirror(reported: false, oldOn: true),
    ]

    private func run(_ state: Mirror, _ events: [Mirror.Event]) -> (Mirror, [Mirror.Action]) {
        var state = state
        var actions: [Mirror.Action] = []
        for event in events {
            let (next, more) = Mirror.step(state, event)
            state = next
            actions += more
        }
        return (state, actions)
    }

    func testItShowsThePhonesWordAndBeforeItTheOldChoice() {
        XCTAssertFalse(Mirror(reported: nil, oldOn: false).isOn, "[NOTIFY-1] off by default")
        XCTAssertTrue(Mirror(reported: nil, oldOn: true).isOn, "[NOTIFY-27] the old choice until the phone speaks")
        XCTAssertFalse(Mirror(reported: false, oldOn: true).isOn, "[NOTIFY-1] the phone's word wins")
        XCTAssertTrue(Mirror(reported: true, oldOn: false).isOn)
    }

    func testAChoiceMadeOnThePhoneIsShownStoredAndNeverAnswered() {
        for state in states {
            for on in [false, true] {
                let (next, actions) = Mirror.step(state, .phoneSaid(on: on, unset: false))
                XCTAssertEqual(next.isOn, on, "[NOTIFY-1] \(state)")
                XCTAssertFalse(next.owesOldOn, "[NOTIFY-27] any choice on the phone settles the old one")
                XCTAssertEqual(actions, state.owesOldOn ? [.store(on: on), .dropOld] : [.store(on: on)], "\(state)")
            }
        }
    }

    func testOnlyAnOldOnIsOfferedAndOnlyToAnUnsetPhone() {
        for state in states {
            let (next, actions) = Mirror.step(state, .phoneSaid(on: false, unset: true))
            if state.owesOldOn {
                XCTAssertEqual(next, state, "[NOTIFY-27] nothing settled until the phone answers")
                XCTAssertEqual(actions, [.send(on: true, ifUnset: true)], "[NOTIFY-27]")
            } else {
                XCTAssertFalse(next.isOn, "[NOTIFY-27] an unset phone with nothing handed over stays off")
                XCTAssertEqual(actions, [.store(on: false)], "[NOTIFY-27] nothing is sent")
            }
        }
    }

    func testAFlipHereIsSentOnlyWhileThePhoneCanHearItAndClaimsNothing() {
        for state in states {
            for on in [false, true] {
                let (live, sent) = Mirror.step(state, .personFlips(on: on, connected: true))
                XCTAssertEqual(live, state, "[SET-DEV-09] no claim before the phone answers")
                XCTAssertEqual(sent, [.send(on: on, ifUnset: false)], "[NOTIFY-1]")
                let (away, none) = Mirror.step(state, .personFlips(on: on, connected: false))
                XCTAssertEqual(away, state, "[SET-DEV-09]")
                XCTAssertEqual(none, [], "[SET-DEV-09] nothing is kept for later")
            }
        }
    }

    func testPairingDropsAnOldChoice() {
        for state in states {
            let (next, actions) = Mirror.step(state, .paired)
            XCTAssertFalse(next.owesOldOn, "[NOTIFY-27]")
            XCTAssertEqual(actions, state.owesOldOn ? [.dropOld] : [], "[NOTIFY-27]")
            if state.owesOldOn { XCTAssertFalse(next.isOn, "[NOTIFY-27] a newly paired Mac starts off") }
            // The unset phone that follows is offered nothing.
            XCTAssertEqual(Mirror.step(next, .phoneSaid(on: false, unset: true)).1, [.store(on: false)])
        }
    }

    func testTheHandOverHappensOnce() {
        let (state, actions) = run(Mirror(reported: nil, oldOn: true), [
            .phoneSaid(on: false, unset: true), .phoneSaid(on: true, unset: false),
        ])
        XCTAssertTrue(state.isOn, "[NOTIFY-27] a person who had sharing on keeps it")
        XCTAssertEqual(actions, [.send(on: true, ifUnset: true), .store(on: true), .dropOld])
        // Turned off on the phone, then any number of reconnects, an unset one included.
        let (later, more) = run(state, [
            .phoneSaid(on: false, unset: false), .phoneSaid(on: false, unset: false), .phoneSaid(on: false, unset: true),
        ])
        XCTAssertFalse(later.isOn, "[NOTIFY-27]")
        XCTAssertFalse(more.contains { if case .send = $0 { true } else { false } }, "[NOTIFY-27] never sent again")
    }

    func testAnOffOnThePhoneBeforeTheFirstConnectEndsTheOldChoice() {
        let (state, actions) = run(Mirror(reported: nil, oldOn: true), [.phoneSaid(on: false, unset: false)])
        XCTAssertFalse(state.isOn, "[NOTIFY-27]")
        XCTAssertEqual(actions, [.store(on: false), .dropOld], "[NOTIFY-27] nothing is offered")
    }

    func testBothFlippedWhileApartThePhoneWins() {
        let (state, actions) = run(Mirror(reported: true, oldOn: false), [
            .personFlips(on: true, connected: false), .phoneSaid(on: false, unset: false),
        ])
        XCTAssertFalse(state.isOn, "[NOTIFY-1]")
        XCTAssertEqual(actions, [.store(on: false)], "[NOTIFY-1] the reconnect sends nothing back")
    }

    func testTheStoreIsPerPhoneAndForgetsBothKeys() {
        let suite = "contigua-shared-switch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!  // defaults-cleaned: a throwaway suite, removed below
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SharedSwitchStore.notifications
        XCTAssertEqual(store.mirror(from: defaults, deviceId: "a"), Mirror(reported: nil, oldOn: false), "[NOTIFY-1] off by default")
        defaults.set(true, forKey: "notify.a")
        XCTAssertEqual(store.mirror(from: defaults, deviceId: "a"), Mirror(reported: nil, oldOn: true), "[NOTIFY-27]")
        XCTAssertEqual(store.mirror(from: defaults, deviceId: "b"), Mirror(reported: nil, oldOn: false), "[NOTIFY-1] per phone")
        store.write(false, for: "a", to: defaults)
        XCTAssertFalse(store.mirror(from: defaults, deviceId: "a").isOn, "[NOTIFY-1]")
        store.dropOld(for: "a", from: defaults)
        XCTAssertEqual(store.mirror(from: defaults, deviceId: "a"), Mirror(reported: false, oldOn: false), "[NOTIFY-27]")
        defaults.set(true, forKey: "notify.a")
        store.forget("a", in: defaults)
        XCTAssertEqual(store.mirror(from: defaults, deviceId: "a"), Mirror(reported: nil, oldOn: false), "[NOTIFY-27]")
        XCTAssertFalse(store.mirror(from: defaults, deviceId: "").isOn)
    }
}
