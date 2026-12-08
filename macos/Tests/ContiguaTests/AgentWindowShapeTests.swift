// MCP-100/MCP-101 (plan T12): an agent's new window takes the phone's shape,
// and the person's own resize or density change hands it back for good.
// MCP-121: or the tall shape, the phone's dp width and twice its dp height.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class AgentWindowShapeTests: XCTestCase {
    private func encoder(align: Int) -> EncoderSpec {
        EncoderSpec(widthAlign: align, heightAlign: align, maxWidth: 4096, maxHeight: 4096,
                    maxPixelsAt60: 4096 * 2304)
    }

    private func shape(_ w: Int, _ h: Int, _ dpi: Int, align: Int = 2, kind: MCPWindowShape = .phone,
                       visible: CGSize = CGSize(width: 3000, height: 3000),
                       chrome: CGSize = .zero) -> AgentWindowShape? {
        AgentWindowShape.make(screenWidth: w, screenHeight: h, screenDpi: dpi, kind: kind,
                              encoder: encoder(align: align), visible: visible, chrome: chrome)
    }

    /// The API 36 emulator's software AVC encoder (#395 spike 1): 2048×2048,
    /// align 2, about 1 MP at 60 fps.
    private let emulatorEncoder = EncoderSpec(widthAlign: 2, heightAlign: 2, maxWidth: 2048, maxHeight: 2048,
                                              maxPixelsAt60: 1_048_576)

    // MARK: Geometry (MCP-100)

    func testA1080x2340PhoneAt450Dpi_MCP100() throws {
        let two = try XCTUnwrap(shape(1080, 2340, 450, align: 2))
        XCTAssertEqual(two.pixels, CGSize(width: 590, height: 1280))
        XCTAssertEqual(two.dpi, 246)
        XCTAssertEqual(two.points, CGSize(width: 384, height: 832))
        let sixteen = try XCTUnwrap(shape(1080, 2340, 450, align: 16))
        XCTAssertEqual(sixteen.pixels, CGSize(width: 576, height: 1280))
        XCTAssertEqual(sixteen.dpi, 240)
        XCTAssertEqual(sixteen.points, CGSize(width: 384, height: 832))
    }

    func testA1440x3120PhoneAt600Dpi_MCP100() throws {
        let shape = try XCTUnwrap(shape(1440, 3120, 600, align: 2))
        XCTAssertEqual(shape.pixels, CGSize(width: 590, height: 1280))
        XCTAssertEqual(shape.dpi, 246)
        XCTAssertEqual(shape.points, CGSize(width: 384, height: 832))
    }

    func testALandscapeReportIsTurnedPortrait_MCP100() throws {
        XCTAssertEqual(try XCTUnwrap(shape(2340, 1080, 450)), try XCTUnwrap(shape(1080, 2340, 450)))
    }

    func testTheWindowFitsTheVisibleFrame_MCP100() throws {
        let shape = try XCTUnwrap(shape(1080, 2340, 450, visible: CGSize(width: 1280, height: 775),
                                        chrome: CGSize(width: 0, height: 43)))
        XCTAssertEqual(shape.points.height, 732)
        XCTAssertEqual(shape.points.width, 338)
        // The stream is still the phone's: the points only scale the picture.
        XCTAssertEqual(shape.pixels, CGSize(width: 590, height: 1280))
        XCTAssertEqual(shape.dpi, 246)
    }

    func testAPhoneWithNoScreenReportGetsNoShape_MCP100() {
        XCTAssertNil(shape(0, 0, 0))
    }

    // MARK: The tall shape (MCP-121)

    /// [MCP-121] Twice the dp height at a 2560 px cap keeps the phone shape's
    /// density: 590×2560 at 246 dpi, 384×1664 dp (576×2560 at 240 on an
    /// encoder that aligns to 16, or with no encoder report).
    func testATallShapeOnA1080x2340PhoneAt450Dpi_MCP121() throws {
        let two = try XCTUnwrap(shape(1080, 2340, 450, align: 2, kind: .tall))
        XCTAssertEqual(two.kind, .tall)
        XCTAssertEqual(two.pixels, CGSize(width: 590, height: 2560))
        XCTAssertEqual(two.dpi, 246)
        XCTAssertEqual(two.points, CGSize(width: 384, height: 1664))
        let sixteen = try XCTUnwrap(shape(1080, 2340, 450, align: 16, kind: .tall))
        XCTAssertEqual(sixteen.pixels, CGSize(width: 576, height: 2560))
        XCTAssertEqual(sixteen.dpi, 240)
        let noReport = try XCTUnwrap(AgentWindowShape.make(
            screenWidth: 1080, screenHeight: 2340, screenDpi: 450, kind: .tall, encoder: nil,
            visible: CGSize(width: 3000, height: 3000), chrome: .zero))
        XCTAssertEqual(noReport.pixels, CGSize(width: 576, height: 2560))
        XCTAssertEqual(noReport.dpi, 240)
    }

    /// [MCP-121] The width stays the phone's dp width, so no tablet layout:
    /// the tall shape has the phone shape's width in dp and its dpi, and
    /// twice its height.
    func testATallShapeKeepsThePhonesDpWidth_MCP121() throws {
        for (w, h, dpi) in [(1080, 2340, 450), (1440, 3120, 600), (1080, 2400, 420)] {
            let phone = try XCTUnwrap(shape(w, h, dpi))
            let tall = try XCTUnwrap(shape(w, h, dpi, kind: .tall))
            XCTAssertEqual(tall.points.width, phone.points.width, "\(w)×\(h)@\(dpi)")
            XCTAssertEqual(tall.points.height, (phone.points.height * 2).rounded(), accuracy: 1, "\(w)×\(h)@\(dpi)")
            XCTAssertEqual(tall.dpi, phone.dpi, "\(w)×\(h)@\(dpi): the phone shape's density")
            XCTAssertEqual(tall.pixels.width, phone.pixels.width, "\(w)×\(h)@\(dpi)")
            XCTAssertEqual(max(tall.pixels.width, tall.pixels.height), 2560, "\(w)×\(h)@\(dpi): the cap")
        }
    }

    /// [MCP-121] The emulator's 2048 limit clamps the tall stream with the
    /// aspect kept: 1080×2400 at 420 dpi → 460×2048 at 179 dpi (411×1829 dp).
    func testATallShapeIsClampedByA2048Encoder_MCP121() throws {
        let tall = try XCTUnwrap(AgentWindowShape.make(
            screenWidth: 1080, screenHeight: 2400, screenDpi: 420, kind: .tall, encoder: emulatorEncoder,
            visible: CGSize(width: 3000, height: 3000), chrome: .zero))
        XCTAssertEqual(tall.pixels, CGSize(width: 460, height: 2048))
        XCTAssertEqual(tall.dpi, 179)
        XCTAssertEqual(tall.points, CGSize(width: 411, height: 1829))
    }

    /// [MCP-121] [CONV-MAC-12] 384×1664 pt never fits a laptop screen: it
    /// shrinks with the aspect kept (775 pt visible, 43 pt chrome →
    /// 169×732 pt); the stream stays the tall one.
    func testATallWindowFitsTheVisibleFrame_MCP121_CONVMAC12() throws {
        let tall = try XCTUnwrap(shape(1080, 2340, 450, kind: .tall, visible: CGSize(width: 1280, height: 775),
                                       chrome: CGSize(width: 0, height: 43)))
        XCTAssertEqual(tall.points, CGSize(width: 169, height: 732))
        XCTAssertEqual(tall.pixels, CGSize(width: 590, height: 2560))
        XCTAssertEqual(tall.dpi, 246)
    }

    /// [MCP-100] `window` is a person's window: no agent shape at all.
    func testTheWindowShapeIsNoAgentShape_MCP100() {
        XCTAssertNil(shape(1080, 2340, 450, kind: .window))
    }

    // MARK: The hand-back machine (MCP-101): every transition

    func testThePersonsResizeHandsTheWindowBack_MCP101() {
        for event: AgentShapeHold.Event in [.personResize, .zoom, .tile, .fullScreen] {
            let (state, actions) = AgentShapeHold.step(.phone, event)
            XCTAssertEqual(state, .ordinary, "\(event)")
            XCTAssertEqual(actions, [.handBack], "\(event)")
        }
    }

    func testADensityChangeHandsTheWindowBack_MCP101() {
        let (state, actions) = AgentShapeHold.step(.phone, .densityChange)
        XCTAssertEqual(state, .ordinary)
        XCTAssertEqual(actions, [.handBack])
    }

    func testAMoveKeepsTheShape_MCP101() {
        let (state, actions) = AgentShapeHold.step(.phone, .move)
        XCTAssertEqual(state, .phone)
        XCTAssertEqual(actions, [])
    }

    func testARaiseKeepsTheShape_MCP101() {
        let (state, actions) = AgentShapeHold.step(.phone, .raise)
        XCTAssertEqual(state, .phone)
        XCTAssertEqual(actions, [])
    }

    func testAnOrdinaryWindowNeverReturnsToThePhoneShape_MCP101() {
        for event in AgentShapeHold.Event.allCases {
            let (state, actions) = AgentShapeHold.step(.ordinary, event)
            XCTAssertEqual(state, .ordinary, "\(event)")
            XCTAssertEqual(actions, [], "\(event)")
        }
    }

    // MARK: On a real window controller

    private var manager: WindowManager?
    private var defaults: UserDefaults?

    private func makeController() -> AppWindowController {
        let defaults = makeIsolatedDefaults("agentshape")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        let manager = WindowManager(session: session, defaults: defaults)
        self.manager = manager
        self.defaults = defaults
        return AppWindowController(stream: 1, pkg: "com.example.shop", activity: nil,
                                   label: "Shop", manager: manager)
    }

    func testAPhoneShapeWindowRemembersNoFrame_MCP100() throws {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
        XCTAssertFalse(controller.remembersFrame, "a phone-shape window writes no remembered frame")
        controller.agentShapeEvent(.move)
        XCTAssertFalse(controller.remembersFrame, "a move keeps the shape")
        controller.agentShapeEvent(.personResize)
        XCTAssertTrue(controller.remembersFrame, "handed back, WIN-13 applies")
        XCTAssertNil(controller.agentShape)
    }

    func testAPhoneShapeWindowIgnoresBothDensitySettings_MCP100() throws {
        let controller = makeController()
        defer { controller.window?.close() }
        let manager = try XCTUnwrap(manager)
        defaults?.set(1.5, forKey: WindowDensity.key)
        manager.densityStore.set(1.25, forKey: WindowDensityStore.key(forPackage: "com.example.shop"))
        controller.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
        XCTAssertEqual(controller.dpi(), 246)
        XCTAssertEqual(controller.displayPixels(), CGSize(width: 590, height: 1280))
    }

    /// The person's own pick on this window: View ▸ Density, ⌘+/⌘−, ⌘0.
    func testADensityPickOnThePhoneShapeWindowHandsItBack_MCP101() throws {
        let picks: [(String, (AppWindowController) -> Void)] = [
            ("View ▸ Density", { $0.setDensityOverride(1.25) }),
            ("⌘+", { $0.adjustDensity(0.25) }),
            ("⌘0", { $0.resetDensity() }),
        ]
        for (name, pick) in picks {
            let controller = makeController()
            defer { controller.window?.close() }
            controller.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
            pick(controller)
            XCTAssertNil(controller.agentShape, "\(name): the person's density change hands the window back")
            XCTAssertNotEqual(controller.displayPixels(), CGSize(width: 590, height: 1280), name)
        }
    }

    /// A stored change the person did not make on this window: the package's
    /// override set from another of its windows, Settings' clear, or the
    /// re-send every window of the package gets. The phone shape reads
    /// neither setting (MCP-100), so it keeps the shape and its dpi.
    func testAStoredDensityChangeKeepsThePhoneShape_MCP100() throws {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
        try XCTUnwrap(manager).densityStore.set(1.25, forKey: WindowDensityStore.key(forPackage: "com.example.shop"))
        controller.applyStoredDensity()
        XCTAssertNotNil(controller.agentShape, "a stored change is not the person's change to this window")
        XCTAssertEqual(controller.dpi(), 246)
        XCTAssertEqual(controller.displayPixels(), CGSize(width: 590, height: 1280))
    }

    /// An agent's `send_link` window learns its app from the phone's first
    /// title; that app's stored override must not hand the shape back.
    func testALinkWindowLearningAnAppWithAnOverrideKeepsThePhoneShape_MCP100() throws {
        _ = makeController().window?.close()
        let manager = try XCTUnwrap(manager)
        manager.densityStore.set(1.25, forKey: WindowDensityStore.key(forPackage: "com.example.shop"))
        let link = LinkWindowController(stream: 2, url: "https://example.com", manager: manager)
        defer { link.window?.close() }
        link.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
        link.adopt(pkg: "com.example.shop")
        XCTAssertNotNil(link.agentShape, "the app learning the package is not the person's change")
        XCTAssertEqual(link.dpi(), 246)
    }

    // MARK: WindowManager's gates (MCP-100, MCP-121, CONV-MAC-12)

    /// The fixture's phone is 1080×2340 at 420 dpi with no encoder report
    /// (align 16): phone shape 576×1280 at 224 dpi, tall 576×2560 at 224.
    private func agentOpen(_ fixture: MultiWindowFixture, shape: MCPWindowShape,
                           _ body: () -> AppWindowController?) -> AppWindowController? {
        fixture.manager.opening(by: .client(MCPClientID(1)), shape: shape, body)
    }

    private func assertFitsItsScreen(_ controller: StreamWindowController,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let frame = try XCTUnwrap(controller.window?.frame, file: file, line: line)
        let visible = (controller.window?.screen ?? NSScreen.main)?.visibleFrame.size
            ?? CGSize(width: 1440, height: 900)
        XCTAssertLessThanOrEqual(frame.height, visible.height + 0.5, "never taller than the screen", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.width, visible.width + 0.5, "never wider than the screen", file: file, line: line)
    }

    /// [MCP-121] [CONV-MAC-12] An agent's `shape: "tall"` passes the
    /// manager's gate: the new window takes the tall shape, asks for the tall
    /// stream at the phone's density, remembers no frame and fits its screen.
    func testATallOpenTakesTheTallShape_MCP121_CONVMAC12() throws {
        let fixture = MultiWindowFixture()
        defer { fixture.closeAll() }
        let window = try XCTUnwrap(agentOpen(fixture, shape: .tall) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)
        })
        let shape = try XCTUnwrap(window.agentShape, "the tall shape passes WindowManager's gate")
        XCTAssertEqual(shape.kind, .tall)
        XCTAssertEqual(window.displayPixels(), CGSize(width: 576, height: 2560))
        XCTAssertEqual(window.dpi(), 224)
        XCTAssertFalse(window.remembersFrame, "a tall window writes no remembered frame (MCP-100)")
        try assertFitsItsScreen(window)
        let frame = try XCTUnwrap(window.window?.frame)
        XCTAssertGreaterThan(frame.height, frame.width * 2, "portrait, about 4.3:1")
    }

    /// [MCP-121] An agent's added window (`newWindow: true`) takes the tall
    /// shape too, at the cascade's place.
    func testATallAddedWindowTakesTheTallShape_MCP121() throws {
        let fixture = MultiWindowFixture()
        defer { fixture.closeAll() }
        fixture.open()
        let added = try XCTUnwrap(agentOpen(fixture, shape: .tall) {
            fixture.manager.openAdditional(pkg: MultiWindowFixture.chrome.pkg)
        })
        XCTAssertEqual(added.agentShape?.kind, .tall)
        XCTAssertEqual(added.displayPixels(), CGSize(width: 576, height: 2560))
        try assertFitsItsScreen(added)
    }

    /// [MCP-100] The phone shape still opens at its own size, and `window`
    /// still opens a person's window.
    func testThePhoneAndWindowShapesStillOpenAsBefore_MCP100() throws {
        let fixture = MultiWindowFixture()
        defer { fixture.closeAll() }
        let phone = try XCTUnwrap(agentOpen(fixture, shape: .phone) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)
        })
        XCTAssertEqual(phone.agentShape?.kind, .phone)
        XCTAssertEqual(phone.displayPixels(), CGSize(width: 576, height: 1280))
        XCTAssertEqual(phone.dpi(), 224)
        let person = try XCTUnwrap(agentOpen(fixture, shape: .window) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.settings.pkg)
        })
        XCTAssertNil(person.agentShape)
    }

    /// [MCP-101] A raise keeps the shape the window has, whatever `shape`
    /// says: a tall window raised with `phone` stays tall.
    func testARaiseKeepsTheTallShape_MCP101_MCP121() throws {
        let fixture = MultiWindowFixture()
        defer { fixture.closeAll() }
        let tall = try XCTUnwrap(agentOpen(fixture, shape: .tall) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)
        })
        let raised = try XCTUnwrap(agentOpen(fixture, shape: .phone) {
            fixture.manager.openOrRaise(pkg: MultiWindowFixture.chrome.pkg)
        })
        XCTAssertTrue(raised === tall)
        XCTAssertEqual(raised.agentShape?.kind, .tall)
        raised.agentShapeEvent(.personResize)
        XCTAssertNil(raised.agentShape, "[MCP-101] the person's resize hands a tall window back too")
    }

    func testFullScreenHandsThePhoneShapeBack_MCP101() throws {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.takeAgentShape(try XCTUnwrap(shape(1080, 2340, 450)))
        controller.simulateFullScreenForTesting(true)
        XCTAssertNil(controller.agentShape)
    }
}
