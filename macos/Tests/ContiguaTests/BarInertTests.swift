// The window's own band is never the phone's (WIN-61). In Compact the band is
// the stream's top edge mirrored up under AppKit's transparent title bar: the
// mirror's content view is the picture, so the hit test decides from the band
// itself, never from where the picture's view ends up. Framed's own bar
// buttons keep their clicks over the frame.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaWindowHost

/// A window kept at the size it is given: a small screen (the runner's
/// 1024x768) must not clamp the band out of it.
private final class UnclampedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Stands in for a view the system's mirror lays over its content: it
/// refuses first mouse, as macOS 26's own hosting view does.
private final class MirrorOwnView: NSView {
    var downs = 0
    override func mouseDown(with event: NSEvent) { downs += 1 }
}

@MainActor
final class BarInertTests: XCTestCase {
    private func makeChrome(_ style: WindowStyle) -> StreamChromeView {
        let stream = NSSize(width: 360, height: 780)
        let video = VideoLayerView(frame: NSRect(origin: .zero, size: stream))
        let chrome = StreamChromeView(video: video, style: style)
        chrome.frame = NSRect(origin: .zero, size: style.contentSize(stream: stream))
        chrome.layoutSubtreeIfNeeded()
        return chrome
    }

    func testCompactsBandIsNeverThePhonesWhereverThePictureEndsUp() throws {
        let chrome = makeChrome(.compact)
        XCTAssertEqual(chrome.contentRect, NSRect(x: 0, y: 0, width: 360, height: 780), "the stream is under the band")
        XCTAssertGreaterThan(chrome.barHeight, 0)
        // The chrome in a container wholly below a titled window's own title
        // bar: no AppKit title bar is over the band, so the window's dispatch
        // (#245: NSWindow.sendEvent, the route a person's click takes) reaches
        // the chrome's own decision, as its hit test does.
        let window = UnclampedWindow(contentRect: NSRect(origin: .zero, size: chrome.frame.size),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(origin: .zero, size: chrome.frame.size))
        window.contentView = container
        container.addSubview(chrome)
        chrome.frame = container.bounds
        chrome.layoutSubtreeIfNeeded()
        // A window that was never ordered in drops the clicks it is sent.
        window.orderFront(nil)
        XCTAssertEqual(container.frame.size, chrome.frame.size, "the whole chrome is in the window")
        XCTAssertGreaterThan(window.frame.height, window.contentLayoutRect.height, "a title bar above the container")
        // The window is key, so a click that reached the picture would be a
        // touch (WIN-86: a window that is not key takes its first click as
        // activation only, which would hide a band that leaks to the picture).
        chrome.video.windowBecameKey()
        var downs = 0
        chrome.video.onPointerDown = { downs += 1 }
        func click(_ point: NSPoint) { WindowClick.click(point, in: chrome) }
        let band = chrome.bounds.height - chrome.barHeight / 2
        for stretched in [false, true] {
            // The mirror may stretch its content view over itself, as the
            // system does in a real window: the band still decides.
            if stretched { chrome.video.frame = chrome.bandMirror.bounds }
            for x in stride(from: 8.0, through: chrome.bounds.width - 8, by: 40) {
                XCTAssertFalse(chrome.hitTest(NSPoint(x: x, y: band)) === chrome.video,
                               "the band at x=\(x) reached the picture: a click there is a touch on the phone")
                click(NSPoint(x: x, y: band))
                XCTAssertEqual(downs, 0, "the band at x=\(x) reached the picture (stretched \(stretched)): "
                                   + "a click there is a touch on the phone")
                XCTAssertTrue(chrome.ownsPoint(NSPoint(x: x, y: band)), "hover in the band is the window's too")
            }
        }
        chrome.layoutChrome()
        let topRow = NSPoint(x: 180, y: chrome.contentRect.maxY - 1)
        XCTAssertTrue(chrome.hitTest(topRow) === chrome.video, "the stream's own top row is the phone's")
        click(topRow)
        XCTAssertEqual(downs, 1, "the stream's own top row is the phone's")
        XCTAssertFalse(chrome.ownsPoint(topRow))
    }

