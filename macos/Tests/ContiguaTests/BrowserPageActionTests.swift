// Open Page on Mac (docs/specs/app-windows.md WIN-84, menus.md MENU-21): a
// browser's window carries the page capsule after Back, a click sends one
// `page.front`, the reply opens the page through the injected opener or says
// why not in a glass pill, and Phone ▸ Open Page on Mac ⌥⌘O follows the key
// window.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

/// The window's clock, driven by the test: a sleep returns only when the test
/// fires it (no wall-clock wait, R-TEST-1).
@MainActor
private final class ManualSleeps {
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var pending: Int { waiting.count }

    func wait(_ duration: Duration) async {
        await withCheckedContinuation { waiting.append($0) }
    }

    func fireAll() {
        let fired = waiting
        waiting = []
        for continuation in fired { continuation.resume() }
    }
}

@MainActor
final class BrowserPageActionTests: XCTestCase {
    static let browser = AppInfo(json: ["pkg": "org.example.browser", "label": "Browser",
                                        "activity": "org.example.browser/.Main",
                                        "multi": true, "browser": true])!

    private var fixture: MultiWindowFixture!
    private var sleeps: ManualSleeps!
    private var opened: [URL] = []

    override func setUp() {
        super.setUp()
        fixture = MultiWindowFixture(apps: [Self.browser, MultiWindowFixture.chrome,
                                            MultiWindowFixture.settings])
        sleeps = ManualSleeps()
        opened = []
        // Nothing launches a browser from a test: the opener only records.
        fixture.manager.openPage = { [weak self] url in self?.opened.append(url) }
    }

    override func tearDown() {
        fixture.closeAll()
        // Every waiting sleep returns, so no task outlives the test.
        sleeps.fireAll()
        fixture = nil
        sleeps = nil
        super.tearDown()
    }

    /// A browser window whose clock the test drives.
    private func openBrowser(firstFrame: Bool = true) -> AppWindowController {
        let window = fixture.open(Self.browser, firstFrame: firstFrame)
        let sleeps = self.sleeps!
        window.pageFrontSleep = { await sleeps.wait($0) }
        // On screen and laid out, so a click lands on the real button.
        window.window?.orderFront(nil)
        window.chrome.layoutChrome()
        return window
    }

