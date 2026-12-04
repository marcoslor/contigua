// Open Page on Mac's request (docs/specs/app-windows.md WIN-84): every state ×
// event of PageFrontMachine, the URL rule the Mac opens by, and the reply's
// decoding.

import Foundation
import XCTest
@testable import ContiguaCore

final class PageFrontMachineTests: XCTestCase {
    private func requesting(_ seq: Int) -> PageFrontMachine {
        PageFrontMachine.step(PageFrontMachine(), .trigger(seq: seq)).0
    }

    // MARK: Idle

    func testATriggerFromIdleSendsAndStartsTheDeadline_WIN81() {
        let (next, actions) = PageFrontMachine.step(PageFrontMachine(), .trigger(seq: 7))
        XCTAssertEqual(next.state, .requesting(seq: 7), "[WIN-84]")
        XCTAssertTrue(next.isRequesting)
        XCTAssertEqual(actions, [.send(seq: 7), .startTimer(seq: 7)], "[WIN-84] one page.front, one 3 s deadline")
        XCTAssertEqual(PageFrontMachine.timeout, .seconds(3))
    }

    func testIdleIgnoresEverythingButATrigger_WIN81() {
        let idle = PageFrontMachine()
        for event: PageFrontMachine.Event in [.reply(seq: 1, url: "https://example.com", code: nil),
                                              .reply(seq: 1, url: nil, code: "no_page"),
                                              .timeout(seq: 1), .disconnected, .windowClosed] {
            let (next, actions) = PageFrontMachine.step(idle, event)
            XCTAssertEqual(next.state, .idle, "[WIN-84] \(event)")
            XCTAssertEqual(actions, [], "[WIN-84] \(event) with nothing out does nothing")
        }
    }

    // MARK: Requesting

    func testADuplicateTriggerWhileRequestingSendsNothing_WIN81() {
        let (next, actions) = PageFrontMachine.step(requesting(3), .trigger(seq: 4))
        XCTAssertEqual(next.state, .requesting(seq: 3), "[WIN-84] the first request stays the one out")
        XCTAssertEqual(actions, [], "[WIN-84] a second pick sends nothing")
    }

    func testAValidReplyOpensTheURL_WIN81() throws {
        let (next, actions) = PageFrontMachine.step(requesting(3),
                                                    .reply(seq: 3, url: "https://example.com/a?b=1", code: nil))
        XCTAssertEqual(next.state, .idle)
        let url = try XCTUnwrap(URL(string: "https://example.com/a?b=1"))
        XCTAssertEqual(actions, [.openURL(url), .clearBusy], "[WIN-84] the page opens, no pill")
    }

    func testNoPageShowsItsOwnNotice_WIN81() {
        let (next, actions) = PageFrontMachine.step(requesting(3), .reply(seq: 3, url: nil, code: "no_page"))
        XCTAssertEqual(next.state, .idle)
        XCTAssertEqual(actions, [.showNotice(.noPage), .clearBusy])
        XCTAssertEqual(PageFrontNotice.noPage.text, "This tab has no page to open.")
    }

    func testEveryOtherFailureSaysItCouldNotRead_WIN81() {
        for code in ["no_window", "busy", "disabled", "not_available", "failed", "something_new"] {
            let (next, actions) = PageFrontMachine.step(requesting(3), .reply(seq: 3, url: nil, code: code))
            XCTAssertEqual(next.state, .idle, code)
            XCTAssertEqual(actions, [.showNotice(.failed), .clearBusy], "[WIN-84] \(code)")
        }
        XCTAssertEqual(PageFrontNotice.failed.text, "Couldn't read this page.")
    }

    func testAURLTheRuleRefusesIsAFailureNeverAnOpen_WIN81() {
        for url in ["file:///etc/hosts", "javascript:alert(1)", "http://localhost:8080/", "https://", nil] {
            let (_, actions) = PageFrontMachine.step(requesting(3), .reply(seq: 3, url: url, code: nil))
            XCTAssertEqual(actions, [.showNotice(.failed), .clearBusy], "[WIN-84] \(url ?? "nil")")
        }
    }

    func testAStaleReplyChangesNothing_WIN81() {
        let machine = requesting(5)
        for event: PageFrontMachine.Event in [.reply(seq: 4, url: "https://example.com", code: nil),
                                              .reply(seq: 6, url: nil, code: "no_page"),
                                              .timeout(seq: 4)] {
            let (next, actions) = PageFrontMachine.step(machine, event)
            XCTAssertEqual(next, machine, "[WIN-84] \(event) is stale")
            XCTAssertEqual(actions, [])
        }
    }

    func testTheDeadlineSaysItCouldNotRead_WIN81() {
        let (next, actions) = PageFrontMachine.step(requesting(2), .timeout(seq: 2))
        XCTAssertEqual(next.state, .idle)
        XCTAssertEqual(actions, [.showNotice(.failed), .clearBusy], "[WIN-84] no answer within 3 s")
        // A reply after the deadline is late: nothing opens.
        let (late, lateActions) = PageFrontMachine.step(next, .reply(seq: 2, url: "https://example.com", code: nil))
        XCTAssertEqual(late.state, .idle)
        XCTAssertEqual(lateActions, [], "[WIN-84] a late reply opens nothing")
    }

    func testADropOrACloseEndsTheRequestWithNoPill_WIN81() {
        for event: PageFrontMachine.Event in [.disconnected, .windowClosed] {
            let (next, actions) = PageFrontMachine.step(requesting(9), event)
            XCTAssertEqual(next.state, .idle, "\(event)")
            XCTAssertEqual(actions, [.clearBusy], "[WIN-84] \(event): nobody waits for a pill")
        }
    }

