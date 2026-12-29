// What the user reads for a failed connection, and when the Mac keeps trying.

import XCTest
@testable import ContiguaCore

final class ConnectionFailureTests: XCTestCase {

    func testPhoneErrorCodesReadAsTheirMeaning() {
        XCTAssertEqual(ConnectionFailure.message(for: "no-pin"),
                       "Pairing was removed on the phone, pair again")
        XCTAssertEqual(ConnectionFailure.message(for: "bad_pin"),
                       "This phone's identity changed. Pair again.")
        XCTAssertEqual(ConnectionFailure.message(for: "pin-mismatch"),
                       "This phone's identity changed. Pair again.")
        XCTAssertEqual(ConnectionFailure.message(for: "busy", phoneName: "Pixel 9"),
                       "Pixel 9 is pairing with another Mac.")
        XCTAssertEqual(ConnectionFailure.message(for: "pair_denied"), "Pairing was denied")
        XCTAssertEqual(ConnectionFailure.message(for: "version"),
                       "This phone runs an incompatible version of Contigua")
        XCTAssertEqual(ConnectionFailure.message(for: "protocol"), "The phone rejected a message from this Mac")
        XCTAssertEqual(ConnectionFailure.message(for: "no_stream"), "That window is no longer open on the phone")
        XCTAssertEqual(ConnectionFailure.message(for: "launch_failed"),
                       "The app could not be started on the phone")
    }

    func testEveryPhoneErrorCodeInTheProtocolHasAMessage() {
        for code in ["busy", "full", "bad_pin", "pair_denied", "pair_timeout", "pair_exporter", "version",
                     "protocol", "no_stream", "launch_failed", "connections_off", "pairing_off"] {
            XCTAssertNotNil(ConnectionFailure.message(for: code), code)
        }
    }

    func testGateRefusalsNameThePhone() {
        XCTAssertEqual(ConnectionFailure.message(for: "connections_off", phoneName: "Pixel 9"),
                       "Connections are turned off on Pixel 9.")
        XCTAssertEqual(ConnectionFailure.message(for: "pairing_off", phoneName: "Pixel 9"),
                       "Pixel 9 isn't accepting new pairings.")
    }

    /// [PAIR-13] `full` reads the phone's own `max`, and a phone that sends
    /// none is served as today's.
    func testAFullPhoneSaysHowManyMacsItHas() {
        XCTAssertEqual(ConnectionFailure.fullReason(max: 3), "full:3")
        XCTAssertEqual(ConnectionFailure.fullReason(max: nil), "full:3")
        XCTAssertEqual(ConnectionFailure.message(for: "full:3", phoneName: "Pixel 9"),
                       "Pixel 9 is already connected to 3 Macs.")
        XCTAssertEqual(ConnectionFailure.message(for: "full:1", phoneName: "Pixel 9"),
                       "Pixel 9 is already connected to 1 Mac.")
        XCTAssertNil(ConnectionFailure.fullMax("busy"))
        XCTAssertNil(ConnectionFailure.fullMax("full:many"))
        XCTAssertTrue(ConnectionFailure.retriesAutomatically("full:3"))
    }

    func testPairingTimeoutSaysWhatHappened() {
        XCTAssertEqual(ConnectionFailure.message(for: "pair_timeout"),
                       "Nobody tapped Allow on the phone in time. Try again.")
        XCTAssertEqual(ConnectionFailure.message(for: "pair_exporter"),
                       "This phone's Android version can't make a secure pairing code. Update Android or Contigua.")
    }

    func testIdentityMismatchExplainsTheRememberedAddress() {
        XCTAssertEqual(ConnectionFailure.message(for: ConnectionFailure.identityMismatch),
                       "Another phone is using the remembered address.")
    }

    func testTransientCloseHasNoMessageSoTheUIShowsReconnecting() {
        for reason in ["closed-by-peer", "timeout", "receive", "failed", "cancelled", "framing", "closed"] {
            XCTAssertNil(ConnectionFailure.message(for: reason), reason)
        }
        XCTAssertNil(ConnectionFailure.message(for: "some_future_code"))
    }

    func testTransientFailuresRetry() {
        for reason in ["closed-by-peer", "timeout", "receive", "failed", "busy", "tls", "no-pin",
                       "connections_off", "pairing_off"] {
            XCTAssertTrue(ConnectionFailure.retriesAutomatically(reason), reason)
        }
    }

    func testPairingFailuresDoNotRetryBecauseEveryRetryPromptsThePhone() {
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("pair_denied"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("pair_timeout"))
        // R2: a cooldown retries only on the person's click, never by itself.
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("pair_cooldown"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("pair_exporter"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("version"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("pin-mismatch"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically("bad_pin"))
        XCTAssertFalse(ConnectionFailure.retriesAutomatically(ConnectionFailure.identityMismatch))
    }
}
