// "Pick up <App>" in the Mac window (docs/specs/deck.md DECK-37): who may ask
// for the app in front (one poller for the card and the window), when the row
// is offered, and the row against a fake phone — asked only in view, continued
// through the panel's own function, an open window raised instead.

import AppKit
import SwiftUI
import XCTest
@testable import Contigua
@testable import ContiguaCore

/// [DECK-37] Every transition of the watch the card and the window share.
final class FrontWatchTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1000)

    private func after(_ events: [FrontWatch.Event]) -> (FrontWatch, [FrontWatch.Action]) {
        events.reduce((FrontWatch(), [])) { FrontWatch.step($0.0, $1) }
    }

    private func check(_ before: [FrontWatch.Event], _ event: FrontWatch.Event, cards: Int, pages: Int,
                       _ actions: [FrontWatch.Action], line: UInt = #line) {
        let (watch, got) = after(before + [event])
        XCTAssertEqual(watch.cards, cards, "[DECK-37] cards", line: line)
        XCTAssertEqual(watch.pages, pages, "[DECK-37] pages", line: line)
        XCTAssertEqual(watch.isWatching, cards + pages > 0, "[DECK-37]", line: line)
        XCTAssertEqual(watch.pageSince != nil, pages > 0, "[DECK-37] since", line: line)
        XCTAssertEqual(got, actions, "[DECK-37] actions", line: line)
    }

    func testTheCardAloneBehavesAsBefore_PANEL26() {
        check([], .cardOpened, cards: 1, pages: 0, [.startAsking])
        check([.cardOpened], .cardOpened, cards: 2, pages: 0, [])
        check([.cardOpened, .cardOpened], .cardClosed, cards: 1, pages: 0, [])
        check([.cardOpened], .cardClosed, cards: 0, pages: 0, [.stopAsking, .reconcileBrowserPage])
        check([], .cardClosed, cards: 0, pages: 0, [.stopAsking, .reconcileBrowserPage])
    }

    func testThePageAloneAsksAndNeverReadsTheBrowser() {
        check([], .pageShown(at: now), cards: 0, pages: 1, [.startAsking])
        check([.pageShown(at: now)], .pageShown(at: now), cards: 0, pages: 2, [])
        check([.pageShown(at: now), .pageShown(at: now)], .pageHidden, cards: 0, pages: 1, [])
        check([.pageShown(at: now)], .pageHidden, cards: 0, pages: 0, [.stopAsking])
        check([], .pageHidden, cards: 0, pages: 0, [])
    }

    func testTheCardAndThePageShareOnePoller() {
        let page = FrontWatch.Event.pageShown(at: now)
        check([page], .cardOpened, cards: 1, pages: 1, [.reconcileBrowserPage])
        check([page, .cardOpened], .cardOpened, cards: 2, pages: 1, [])
        check([page, .cardOpened], .cardClosed, cards: 0, pages: 1, [.reconcileBrowserPage])
        check([page], .cardClosed, cards: 0, pages: 1, [.reconcileBrowserPage])
        check([.cardOpened], page, cards: 1, pages: 1, [])
        check([.cardOpened, page], .pageHidden, cards: 1, pages: 0, [])
        check([.cardOpened], .pageHidden, cards: 1, pages: 0, [])
    }

    func testThePageKeepsItsFirstMomentUntilNoneIsInView() {
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(after([.pageShown(at: now), .pageShown(at: later), .pageHidden]).0.pageSince, now, "[DECK-37]")
        XCTAssertEqual(after([.pageShown(at: now), .pageHidden, .pageShown(at: later)]).0.pageSince, later, "[DECK-37]")
    }
}

/// [DECK-37] The offer for every state of the foreground machine.
final class PickUpOfferTests: XCTestCase {
    private let since = Date(timeIntervalSinceReferenceDate: 1000)

