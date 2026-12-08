// WIN-11's opening cover in the chrome: while the cover is up the window wears
// one sheet from its top edge — no style bar or frame and none of our
// controls, only the traffic lights at the style's own insets — and the
// windowed chrome (Compact's mirror or Framed's material) waits for the first
// frame. The stored style never
// changes; the stall overlay (WIN-39) still spans the whole window.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

@MainActor
final class OpeningCoverChromeTests: XCTestCase {
    /// A window that keeps the size it was given. AppKit fits a titled window
    /// to the screen's visible frame when it is ordered front, and the Framed
    /// window here (643 pt of content under the title bar) is taller than a
    /// 768 pt screen's visible frame (the CI runner's: 674 pt, with a 32 pt
    /// title bar), which cut the stream to 599 pt. These tests are about the
    /// chrome's geometry, not about fitting a screen (WindowFrameLimitTests).
    private final class UnconstrainedWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    override func setUp() {
        super.setUp()
        // The fade assertions are written for full motion. Under the system's
        // Reduce Motion (the CI runner has it on) the cover goes at once, so the
        // tests fix the setting instead of reading it.
        let motion = Motion.overrideFull
        Motion.overrideFull = true
        addTeardownBlock { Motion.overrideFull = motion }
    }

    private func makeChrome(style: WindowStyle = .framed, actions: [HeaderAction] = [],
                            coverUp: Bool = true) -> (NSWindow, StreamChromeView) {
        let size = style.windowSize(stream: CGSize(width: 900, height: 600))
        let window = UnconstrainedWindow(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let video = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        video.setVideoSizeForTesting(CGSize(width: 900, height: 600))
        let chrome = StreamChromeView(video: video, style: style)
        chrome.frame = NSRect(origin: .zero, size: size)
        window.contentView = chrome
        window.makeKeyAndOrderFront(nil)
        XCTAssertEqual(chrome.bounds.size, size, "the test window keeps the content size it was given")
        chrome.setActions(actions)
        if coverUp {
            chrome.openingCover.show(OpeningCover.display(.opening, name: "Chrome", phone: "Pixel 9",
                                                          phoneMode: false), icon: nil)
        }
        chrome.layoutChrome()
        return (window, chrome)
    }

    private func openingDisplay() -> OpeningCover.Display {
        OpeningCover.display(.opening, name: "Chrome", phone: "Pixel 9", phoneMode: false)!
    }

    /// Reduce Motion: the cover comes and goes at once, with no fade
    /// (CONV-MAC-22). The other tests here fix full motion, so this one forces
    /// the reduced path whatever the machine's setting.
    func testTheCoverComesAndGoesAtOnceUnderReduceMotion() throws {
        let (window, chrome) = makeChrome(coverUp: false)
        defer { window.close() }
        chrome.openingCover.reduceMotion = { true }
        chrome.openingCover.show(openingDisplay(), icon: nil)
        XCTAssertEqual(chrome.openingCover.fade.state, .shown, "the cover is up at once, with no fade-in")
        XCTAssertFalse(chrome.openingCover.isHidden, "the cover shows")
        chrome.openingCover.show(nil, icon: nil)
        XCTAssertEqual(chrome.openingCover.fade.state, .hidden, "the cover goes at once, with no fade-out")
        XCTAssertTrue(chrome.openingCover.isHidden, "no sheet is left fading out")
    }

    /// The cover is one sheet over the whole content, the stream keeps the
    /// stored style's rect, and nothing of the style's chrome shows. The first
    /// frame brings the Framed frame back exactly as it was.
    func testTheCoverIsOneSheetAndTheWindowedChromeWaitsForTheFirstFrame() throws {
        let (window, chrome) = makeChrome()
        defer { window.close() }
        XCTAssertEqual(chrome.style, .framed, "the window's stored style is framed")
        XCTAssertEqual(chrome.openingCover.frame, chrome.bounds,
                       "the cover is one sheet over the whole content, the frame's band included")
        XCTAssertEqual(chrome.barHeight, 0, "no style band is laid out while the cover shows")
        XCTAssertEqual(chrome.streamContentRect,
                       NSRect(x: FramedChrome.sideInset, y: FramedChrome.bottomInset,
                              width: 900, height: 600),
                       "the stream keeps the framed style's rect, so the virtual display does not move")
        XCTAssertTrue(chrome.framedTitleView.isHidden, "the Framed frame is not drawn under the cover")

        chrome.openingCover.show(nil, icon: nil)
        chrome.layoutChrome()
        XCTAssertFalse(chrome.openingCover.isShowing, "the cover is logically gone at once")
        XCTAssertEqual(chrome.barHeight, FramedChrome.topInset,
                       "the first frame brings the Framed frame back at once, under the fade")
        XCTAssertFalse(chrome.openingCover.isHidden, "the old sheet is still fading out")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertTrue(chrome.openingCover.isHidden, "the 200 ms fade-out ends hidden")
        XCTAssertEqual(chrome.style, .framed, "the first frame does not change the stored style")
        XCTAssertEqual(chrome.barHeight, FramedChrome.topInset, "the frame comes back with the picture")
        XCTAssertEqual(chrome.streamContentRect,
                       NSRect(x: FramedChrome.sideInset, y: FramedChrome.bottomInset,
                              width: 900, height: 600),
                       "the stream keeps its framed area")
    }

    /// WIN-11: the cover has no bar, so our controls wait for the first frame
    /// in every style; only the lights stay. Framed's lights sit at its own
    /// 12 pt insets, so the first frame moves nothing; Immersive's at the
    /// bar's 7 pt, so a loading window can still be closed.
    func testTheCoverHidesOurControlsAndKeepsTheLightsOnTheStylesRow() throws {
        let actions: [HeaderAction] = [.back {}, .home {}, .recents {}]
        for (style, inset) in [(WindowStyle.framed, FramedChrome.lightInset),
                               (.immersive, ChromeBar.trafficLightInset)] {
            let (window, chrome) = makeChrome(style: style, actions: actions)
            defer { window.close() }
            chrome.placeTrafficLights()
            XCTAssertTrue(chrome.actionsHiddenForTesting, "\(style): no action capsules under the cover")
            XCTAssertTrue(chrome.liveTextButton.isHidden, "\(style): no Live Text button under the cover")
            XCTAssertTrue(chrome.liveTextCapsuleHiddenForTesting, "\(style): no Live Text capsule")

            let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
            XCTAssertFalse(close.isHidden, "\(style): the lights stay on the cover")
            let light = close.convert(close.bounds, to: nil)
            XCTAssertEqual(light.minX, inset, accuracy: 0.5, "\(style): the lights' left inset")
            XCTAssertEqual(window.frame.height - light.maxY, inset, accuracy: 0.5, "\(style): their top inset")
        }
    }

    /// WIN-11, MIRROR-2: Framed's lights are at 12 pt under the cover and stay
    /// there when the first frame brings the bar back, with the controls.
    func testTheFirstFrameBringsTheControlsBackAndLeavesFramedsLightsWhereTheyWere() throws {
        let (window, chrome) = makeChrome(actions: [.back {}, .home {}, .recents {}])
        defer { window.close() }
        chrome.placeTrafficLights()
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let underCover = close.convert(close.bounds, to: nil)
        XCTAssertEqual(underCover.minX, FramedChrome.lightInset, accuracy: 0.5)
        XCTAssertEqual(window.frame.height - underCover.maxY, FramedChrome.lightInset, accuracy: 0.5)

        chrome.openingCover.show(nil, icon: nil)
        let live = close.convert(close.bounds, to: nil)
        XCTAssertEqual(live.minX, underCover.minX, accuracy: 0.01, "the first frame does not move the lights")
        XCTAssertEqual(live.minY, underCover.minY, accuracy: 0.01, "nor up or down")
        XCTAssertFalse(chrome.actionsHiddenForTesting, "the action capsules come with the first frame")
        XCTAssertFalse(chrome.liveTextButton.isHidden, "and the Live Text button")
        XCTAssertFalse(chrome.liveTextCapsuleHiddenForTesting)
        XCTAssertEqual(chrome.liveTextButton.frame.minX,
                       chrome.bounds.width - FramedChrome.controlsRightInset - HeaderBar.liveTextSide,
                       accuracy: 0.5, "Live Text at Framed's right inset")
    }

    /// WIN-11: Compact's controls ride AppKit's title bar; the accessory stays
    /// hidden under the cover and comes with the first frame.
    func testCompactsTitlebarControlsWaitForTheFirstFrame() throws {
        let (window, chrome) = makeChrome(style: .compact, actions: [.back {}, .home {}, .recents {}],
                                          coverUp: false)
        defer { window.close() }
        chrome.lightsManagedByAppKit = true
        chrome.openingCover.show(openingDisplay(), icon: nil)
        XCTAssertTrue(chrome.titlebarControls.isHidden, "the title-bar accessory waits for the first frame")
        XCTAssertTrue(chrome.actionsHiddenForTesting)
        XCTAssertTrue(chrome.liveTextButton.isHidden)
        XCTAssertTrue(chrome.liveTextCapsuleHiddenForTesting)

        chrome.openingCover.show(nil, icon: nil)
        XCTAssertFalse(chrome.titlebarControls.isHidden, "the first frame brings the accessory back")
        XCTAssertFalse(chrome.actionsHiddenForTesting)
        XCTAssertFalse(chrome.liveTextButton.isHidden)
        XCTAssertFalse(chrome.liveTextCapsuleHiddenForTesting)
    }

    /// WIN-39 is unchanged: the stall overlay still spans the window, with its
    /// words in the body under the style's top band — and with the cover up it
    /// still spans the same window.
    func testTheStallOverlayKeepsItsGeometry() throws {
        let (window, chrome) = makeChrome(coverUp: false)
        defer { window.close() }
        chrome.stallOverlay.show(StallOverlayDisplay(kind: .stalled, phone: "Pixel 9"), icon: nil)
        chrome.layoutChrome()
        XCTAssertEqual(chrome.stallOverlay.frame, chrome.bounds, "the overlay is one sheet")
        XCTAssertEqual(chrome.stallOverlay.topInset, FramedChrome.topInset,
                       "its words stay centred in the body under the bar")

        chrome.openingCover.show(openingDisplay(), icon: nil)
        chrome.layoutChrome()
        XCTAssertEqual(chrome.openingCover.frame, chrome.bounds)
        XCTAssertEqual(chrome.stallOverlay.frame, chrome.bounds)
        XCTAssertEqual(chrome.barHeight, 0, "the cover's one sheet leaves no style band")
    }
}

/// WIN-11: AppKit's titlebar re-runs its layout (key or resign, hover, a
/// layout pass) and puts the standard buttons back in its own slot. Where our
/// chrome owns the lights it puts them back; where AppKit owns them (Compact,
/// full screen) it never writes their frames.
@MainActor
final class TrafficLightLockTests: XCTestCase {
    private func makeManager(_ style: WindowStyle) -> WindowManager {
        let defaults = makeIsolatedDefaults("lights")
        defaults.set(style.rawValue, forKey: WindowStyleStore.key(forPackage: "com.example.app"))
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client", pinStore: PhonePinStoreV2())
        return WindowManager(session: session, defaults: defaults)
    }

