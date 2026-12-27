// The status item's drawing (MenuBar.swift): the mark each link state draws,
// the template image the button owns, the agent dot drawn into that image, and
// every transition of the reconnecting pulse.

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class MenuBarIconTests: XCTestCase {
    private let phone = PhoneRef(id: "phone-a", name: "Test Phone", model: "Pixel 9")

    private func link(_ state: MenuBarPulseTestLink) -> Link {
        switch state {
        case .idle: .idle
        case .connecting: .connecting(phone)
        case .online: .online(phone)
        case .reconnecting: .reconnecting(phone)
        case .offline: .offline(phone, .unreachable)
        case .needsPairing: .needsPairing(phone)
        case .pairing: .pairing(phone, .contacting)
        case .settingUp: .settingUp(phone, .shizukuStopped)
        }
    }

    /// [MCP-126] While a hand-over waits, the dot's slot draws a ring, with or
    /// without an agent connected: the same slot, the same image size, the
    /// glyph in place, a hollow centre, and the item's label says so.
    func testMCP126_AWaitingHandOverDrawsTheRingInTheDotsSlot() throws {
        for state in MenuBarPulseTestLink.allCases {
            let dotted = MenuBarGlyph.layout(link: link(state), dot: true)
            for dot in [false, true] {
                let waiting = MenuBarGlyph.layout(link: link(state), dot: dot, waiting: true)
                XCTAssertEqual(waiting.imageSize, dotted.imageSize, "\(state)")
                XCTAssertEqual(waiting.glyphRect, dotted.glyphRect, "\(state)")
                XCTAssertEqual(waiting.dotRect, dotted.dotRect, "\(state): the ring sits in the dot's slot")
                XCTAssertTrue(waiting.ring, "\(state)")
            }
            XCTAssertFalse(dotted.ring)
        }
        func alpha(_ image: NSImage, at point: NSPoint) throws -> CGFloat {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            let scale = CGFloat(rep.pixelsWide) / image.size.width
            let x = Int(point.x * scale)
            let y = rep.pixelsHigh - 1 - Int(point.y * scale)
            return try XCTUnwrap(rep.colorAt(x: x, y: y)).alphaComponent
        }
        let slot = try XCTUnwrap(MenuBarGlyph.layout(link: .online(phone), dot: true).dotRect)
        let centre = NSPoint(x: slot.midX, y: slot.midY)
        let dot = MenuBarGlyph.image(link: .online(phone), dot: true)
        let ring = MenuBarGlyph.image(link: .online(phone), dot: true, waiting: true)
        XCTAssertGreaterThan(try alpha(dot, at: centre), 0.5, "the dot is filled")
        XCTAssertLessThan(try alpha(ring, at: centre), 0.5, "[MCP-126] the ring is hollow")
        XCTAssertTrue(ring.isTemplate)
        XCTAssertEqual(MenuBarGlyph.accessibilityLabel(dot: false, waiting: true),
                       "Contigua, an AI agent is waiting for you")
        XCTAssertEqual(MenuBarGlyph.accessibilityLabel(dot: true, waiting: false), "Contigua, an AI agent is connected")
        XCTAssertEqual(MenuBarGlyph.accessibilityLabel(dot: false, waiting: false), "Contigua")
    }

    /// [PANEL-1] The phone's O rests on the C only while connected, and is gone
    /// only while offline.
    func testTheMarkFollowsTheLink() {
        let expected: [MenuBarPulseTestLink: CoMarkState] = [
            .idle: .apart, .connecting: .apart, .online: .joined, .reconnecting: .apart,
            .offline: .gone, .needsPairing: .apart, .pairing: .apart, .settingUp: .apart,
        ]
        for state in MenuBarPulseTestLink.allCases {
            XCTAssertEqual(MenuBarGlyph.mark(for: link(state)), expected[state], "\(state)")
        }
    }

    /// [PANEL-25] The three marks look different by shape alone, and every one
    /// is as high as the others, so the C never moves up or down.
    func testTheMarksDifferByShapeAndShareOneHeight() {
        let size = Dictionary(uniqueKeysWithValues: CoMarkState.allCases.map {
            ($0, CoMark.path($0, height: 15, strokeWidth: 9))
        })
        XCTAssertEqual(Set(size.values.map(\.size.height)), [15])
        XCTAssertLessThan(size[.gone]!.size.width, size[.joined]!.size.width)
        XCTAssertLessThan(size[.joined]!.size.width, size[.apart]!.size.width)
        for (state, mark) in size {
            let box = CGRect(origin: .zero, size: mark.size).insetBy(dx: -0.01, dy: -0.01)
            XCTAssertTrue(box.contains(mark.path.boundingBoxOfPath), "\(state): the ink stays in its box")
        }
    }

    /// The O keeps its hole at the menu bar's size, joined or apart.
    func testThePhonesOKeepsItsHole() {
        let joined = CoMark.outline(.joined, strokeWidth: 9)
        let apart = CoMark.outline(.apart, strokeWidth: 9)
        XCTAssertFalse(joined.contains(CGPoint(x: 69, y: 57)))
        XCTAssertFalse(apart.contains(CGPoint(x: 98, y: 44)))
        XCTAssertTrue(joined.contains(CGPoint(x: 69, y: 71)), "the O rests on the C's foot")
        XCTAssertFalse(CoMark.outline(.gone, strokeWidth: 9).contains(CGPoint(x: 69, y: 43)))
    }

    func testTheImageIsAlwaysTheButtonsOwnTemplate() {
        for state in MenuBarPulseTestLink.allCases {
            for dot in [false, true] {
                for dimmed in [false, true] {
                    let image = MenuBarGlyph.image(link: link(state), dot: dot, dimmed: dimmed)
                    XCTAssertTrue(image.isTemplate, "\(state) dot=\(dot) dimmed=\(dimmed)")
                    XCTAssertGreaterThan(image.size.height, 0)
                }
            }
        }
    }

    /// ISS-75: the dot is drawn in a slot the image reserves in both states, so
    /// an agent connecting never widens the item or moves the glyph (PANEL-25).
    func testTheDotKeepsTheImageSizeAndTheGlyphInPlace() {
        for state in MenuBarPulseTestLink.allCases {
            let plain = MenuBarGlyph.layout(link: link(state), dot: false)
            let dotted = MenuBarGlyph.layout(link: link(state), dot: true)
            XCTAssertEqual(plain.imageSize, dotted.imageSize,
                           "\(state): the dot never widens the image")
            XCTAssertEqual(plain.glyphRect, dotted.glyphRect,
                           "\(state): the glyph keeps its place")
            XCTAssertNil(plain.dotRect, "\(state): no dot, nothing drawn in its slot")
            guard let dot = dotted.dotRect else {
                return XCTFail("\(state): the dot has no rect")
            }
            XCTAssertTrue(NSRect(origin: .zero, size: dotted.imageSize).contains(dot),
                          "\(state): the dot stays inside the image")
        }

        let plain = MenuBarGlyph.image(link: .online(phone), dot: false)
        let dotted = MenuBarGlyph.image(link: .online(phone), dot: true)
        XCTAssertEqual(plain.size, dotted.size, "the drawn images are the same size")
        XCTAssertTrue(plain.isTemplate && dotted.isTemplate)
    }

    func testTheDimFrameKeepsTheImagesSize() {
        let full = MenuBarGlyph.image(link: .reconnecting(phone), dot: false)
        let dim = MenuBarGlyph.image(link: .reconnecting(phone), dot: false, dimmed: true)
        XCTAssertEqual(dim.size, full.size)
        XCTAssertTrue(dim.isTemplate)
    }

    // MARK: The pulse machine

    private func assert(_ state: MenuBarPulseState, _ event: MenuBarPulseEvent,
                        becomes next: MenuBarPulseState, actions: [MenuBarPulseAction],
                        file: StaticString = #filePath, line: UInt = #line) {
        var machine = MenuBarPulseMachine()
        switch state {
        case .steady:
            break
        case .bright:
            _ = machine.handle(.pulses(true))
        case .dim:
            _ = machine.handle(.pulses(true))
            _ = machine.handle(.tick)
        }
        XCTAssertEqual(machine.handle(event), actions, "\(state) --\(event)-- actions",
                       file: file, line: line)
        XCTAssertEqual(machine.state, next, "\(state) --\(event)-- state", file: file, line: line)
    }

    func testAPulseStartsOnTheBrightFrameAndStopsBackAtSteady() {
        var machine = MenuBarPulseMachine()
        XCTAssertFalse(machine.isDim)
        XCTAssertEqual(machine.handle(.pulses(true)), [.show(dim: false), .startTimer])
        XCTAssertEqual(machine.state, .bright)
        XCTAssertEqual(machine.handle(.tick), [.show(dim: true)])
        XCTAssertTrue(machine.isDim)
        XCTAssertEqual(machine.handle(.tick), [.show(dim: false)])
        XCTAssertEqual(machine.state, .bright)
        XCTAssertEqual(machine.handle(.pulses(false)), [.show(dim: false), .stopTimer])
        XCTAssertEqual(machine.state, .steady)
    }

    func testEveryTransition() {
        let dim = [MenuBarPulseAction.show(dim: true)]
        let bright = [MenuBarPulseAction.show(dim: false)]
        let start: [MenuBarPulseAction] = [.show(dim: false), .startTimer]
        let stop: [MenuBarPulseAction] = [.show(dim: false), .stopTimer]
        assert(.steady, .pulses(false), becomes: .steady, actions: [])
        assert(.steady, .pulses(true), becomes: .bright, actions: start)
        assert(.steady, .tick, becomes: .steady, actions: [])
        assert(.bright, .pulses(true), becomes: .bright, actions: [])
        assert(.bright, .pulses(false), becomes: .steady, actions: stop)
        assert(.bright, .tick, becomes: .dim, actions: dim)
        assert(.dim, .pulses(true), becomes: .dim, actions: [])
        assert(.dim, .pulses(false), becomes: .steady, actions: stop)
        assert(.dim, .tick, becomes: .bright, actions: bright)
    }
}

/// The seven link states, so a test walks all of them. (`Link` itself carries
/// associated values, so the enum is the test's own closed list.)
enum MenuBarPulseTestLink: String, CaseIterable {
    case idle, connecting, online, reconnecting, offline, needsPairing, pairing, settingUp
}