    private func offer(_ machine: FrontAppMachine, online: Bool = true, shown: Bool = true,
                       answered: TimeInterval? = 1, label: String? = "Maps") -> PickUpOffer? {
        PickUpOffer.offer(online: online, pageSince: shown ? since : nil, answer: machine.answer,
                          answeredAt: answered.map { since.addingTimeInterval($0) }, label: label, icon: nil)
    }

    private func answered(_ pkg: String?) -> FrontAppMachine {
        var machine = FrontAppMachine()
        machine.ask(seq: 1)
        machine.reply(seq: 1, pkg: pkg)
        return machine
    }

    func testTheRowFollowsTheForegroundMachine() {
        var machine = FrontAppMachine()
        XCTAssertNil(offer(machine), "[DECK-37] idle, or a phone that cannot say")
        machine.ask(seq: 1)
        XCTAssertNil(offer(machine), "[DECK-37] asked, no answer yet")
        machine.reply(seq: 1, pkg: "p.maps")
        XCTAssertEqual(offer(machine), PickUpOffer(pkg: "p.maps", label: "Maps", icon: nil), "[DECK-37] known")
        XCTAssertEqual(offer(machine)?.title, "Pick up Maps", "[DECK-37]")
        machine.ask(seq: 2)
        XCTAssertEqual(offer(machine)?.pkg, "p.maps", "[DECK-37] the row stays while the next answer is out")
        machine.reply(seq: 2, pkg: nil)
        XCTAssertNil(offer(machine), "[DECK-37] home, Contigua or nothing in front")
        machine.ask(seq: 3)
        XCTAssertNil(offer(machine), "[DECK-37] still nothing while asking again")
        machine.reply(seq: 3, pkg: "p.maps")
        machine.reset()
        XCTAssertNil(offer(machine), "[DECK-37] the link went, or another phone is in use")
    }

    func testNoRowOfflineOutOfViewOrWithoutAName() {
        let known = answered("p.maps")
        XCTAssertNil(offer(known, online: false), "[DECK-37]")
        XCTAssertNil(offer(known, shown: false), "[DECK-37]")
        XCTAssertNil(offer(known, label: nil), "[DECK-37]")
        XCTAssertNil(offer(known, label: ""), "[DECK-37]")
    }

    func testAnOldAnswerIsNotShownWhenThePageComesBack() {
        let known = answered("p.maps")
        XCTAssertNil(offer(known, answered: nil), "[DECK-37]")
        XCTAssertNil(offer(known, answered: -60), "[DECK-37] an answer from before the page was hidden")
        XCTAssertNotNil(offer(known, answered: -1), "[DECK-37] the card's fresh answer serves the page at once")
    }
}

/// [DECK-37] The row against a fake phone.
@MainActor
final class PickUpFlowTests: XCTestCase {
    private var server: FakeServer!
    private var controller: ConnectionController!
    private var received: [JSONMessage] = []
    private var window: NSWindow?

