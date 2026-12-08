// WindowHostWire v1's typed control payloads (docs/PROTOCOL.md §"Local: window
// host"): every message round trips, and every decoder refuses a payload whose
// `"t"` names another message or is missing.

import XCTest
@testable import ContiguaCore

final class WindowHostControlMessagesTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Every message carries "t" and round trips

    func testEveryMessageEncodesItsOwnTToken() throws {
        let attach = WindowHostAttach(
            stream: 7, kind: .app, pkg: "com.example", activity: "Main", deviceId: "dev",
            title: "Title", label: "Example", style: "framed", density: 1, onTop: true,
            frame: WindowHostFrameRect(x: 1, y: 2, w: 3, h: 4), key: false, agent: true,
            displayId: 4, phoneName: "Phone", online: true, linkPhase: "up", maxWindows: 5,
            phoneWidth: 1080, phoneHeight: 2340, phoneDpi: 420, streamStrategy: "present=immediate")
        let messages: [(WindowHostControl, WindowHostControlType)] = [
            (
                .hello(
                    WindowHostHello(
                        deviceId: "dev", pkg: "pkg", pid: 9, token: "t",
                        automatic: true, agent: false)), .hello
            ),
            (
                .welcome(
                    WindowHostWelcome(
                        hostPid: 2, phoneName: "P", online: true,
                        linkPhase: "up", maxWindows: 4)), .welcome
            ),
            (.reject(WindowHostReject(reason: .badVersion)), .reject),
            (.openedAck(WindowHostOpenedAck(stream: 3)), .windowOpenedAck),
            (.windowClosed(WindowHostWindowClosed(stream: 3, cause: .person)), .windowClosed),
            (.oneStream(.windowFocused, stream: 3), .windowFocused),
            (.oneStream(.windowResigned, stream: 3), .windowResigned),
            (.oneStream(.windowKeyframe, stream: 3), .windowKeyframe),
            (.oneStream(.windowPause, stream: 3), .windowPause),
            (.oneStream(.windowResume, stream: 3), .windowResume),
            (.oneStream(.windowOpenAdditional, stream: 3), .windowOpenAdditional),
            (.oneStream(.windowContinueOnPhone, stream: 3), .windowContinueOnPhone),
            (.oneStream(.windowPageFront, stream: 3), .windowPageFront),
            (.occluded(WindowHostOccluded(stream: 3, occluded: true)), .windowOccluded),
            (.resize(WindowHostResize(stream: 3, w: 900, h: 600, density: 1.5)), .windowResize),
            (.frameDiscarded(WindowHostFrameDiscarded(stream: 3, count: 2)), .windowFrameDiscarded),
            (
                .chromeState(
                    WindowHostChromeStateMessage(
                        stream: 3,
                        state: WindowHostChromeState(
                            style: "framed", density: 1, onTop: false,
                            liveText: true, fullScreen: false,
                            hideDelay: "short"))), .windowChromeState
            ),
            (.appControl(WindowHostAppControl(.appReopen)), .appReopen),
            (.appControl(WindowHostAppControl(.appQuit)), .appQuit),
            (.pong(WindowHostPong(n: 3)), .pong),
            (.attach(attach), .windowAttach),
            (.detach(WindowHostDetach(stream: 3, reason: "closed")), .windowDetach),
            (.raise(WindowHostRaise(stream: 3, key: false)), .windowRaise),
            (.close(WindowHostClose(stream: 3)), .windowClose),
            (.retitle(WindowHostRetitle(stream: 3, title: "T", label: "L")), .windowRetitle),
            (.still(WindowHostStill(stream: 3, still: true)), .windowStill),
            (.resizeAck(WindowHostResizeAck(stream: 3, w: 900, h: 600)), .windowResizeAck),
            (
                .setContentSize(WindowHostSetContentSize(stream: 3, w: 400, h: 800)),
                .windowSetContentSize
            ),
            (
                .sessionState(
                    WindowHostSessionState(
                        linkPhase: "up", phoneName: "P", maxWindows: 4,
                        online: true)), .sessionState
            ),
            (
                .settingsSync(
                    WindowHostSettingsSync(
                        defaultDensity: 1, pkgDensity: nil, showTouches: true, revealDelay: "short",
                        hover: true, secondaryClick: "longPress", streamStrategy: "default")), .settingsSync
            ),
            (.ping(WindowHostPing(n: 11)), .ping),
            (.shutdown(WindowHostShutdown()), .hostShutdown),
        ]
        for (control, type) in messages {
            let data = try control.encode()
            XCTAssertEqual(object(data)["t"] as? String, type.rawValue, "\(type)")
            XCTAssertEqual(WindowHostControl.token(in: data), type)
            let decoded = try WindowHostControl.decode(data)
            XCTAssertEqual(decoded, control, "\(type)")
            XCTAssertEqual(decoded.type, type)
        }
    }

    // MARK: Discriminator failures

    func testAMessageWithAnotherTokenDoesNotDecode() throws {
        let data = Data(#"{"t":"window.detach","stream":3,"reason":"closed"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WindowHostClose.self, from: data))
        XCTAssertThrowsError(try JSONDecoder().decode(WindowHostOpenedAck.self, from: data))
    }

    func testAMessageWithoutATokenDoesNotDecode() {
        let data = Data(#"{"stream":3}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WindowHostClose.self, from: data))
        XCTAssertThrowsError(try WindowHostControl.decode(data))
        XCTAssertNil(WindowHostControl.token(in: data))
    }

    func testAStreamControlOnlyAcceptsTheOneStreamTokens() throws {
        let close = Data(#"{"t":"window.close","stream":3}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WindowHostStreamControl.self, from: close))
        let pause = Data(#"{"t":"window.pause","stream":3}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(WindowHostStreamControl.self, from: pause),
            WindowHostStreamControl(.windowPause, stream: 3))
    }

    func testAnAppControlOnlyAcceptsReopenAndQuit() throws {
        let hello = Data(#"{"t":"hello"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WindowHostAppControl.self, from: hello))
        let reopen = Data(#"{"t":"app.reopen"}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(WindowHostAppControl.self, from: reopen),
            WindowHostAppControl(.appReopen))
    }

    func testAnUnknownTokenIsNotAControlMessage() {
        XCTAssertThrowsError(try WindowHostControl.decode(Data(#"{"t":"nope"}"#.utf8)))
    }

    // MARK: Values

    func testTheCloseCauseIsTheWireToken() throws {
        let encoded = try JSONEncoder().encode(WindowHostWindowClosed(stream: 1, cause: .person))
        let object = (try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        XCTAssertEqual(object["t"] as? String, "window.closed")
        XCTAssertEqual(object["stream"] as? Int, 1)
        XCTAssertEqual(object["cause"] as? String, "person")
    }

    func testAnAttachCarriesTheWindowsFirstFacts() throws {
        let attach = WindowHostAttach(
            stream: 5, kind: .app, pkg: "com.example", deviceId: "dev", title: "T", label: "L",
            style: "framed", density: 1.25, onTop: true, key: false, agent: true)
        XCTAssertEqual(try roundTrip(attach), attach)
        XCTAssertEqual(attach.kind, .app)
        XCTAssertFalse(attach.key)
        XCTAssertTrue(attach.agent)
    }

    func testTheStrategyTravelsAsItsThreeTokens() {
        let strategy = MacStreamStrategy(present: .paced, pixels: .panel, net: .video)
        XCTAssertEqual(MacStreamStrategy(wireValue: strategy.wireValue), strategy)
        XCTAssertEqual(MacStreamStrategy(wireValue: "nonsense"), MacStreamStrategy())
    }
}
