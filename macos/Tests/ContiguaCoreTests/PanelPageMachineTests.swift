// The menu-bar card's read of the browser's page (docs/specs/panel.md
// PANEL-30): every state × event of PanelPageMachine, the reply's title, the
// page a reply names, and the Browser switch's words (SET-DEV-27).

import Foundation
import XCTest
@testable import ContiguaCore

final class PanelPageMachineTests: XCTestCase {
    private let example = FrontPage(url: URL(string: "https://docs.swift.org/a?b=1")!,
                                    host: "docs.swift.org", title: "The Swift Book")

    private func ok(_ seq: Int, _ url: String = "https://docs.swift.org/a?b=1",
                    title: String? = "The Swift Book") -> PageFrontReply {
        PageFrontReply(seq: seq, ok: true, url: url, exact: true, title: title)
    }

    private func refused(_ seq: Int, _ code: String) -> PageFrontReply {
        PageFrontReply(seq: seq, ok: false, code: code)
    }

    private func step(_ machine: PanelPageMachine, _ events: PanelPageMachine.Event...) -> PanelPageMachine {
        events.reduce(machine) { PanelPageMachine.step($0, $1).0 }
    }

    private var known: PanelPageMachine { step(PanelPageMachine(), .activate(seq: 1), .reply(ok(1))) }

    // MARK: Idle

    func testActivateFromIdleAsksOnce() {
        let (next, actions) = PanelPageMachine.step(PanelPageMachine(), .activate(seq: 7))
        XCTAssertEqual(next.state, .asking(seq: 7, shown: nil), "[PANEL-30]")
        XCTAssertTrue(next.isActive)
        XCTAssertNil(next.page, "[PANEL-30] nothing is shown before the first answer")
        XCTAssertEqual(actions, [.send(seq: 7)], "[PANEL-30] one page.front on entry")
        XCTAssertEqual(PanelPageMachine.interval, .seconds(2), "[PANEL-30] the 2 s cadence")
    }

    func testIdleIgnoresEverythingButActivate() {
        for event: PanelPageMachine.Event in [.tick(seq: 2), .reply(ok(2)), .reply(refused(2, "no_page")),
                                              .deactivate, .reset] {
            let (next, actions) = PanelPageMachine.step(PanelPageMachine(), event)
            XCTAssertEqual(next.state, .idle, "[PANEL-30] \(event)")
            XCTAssertEqual(actions, [], "[PANEL-30] \(event) with nothing asked does nothing")
        }
    }

    // MARK: Asking

    func testAValidReplyIsKnown() {
        let (next, actions) = PanelPageMachine.step(step(PanelPageMachine(), .activate(seq: 3)), .reply(ok(3)))
        XCTAssertEqual(next.state, .known(example), "[PANEL-30]")
        XCTAssertEqual(next.page?.actionTitle, "Open docs.swift.org on Mac", "[PANEL-31] the host, verbatim")
        XCTAssertEqual(actions, [])
    }

    func testAStaleReplyChangesNothing() {
        let asking = step(PanelPageMachine(), .activate(seq: 3), .tick(seq: 4))
        for reply in [ok(3), refused(3, "no_page"), ok(5)] {
            let (next, actions) = PanelPageMachine.step(asking, .reply(reply))
            XCTAssertEqual(next, asking, "[PANEL-30] seq \(reply.seq) is not the newest request")
            XCTAssertEqual(actions, [])
        }
    }

    func testEveryRefusalButBusyClearsThePage() {
        for code in ["no_page", "locked", "screen_off", "disabled", "not_available", "something_new"] {
            let asking = step(known, .tick(seq: 2))
            XCTAssertEqual(asking.page, example, "[PANEL-30] the page stays on show while asking")
            let (next, _) = PanelPageMachine.step(asking, .reply(refused(2, code)))
            XCTAssertEqual(next.state, .none, "[PANEL-30] \(code)")
            XCTAssertNil(next.page, "[PANEL-31] \(code) leaves the plain app row")
        }
    }

    func testBusyKeepsThePageOnShow() {
        let (next, _) = PanelPageMachine.step(step(known, .tick(seq: 2)), .reply(refused(2, "busy")))
        XCTAssertEqual(next.state, .known(example), "[PANEL-30] busy never blinks the row")
        let (empty, _) = PanelPageMachine.step(step(PanelPageMachine(), .activate(seq: 1)),
                                              .reply(refused(1, "busy")))
        XCTAssertEqual(empty.state, .none, "[PANEL-30] busy with nothing shown is None")
    }

    func testAURLTheRuleRefusesIsNone() {
        for url in ["file:///etc/hosts", "javascript:alert(1)", "http://localhost:8080/", "https://"] {
            let (next, _) = PanelPageMachine.step(step(known, .tick(seq: 2)), .reply(ok(2, url)))
            XCTAssertEqual(next.state, .none, "[PANEL-30] \(url) is never offered")
        }
    }

    func testTicksAskAgainKeepingTheAnswerOnShow() {
        let (asking, actions) = PanelPageMachine.step(known, .tick(seq: 2))
        XCTAssertEqual(asking.state, .asking(seq: 2, shown: example), "[PANEL-30] [PANEL-29] no flicker")
        XCTAssertEqual(actions, [.send(seq: 2)])
        let (again, more) = PanelPageMachine.step(asking, .tick(seq: 3))
        XCTAssertEqual(again.state, .asking(seq: 3, shown: example), "[PANEL-30] an unanswered ask is replaced")
        XCTAssertEqual(more, [.send(seq: 3)])
        let none = step(PanelPageMachine(), .activate(seq: 1), .reply(refused(1, "no_page")))
        let (fromNone, sent) = PanelPageMachine.step(none, .tick(seq: 2))
        XCTAssertEqual(fromNone.state, .asking(seq: 2, shown: nil), "[PANEL-30]")
        XCTAssertEqual(sent, [.send(seq: 2)])
    }