    /// WIN-86: the system's mirror is never a click target. A view the mirror
    /// lays over its content (macOS 26's own hosting view, and a stand-in that
    /// refuses first mouse as that one does, so 27 has one too) never takes
    /// the picture's hit, so a key window's click on the picture is a touch
    /// and the band is still the window's own. The test process is never
    /// active, so AppKit asks the hit view about every click (its first-mouse
    /// answer): the stand-in, which refuses, would drop it.
    func testWIN86_TheSystemMirrorIsNeverAClickTarget() throws {
        let chrome = makeChrome(.compact)
        let window = UnclampedWindow(contentRect: NSRect(origin: .zero, size: chrome.frame.size),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(origin: .zero, size: chrome.frame.size))
        window.contentView = container
        container.addSubview(chrome)
        chrome.frame = container.bounds
        chrome.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        let cover = MirrorOwnView(frame: chrome.bandMirror.bounds)
        chrome.bandMirror.addSubview(cover, positioned: .above, relativeTo: nil)
        let picture = NSPoint(x: 180, y: 400)
        // On 26 the system's own hosting view may lie over the stand-in: either
        // way the mirror's own hit over the picture is not the picture.
        let mirrorHit = try XCTUnwrap(chrome.bandMirror.hitTest(picture))
        XCTAssertFalse(mirrorHit.isDescendant(of: chrome.video),
                       "a view of the mirror's own is over the picture, as 26's hosting view is")
        XCTAssertFalse(window.isKeyWindow, "AppKit asks the hit view whether it takes the click")
        // The window's own key record: the picture takes the click as a key
        // window's (an inactive window's first click is FirstClickTests').
        chrome.video.windowBecameKey()
        var downs = 0
        chrome.video.onPointerDown = { downs += 1 }
        XCTAssertTrue(chrome.hitTest(picture) === chrome.video, "the picture's hit is the video, not the mirror's view")
        WindowClick.click(picture, in: chrome)
        XCTAssertEqual(downs, 1, "a click on a key window's picture is a touch on the phone")
        XCTAssertEqual(cover.downs, 0, "the mirror's own view took the click")
        let band = NSPoint(x: 180, y: chrome.bounds.height - chrome.barHeight / 2)
        XCTAssertTrue(chrome.hitTest(band) === chrome, "the band is still the window's own (WIN-61)")
    }

    /// A real click in the band lands in AppKit's transparent title bar,
    /// which drags and zooms; it never reaches the picture.
    func testARealClickInTheBandIsTheTitleBarsNotThePictures() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 812),
                              styleMask: WindowStyle.compact.styleMask, backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let video = VideoLayerView(frame: NSRect(x: 0, y: 0, width: 360, height: 780))
        let chrome = StreamChromeView(video: video, style: .compact)
        window.contentView = chrome
        window.orderFront(nil)
        window.layoutIfNeeded()
        chrome.layoutChrome()
        let frameView = try XCTUnwrap(chrome.superview)
        let titlebar = window.frame.height - window.contentLayoutRect.height
        XCTAssertGreaterThan(titlebar, 0)
        let inBand = NSPoint(x: 180, y: window.frame.height - titlebar / 2)
        let hit = frameView.hitTest(inBand)
        XCTAssertFalse(hit === chrome.video || hit?.isDescendant(of: chrome.video) == true,
                       "the band is the window's: \(String(describing: hit))")
    }

    func testTheBarsOwnButtonsStillTakeTheirClicks() {
        let chrome = makeChrome(.framed)
        var fired = 0
        chrome.setActions([.back { fired += 1 }])
        chrome.layoutSubtreeIfNeeded()
        var button: NSView?
        func find(_ view: NSView) {
            for sub in view.subviews {
                if sub is HeaderActionButton { button = sub }
                find(sub)
            }
        }
        find(chrome)
        guard let button else { return XCTFail("no bar action button") }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: chrome)
        let hit = chrome.hitTest(point)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true,
                      "the bar's own button must keep its click")
    }
}
