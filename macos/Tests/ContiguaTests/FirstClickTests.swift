// WIN-86 (#436): a click on the picture of a window that is not key only
// activates the window; it is never a touch on the phone. The touch comes from
// the next click. App windows and the Phone Mirror alike.
//
// The clicks go through the window's own dispatch (NSWindow.sendEvent,
// WindowClick), the route a person's click takes. An XCTest process is never
// active, so AppKit takes every one of them as an activation click and hands
// it to the picture only when the picture accepts first mouse: the picture's
// own decision is what these tests read, on a runner that can activate the
// process (a window then really becomes key) and on one that never can.

import AppKit
import XCTest
@testable import Contigua
import ContiguaCore

@MainActor
final class FirstClickTests: XCTestCase {
    private enum Subject: String, CaseIterable {
        case appWindow
        case phoneMirror
    }

    /// What reached the picture and what the phone was sent.
    private final class Witness {
        var downs = 0
        var commands: [InputMapper.Command] = []
    }

    private func makeManager() -> WindowManager {
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        return WindowManager(session: session, defaults: makeIsolatedDefaults("firstclick"))
    }

    /// A live window of the subject's kind (its first frame is in, nothing
    /// freezes it), on screen and not key: another window holds the keyboard
    /// where AppKit can give it one, and nothing is key where it never can.
    private func openInactive(_ subject: Subject, in manager: WindowManager,
                              behind other: NSWindow) throws -> (StreamWindowController, NSWindow, Witness) {
        let controller: StreamWindowController
        switch subject {
        case .appWindow:
            controller = AppWindowController(stream: 1, pkg: "com.example.app", activity: nil,
                                             label: "Example", manager: manager)
        case .phoneMirror:
            controller = manager.openPhoneWindow()
        }
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.noteFirstFrame()
        window.contentView?.layoutSubtreeIfNeeded()
        other.makeKeyAndOrderFront(nil)
        // A window that is not in front still takes the click it is sent.
        window.orderFront(nil)
        XCTAssertFalse(window.isKeyWindow, "[WIN-86] \(subject): the window is not key before the click")
        XCTAssertFalse(controller.frozen, "[WIN-86] \(subject): the picture is live")

        let witness = Witness()
        let video = controller.videoView
        let mapper = try XCTUnwrap(video.inputMapper, "\(subject): the picture has no input mapper")
        mapper.send = { witness.commands.append($0) }
        let pointerDown = video.onPointerDown
        video.onPointerDown = {
            witness.downs += 1
            pointerDown?()
        }
        return (controller, window, witness)
    }

    /// The window the inactive one sits behind.
    private func makeOther() -> NSWindow {
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        return other
    }

    /// The picture's centre, in the window's content view.
    private func pictureCentre(_ controller: StreamWindowController, in window: NSWindow) throws -> (NSView, NSPoint) {
        let content = try XCTUnwrap(window.contentView)
        let video = controller.videoView
        return (content, content.convert(NSPoint(x: video.bounds.midX, y: video.bounds.midY), from: video))
    }

    /// The picture's own answer to AppKit for a click that comes later. Asked
    /// only after the click under test: AppKit's question is itself the
    /// window's activation when the answer is no.
    private func picturesFirstMouse(_ controller: StreamWindowController, in window: NSWindow) -> Bool {
        let later = WindowClick.event(.leftMouseDown, at: NSPoint(x: 10, y: 10), in: window)
        return controller.videoView.acceptsFirstMouse(for: later)
    }

    func testWIN86_AFirstClickOnAnInactiveWindowOnlyActivatesIt() throws {
        for subject in Subject.allCases {
            let manager = makeManager()
            let other = makeOther()
            defer { other.close() }
            let (controller, window, witness) = try openInactive(subject, in: manager, behind: other)
            defer { window.close() }
            let (content, centre) = try pictureCentre(controller, in: window)
            XCTAssertTrue(content.hitTest(centre)?.isDescendant(of: controller.videoView) == true,
                          "[WIN-86] \(subject): the click lands on the picture")

            WindowClick.click(centre, in: content)

            XCTAssertEqual(witness.downs, 0, "[WIN-86] \(subject): the first click reached the picture's mouse-down")
            XCTAssertTrue(witness.commands.isEmpty,
                          "[WIN-86] \(subject): the first click sent \(witness.commands.count) touch(es) to the phone")
            // The window becomes key: AppKit's own key window where the process
            // can be active; where it never can, the window's own record, which
            // the picture answers AppKit from (the next click is a key
            // window's).
            XCTAssertTrue(window.isKeyWindow || picturesFirstMouse(controller, in: window),
                          "[WIN-86] \(subject): the first click did not make the window key")
        }
    }

    func testWIN86_TheNextClickIsATouch() throws {
        for subject in Subject.allCases {
            let manager = makeManager()
            let other = makeOther()
            defer { other.close() }
            let (controller, window, witness) = try openInactive(subject, in: manager, behind: other)
            defer { window.close() }
            let (content, centre) = try pictureCentre(controller, in: window)

            WindowClick.click(centre, in: content)
            XCTAssertEqual(witness.downs, 0, "[WIN-86] \(subject): the activating click is not a touch")
            XCTAssertTrue(witness.commands.isEmpty, "[WIN-86] \(subject): the activating click reached the phone")

            WindowClick.click(centre, in: content)
            XCTAssertEqual(witness.downs, 1, "[WIN-86] \(subject): the next click reaches the picture once")
            // An app window's click is a mouse press, the Phone Mirror's a
            // touch (WIN-15): a drag selects text in one and swipes in the other.
            let presses = witness.commands.compactMap { command -> String? in
                switch command {
                case .touch(let touch): return "touch \(touch.action)"
                case .mouse(let mouse): return "mouse \(mouse.action)"
                default: return nil
                }
            }
            let kind = subject == .appWindow ? "mouse" : "touch"
            XCTAssertEqual(presses, ["\(kind) down", "\(kind) up"],
                           "[WIN-86] [WIN-15] \(subject): the next click is one press on the phone")
        }
    }
}