    private func open(_ style: WindowStyle, manager: WindowManager) throws -> (AppWindowController, NSWindow) {
        let controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.noteFirstFrame()
        controller.chrome.layoutChrome()
        controller.chrome.placeTrafficLights()
        return (controller, window)
    }

    /// AppKit's default slot for a light: what it puts back on its own pass.
    private func appKitSlot(_ light: NSButton, in window: NSWindow) -> NSRect {
        let slot = NSRect(x: 7, y: window.frame.height - 16 - ChromeBar.trafficLightButtonSide / 2,
                          width: light.frame.width, height: light.frame.height)
        return light.superview?.convert(slot, from: nil) ?? slot
    }

    func testFramedLightsStayAtTheirInsetAfterAppKitPutsThemBack() throws {
        let manager = makeManager(.framed)
        let (controller, window) = try open(.framed, manager: manager)
        defer { window.close() }
        XCTAssertEqual(controller.chrome.style, .framed)
        XCTAssertFalse(controller.chrome.lightsManagedByAppKit)
        XCTAssertTrue(window is StreamWindow)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let light = try XCTUnwrap(window.standardWindowButton(kind))
            light.frame = appKitSlot(light, in: window)
            window.layoutIfNeeded()
            let frame = light.convert(light.bounds, to: nil)
            XCTAssertEqual(window.frame.height - frame.maxY, FramedChrome.lightInset, accuracy: 0.5,
                           "\(kind): back on Framed's 12 pt line, not AppKit's slot")
        }
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertEqual(close.convert(close.bounds, to: nil).minX, FramedChrome.lightInset, accuracy: 0.5)

        // A key change re-runs AppKit's titlebar layout: the lights hold.
        close.frame = appKitSlot(close, in: window)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertEqual(window.frame.height - close.convert(close.bounds, to: nil).maxY,
                       FramedChrome.lightInset, accuracy: 0.5)
    }

    func testCompactLeavesTheLightsToAppKit() throws {
        let manager = makeManager(.compact)
        let (controller, window) = try open(.compact, manager: manager)
        defer { window.close() }
        XCTAssertTrue(controller.chrome.lightsManagedByAppKit)
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let moved = close.frame.offsetBy(dx: 3, dy: -2)
        close.frame = moved
        controller.chrome.placeTrafficLights()
        XCTAssertEqual(close.frame, moved, "the chrome never writes AppKit's lights")
        window.layoutIfNeeded()
        let frame = close.convert(close.bounds, to: nil)
        XCTAssertNotEqual(window.frame.height - frame.maxY, FramedChrome.lightInset, accuracy: 0.5,
                          "Compact's lights are never put on Framed's line")
    }
}
