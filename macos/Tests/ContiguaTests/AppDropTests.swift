// A drop on an app's icon: every step of the machine (SHARE-27).

import XCTest
@testable import Contigua

final class AppDropMachineTests: XCTestCase {
    private let app = "com.example.app"
    private let story = ShareWay(id: "com.example.app/.Story", label: "Story")
    private let chat = ShareWay(id: "com.example.app/.Chat", label: "Chat")

    private func machine(_ events: AppDropMachine.Event...) -> AppDropMachine {
        var machine = AppDropMachine()
        for event in events { _ = machine.handle(event) }
        return machine
    }

    /// [SHARE-27] One way is no question: the app opens, and the file follows its window.
    func testOneWayOpensTheAppAndSharesOnceItsWindowIsOpen() {
        var machine = AppDropMachine()
        XCTAssertEqual(machine.handle(.dropped(pkg: app)), [.ask(pkg: app), .wait(seconds: 3)])
        XCTAssertEqual(machine.handle(.answered(ShareOffer(ways: [chat]))), [.wait(seconds: 20), .open(pkg: app)])
        XCTAssertEqual(machine.handle(.windowReady(pkg: "com.example.other")), [], "another app's window is not it")
        XCTAssertEqual(machine.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: SharePick(way: chat.id))])
        XCTAssertEqual(machine.state, .idle)
    }

    /// [SHARE-33] A person's row: their chat gets it with no question; one the app
    /// does not offer for this file is never swapped for another.
    func testAPersonsRowGoesToTheirChat() {
        let ana = ShareChat(id: "a1", label: "Ana", way: chat.id)
        let tom = ShareChat(id: "b2", label: "Tom", way: chat.id)
        func dropped() -> AppDropMachine { machine(.dropped(pkg: app, chat: "a1")) }

        var known = dropped()
        XCTAssertEqual(known.handle(.answered(ShareOffer(ways: [story, chat], chats: [tom, ana]))),
                       [.wait(seconds: 20), .open(pkg: app)], "[SHARE-33]")
        XCTAssertEqual(known.handle(.windowReady(pkg: app)),
                       [.stopWaiting, .share(pkg: app, pick: SharePick(way: chat.id, chat: "a1"))], "[SHARE-33]")

        var other = dropped()
        XCTAssertEqual(other.handle(.answered(ShareOffer(ways: [chat], chats: [tom]))), [.stopWaiting], "[SHARE-33] asks")
        XCTAssertEqual(other.choosing, app)
        var none = dropped()
        _ = none.handle(.answered(ShareOffer(ways: [chat])))
        XCTAssertEqual(none.handle(.windowReady(pkg: app)),
                       [.stopWaiting, .share(pkg: app, pick: SharePick(way: chat.id))], "[SHARE-33] the app asks")
        var silent = dropped()
        _ = silent.handle(.timedOut)
        XCTAssertEqual(silent.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: SharePick())], "[SHARE-33]")
    }

    /// [SHARE-27] Several ways are the person's choice, and nothing opens before it.
    func testSeveralWaysAreChosenOnTheMac() {
        var machine = machine(.dropped(pkg: app))
        XCTAssertEqual(machine.handle(.answered(ShareOffer(ways: [story, chat]))), [.stopWaiting])
        XCTAssertEqual(machine.state, .choosing(pkg: app, offer: ShareOffer(ways: [story, chat])))
        XCTAssertEqual(machine.handle(.picked(SharePick(way: "com.example.app/.Other"))), [], "only what was offered")
        XCTAssertEqual(machine.handle(.picked(SharePick(way: story.id))), [.wait(seconds: 20), .open(pkg: app)])
        XCTAssertEqual(machine.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: SharePick(way: story.id))])
    }

    /// [SHARE-27] What cannot work says so, and keeps no file.
    func testAnAppThatTakesNothingAndOneThatDoesNotOpen() {
        var none = machine(.dropped(pkg: app))
        XCTAssertEqual(none.handle(.answered(ShareOffer(ways: []))), [.stopWaiting, .takesNoFile(pkg: app), .discard])
        XCTAssertEqual(none.state, .idle)
        var shut = machine(.dropped(pkg: app), .answered(ShareOffer(ways: [chat])))
        XCTAssertEqual(shut.handle(.timedOut), [.didNotOpen(pkg: app), .discard])
        XCTAssertEqual(shut.state, .idle)
    }

    /// [SHARE-27] A phone that does not answer still gets the file, and asks in the window.
    func testASilentPhoneStillShares() {
        var machine = machine(.dropped(pkg: app))
        XCTAssertEqual(machine.handle(.timedOut), [.wait(seconds: 20), .open(pkg: app)])
        XCTAssertEqual(machine.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: SharePick())])
    }

    /// [SHARE-32] The Mac's share sheet has picked already: nothing is asked, and it waits its turn.
    func testAPickFromTheShareSheetOpensAtOnce() {
        let pick = SharePick(way: chat.id, chat: "1")
        var machine = AppDropMachine()
        XCTAssertEqual(machine.handle(.chosen(pkg: app, pick: pick)), [.wait(seconds: 20), .open(pkg: app)])
        XCTAssertEqual(machine.handle(.chosen(pkg: app, pick: pick)), [.busy])
        XCTAssertEqual(machine.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: pick)])
        for var busy in [self.machine(.dropped(pkg: app)), self.machine(.dropped(pkg: app), .answered(ShareOffer(ways: [story, chat])))] {
            XCTAssertEqual(busy.handle(.chosen(pkg: app, pick: pick)), [.busy])
        }
    }

    /// [SHARE-27] Closing the picker, Cancel and a lost phone end it at every step.
    func testEveryStepCanEnd() {
        for end in [AppDropMachine.Event.dismissed, .lost] {
            for var machine in [machine(.dropped(pkg: app)), machine(.dropped(pkg: app), .answered(ShareOffer(ways: [story, chat]))),
                                machine(.dropped(pkg: app), .answered(ShareOffer(ways: [chat])))] {
                XCTAssertEqual(machine.handle(.dropped(pkg: app)), [.busy], "one drop at a time")
                XCTAssertEqual(machine.handle(end), [.stopWaiting, .discard])
                XCTAssertEqual(machine.state, .idle)
            }
        }
    }

    /// Late and stray events change nothing.
    func testStrayEventsChangeNothing() {
        let stray: [(AppDropMachine, [AppDropMachine.Event])] = [
            (machine(), [.answered(ShareOffer(ways: [chat])), .picked(SharePick(way: chat.id)), .dismissed, .windowReady(pkg: app), .timedOut, .lost]),
            (machine(.dropped(pkg: app)), [.picked(SharePick(way: chat.id)), .windowReady(pkg: app)]),
            (machine(.dropped(pkg: app), .answered(ShareOffer(ways: [story, chat]))), [.answered(ShareOffer(ways: [chat])), .windowReady(pkg: app), .timedOut]),
            (machine(.dropped(pkg: app), .answered(ShareOffer(ways: [chat]))), [.answered(ShareOffer(ways: [story])), .picked(SharePick(way: chat.id))]),
        ]
        for (machine, events) in stray {
            for event in events {
                var after = machine
                XCTAssertEqual(after.handle(event), [], "\(event)")
                XCTAssertEqual(after, machine, "\(event)")
            }
        }
    }
}