    func testHandleIsTheStepAsAMutation_WIN81() {
        var machine = PageFrontMachine()
        XCTAssertEqual(machine.handle(.trigger(seq: 1)), [.send(seq: 1), .startTimer(seq: 1)])
        XCTAssertEqual(machine.handle(.trigger(seq: 2)), [])
        XCTAssertEqual(machine.handle(.reply(seq: 1, url: nil, code: "no_page")), [.showNotice(.noPage), .clearBusy])
        XCTAssertEqual(machine.state, .idle)
    }

    // MARK: The URL rule

    func testTheRuleOpensWebPagesOnTheNetwork_WIN81() {
        for raw in ["https://example.com", "http://example.com/a/b?c=d#e", "  https://example.com/x  ",
                    "HTTPS://Example.com/", "http://192.168.1.20:8080/", "http://10.0.0.5/",
                    "http://printer.local/", "https://user@example.com/", "http://[fe80::1]/",
                    "https://127.example.com/", "https://localhost.example.com/"] {
            XCTAssertNotNil(PageFrontURL.validate(raw), "[WIN-84] \(raw) is a page the Mac may open")
        }
    }

    func testTheRuleRefusesEveryOtherScheme_WIN81() {
        for raw in ["file:///Users/a/secret.txt", "javascript:alert(1)", "contigua://open?url=x",
                    "intent://scan/#Intent;scheme=zxing;end", "ftp://example.com/", "mailto:a@b.c",
                    "data:text/html,hi", "about:blank", "chrome://settings", "https:example.com",
                    "http:/example.com", "example.com"] {
            XCTAssertNil(PageFrontURL.validate(raw), "[WIN-84] \(raw) never opens")
        }
    }

    func testTheRuleRefusesEmptyHostlessSpacedAndOversizedURLs_WIN81() {
        XCTAssertNil(PageFrontURL.validate(nil))
        XCTAssertNil(PageFrontURL.validate(""))
        XCTAssertNil(PageFrontURL.validate("   "))
        XCTAssertNil(PageFrontURL.validate("https://"))
        XCTAssertNil(PageFrontURL.validate("https:///path"))
        XCTAssertNil(PageFrontURL.validate("https://exa mple.com/"))
        XCTAssertNil(PageFrontURL.validate("https://example.com/\u{0007}"))
        XCTAssertNil(PageFrontURL.validate("https://example.com/a\nb"))
        let long = "https://example.com/" + String(repeating: "a", count: PageFrontURL.maxBytes)
        XCTAssertNil(PageFrontURL.validate(long), "[WIN-84] more than 8 KiB")
        let fits = "https://example.com/" + String(repeating: "a", count: PageFrontURL.maxBytes - 20)
        XCTAssertNotNil(PageFrontURL.validate(fits), "[WIN-84] exactly 8 KiB still opens")
    }

    func testTheRuleRefusesEveryLoopbackSpelling_WIN81() {
        for raw in ["http://localhost/", "http://LOCALHOST:3000/", "http://localhost./",
                    "http://app.localhost/", "http://127.0.0.1/", "http://127.1.2.3:8080/",
                    "http://127.1/", "http://0x7f.0.0.1/", "http://2130706433/", "http://0177.0.0.1/",
                    "http://0.0.0.0/", "http://0/", "http://[::1]/", "http://[::]/",
                    "http://[0:0:0:0:0:0:0:1]/", "http://[::ffff:127.0.0.1]/",
                    "http://%6c%6fcalhost/"] {
            XCTAssertNil(PageFrontURL.validate(raw), "[WIN-84] \(raw) names the Mac itself")
        }
    }

    // MARK: The reply

    func testTheReplyDecodesBothShapes_WIN81() throws {
        let ok = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 4, "ok": true, "url": "https://example.com", "exact": true])))
        XCTAssertEqual(ok, PageFrontReply(seq: 4, ok: true, url: "https://example.com", exact: true))
        XCTAssertEqual(ok.closedCode, "ok")
        let failed = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 5, "stream": 3, "ok": false, "code": "no_page"])))
        XCTAssertEqual(failed, PageFrontReply(seq: 5, stream: 3, ok: false, code: "no_page"))
        XCTAssertEqual(failed.closedCode, "no_page")
        let odd = try XCTUnwrap(PageFrontReply(message: JSONMessage(raw: [
            "t": "page.front", "seq": 6, "ok": false, "code": "https://leak.example"])))
        XCTAssertEqual(odd.closedCode, "other", "[WIN-84] a code outside the closed set is never logged")
        XCTAssertNil(PageFrontReply(message: JSONMessage(raw: ["t": "page.front", "ok": true])), "no seq")
        XCTAssertNil(PageFrontReply(message: JSONMessage(raw: ["t": "page.front", "seq": 1])), "no ok")
    }

    func testAnAppListEntryIsABrowserOnlyWhenItSaysSo_WIN81() throws {
        let plain = try XCTUnwrap(AppInfo(json: ["pkg": "com.example.notes", "label": "Notes"]))
        XCTAssertFalse(plain.browser, "[WIN-84] a phone that says nothing lists no browser")
        let browser = try XCTUnwrap(AppInfo(json: ["pkg": "org.example.browser", "label": "Browser",
                                                   "browser": true]))
        XCTAssertTrue(browser.browser)
    }
}
