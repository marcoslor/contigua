// [WIN-45, WIN-89] What the Mac does with one `window.task`: the same app's
// task follows the New-item rule; another app's task gets that app's own
// window, raised when it has one, opened first otherwise.

import XCTest
@testable import ContiguaCore

final class TaskArrivalPolicyTests: XCTestCase {
    private let chrome = "com.android.chrome"
    private let youtube = "com.google.android.youtube"

    private func item(multi: Bool = true, opening: Bool = false, windows: Int = 1, cap: Int = 4,
                      link: PhoneLinkPhase = .up) -> NewWindowItem {
        NewWindowItem.make(app: "YouTube", windowCount: windows, multi: multi, opening: opening, cap: cap, link: link)
    }

    private func decide(taskId: Int = 42, source: String? = "com.android.chrome", pkg: String = "com.google.android.youtube",
                        target: Bool? = nil, appWindows: Int = 0, newWindow: NewWindowItem? = nil,
                        windows: Int = 1, cap: Int = 4, link: PhoneLinkPhase = .up) -> TaskArrivalDecision {
        TaskArrivalPolicy.decide(taskId: taskId, sourcePkg: source, pkg: pkg, app: "YouTube",
                                 targetOpen: target, appWindowCount: appWindows,
                                 newWindow: newWindow ?? item(multi: false, windows: windows, cap: cap, link: link),
                                 windowCount: windows, cap: cap, link: link)
    }

    func testWIN89AnotherAppWithNoWindowOpensItsFirstEvenWhenItOpensOneWindow() {
        XCTAssertEqual(decide(), .adoptFirst)
    }

    func testWIN89AnotherAppWithAWindowIsRaised() {
        XCTAssertEqual(decide(appWindows: 1), .raise)
    }

    func testWIN89ATargetStreamRaisesThatWindowAndAdoptsNothing() {
        XCTAssertEqual(decide(target: true, appWindows: 1), .raise)
        XCTAssertEqual(decide(target: true), .raise)
        // The target closed meanwhile and the app has no window: nothing.
        XCTAssertEqual(decide(target: false), .ignore)
        XCTAssertEqual(decide(target: false, appWindows: 1), .raise)
    }

    func testWIN89AtTheCapNoWindowAndTheDeckSaysWhy() {
        XCTAssertEqual(decide(windows: 4, cap: 4), .atCap("Close a window to open YouTube."))
        XCTAssertEqual(TaskArrivalPolicy.crossAppCapSentence(app: "Maps"), "Close a window to open Maps.")
    }

    func testWIN89ADownLinkSendsNothing() {
        XCTAssertEqual(decide(link: .reconnecting), .ignore)
    }

    func testWIN89ANoTaskOrNoPackageIsIgnored() {
        XCTAssertEqual(decide(taskId: 0), .ignore)
        XCTAssertEqual(decide(pkg: ""), .ignore)
    }

    func testWIN45TheSameAppKeepsTheNewItemRule() {
        let multi = item(multi: true)
        XCTAssertEqual(decide(source: chrome, pkg: chrome, appWindows: 1, newWindow: multi), .adoptAnother)
        XCTAssertEqual(decide(source: chrome, pkg: chrome, appWindows: 1, newWindow: item(multi: false)), .ignore)
        XCTAssertEqual(decide(source: chrome, pkg: chrome, appWindows: 1, newWindow: item(opening: true)), .ignore)
        XCTAssertEqual(decide(source: chrome, pkg: chrome, appWindows: 1, newWindow: item(link: .reconnecting)), .ignore)
        XCTAssertEqual(decide(source: chrome, pkg: chrome, appWindows: 1, newWindow: item(windows: 4, cap: 4)),
                       .atCap("Close a YouTube window to open another."))
    }

    func testWIN45AReportFromAClosedWindowOfTheSameAppKeepsTheNewItemRule() {
        XCTAssertEqual(decide(source: nil, pkg: chrome, appWindows: 1, newWindow: item(multi: true)), .adoptAnother)
        XCTAssertEqual(decide(source: nil, pkg: chrome, appWindows: 0, newWindow: item(multi: true)), .adoptFirst)
    }

    func testWIN89UnrememberedFirstWindowStaysOnSourceScreen() {
        let secondMonitor = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let source = CGRect(x: 2000, y: 200, width: 900, height: 600)
        let placed = TaskArrivalPlacement.frame(size: CGSize(width: 900, height: 600),
                                                source: source, screen: secondMonitor,
                                                sourceFloating: false)
        XCTAssertTrue(secondMonitor.contains(placed), "stays on the source window's display")
        XCTAssertEqual(placed.minX, source.minX + TaskArrivalPlacement.cascadeOffset)
        XCTAssertEqual(placed.maxY, source.maxY - TaskArrivalPlacement.cascadeOffset)
    }

    func testWIN89FloatingSourcePlacesNewWindowBesideItWhenRoomExists() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let floatingLeft = CGRect(x: 100, y: 400, width: 900, height: 600)
        let right = TaskArrivalPlacement.frame(size: CGSize(width: 900, height: 600),
                                               source: floatingLeft, screen: screen,
                                               sourceFloating: true)
        XCTAssertEqual(right.minX, floatingLeft.maxX + TaskArrivalPlacement.sideGap)
        XCTAssertFalse(right.intersects(floatingLeft), "not buried behind the floating window")

        let floatingRight = CGRect(x: 1500, y: 400, width: 900, height: 600)
        let left = TaskArrivalPlacement.frame(size: CGSize(width: 900, height: 600),
                                              source: floatingRight, screen: screen,
                                              sourceFloating: true)
        XCTAssertEqual(left.maxX, floatingRight.minX - TaskArrivalPlacement.sideGap)
        XCTAssertFalse(left.intersects(floatingRight))

        // Narrow screen with no side room falls back to a clamped cascade.
        let narrow = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let wideSource = CGRect(x: 100, y: 100, width: 900, height: 600)
        let fallback = TaskArrivalPlacement.frame(size: CGSize(width: 900, height: 600),
                                                  source: wideSource, screen: narrow,
                                                  sourceFloating: true)
        XCTAssertTrue(narrow.contains(fallback))
    }
}
