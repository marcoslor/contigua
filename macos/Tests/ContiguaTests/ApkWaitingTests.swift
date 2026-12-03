// FILES-16: an install asked for while the phone is paired but away waits for
// the link (up to 120 s), shows "Waiting for your phone…" with Cancel, and a
// Cancel drops the queued file; the sentence names the step that can fix it.

import XCTest
@testable import Contigua

@MainActor
final class ApkWaitingTests: XCTestCase {
    func testAPairedPhoneThatIsAwayShowsTheWaitingPhase() {
        let installer = ApkInstaller()
        installer.wait(for: URL(fileURLWithPath: "/tmp/thing.apk"))
        XCTAssertEqual(installer.phase, .waiting("thing.apk"))
        XCTAssertTrue(installer.isBusy)
    }

    func testCancelWhileWaitingDropsTheQueuedFile() {
        let installer = ApkInstaller()
        var cancelled = false
        installer.onWaitingCancelled = { cancelled = true }
        installer.wait(for: URL(fileURLWithPath: "/tmp/thing.apk"))
        installer.cancel()
        XCTAssertTrue(cancelled, "the controller is told to forget the pending file")
        XCTAssertEqual(installer.phase, .finished("Install cancelled.", ok: false))
        XCTAssertFalse(installer.isBusy)
    }

    /// The phone leaving is why the install waits; it must not replace the
    /// waiting phase with a "lost the connection" failure.
    func testThePhoneLeavingKeepsTheWaitingPhase() {
        let installer = ApkInstaller()
        installer.wait(for: URL(fileURLWithPath: "/tmp/thing.apk"))
        installer.connectionLost()
        XCTAssertEqual(installer.phase, .waiting("thing.apk"))
    }

    func testTheWaitTimesOutWithASentence() {
        let installer = ApkInstaller()
        installer.wait(for: URL(fileURLWithPath: "/tmp/thing.apk"))
        installer.waitingExpired()
        XCTAssertEqual(installer.phase, .finished("Your phone didn't connect.", ok: false))
    }

    /// The sentence names the step that can fix it: pairing for no phone, the
    /// connection for one that is paired and away.
    func testTheOfflineSentenceNamesTheRightStep() {
        XCTAssertEqual(ConnectionController.installWaitingLine(paired: false),
                       "Pair a phone to install apps on it.")
        XCTAssertEqual(ConnectionController.installWaitingLine(paired: true),
                       "Connect your phone to install apps on it.")
    }

    /// [FILES-16] One formatter for every surface: the Deck's card, the panel
    /// and the menu bar read the same words, "Sending x.apk… 40 %".
    func testEveryPhaseReadsTheSameLineEverywhere() {
        XCTAssertNil(ApkInstallText.line(.idle))
        XCTAssertEqual(ApkInstallText.line(.waiting("x.apk")), "Waiting for your phone…")
        XCTAssertEqual(ApkInstallText.line(.preparing("x.apk")), "Preparing x.apk…")
        XCTAssertEqual(ApkInstallText.line(.sending("x.apk", fraction: 0.4)), "Sending x.apk… 40 %")
        XCTAssertEqual(ApkInstallText.line(.sending("x.apk", fraction: 0.996)), "Sending x.apk… 100 %")
        XCTAssertEqual(ApkInstallText.line(.sending("x.apk", fraction: 1.5)), "Sending x.apk… 100 %")
        XCTAssertEqual(ApkInstallText.line(.installing("x.apk")), "Installing x.apk…")
        XCTAssertEqual(ApkInstallText.line(.finished("Installed.", ok: true)), "Installed.")
        // The panel and menu bar item: the running line, else the verb.
        XCTAssertEqual(ApkInstallText.menuTitle(.idle), "Install APK…")
        XCTAssertEqual(ApkInstallText.menuTitle(.finished("Installed.", ok: true)), "Install APK…")
        XCTAssertEqual(ApkInstallText.menuTitle(.sending("x.apk", fraction: 0.4)), "Sending x.apk… 40 %")
        XCTAssertEqual(ApkInstallText.menuTitle(.waiting("x.apk")), "Waiting for your phone…")
    }

    /// [FILES-16] The phase names the file as the person sees it, extension
    /// included.
    func testThePhaseNamesTheFileWithItsExtension() {
        let installer = ApkInstaller()
        installer.wait(for: URL(fileURLWithPath: "/tmp/x.apk"))
        XCTAssertEqual(ApkInstallText.line(installer.phase), "Waiting for your phone…")
        XCTAssertEqual(installer.phase, .waiting("x.apk"))
    }
}