    func testActivateWhileReadingSendsNothing() {
        for machine in [step(PanelPageMachine(), .activate(seq: 1)), known,
                        step(PanelPageMachine(), .activate(seq: 1), .reply(refused(1, "no_page")))] {
            let (next, actions) = PanelPageMachine.step(machine, .activate(seq: 9))
            XCTAssertEqual(next, machine, "[PANEL-30] already reading")
            XCTAssertEqual(actions, [])
        }
    }

    func testKnownAndNoneIgnoreAReply() {
        for machine in [known, step(PanelPageMachine(), .activate(seq: 1), .reply(refused(1, "no_page")))] {
            let (next, actions) = PanelPageMachine.step(machine, .reply(ok(1)))
            XCTAssertEqual(next, machine, "[PANEL-30] a second reply to an answered seq is stale")
            XCTAssertEqual(actions, [])
        }
    }

    // MARK: Leaving

    func testDeactivateAndResetDropThePageFromEveryState() {
        let states = [step(PanelPageMachine(), .activate(seq: 1)), known, step(known, .tick(seq: 2)),
                      step(PanelPageMachine(), .activate(seq: 1), .reply(refused(1, "no_page")))]
        for machine in states {
            for event: PanelPageMachine.Event in [.deactivate, .reset] {
                let (next, actions) = PanelPageMachine.step(machine, event)
                XCTAssertEqual(next.state, .idle, "[PANEL-30] \(event) from \(machine.state)")
                XCTAssertNil(next.page, "[PANEL-30] no page outlives the open card")
                XCTAssertEqual(actions, [])
                // A reply in flight when the card closed is stale.
                XCTAssertEqual(PanelPageMachine.step(next, .reply(ok(2))).0.state, .idle)
            }
        }
    }

    func testTheMutationReturnsTheStepsActions() {
        var machine = PanelPageMachine()
        XCTAssertEqual(machine.handle(.activate(seq: 4)), [.send(seq: 4)], "[PANEL-30]")
        XCTAssertEqual(machine.handle(.reply(ok(4))), [])
        XCTAssertEqual(machine.page, example)
    }

    // MARK: The reply and the page

    func testTheReplyCarriesATrimmedCappedTitle() throws {
        let long = String(repeating: "a", count: 300)
        let reply = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 4, "ok": true, "url": "https://example.com", "exact": true,
            "title": "  \(long)  "])))
        XCTAssertEqual(reply.title?.count, PageFrontReply.maxTitle, "[PANEL-31] at most 120 characters")
        XCTAssertEqual(PageFrontReply.maxTitle, 120)
        let blank = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 4, "ok": true, "url": "https://example.com", "title": "   "])))
        XCTAssertNil(blank.title, "[PANEL-31] a blank title is none")
        let refusedWithTitle = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 4, "ok": false, "code": "locked", "title": "x"])))
        XCTAssertNil(refusedWithTitle.title, "[PANEL-30] a refusal carries no title")
    }

    func testTheNewCodesAreClosedTokens() {
        XCTAssertEqual(refused(1, "locked").closedCode, "locked", "[PANEL-30]")
        XCTAssertEqual(refused(1, "screen_off").closedCode, "screen_off", "[PANEL-30]")
        XCTAssertEqual(refused(1, "https://leak.example").closedCode, "other", "[PANEL-30]")
    }

    func testAPageNeedsAnOpenableURL() {
        XCTAssertEqual(FrontPage(reply: ok(1, "https://www.example.com/path?q=1", title: nil))?.host,
                       "www.example.com", "[PANEL-31] the host as the URL names it")
        XCTAssertNil(FrontPage(reply: ok(1, "http://127.0.0.1/")), "[PANEL-30]")
        XCTAssertNil(FrontPage(reply: refused(1, "no_page")), "[PANEL-30]")
        XCTAssertEqual(FrontPage(reply: ok(1))?.actionTitle, "Open docs.swift.org on Mac", "[PANEL-31]")
    }

    // MARK: Settings ▸ <Phone> ▸ Browser

    func testTheSwitchChangesOnlyWhileConnected() {
        let connected = PageSettingState(isOn: true, connected: true)
        XCTAssertTrue(connected.isEnabled, "[SET-DEV-27]")
        XCTAssertNil(connected.hint)
        let away = PageSettingState(isOn: true, connected: false)
        XCTAssertFalse(away.isEnabled, "[SET-DEV-27] the phone owns the switch")
        XCTAssertEqual(away.hint, "Connect this phone to change this setting.", "[SET-DEV-27]")
        XCTAssertEqual(PageSettingState.label, "Read the page open in the phone's browser", "[SET-DEV-27]")
    }

    func testTheFooterSaysWhenAndWhatIsRead() {
        for on in [true, false] {
            let footer = PageSettingState.footerText(isOn: on, connected: true)
            XCTAssertTrue(footer.contains("While this is on and the phone is connected and unlocked"),
                          "[SET-DEV-27]")
            XCTAssertTrue(footer.contains("Phone ▸ Recent Pages keeps the pages you view in memory"),
                          "[SET-DEV-27] [MENU-22] the passive pages are named")
            XCTAssertTrue(footer.contains("Private tabs are never read"), "[SET-DEV-27]")
            XCTAssertTrue(footer.contains("nothing is saved"), "[SET-DEV-27]")
        }
        XCTAssertNotEqual(PageSettingState.footerText(isOn: true, connected: true),
                          PageSettingState.footerText(isOn: false, connected: true))
    }
}