    /// Called by each test, not by an async `setUp`: that runs as a job on the
    /// main queue, so nothing else on the queue could run while it waits here.
    private func goOnline() throws {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-pickup")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        controller.panelPageInterval = 3600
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
        self.controller = controller
        // After the profile's own teardown, so it runs first (LIFO).
        addTeardownBlock {
            MainActor.assumeIsolated {
                for stream in controller.windows.openStreams {
                    controller.windows.controller(for: stream)?.window?.close()
                }
                controller.shutdown()
                server.stop()
            }
        }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")
        phone(["t": "apps", "apps": [["pkg": "org.example.browser", "label": "Browser", "browser": true],
                                     ["pkg": "org.example.maps", "label": "Maps"]]])
        XCTAssertTrue(spin { controller.apps.count == 2 }, "the app list never arrived")
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func phone(_ json: [String: Any]) { server.accepted.first?.sendJSON(json) }

    private func count(_ type: String) -> Int { received.filter { $0.t == type }.count }

    /// Answers the newest `task.front` once more than `asked` went out.
    private func answer(_ pkg: String?, after asked: Int = 0) throws {
        XCTAssertTrue(spin { count("task.front") > asked }, "[DECK-37] task.front was not asked")
        let seq = try XCTUnwrap(received.last { $0.t == "task.front" }?.int("seq"))
        phone(["t": "task.front", "seq": seq, "pkg": pkg.map { $0 as Any } ?? NSNull()])
    }

    func testThePhoneIsAskedOnlyWhileThePageIsInView() throws {
        try goOnline()
        wait(0.3)
        XCTAssertEqual(count("task.front"), 0, "[DECK-37] asked with no page in view")

        controller.beginPickUpWatch()
        try answer("org.example.maps")
        XCTAssertTrue(spin { controller.pickUpOffer?.title == "Pick up Maps" }, "[DECK-37] no row for the app in front")
        try answer(nil, after: 1)
        XCTAssertTrue(spin { controller.pickUpOffer == nil }, "[DECK-37] the home screen must take the row away")

        controller.endPickUpWatch()
        let asked = count("task.front")
        wait(2.5)
        XCTAssertEqual(count("task.front"), asked, "[DECK-37] a page out of view kept asking")
    }

    func testTheRowGoesWithThePhone() throws {
        try goOnline()
        controller.beginPickUpWatch()
        try answer("org.example.maps")
        XCTAssertTrue(spin { controller.pickUpOffer != nil })
        server.stop()
        XCTAssertTrue(spin { !controller.link.isOnline }, "the link never went")
        XCTAssertNil(controller.pickUpOffer, "[DECK-37] a row for a phone that is away")
        let asked = count("task.front")
        wait(2.5)
        XCTAssertEqual(count("task.front"), asked, "[DECK-37] asked a phone that is away")
        controller.endPickUpWatch()
    }

    func testTheCardAndThePageAskOnce() throws {
        try goOnline()
        controller.beginPickUpWatch()
        controller.beginPanelFrontWatch()
        XCTAssertTrue(spin { count("task.front") == 1 }, "[DECK-37] nobody asked")
        wait(0.5)
        XCTAssertEqual(count("task.front"), 1, "[DECK-37] the card and the page each asked")
        XCTAssertTrue(spin(until: { count("task.front") >= 2 }, timeout: 4), "[DECK-37] the poller stopped")
        wait(0.5)
        XCTAssertEqual(count("task.front"), 2, "[DECK-37] two pollers")

        controller.endPanelFrontWatch()
        XCTAssertTrue(spin(until: { count("task.front") >= 3 }, timeout: 4),
                      "[DECK-37] closing the card stopped the page's asks")
        controller.endPickUpWatch()
    }

    func testOnlyTheCardReadsTheBrowsersPage_PANEL30() throws {
        try goOnline()
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.pageReadingEnabled && controller.status?.locked == false })
        controller.beginPickUpWatch()
        try answer("org.example.browser")
        XCTAssertTrue(spin { controller.pickUpOffer != nil })
        wait(0.2)
        XCTAssertEqual(count("page.front"), 0, "[DECK-37] the Mac window's page read the browser")