final class AppDropTakerTests: XCTestCase {
    /// [PHOTOS-13] [SHARE-27] The app a drop went to stays marked until its window has the file.
    func testTheAppIsMarkedFromTheDropToTheShare() {
        var machine = AppDropMachine()
        XCTAssertNil(machine.pkg)
        for event in [AppDropMachine.Event.dropped(pkg: "a"), .answered(ShareOffer(ways: [ShareWay(id: "1", label: "1"), ShareWay(id: "2", label: "2")])), .picked(SharePick(way: "2"))] {
            _ = machine.handle(event)
            XCTAssertEqual(machine.pkg, "a", "[SHARE-27] \(event)")
        }
        _ = machine.handle(.windowReady(pkg: "a"))
        XCTAssertNil(machine.pkg, "[SHARE-27]")
    }
}

@MainActor
final class AppDragTests: XCTestCase {
    /// [DECK-41] The Dock and a folder take an app's Mac app; nothing in
    /// Contigua does, and one made for a drag that nothing took goes again.
    func testAnAppDragLeavesOneMacAppOrNothing() {
        let file = URL(fileURLWithPath: "/tmp/Maps.app")
        var undone = 0
        func drag(made: Bool) -> DragOut { .app(file, image: NSImage(), made: made) { undone += 1 } }
        XCTAssertEqual(drag(made: true).item as? NSURL, file as NSURL, "[DECK-41]")
        XCTAssertFalse(DragSourceView.operations(drag(made: true), for: .outsideApplication).isEmpty, "[DECK-41]")
        XCTAssertEqual(DragSourceView.operations(drag(made: true), for: .withinApplication), [], "[DECK-41]")

        drag(made: true).ended(.link)
        drag(made: false).ended([])
        XCTAssertEqual(undone, 0, "[DECK-41] a taken one, and one the person already had, stay")
        drag(made: true).ended([])
        XCTAssertEqual(undone, 1, "[DECK-41]")
    }
}
