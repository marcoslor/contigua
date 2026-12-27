// The pairing sheet against a phone that shows its code and then waits for a
// person: nothing on the Mac may time out while the sheet is up, and Cancel
// must hang up so the phone can dismiss its prompt. v2 peer = TLS fake phone.

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
final class PairingFlowTests: XCTestCase {
    private var server: FakeServer!
    private var brain: FakeV2PhoneBrain!
    private var controller: ConnectionController!
    private var profile: Profile!

    override func setUp() async throws {
        // The window set's menu pass reads NSApp; a filtered run of this class
        // is the first thing that creates a window, so create the app first.
        _ = NSApplication.shared
        profile = TestDefaults.profile(prefix: "unit-pairing")!
        controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]), profile: profile)
        // One attempt may take 0.4 s; the person gets 30 s.
        controller.connectTimeout = 0.4
        controller.pairingTimeout = 30
        server = try FakeServer(trustingClientPem: controller.identity.certPem)
        brain = FakeV2PhoneBrain(identity: server.phoneIdentity, deviceId: "phone-1")
        server.brain = brain
    }

    override func tearDown() async throws {
        controller.shutdown()
        server.stop()
        TestDefaults.remove(profile)
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    private func spin(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private var comparing: Bool {
        guard let code = brain.lastCode else { return false }
        if case .pairing(_, .comparing(code: let shown)) = controller.link, shown == PairingCodeV2.codeHex(code) {
            return true
        }
        return false
    }

    /// The report: the Mac showed the sheet and, almost at once, "The phone stopped
    /// waiting". Here the code is up for four attempt-watchdogs; the sheet must hold.
    func testTheSheetStaysUpWhileAPersonCompares() throws {
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { comparing }, "never reached the code: \(controller.link)")
        XCTAssertEqual(controller.sheet, .code)

        spin(for: 1.6)
        XCTAssertTrue(comparing, "link moved on while the person was deciding: \(controller.link)")
        XCTAssertEqual(controller.sheet, .code)

        brain.allow(server.accepted.first!)
        XCTAssertTrue(spin { controller.link.isOnline }, "not online after Allow: \(controller.link)")
        XCTAssertTrue(controller.pairingSucceeded)
    }

    /// [PAIR-41] A phone whose shell service is not there pairs all the same: the
    /// sheet closes as paired, the pin is kept, and nothing is asked of the phone.
    /// The closed connection is a new dial, which finds the service.
    func testPAIR41_PairingEndsInSetupThenGoesOnline() throws {
        let asked = SessionLockedBox<[String]>(value: [])
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { comparing }, "never reached the code: \(controller.link)")
        let connection = try XCTUnwrap(server.accepted.first)
        brain.setupNeeds = "shizuku_stopped"
        server.onFrame = { _, frame in
            if let t = JSONFrame.decode(payload: frame.payload)?.t { asked.set(asked.get() + [t]) }
        }
        brain.allow(connection)
        let ref = PhoneRef(id: "phone-1", name: "Pixel", model: "Pixel")
        XCTAssertTrue(spin { controller.link == .settingUp(ref, .shizukuStopped) }, "\(controller.link)")
        XCTAssertTrue(controller.pairingSucceeded)
        XCTAssertTrue(controller.hasPinnedKey(deviceId: "phone-1"))
        XCTAssertEqual(controller.rememberedPhones.map(\.id), ["phone-1"])
        XCTAssertTrue(spin { controller.sheet == nil })

        // Longer than an attempt may take: no timer ends the wait.
        spin(for: 1)
        XCTAssertEqual(controller.link, .settingUp(ref, .shizukuStopped))
        XCTAssertEqual(asked.get(), [], "a setup connection answers nothing")

        brain.sendSetup(connection, needs: "starting")
        XCTAssertTrue(spin { controller.link == .settingUp(ref, .starting) }, "\(controller.link)")

        // Each hand-over closes without a word: never "closed early" (PAIR-23).
        connection.close()
        XCTAssertTrue(spin { controller.link == .connecting(ref) }, "\(controller.link)")
        XCTAssertNil(controller.banner)
    }

    func testCancelHangsUpOnThePhone() throws {
        let closed = expectation(description: "the phone sees EOF")
        closed.assertForOverFulfill = false
        server.onClosed = { _ in closed.fulfill() }
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { comparing })
        controller.sheet = nil
        controller.sheetDismissed()
        wait(for: [closed], timeout: 5)
        XCTAssertEqual(controller.link, .idle)
    }

    func testPairAgainOnAnAbsentPhoneTargetsItInTheAddSheet() throws {
        // PAIR-33/34: a trust-lost phone that is not in range opens the one
        // add-phone sheet with that phone as its target.
        let absent = PhoneRef(id: "absent-1", name: "Pixel 8", model: "G9S9B")
        controller.remembered.remember(absent)
        XCTAssertTrue(controller.discovered.isEmpty)
        controller.pairAgain(for: controller.remembered.phone(id: "absent-1")!)
        XCTAssertEqual(controller.sheet, .addPhone)
        XCTAssertEqual(controller.addPhoneTarget?.id, "absent-1")
        controller.sheet = nil
        controller.sheetDismissed()
        XCTAssertNil(controller.addPhoneTarget, "the target ends with the sheet")
    }

    func testDeniedAndTimedOutReachTheSheet() throws {
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertTrue(spin { comparing })
        let connection = try XCTUnwrap(server.accepted.first)
        server.brain = nil
        server.onFrame = { _, _ in }
        connection.sendJSON(["t": "error", "code": "pair_timeout"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { connection.close() }
        XCTAssertTrue(spin {
            if case .pairing(_, .timedOut) = controller.link { return true }
            return false
        }, "\(controller.link)")
    }

    private var unreachable: Bool {
        if case .pairing(_, .unreachable) = controller.link { return true }
        return false
    }

    /// PAIR-6/PAIR-5 (#379): the hint's clock runs only while the code is up;
    /// a dropped pairing stops it and Try again's dial starts with none.
    func testTheSlowHintClockRunsOnlyWhileComparing_PAIR6_PAIR5() throws {
        controller.connectManually(host: "127.0.0.1", port: server.port)
        XCTAssertNil(controller.slowHintClock, "no clock while dialling")
        XCTAssertTrue(spin { comparing }, "never reached the code: \(controller.link)")
        let code = try XCTUnwrap(brain.lastCode)
        XCTAssertEqual(controller.slowHintClock?.code, PairingCodeV2.codeHex(code))

        server.stop()
        XCTAssertTrue(spin { unreachable }, "\(controller.link)")
        XCTAssertNil(controller.slowHintClock, "a failure stops the clock")
        controller.retryPairing()
        guard case .pairing(_, .contacting) = controller.link else { return XCTFail("\(controller.link)") }
        XCTAssertNil(controller.slowHintClock, "Try again dials with no clock running")
    }

    /// PAIR-14/PAIR-33/PAIR-34 (#380): Pair again on a phone that is not
    /// discovered dials its last address; a reinstalled phone is not there any
    /// more, so the unreachable sheet offers Add Phone…, which ends the
    /// pairing and opens the add-phone sheet instead of looping on Try again.
    func testAStaleLastAddressOffersAddPhone_PAIR14_PAIR33_PAIR34() throws {
        let dead = try FakeServer(trustingClientPem: controller.identity.certPem)
        let deadPort = dead.port
        dead.stop()
        let old = PhoneRef(id: "old-1", name: "Pixel 8", model: "G9S9B")
        controller.remembered.remember(old)
        controller.cache.store(CachedAddress(host: "127.0.0.1", port: deadPort), deviceId: "old-1")
        XCTAssertTrue(controller.discovered.isEmpty)

        controller.pairAgain(for: try XCTUnwrap(controller.remembered.phone(id: "old-1")))
        XCTAssertEqual(controller.sheet, .code)
        XCTAssertEqual(controller.pairingDial, .lastAddress)
        XCTAssertTrue(spin { unreachable }, "\(controller.link)")
        guard case .pairing(_, let state) = controller.link else { return XCTFail("\(controller.link)") }
        XCTAssertTrue(PairingDial.offersAddPhone(controller.pairingDial, state: state))

        // Try again keeps the same dial (and so the same way out).
        controller.retryPairing()
        XCTAssertEqual(controller.pairingDial, .lastAddress)
        XCTAssertTrue(spin { unreachable }, "\(controller.link)")

        controller.addPhoneInsteadOfPairing()
        XCTAssertEqual(controller.sheet, .addPhone)
        XCTAssertNil(controller.addPhoneTarget, "the reinstalled phone has a new id: no old target to mark")
        XCTAssertNil(controller.pairingDial, "the pairing ended")
        if case .pairing = controller.link { XCTFail("still pairing: \(controller.link)") }
    }

    /// PAIR-14 (#380): a bare address (no discovery record, no remembered
    /// phone) that cannot be reached keeps Cancel and Try again only; Add
    /// Phone… is for a remembered phone's stale address.
    func testATypedAddressDoesNotOfferAddPhone_PAIR14() throws {
        let dead = try FakeServer(trustingClientPem: controller.identity.certPem)
        let deadPort = dead.port
        dead.stop()
        controller.connectManually(host: "127.0.0.1", port: deadPort)
        XCTAssertEqual(controller.pairingDial, .typedAddress)
        XCTAssertTrue(spin { unreachable }, "\(controller.link)")
        guard case .pairing(_, let state) = controller.link else { return XCTFail("\(controller.link)") }
        XCTAssertFalse(PairingDial.offersAddPhone(controller.pairingDial, state: state))
        controller.addPhoneInsteadOfPairing()
        XCTAssertEqual(controller.sheet, .code, "no way out where none is offered")
    }
}
