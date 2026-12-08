// The handoff window's "Opened fresh" note (SHARE-10): the phone could not
// move the app it was showing, so the Mac relaunched it and says so. The note
// is not permanent — it leaves after its five seconds, and Esc takes it away
// before Esc can become the phone's Back.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class HandoffNoticeTests: XCTestCase {
    private var manager: WindowManager?

    /// The controller holds its manager unowned: the test keeps it alive.
    private func makeController(sleep: @escaping @Sendable (Duration) async -> Void
                                = { _ in }) -> HandoffWindowController {
        let defaults = makeIsolatedDefaults("handoff-notice")
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        let manager = WindowManager(session: session, defaults: defaults)
        self.manager = manager
        let controller = HandoffWindowController(stream: 1, manager: manager)
        // A sleep the test drives: the notice's clock never waits in real time.
        controller.freshNoticeSleep = sleep
        return controller
    }

    private func escEvent() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                         keyCode: InputMapper.keyCodeEscape)!
    }

    /// The note goes up with the spec's exact copy (SHARE-10).
    func testTheFreshNoticeShowsTheSpecCopy() {
        let controller = makeController()
        defer { controller.window?.close() }
        XCTAssertFalse(controller.isFreshNoticeVisible)
        controller.showFreshNotice()
        XCTAssertTrue(controller.isFreshNoticeVisible)
        XCTAssertEqual(controller.freshNoticePill?.text,
                       "Opened fresh: the app couldn't be moved")
    }

    /// The note leaves on its own five seconds after it went up.
    func testTheFreshNoticeLeavesAfterItsOwnHold() {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.showFreshNotice()
        XCTAssertTrue(controller.isFreshNoticeVisible)
        // The injected clock returns at once; spin the main loop so the
        // notice's task can run to its dismissal.
        XCTAssertTrue(spin { !controller.isFreshNoticeVisible },
                      "the fresh note stayed up after its hold")
    }

    /// Esc takes the note away and never reaches the phone as Back (SHARE-10).
    func testEscDismissesTheFreshNoticeWithoutSendingBack() {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.showFreshNotice()
        let mapper = controller.videoView.inputMapper
        var commands: [InputMapper.Command] = []
        mapper?.send = { commands.append($0) }
        mapper?.escapeAllowed = { true }

        mapper?.keyDown(escEvent())
        XCTAssertFalse(controller.isFreshNoticeVisible, "Esc left the fresh note up")
        XCTAssertTrue(commands.isEmpty, "Esc became the phone's Back over the note")
    }

    /// With no note up, Esc is the phone's Back as it always was.
    func testEscWithoutTheNoticeStillSendsBack() {
        let controller = makeController()
        defer { controller.window?.close() }
        let mapper = controller.videoView.inputMapper
        var commands: [InputMapper.Command] = []
        mapper?.send = { commands.append($0) }
        mapper?.escapeAllowed = { true }

        mapper?.keyDown(escEvent())
        XCTAssertEqual(commands.count, 1, "Esc must still be the phone's Back")
    }

    private func spin(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return condition()
    }
}