        controller.beginPanelFrontWatch()
        XCTAssertTrue(spin(until: { count("page.front") == 1 }, timeout: 1),
                      "[PANEL-30] the card did not read the page on entry")
        controller.endPanelFrontWatch()
        XCTAssertFalse(controller.panelPage.isActive, "[PANEL-30] the page read outlived the card")
        controller.endPickUpWatch()
    }

    // MARK: - The row

    /// A page as its host builds it: the row between two others.
    private struct Page: View {
        var present = true
        var visible = true

        var body: some View {
            if present {
                VStack(spacing: 20) {
                    Color.clear.frame(height: 10)
                    PickUpPill()
                }
                .frame(width: 440)
                .pickUpWatch(visible: visible)
            }
        }
    }

    private func host() -> NSHostingView<AnyView> {
        let view = NSHostingView(rootView: page())
        view.frame = NSRect(x: 0, y: 0, width: 440, height: 120)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        self.window = window
        return view
    }

    private func page(present: Bool = true, visible: Bool = true) -> AnyView {
        AnyView(Page(present: present, visible: visible).environment(controller))
    }

    func testTheHostsVisibilityStartsAndStopsTheAsking() throws {
        try goOnline()
        let view = host()
        XCTAssertTrue(spin { controller.frontWatch.pages == 1 }, "[DECK-37] a page in view does not watch")
        view.rootView = page(visible: false)
        XCTAssertTrue(spin { controller.frontWatch.pages == 0 }, "[DECK-37] a hidden page still watches")
        view.rootView = page()
        XCTAssertTrue(spin { controller.frontWatch.pages == 1 }, "[DECK-37] a page that came back does not watch")
        view.rootView = page(present: false)
        XCTAssertTrue(spin { controller.frontWatch.pages == 0 }, "[DECK-37] a page that is gone still watches")
    }

    func testTheRowLeavesNoGapAndItsButtonPicksTheAppUpOnce() throws {
        try goOnline()
        let view = host()
        XCTAssertEqual(view.fittingSize.height, 10, accuracy: 0.5, "[DECK-37] an absent row left a gap")
        try answer("org.example.maps")
        XCTAssertTrue(spin { view.fittingSize.height > 60 }, "[DECK-37] the row never came")

        try clickOpen(in: view)
        XCTAssertTrue(spin { count("task.continue") == 1 }, "[DECK-37] the button did not continue the app")
        let handoff = try XCTUnwrap(controller.windows.openStreams.first)
        XCTAssertTrue(controller.windows.controller(for: handoff) is HandoffWindowController, "[DECK-37]")
        XCTAssertEqual(controller.deckFoot.map(\.pkg), [], "[DECK-26] nothing is open yet")

        // The row stays until the phone's next answer: a second click raises.
        controller.pickUp(PickUpOffer(pkg: "org.example.maps", label: "Maps", icon: nil))
        wait(0.2)
        XCTAssertEqual(controller.windows.openStreams, [handoff], "[DECK-37] a second click opened another window")
        XCTAssertEqual(count("task.continue"), 1, "[DECK-37]")

        // The page redraws when the phone names what came: the app that was in
        // front by then, whatever the offer said.
        let drawn = controller.openWindowsRevision
        phone(["t": "window.title", "stream": Int(handoff), "label": "Browser", "pkg": "org.example.browser"])
        XCTAssertTrue(spin { controller.openWindowsRevision > drawn }, "[DECK-27] nothing told the page")
        XCTAssertEqual(controller.deckOpenPkgs, ["org.example.browser"], "[DECK-27] a picked-up app is open")
        XCTAssertEqual(controller.deckFoot.first?.pkg, "org.example.browser", "[DECK-26] and opened last from this Mac")
        XCTAssertEqual(controller.windows.controller(for: handoff)?.dropTargetPackage, "org.example.browser", "[SHARE-17]")
    }

    func testAnAppOpenOnThisMacRaisesItsWindow() throws {
        try goOnline()
        let maps = try XCTUnwrap(controller.windows.openOrRaise(pkg: "org.example.maps"))
        controller.pickUp(PickUpOffer(pkg: "org.example.maps", label: "Maps", icon: nil))
        wait(0.2)
        XCTAssertEqual(controller.windows.openStreams, [maps.stream], "[DECK-37] the open app got a second window")
        XCTAssertEqual(count("task.continue"), 0, "[DECK-37]")

        // Another app is not that window.
        controller.pickUp(PickUpOffer(pkg: "org.example.browser", label: "Browser", icon: nil))
        XCTAssertTrue(spin { count("task.continue") == 1 }, "[DECK-37] another app's window took the click")
    }

    /// The person's click on the row's trailing button.
    private func clickOpen(in view: NSView) throws {
        let window = try XCTUnwrap(window)
        let size = view.fittingSize
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        // The button is the page's last 44 pt, in its middle.
        let point = CGPoint(x: size.width / 2, y: 22)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        wait(0.05)
    }
}
