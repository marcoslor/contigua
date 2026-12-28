// The browser's page on the menu-bar card (docs/specs/panel.md PANEL-30/31)
// and its switch (docs/specs/settings.md SET-DEV-27): the handoff row's two
// actions as a person sees and clicks them, the plain row without a page, the
// Browser section, the per-phone setting, and the controller's read against a
// fake phone — asked with no `stream` only while every condition holds, the
// phone's `page.state` stored without an echo, `page.enable` only while the
// phone is connected.

import AppKit
import SwiftUI
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class PanelBrowserPageTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
    }

    // MARK: - The view

    private let page = FrontPage(url: URL(string: "https://docs.swift.org/book/intro?x=1")!,
                                 host: "docs.swift.org", title: "The Swift Programming Language")
    private let browser = FrontAppRow(pkg: "org.example.browser", label: "Browser", icon: nil)

    private func panelState(page: FrontPage?) -> PhoneControlsState {
        var state = PhoneControlsState()
        state.phoneName = "Pixel 9"
        state.connection = .online
        state.volume = 8
        state.volumeMax = 15
        state.dnd = .off
        state.ringer = .normal
        state.hotspot = HotspotStatus(on: false)
        state.hotspotAllowed = true
        state.handoff = browser
        state.frontPage = page
        return state
    }

    @discardableResult
    private func host(_ state: PhoneControlsState,
                      _ actions: PhoneControlsActions = PhoneControlsActions()) -> NSHostingView<PhonePanelView> {
        window?.orderOut(nil)
        let view = NSHostingView(rootView: PhonePanelView(state: state, actions: actions))
        view.frame = NSRect(x: 0, y: 0, width: PhonePanelView.width, height: 640)
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        self.window = window
        return view
    }

    /// The laid-out focusable controls, top to bottom then left to right: the
    /// same order `PhonePanelItem.focusOrder` names (PhonePanelViewTests).
    private func controls(in view: NSView) -> [NSView] {
        func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
        return descendants(view)
            .filter {
                let name = String(describing: type(of: $0))
                return name.contains("KeyViewProxy") || $0 is NSSwitch || $0 is NSSlider || name.contains("PopupButton")
            }
            .sorted { a, b in
                let fa = a.convert(a.bounds, to: view), fb = b.convert(b.bounds, to: view)
                return fa.minY == fb.minY ? fa.minX < fb.minX : fa.minY < fb.minY
            }
    }

    private func frame(_ item: PhonePanelItem, state: PhoneControlsState, in view: NSView) -> CGRect? {
        guard let index = PhonePanelItem.focusOrder(for: state).firstIndex(of: item) else { return nil }
        let laidOut = controls(in: view)
        guard index < laidOut.count else { return nil }
        return laidOut[index].convert(laidOut[index].bounds, to: view)
    }

    private func click(_ item: PhonePanelItem, state: PhoneControlsState, in view: NSView) {
        guard let window, let index = PhonePanelItem.focusOrder(for: state).firstIndex(of: item),
              index < controls(in: view).count else { return XCTFail("no \(item) control") }
        let control = controls(in: view)[index]
        let rect = control.convert(control.bounds, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: CGPoint(x: rect.midX, y: rect.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    func testTheRowCarriesThePageThenTheApp() throws {
        let state = panelState(page: page)
        XCTAssertTrue(state.showsFrontPage, "[PANEL-31]")
        let items = PhonePanelItem.focusOrder(for: state)
        let pageIndex = try XCTUnwrap(items.firstIndex(of: .openPage), "[PANEL-31] no page button")
        XCTAssertEqual(items[pageIndex + 1], .continueOnMac, "[PANEL-31] Tab: the page, then the app")
        XCTAssertEqual(items[pageIndex + 2], .phoneScreen, "[PANEL-31] then WINDOWS")
        XCTAssertEqual(page.actionTitle, "Open docs.swift.org on Mac", "[PANEL-31]")

        let view = host(state)
        XCTAssertEqual(controls(in: view).count, items.count, "[PANEL-31] one laid-out control per item")
        let pageFrame = try XCTUnwrap(frame(.openPage, state: state, in: view))
        let appFrame = try XCTUnwrap(frame(.continueOnMac, state: state, in: view))
        XCTAssertLessThan(pageFrame.minX, appFrame.minX, "[PANEL-31] the page leads, the app trails")
        XCTAssertLessThan(abs(pageFrame.midY - appFrame.midY), 2, "[PANEL-31] one row, not two")
        XCTAssertEqual(appFrame.width, PhonePanelMetrics.pageAppButtonWidth, accuracy: 1,
                       "[PANEL-31] the app's button is 48 pt")
        XCTAssertGreaterThanOrEqual(pageFrame.height, PhonePanelMetrics.pageHandoffMinHeight - 0.5, "[PANEL-31]")
    }

    func testWithoutAPageTheRowIsThePlainAppRow() throws {
        let plain = panelState(page: nil)
        XCTAssertFalse(plain.showsFrontPage, "[PANEL-31]")
        let items = PhonePanelItem.focusOrder(for: plain)
        XCTAssertFalse(items.contains(.openPage), "[PANEL-31] no page placeholder")
        XCTAssertTrue(items.contains(.continueOnMac), "[PANEL-31] PANEL-28's row stays")
        let plainView = host(plain)
        XCTAssertEqual(controls(in: plainView).count, items.count)
        let plainHeight = plainView.fittingSize.height
        let appFrame = try XCTUnwrap(frame(.continueOnMac, state: plain, in: plainView))
        XCTAssertGreaterThan(appFrame.width, 200, "[PANEL-31] the plain row is full width")

        let withPage = host(panelState(page: page)).fittingSize.height
        let grew = withPage - plainHeight
        XCTAssertGreaterThan(grew, 0, "[PANEL-31] the page row is taller")
        XCTAssertLessThanOrEqual(grew, 12, "[PANEL-31] +8 pt, never an extra row")

        // Offline the row is gone, page or not.
        var away = panelState(page: page)
        away.connection = .offline
        XCTAssertFalse(away.showsFrontPage, "[PANEL-31]")
        XCTAssertFalse(PhonePanelItem.focusOrder(for: away).contains(.openPage))
    }

    func testEachButtonRunsItsOwnAction() {
        var calls: [String] = []
        var actions = PhoneControlsActions()
        actions.openFrontPage = { calls.append("page") }
        actions.continueOnMac = { calls.append("app") }
        let state = panelState(page: page)
        let view = host(state, actions)
        click(.openPage, state: state, in: view)
        XCTAssertEqual(calls, ["page"], "[PANEL-31] the page button opens the page")
        click(.continueOnMac, state: state, in: view)
        XCTAssertEqual(calls, ["page", "app"], "[PANEL-31] the app button opens the handoff window")
    }

    func testTheMenuBarHostClosesTheCardAfterThePage() {
        // [PANEL-31] the menu-bar host wraps the page action with the card's
        // close, the same way it wraps the handoff (PANEL-2: a window action
        // closes the card).
        var events: [String] = []
        var base = PhoneControlsActions()
        base.openFrontPage = { events.append("page") }
        let wrapped = MenuBarContent.wrap(base) { events.append("close") }
        wrapped.openFrontPage()
        XCTAssertEqual(events, ["page", "close"], "[PANEL-31]")
    }

    // MARK: - Settings ▸ <Phone> ▸ Browser

    func testTheBrowserSectionSitsBetweenNotificationsAndApplications() throws {
        let sections = PhonePageSection.allCases
        let browserIndex = try XCTUnwrap(sections.firstIndex(of: .browser), "[SET-DEV-27]")
        XCTAssertEqual(sections[browserIndex - 1], .notifications, "[SET-DEV-27]")
        XCTAssertEqual(sections[browserIndex + 1], .applications, "[SET-DEV-27]")
        XCTAssertEqual(PhonePageSection.browser.rawValue, "Browser", "[SET-DEV-27] a plain heading")
    }

    func testTheSettingIsOffByDefaultAndPerPhone() {
        let defaults = makeIsolatedDefaults("page-read")
        XCTAssertFalse(PageReadSetting.read(from: defaults, deviceId: "a"), "[SET-DEV-27] off by default")
        PageReadSetting.write(true, for: "a", to: defaults)
        XCTAssertTrue(PageReadSetting.read(from: defaults, deviceId: "a"), "[SET-DEV-27]")
        XCTAssertFalse(PageReadSetting.read(from: defaults, deviceId: "b"), "[SET-DEV-27] per phone")
        PageReadSetting.write(false, for: "a", to: defaults)
        XCTAssertFalse(PageReadSetting.read(from: defaults, deviceId: "a"), "[SET-DEV-27]")
        XCTAssertNil(defaults.object(forKey: PageReadSetting.key("a")), "[SET-DEV-27] off leaves nothing stored")
        XCTAssertFalse(PageReadSetting.read(from: defaults, deviceId: ""), "[SET-DEV-27]")
    }

    // MARK: - The controller against a fake phone

    private var server: FakeServer?
    private var controller: ConnectionController?
    private var received: [JSONMessage] = []

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func phone(_ json: [String: Any]) {
        server?.accepted.first?.sendJSON(json)
    }

    private func pageRequests() -> [JSONMessage] { received.filter { $0.t == "page.front" } }

    /// An online controller whose fake phone has a browser in its app list.
    private func online() throws -> ConnectionController {
        _ = NSApplication.shared
        let profile = try makeIsolatedProfile(prefix: "unit-page")
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        // The 2 s cadence is driven by hand (`panelPageTick()`), never the clock.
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
        // Registered after the profile's own teardown, so it runs first (LIFO):
        // the controller stops before its profile's folders go.
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.shutdown()
                server.stop()
            }
        }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online: \(controller.link)")
        phone(["t": "apps", "apps": [["pkg": "org.example.browser", "label": "Browser", "browser": true],
                                     ["pkg": "org.example.maps", "label": "Maps"]]])
        XCTAssertTrue(spin { controller.apps.count == 2 }, "the app list never arrived")
        return controller
    }

    /// Open the card and answer its `task.front` with this package (and, for
    /// a Custom Tab, `browser: true`).
    private func openCard(_ controller: ConnectionController, front pkg: String, browser: Bool? = nil) throws {
        controller.beginPanelFrontWatch()
        XCTAssertTrue(spin { self.received.contains { $0.t == "task.front" } }, "the card never asked task.front")
        let seq = try XCTUnwrap(received.last { $0.t == "task.front" }?.int("seq"))
        var reply: [String: Any] = ["t": "task.front", "seq": seq, "pkg": pkg]
        if let browser { reply["browser"] = browser }
        phone(reply)
        XCTAssertTrue(spin { controller.frontApp.pkg == pkg }, "the front app never arrived")
    }

    func testThePhonesSwitchIsStoredAndNeverEchoed() throws {
        let controller = try online()
        let id = try XCTUnwrap(controller.link.phone?.id)
        XCTAssertFalse(controller.pageReadingEnabled, "[SET-DEV-27] off until the phone says otherwise")
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.pageReadingEnabled }, "[SET-DEV-27] page.state was not taken")
        XCTAssertTrue(PageReadSetting.read(from: controller.profile.defaults, deviceId: id),
                      "[SET-DEV-27] the last reported value is stored for that phone")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(received.contains { $0.t == "page.enable" }, "[SET-DEV-27] page.state is never echoed")

        // A flip on the Mac goes to the phone; the switch follows its answer.
        XCTAssertTrue(controller.canSetPageReading(deviceId: id), "[SET-DEV-27]")
        controller.setPageReading(false, for: id)
        XCTAssertTrue(spin { self.received.contains { $0.t == "page.enable" } }, "[SET-DEV-27] no page.enable")
        XCTAssertEqual(received.last { $0.t == "page.enable" }?.bool("on"), false, "[SET-DEV-27]")
        XCTAssertTrue(controller.pageReadingEnabled, "[SET-DEV-27] no claim before the phone answers")
        phone(["t": "page.state", "on": false])
        XCTAssertTrue(spin { !controller.pageReadingEnabled }, "[SET-DEV-27]")

        // Another phone's switch cannot be sent: it is not the one connected.
        let sent = received.filter { $0.t == "page.enable" }.count
        XCTAssertFalse(controller.canSetPageReading(deviceId: "other-phone"), "[SET-DEV-27]")
        controller.setPageReading(true, for: "other-phone")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(received.filter { $0.t == "page.enable" }.count, sent, "[SET-DEV-27]")
    }

    func testTheCardReadsThePageOnlyWhileEveryConditionHolds() throws {
        let controller = try online()
        var opened: [URL] = []
        controller.windows.openPage = { opened.append($0) }
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        XCTAssertTrue(spin { controller.status?.locked == false }, "the state never arrived")

        // The switch is off: an open card with a browser in front asks nothing.
        try openCard(controller, front: "org.example.browser")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(pageRequests().isEmpty, "[PANEL-30] page.front with the switch off")

        // On: one Display-0 request, with no stream.
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { !self.pageRequests().isEmpty }, "[PANEL-30] the card never asked page.front")
        let first = try XCTUnwrap(pageRequests().last)
        XCTAssertNil(first.raw["stream"], "[PANEL-30] Display 0 is asked with no stream")
        let firstSeq = try XCTUnwrap(first.int("seq"))
        phone(["t": "page.front", "seq": firstSeq, "ok": true, "exact": true,
               "url": "https://example.com/a/b?q=secret", "title": "Example"])
        XCTAssertTrue(spin { controller.frontPage != nil }, "[PANEL-30] the reply was not taken")
        XCTAssertEqual(controller.frontPage?.host, "example.com", "[PANEL-31]")
        XCTAssertEqual(controller.frontPage?.title, "Example", "[PANEL-31]")
        XCTAssertEqual(PhoneControlsState(controller: controller).frontPage?.host, "example.com",
                       "[PANEL-31] the card's state carries the page")

        // A hand-driven tick asks again; the older reply is stale.
        controller.panelPageTick()
        XCTAssertTrue(spin { (self.pageRequests().last?.int("seq") ?? firstSeq) != firstSeq },
                      "[PANEL-30] the tick asked nothing")
        let secondSeq = try XCTUnwrap(pageRequests().last?.int("seq"))
        XCTAssertEqual(controller.frontPage?.host, "example.com", "[PANEL-30] the page stays on show while asking")
        phone(["t": "page.front", "seq": firstSeq, "ok": false, "code": "no_page"])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(controller.frontPage?.host, "example.com", "[PANEL-30] a stale reply moved the page")
        phone(["t": "page.front", "seq": secondSeq, "ok": false, "code": "no_page"])
        XCTAssertTrue(spin { controller.frontPage == nil }, "[PANEL-30] no_page must clear the page")

        // The page button opens what the phone sent, through the windows' opener.
        controller.panelPageTick()
        XCTAssertTrue(spin { (self.pageRequests().last?.int("seq") ?? secondSeq) != secondSeq })
        let thirdSeq = try XCTUnwrap(pageRequests().last?.int("seq"))
        phone(["t": "page.front", "seq": thirdSeq, "ok": true, "exact": true, "url": "https://example.com/c"])
        XCTAssertTrue(spin { controller.frontPage != nil })
        controller.openFrontPage()
        XCTAssertEqual(opened, [URL(string: "https://example.com/c")!], "[PANEL-31] the page went to the Mac's browser")

        // A lock stops the read and drops the page; a tick asks nothing.
        phone(["t": "state", "locked": true, "battery": 80, "charging": false])
        XCTAssertTrue(spin { controller.frontPage == nil && !controller.panelPage.isActive },
                      "[PANEL-30] a locked phone is still read")
        let asked = pageRequests().count
        controller.panelPageTick()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(pageRequests().count, asked, "[PANEL-30] page.front while locked")

        // Unlocked again: the read resumes; closing the card stops it.
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        XCTAssertTrue(spin { self.pageRequests().count > asked }, "[PANEL-30] the unlock did not resume the read")
        controller.endPanelFrontWatch()
        XCTAssertFalse(controller.panelPage.isActive, "[PANEL-30] the closed card still reads")
        XCTAssertNil(controller.frontPage, "[PANEL-30] no page outlives the card")
        let closed = pageRequests().count
        controller.panelPageTick()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(pageRequests().count, closed, "[PANEL-30] page.front with the card closed")
    }

    func testANonBrowserInFrontIsNeverRead() throws {
        let controller = try online()
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.pageReadingEnabled && controller.status?.locked == false })
        try openCard(controller, front: "org.example.maps")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(pageRequests().isEmpty, "[PANEL-30] page.front with no browser in front")
        controller.endPanelFrontWatch()
    }

    /// #443: a browser's Custom Tab on a non-browser app's task. The app list
    /// says Maps is no browser, but the phone's `task.front` says a browser is
    /// on top: the card reads the page (without the flag it does not:
    /// `testANonBrowserInFrontIsNeverRead`).
    func testACustomTabInANonBrowserAppIsRead() throws {
        let controller = try online()
        phone(["t": "state", "locked": false, "battery": 80, "charging": false])
        phone(["t": "page.state", "on": true])
        XCTAssertTrue(spin { controller.pageReadingEnabled && controller.status?.locked == false })
        try openCard(controller, front: "org.example.maps", browser: true)
        XCTAssertEqual(controller.frontApp.browser, true, "[PANEL-30] task.front's browser was not decoded")
        XCTAssertTrue(spin { !self.pageRequests().isEmpty }, "[PANEL-30] a Custom Tab in front was never read")
        XCTAssertNil(pageRequests().last?.raw["stream"], "[PANEL-30] Display 0 is asked with no stream")

        controller.endPanelFrontWatch()
    }
}