    private func click(_ button: HeaderActionButton) {
        let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: centre, modifierFlags: [], timestamp: 0,
                                           windowNumber: button.window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
        }
    }

    private var requests: [[String: Any]] { fixture.session.sent("page.front") }

    private func lastSeq() throws -> Int {
        try XCTUnwrap(requests.last?["seq"] as? Int)
    }

    private func reply(_ reply: PageFrontReply) {
        fixture.manager.handle(.pageFront(reply))
    }

    private func escEvent() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                         keyCode: InputMapper.keyCodeEscape)!
    }

    private func spin(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return condition()
    }

    // MARK: The bar (WIN-84)

    func testABrowserWindowsBarIsBackPageLiveTextPlus_WIN81() throws {
        let app = openBrowser()
        XCTAssertTrue(app.isBrowserWindow)
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .openPage, .newWindow],
                       "[WIN-84] Back · Page · Live Text · +")
        let page = app.chrome.actionsForTesting[1]
        XCTAssertEqual(page.symbol, "globe")
        XCTAssertEqual(page.help, "Open Page on Mac (⌥⌘O)")
        XCTAssertEqual(page.label, "Open Page on Mac")
        app.window?.orderFront(nil)
        app.chrome.layoutChrome()
        let button = try XCTUnwrap(app.chrome.headerButton(for: .openPage))
        XCTAssertEqual(button.toolTip, "Open Page on Mac (⌥⌘O)", "[WIN-84] the help tag names the shortcut")
        XCTAssertEqual(button.accessibilityLabel(), "Open Page on Mac", "[WIN-84] VoiceOver names the action")
        XCTAssertEqual(button.accessibilityRole(), .button)
        XCTAssertTrue(button.isEnabled)
    }

    func testANonBrowserWindowKeepsBackLiveTextPlus_WIN81() {
        let chrome = fixture.open(MultiWindowFixture.chrome)
        XCTAssertFalse(chrome.isBrowserWindow)
        XCTAssertEqual(chrome.chrome.actionsForTesting.map(\.kind), [.back, .newWindow],
                       "[WIN-84] a non-browser window is unchanged")
        let settings = fixture.open(MultiWindowFixture.settings)
        XCTAssertEqual(settings.chrome.actionsForTesting.map(\.kind), [.back, .newWindow])
        let phone = fixture.manager.openPhoneWindow()
        XCTAssertEqual(phone.chrome.actionsForTesting.map(\.kind), [.back, .home, .recents, .custom],
                       "[WIN-84] never on the Phone Mirror")
    }

    /// In Framed and Compact the capsule sits between Back and Live Text, a
    /// capsule gap from each.
    func testThePageCapsuleSitsBetweenBackAndLiveText_WIN81() throws {
        for style in [WindowStyle.framed, .compact] {
            fixture.manager.styleStore.set(style, forKey: WindowStyleStore.key(forPackage: Self.browser.pkg))
            let app = openBrowser()
            defer { app.window?.close() }
            XCTAssertEqual(app.style, style)
            app.window?.orderFront(nil)
            app.chrome.layoutChrome()
            let host = try XCTUnwrap(app.chrome.liveTextButton.superview, "\(style)")
            let backButton = try XCTUnwrap(app.chrome.headerButton(for: .back), "\(style)")
            let pageButton = try XCTUnwrap(app.chrome.headerButton(for: .openPage), "\(style)")
            let plusButton = try XCTUnwrap(app.chrome.headerButton(for: .newWindow), "\(style)")
            let back = backButton.convert(backButton.bounds, to: host)
            let page = pageButton.convert(pageButton.bounds, to: host)
            let live = app.chrome.liveTextButton.frame
            let plus = plusButton.convert(plusButton.bounds, to: host)
            XCTAssertLessThan(back.maxX, page.minX, "[WIN-84] \(style): Page after Back")
            XCTAssertLessThan(page.maxX, live.minX, "[WIN-84] \(style): Page before Live Text")
            XCTAssertLessThan(live.maxX, plus.minX, "\(style): the \"+\" after Live Text")
            XCTAssertEqual(page.minX - back.maxX, HeaderBar.capsuleGap, accuracy: 0.5, "\(style)")
            XCTAssertEqual(live.minX - page.maxX, HeaderBar.capsuleGap, accuracy: 0.5, "\(style)")
        }
    }

    /// The app list arriving (or changing) adds the capsule to an open window
    /// and widens its minimum to the longer bar.
    func testTheCapsuleFollowsTheAppList_WIN81() throws {
        let app = fixture.open(MultiWindowFixture.chrome)
        let window = try XCTUnwrap(app.window)
        let before = window.minSize.width
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .newWindow])
        var info = MultiWindowFixture.chrome
        info.browser = true
        fixture.manager.appsByPkg[info.pkg] = info
        fixture.manager.applyLabels()
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .openPage, .newWindow],
                       "[WIN-84] the list says browser: the capsule appears")
        let floor = app.style.windowSize(stream: NSSize(width: 320, height: 240))
        XCTAssertEqual(window.minSize, HeaderBar.minimumWindowSize(floor: floor, actions: app.headerActions()),
                       "[WIN-84] the minimum follows the longer bar")
        XCTAssertGreaterThanOrEqual(window.minSize.width, before)
        XCTAssertGreaterThan(HeaderBar.minimumWidth(for: app.headerActions()),
                             HeaderBar.minimumWidth(for: [app.backAction()]))
    }

    /// A link window learns its app from the phone: a browser adds the capsule.
    func testAnAdoptedBrowserLinkWindowCarriesTheCapsule_WIN81() {
        let link = fixture.manager.openLink("https://example.com/a")
        XCTAssertEqual(link.chrome.actionsForTesting.map(\.kind), [.back])
        link.adopt(pkg: Self.browser.pkg)
        XCTAssertEqual(link.chrome.actionsForTesting.map(\.kind), [.back, .openPage],
                       "[WIN-84] an adopted browser: Back · Page · Live Text")
        let handoff = fixture.manager.openHandoffWindow()
        handoff.adopt(pkg: MultiWindowFixture.settings.pkg)
        XCTAssertEqual(handoff.chrome.actionsForTesting.map(\.kind), [.back],
                       "[WIN-84] an adopted non-browser keeps Back alone")
    }

    /// #443: a non-browser app opens a link in a browser's Custom Tab. The
    /// phone's `window.title` says `browser: true` (its `pkg` stays the app's)
    /// and the window gains the capsule and ⌥⌘O; `browser: false` when the
    /// person is back in the app takes both away. A message without the flag
    /// changes nothing.
    func testACustomTabInANonBrowserWindowFollowsWindowTitle_WIN84() throws {
        let app = fixture.open(MultiWindowFixture.settings)
        let window = try XCTUnwrap(app.window)
        let narrow = window.minSize.width
        fixture.session.onEvent = { [manager = fixture.manager] event in manager.handle(event) }
        func title(_ browser: Bool?) {
            var raw: [String: Any] = ["t": "window.title", "stream": Int(app.stream), "label": "Settings",
                                      "pkg": MultiWindowFixture.settings.pkg, "title": "Help"]
            if let browser { raw["browser"] = browser }
            fixture.session.receive(JSONMessage(raw: raw))
        }
        XCTAssertFalse(app.isBrowserWindow)
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .newWindow])

        title(true)
        XCTAssertTrue(app.isBrowserWindow, "[WIN-84] a Custom Tab on top is a browser window")
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .openPage, .newWindow],
                       "[WIN-84] the capsule appears while the tab is on top")
        let floor = app.style.windowSize(stream: NSSize(width: 320, height: 240))
        XCTAssertEqual(window.minSize, HeaderBar.minimumWindowSize(floor: floor, actions: app.headerActions()),
                       "[WIN-84] the minimum follows the longer bar")
        XCTAssertGreaterThanOrEqual(window.minSize.width, narrow)
        XCTAssertTrue(app.menuValues.browser, "[MENU-21] the menu's flag follows the tab")
        let state = StreamMenuState()
        state.handle(.streamBecameKey(app.menuValues))
        XCTAssertTrue(state.openPage.enabled, "[MENU-21] ⌥⌘O is enabled while the tab is on top")
        app.openCurrentPageOnMac()
        XCTAssertEqual(requests.count, 1, "[WIN-84] the capsule's read goes out for the tab")
        XCTAssertEqual(requests.last?["stream"] as? Int, Int(app.stream))

        title(nil)
        XCTAssertTrue(app.isBrowserWindow, "[WIN-84] no flag: the last one stands")

        title(false)
        XCTAssertFalse(app.isBrowserWindow, "[WIN-84] back in the app")
        XCTAssertEqual(app.chrome.actionsForTesting.map(\.kind), [.back, .newWindow],
                       "[WIN-84] the capsule leaves with the tab")
        state.handle(.streamValuesChanged(app.menuValues))
        XCTAssertFalse(state.openPage.enabled, "[MENU-21] ⌥⌘O is disabled once the tab is gone")
    }

    /// #443: the phone's live flag wins over the app list on a link window too.
    func testALinkWindowFollowsTheLiveFlag_WIN84() {
        let link = fixture.manager.openLink("https://example.com/a")
        fixture.session.onEvent = { [manager = fixture.manager] event in manager.handle(event) }
        fixture.session.receive(JSONMessage(raw: [
            "t": "window.title", "stream": Int(link.stream), "label": "Settings",
            "pkg": MultiWindowFixture.settings.pkg, "title": "Help", "browser": true]))
        XCTAssertEqual(link.chrome.actionsForTesting.map(\.kind), [.back, .openPage],
                       "[WIN-84] an adopted non-browser with a Custom Tab on top")
    }

    // MARK: Dimmed (WIN-84)

    func testUnderTheCoverTheCapsuleIsDimmedAndSendsNothing_WIN81() throws {
        let app = openBrowser(firstFrame: false)
        XCTAssertTrue(app.frozen)
        let button = try XCTUnwrap(app.chrome.headerButton(for: .openPage))
        XCTAssertFalse(button.isEnabled, "[WIN-84] a frozen capsule is dimmed")
        click(button)
        app.openCurrentPageOnMac()
        XCTAssertTrue(requests.isEmpty, "[WIN-84] a frozen window sends nothing")
        app.noteFirstFrame()
        XCTAssertEqual(app.chrome.headerButton(for: .openPage)?.isEnabled, true)
    }

    func testWhileTheLinkIsDownTheCapsuleSaysWhyAndSendsNothing_WIN81() throws {
        let app = openBrowser()
        app.setLinkDown(true, at: ProcessInfo.processInfo.systemUptime)
        let button = try XCTUnwrap(app.chrome.headerButton(for: .openPage))
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.disabledReason, "Connect your phone to use these.")
        click(button)
        app.openCurrentPageOnMac()
        XCTAssertTrue(requests.isEmpty, "[WIN-84] nothing reaches a dead link")
        app.setLinkDown(false)
        XCTAssertEqual(app.chrome.headerButton(for: .openPage)?.isEnabled, true)
    }

    // MARK: The request (WIN-84)

    func testOneClickSendsOnePageFrontAndASecondSendsNothing_WIN81() throws {
        let app = openBrowser()
        click(try XCTUnwrap(app.chrome.headerButton(for: .openPage)))
        XCTAssertEqual(requests.count, 1, "[WIN-84] one click, one page.front")
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request["stream"] as? Int, Int(app.stream), "[WIN-84] the window's stream")
        XCTAssertNotNil(request["seq"] as? Int)
        XCTAssertEqual(Set(request.keys), ["t", "seq", "stream"], "[WIN-84] nothing else on the wire")
        XCTAssertTrue(spin { sleeps.pending == 1 }, "[WIN-84] the 3 s deadline started")
        // While it is out the capsule is dimmed with its sentence, and nothing
        // sends a second one.
        let busy = try XCTUnwrap(app.chrome.headerButton(for: .openPage))
        XCTAssertFalse(busy.isEnabled)
        XCTAssertEqual(busy.disabledReason, "Reading this page…")
        click(busy)
        app.openCurrentPageOnMac()
        XCTAssertEqual(requests.count, 1, "[WIN-84] a request in flight is not sent twice")
    }

    func testAValidReplyOpensThePageOnceThroughTheOpener_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        let seq = try lastSeq()
        reply(PageFrontReply(seq: seq, ok: true, url: "https://example.com/news?id=4", exact: true))
        XCTAssertEqual(opened, [URL(string: "https://example.com/news?id=4")!], "[WIN-84] the page opens on the Mac")
        XCTAssertFalse(app.isPageNoticeVisible, "[WIN-84] an opened page shows no pill")
        XCTAssertEqual(app.chrome.headerButton(for: .openPage)?.isEnabled, true, "the capsule is free again")
        reply(PageFrontReply(seq: seq, ok: true, url: "https://example.com/news?id=4", exact: true))
        XCTAssertEqual(opened.count, 1, "[WIN-84] a repeated reply opens nothing more")
    }

    func testAStaleReplyOrALoopbackURLOpensNothing_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        let seq = try lastSeq()
        reply(PageFrontReply(seq: seq + 1, ok: true, url: "https://example.com/", exact: true))
        XCTAssertTrue(opened.isEmpty, "[WIN-84] a reply for another request is stale")
        XCTAssertTrue(app.pageFront.isRequesting)
        reply(PageFrontReply(seq: seq, ok: true, url: "http://127.0.0.1:8080/admin", exact: true))
        XCTAssertTrue(opened.isEmpty, "[WIN-84] a loopback page is never opened")
        XCTAssertTrue(app.isPageNoticeVisible)
        XCTAssertEqual(app.pageNoticePill?.text, "Couldn't read this page.")
    }

    func testNoPageShowsItsPillAndEscTakesItAwayWithoutABack_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        reply(PageFrontReply(seq: try lastSeq(), ok: false, code: "no_page"))
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(app.isPageNoticeVisible)
        XCTAssertEqual(app.pageNoticePill?.text, "This tab has no page to open.", "[WIN-84] the spec's copy")
        let mapper = try XCTUnwrap(app.videoView.inputMapper)
        var commands: [InputMapper.Command] = []
        mapper.send = { commands.append($0) }
        mapper.escapeAllowed = { true }
        mapper.keyDown(escEvent())
        XCTAssertFalse(app.isPageNoticeVisible, "[WIN-84] Esc takes the pill away")
        XCTAssertTrue(commands.isEmpty, "[WIN-84] Esc over the pill is not the phone's Back")
        mapper.keyDown(escEvent())
        XCTAssertEqual(commands.count, 1, "with no pill Esc is Back again")
    }

    func testThePillLeavesAfterItsHold_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        reply(PageFrontReply(seq: try lastSeq(), ok: false, code: "no_page"))
        XCTAssertTrue(app.isPageNoticeVisible)
        XCTAssertEqual(app.pageNoticeHold, .seconds(3))
        // The deadline's (cancelled) wait and the pill's hold are both waiting.
        XCTAssertTrue(spin { sleeps.pending == 2 })
        sleeps.fireAll()
        XCTAssertTrue(spin { !app.isPageNoticeVisible }, "[WIN-84] the pill leaves after 3 s")
    }

    func testEveryOtherFailureSaysItCouldNotRead_WIN81() throws {
        let app = openBrowser()
        for code in ["busy", "disabled", "no_window", "not_available"] {
            app.openCurrentPageOnMac()
            reply(PageFrontReply(seq: try lastSeq(), ok: false, code: code))
            XCTAssertEqual(app.pageNoticePill?.text, "Couldn't read this page.", "[WIN-84] \(code)")
            app.dismissPageNotice()
        }
        XCTAssertTrue(opened.isEmpty)
    }

    func testNoReplyWithinTheDeadlineSaysItCouldNotRead_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        let seq = try lastSeq()
        XCTAssertTrue(spin { sleeps.pending == 1 })
        sleeps.fireAll()
        XCTAssertTrue(spin { app.isPageNoticeVisible }, "[WIN-84] the deadline's pill")
        XCTAssertEqual(app.pageNoticePill?.text, "Couldn't read this page.")
        XCTAssertFalse(app.pageFront.isRequesting)
        reply(PageFrontReply(seq: seq, ok: true, url: "https://example.com/", exact: true))
        XCTAssertTrue(opened.isEmpty, "[WIN-84] a reply after the deadline opens nothing")
    }

    func testADropEndsTheRequestWithNoPill_WIN81() throws {
        let app = openBrowser()
        app.openCurrentPageOnMac()
        let seq = try lastSeq()
        app.setLinkDown(true, at: ProcessInfo.processInfo.systemUptime)
        XCTAssertFalse(app.pageFront.isRequesting, "[WIN-84] the drop ends the request")
        XCTAssertFalse(app.isPageNoticeVisible, "[WIN-84] nobody waits for a pill")
        reply(PageFrontReply(seq: seq, ok: true, url: "https://example.com/", exact: true))
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: Phone ▸ Open Page on Mac (MENU-21)

    func testTheMenuItemIsEnabledOnlyForALiveBrowserWindowOnline_MENU19() {
        XCTAssertEqual(MenuModel.openPage(hasStream: true, browser: true, frozen: false, offline: false),
                       .init(enabled: true, help: MenuModel.openPageHelp), "[MENU-21]")
        XCTAssertEqual(MenuModel.openPage(hasStream: false, browser: false, frozen: false, offline: false),
                       .init(enabled: false, help: "Works in a browser window from your phone."),
                       "[MENU-21] the Deck (or nothing) key")
        XCTAssertEqual(MenuModel.openPage(hasStream: true, browser: false, frozen: false, offline: false),
                       .init(enabled: false, help: "Works in a browser window from your phone."),
                       "[MENU-21] a non-browser window key")
        XCTAssertEqual(MenuModel.openPage(hasStream: true, browser: true, frozen: false, offline: true),
                       .init(enabled: false, help: "Connect your phone to use these."), "[MENU-21] offline")
        XCTAssertEqual(MenuModel.openPage(hasStream: true, browser: true, frozen: true, offline: true),
                       .init(enabled: false, help: "Connect your phone to use these."), "[MENU-21] the link first")
        XCTAssertEqual(MenuModel.openPage(hasStream: true, browser: true, frozen: true, offline: false),
                       .init(enabled: false, help: "Works while the window shows a live picture."),
                       "[MENU-21] Live Text or a cover")
        XCTAssertEqual(MenuModel.openPageTitle, "Open Page on Mac")
    }

    func testTheKeyWindowCarriesItsBrowserFlagToTheMenu_MENU19() {
        let browser = openBrowser()
        XCTAssertTrue(browser.menuValues.browser, "[MENU-21]")
        let settings = fixture.open(MultiWindowFixture.settings)
        XCTAssertFalse(settings.menuValues.browser, "[MENU-21]")
        let state = StreamMenuState()
        state.handle(.streamBecameKey(browser.menuValues))
        XCTAssertTrue(state.openPage.enabled, "[MENU-21] a live browser window key")
        state.handle(.streamBecameKey(settings.menuValues))
        XCTAssertFalse(state.openPage.enabled, "[MENU-21] a non-browser window key")
        state.handle(.otherWindowBecameKey)
        XCTAssertFalse(state.openPage.enabled, "[MENU-21] the Deck key")
    }

    func testTheMarksWriteTheFlagAndTheSentenceWhenTheItemIsThere_MENU19() {
        let state = StreamMenuState()
        state.handle(.streamBecameKey(StreamMenuValues(stream: 4, browser: true)))
        let items = [MenuMarks.Item(title: "Phone Mirror"),
                     MenuMarks.Item(title: "Open Page on Mac", keyEquivalent: "o", modifiers: [.command, .option])]
        let edits = MenuMarks.phoneEdits(items: items, phone: PhoneControlsState(), stream: state)
        XCTAssertTrue(edits.contains(.enable(["Open Page on Mac"], true)), "[MENU-21]")
        XCTAssertTrue(edits.contains(.help(["Open Page on Mac"], MenuModel.openPageHelp)), "[MENU-21]")
        state.handle(.streamValuesChanged(StreamMenuValues(stream: 4, phoneOffline: true, browser: true)))
        let offline = MenuMarks.phoneEdits(items: items, phone: PhoneControlsState(), stream: state)
        XCTAssertTrue(offline.contains(.enable(["Open Page on Mac"], false)), "[MENU-21] disabled, never hidden")
        XCTAssertTrue(offline.contains(.help(["Open Page on Mac"], "Connect your phone to use these.")))
        let without = MenuMarks.phoneEdits(items: [MenuMarks.Item(title: "Phone Mirror")],
                                           phone: PhoneControlsState(), stream: state)
        XCTAssertFalse(without.contains { edit in
            if case .enable(let path, _) = edit { return path == ["Open Page on Mac"] }
            if case .help(let path, _) = edit { return path == ["Open Page on Mac"] }
            return false
        }, "an edit only for an item the menu holds")
    }

    func testThePickWithNoStreamWindowKeySendsNothing_MENU19() {
        _ = openBrowser()
        if NSApp.keyWindow?.windowController is StreamWindowController { return }
        fixture.manager.openKeyWindowPage()
        XCTAssertTrue(requests.isEmpty, "[MENU-21] no key stream window: nothing to read")
    }

    func testOptionCommandOStaysOnTheMac_MENU19() {
        XCTAssertNil(InputMapper.chordKey(keyCode: 31, characters: "o", flags: [.command, .option]),
                     "[MENU-21] ⌥⌘O never reaches the phone (WIN-15)")
        XCTAssertNotNil(InputMapper.chordKey(keyCode: 31, characters: "o", flags: [.command]),
                        "⌘O alone is still the app's Ctrl+O: the ⌥ keeps the chord on the Mac")
    }
}
