import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

/// The primary button over an app window is a mouse press (WIN-15): a
/// click-drag reaches the phone as MOUSE down, moves and up, so an app selects
/// the text under it where a finger's drag would scroll. The Phone Mirror keeps
/// the touch, and the kind a press started as holds to its end.
final class MouseSelectTests: XCTestCase {

    private var mapper: InputMapper!
    private var commands: [InputMapper.Command] = []
    private var clickIsMouse = true

    override func setUp() {
        super.setUp()
        mapper = InputMapper(stream: 1)
        commands = []
        clickIsMouse = true
        mapper.videoRectProvider = { CGRect(x: 0, y: 0, width: 100, height: 200) }
        mapper.locationProvider = { $0.locationInWindow }
        mapper.viewIsFlipped = { false }
        mapper.send = { [weak self] command in self?.commands.append(command) }
        mapper.clickIsMouse = { [weak self] in self?.clickIsMouse ?? false }
    }

    func testAClickDragInAnAppWindowIsAMousePress() { // [WIN-15]
        mapper.mouseDown(event(.leftMouseDown, at: CGPoint(x: 25, y: 150)))
        mapper.mouseDragged(event(.leftMouseDragged, at: CGPoint(x: 50, y: 150)))
        mapper.mouseUp(event(.leftMouseUp, at: CGPoint(x: 75, y: 150)))
        XCTAssertEqual(presses(), ["mouse down 0.25 0.25", "mouse move 0.5 0.25", "mouse up 0.75 0.25"])
    }

    func testThePhoneMirrorKeepsTheTouch() { // [WIN-15] [MIRROR-14]
        clickIsMouse = false
        mapper.mouseDown(event(.leftMouseDown, at: CGPoint(x: 25, y: 150)))
        mapper.mouseDragged(event(.leftMouseDragged, at: CGPoint(x: 50, y: 150)))
        mapper.mouseUp(event(.leftMouseUp, at: CGPoint(x: 75, y: 150)))
        XCTAssertEqual(presses(), ["touch down 0.25 0.25", "touch move 0.5 0.25", "touch up 0.75 0.25"])
    }

    func testAPressKeepsTheKindItStartedAs() { // [WIN-15]
        mapper.mouseDown(event(.leftMouseDown))
        clickIsMouse = false
        mapper.mouseDragged(event(.leftMouseDragged))
        mapper.mouseUp(event(.leftMouseUp))
        XCTAssertEqual(presses().map { $0.split(separator: " ").first.map(String.init) ?? "" },
                       ["mouse", "mouse", "mouse"], "a drag never ends as another kind than it began")
    }

    func testAFrozenModeCancelsTheHeldMousePress() { // [WIN-15]
        mapper.mouseDown(event(.leftMouseDown, at: CGPoint(x: 50, y: 100)))
        commands = []
        mapper.dropPendingInput()
        XCTAssertEqual(presses(), ["mouse cancel 0.5 0.5"])
        commands = []
        mapper.dropPendingInput()
        XCTAssertTrue(commands.isEmpty, "a press is cancelled once")
    }

    func testTheMouseFrameIsReliable() { // [WIN-15]
        XCTAssertTrue(PathCodec.isReliable(MessageType.mouse.rawValue), "a lost button-up would leave the button held")
        let event = MouseEvent(action: .move, nx: 0.5, ny: 0.25)
        XCTAssertEqual(try MouseEvent(payload: event.payload), event)
        XCTAssertEqual(event.payload.count, 9)
    }

    // MARK: Helpers

    private func presses() -> [String] {
        commands.compactMap { command in
            switch command {
            case .touch(let touch): return "touch \(touch.action) \(touch.nx) \(touch.ny)"
            case .mouse(let mouse): return "mouse \(mouse.action) \(mouse.nx) \(mouse.ny)"
            default: return nil
            }
        }
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint = CGPoint(x: 10, y: 10)) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: 1)!
    }
}
