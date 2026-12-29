// The connection state machine the UI sees (docs/design/mac-redesign.md §4.3),
// driven with a fake clock: no sockets, no timers.

import XCTest
@testable import ContiguaCore

final class LinkMachineTests: XCTestCase {
    private let phone = PhoneRef(id: "aaa", name: "Pixel 9", model: "Pixel 9")
    private let other = PhoneRef(id: "bbb", name: "Galaxy", model: "SM-S936B")
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func online() -> LinkMachine {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        machine.handle(.welcome(phone), at: at(1))
        return machine
    }

    func testOnlyTheTwoRetryStatesAreDownForWindows() {
        XCTAssertTrue(Link.reconnecting(phone).isDown)
        XCTAssertTrue(Link.offline(phone, .unreachable).isDown)
        XCTAssertFalse(Link.connecting(phone).isDown)
        XCTAssertFalse(Link.online(phone).isDown)
        XCTAssertFalse(Link.idle.isDown)
        XCTAssertFalse(Link.needsPairing(phone).isDown)
        XCTAssertFalse(Link.pairing(phone, .contacting).isDown)
    }

    func testAPairingFailureDoesNotRestoreTheWindows() {
        // online -> needsPairing is not "down", but it is no session either.
        // The one-shot linkLost is the truth; the reconcile must leave it.
        XCTAssertEqual(Link.online(phone).windowDesiredDown, false)
        XCTAssertNil(Link.needsPairing(phone).windowDesiredDown)
        XCTAssertNil(Link.idle.windowDesiredDown)
        XCTAssertNil(Link.connecting(phone).windowDesiredDown)
        XCTAssertNil(Link.pairing(phone, .verifying).windowDesiredDown)
        XCTAssertEqual(Link.reconnecting(phone).windowDesiredDown, true)
        XCTAssertEqual(Link.offline(phone, .unreachable).windowDesiredDown, true)
    }

    // MARK: Launch

    func testLaunchWithoutARememberedPhoneStaysIdle() {
        var machine = LinkMachine()
        XCTAssertEqual(machine.handle(.launch(nil), at: t0), [])
        XCTAssertEqual(machine.link, .idle)
    }

    func testLaunchWithARememberedPhoneConnectsAtOnceWithoutAScreen() {
        var machine = LinkMachine()
        XCTAssertEqual(machine.handle(.launch(phone), at: t0), [.attempt(after: 0)])
        XCTAssertEqual(machine.link, .connecting(phone))
        XCTAssertNil(machine.link.banner)
        XCTAssertEqual(machine.link.chip, Chip(text: "Connecting…", style: .grey))
    }

    func testWelcomeGoesOnline() {
        let machine = online()
        XCTAssertEqual(machine.link, .online(phone))
        XCTAssertEqual(machine.link.chip, Chip(text: "Connected", style: .green))
        XCTAssertNil(machine.link.banner)
    }

    // MARK: Transient failures are silent

    func testTransientFailuresBackOffAndShowNothing() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        for (index, delay) in [1.0, 2, 4, 8, 15, 15, 15].enumerated() {
            let actions = machine.handle(.attemptFailed(reason: "closed-by-peer"), at: at(Double(index)))
            XCTAssertEqual(actions, [.attempt(after: delay)], "failure \(index + 1)")
            XCTAssertEqual(machine.link, .connecting(phone))
            XCTAssertNil(machine.link.banner)
        }
    }

    func testEveryTransientReasonOnlyRetries() {
        for reason in ["closed-by-peer", "timeout", "receive", "failed", "cancelled", "framing", "closed"] {
            var machine = online()
            let actions = machine.handle(.attemptFailed(reason: reason), at: at(5))
            XCTAssertEqual(actions, [.attempt(after: 1)], reason)
            XCTAssertEqual(machine.link, .reconnecting(phone), reason)
            XCTAssertNil(machine.link.banner, reason)
        }
    }

    func testLinkLossWhileOnlineBecomesReconnecting() {
        var machine = online()
        machine.handle(.attemptFailed(reason: "closed-by-peer"), at: at(10))
        XCTAssertEqual(machine.link, .reconnecting(phone))
        XCTAssertEqual(machine.link.chip, Chip(text: "Reconnecting…", style: .pulsingOrange))
    }

    func testOfflineOnlyAfterFifteenSecondsWithoutASession() {
        var machine = online()
        // The last welcome address is known: the 15 s sentence is the one that
        // fits, not PAIR-35's "Can't find" (no address and no advertisement).
        machine.handle(.reachability(advertised: false, hasAddress: true, changed: false), at: at(2))
        machine.handle(.attemptFailed(reason: "closed-by-peer"), at: at(10))
        machine.handle(.tick, at: at(24.9))
        XCTAssertEqual(machine.link, .reconnecting(phone))
        machine.handle(.tick, at: at(25))
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
        XCTAssertEqual(machine.link.banner?.action, .tryNow)
        XCTAssertEqual(machine.link.banner?.text, "Can't reach Pixel 9. Check that it's on the same Wi-Fi.")
    }

    func testOfflineAtLaunchUsesTheSameFifteenSeconds() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        machine.handle(.reachability(advertised: false, hasAddress: true, changed: false), at: t0)
        machine.handle(.tick, at: at(14))
        XCTAssertEqual(machine.link, .connecting(phone))
        machine.handle(.tick, at: at(15))
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
    }

    func testOfflineRetriesKeepTheFifteenSecondCadenceAndRecoverSilently() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        machine.handle(.reachability(advertised: false, hasAddress: true, changed: false), at: t0)
        machine.handle(.tick, at: at(15))
        let actions = machine.handle(.attemptFailed(reason: "timeout"), at: at(16))
        XCTAssertEqual(actions, [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
        machine.handle(.welcome(phone), at: at(40))
        XCTAssertEqual(machine.link, .online(phone))
        XCTAssertNil(machine.link.banner)
    }

    // MARK: Hints reset the backoff

    func testReachabilityHintsAndTryNowRetryImmediately() {
        for event in [LinkEvent.reachabilityHint, .tryNow] {
            var machine = LinkMachine()
            machine.handle(.launch(phone), at: t0)
            for _ in 0..<4 { machine.handle(.attemptFailed(reason: "timeout"), at: at(1)) }
            XCTAssertEqual(machine.consecutiveFailures, 4)
            XCTAssertEqual(machine.handle(event, at: at(5)), [.attempt(after: 0)], "\(event)")
            XCTAssertEqual(machine.consecutiveFailures, 0)
        }
    }

    func testHintsDoNothingWhileOnlineOrWaitingForTheUser() {
        var machine = online()
        XCTAssertEqual(machine.handle(.reachabilityHint, at: at(5)), [])
        machine.handle(.attemptFailed(reason: "pin-mismatch"), at: at(6))
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.handle(.reachabilityHint, at: at(7)), [])
        XCTAssertEqual(machine.handle(.tryNow, at: at(8)), [])
    }

    // MARK: Failures that need the user

    func testRejectedKeyNeedsPairingAndStopsRetrying() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "bad_pin"), at: at(5)), [.stopAttempts])
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.link.banner, Banner(text: "Pixel 9 no longer trusts this Mac.", action: .pairAgain))
        XCTAssertEqual(machine.link.chip, Chip(text: "Pair again", style: .orange))
    }

    // MARK: PAIR-23: the phone no longer has this Mac

    func testNotPairedIsTheTrustLostStateAtOnce() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "not_paired"), at: at(5)), [.stopAttempts])
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.link.banner, Banner(text: "Pixel 9 no longer trusts this Mac.", action: .pairAgain))
        XCTAssertEqual(machine.link.chip, Chip(text: "Pair again", style: .orange))
    }

    func testARetryWhilePairingsAreOffKeepsItsSentenceAndBackoff() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "pairing_off"), at: at(1)), [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .offline(phone, .pairingsOff))
        XCTAssertEqual(machine.link.banner?.text, "Pixel 9 isn't accepting new pairings.")
        // The retry cannot present a pin at all: that is the same refusal, not a
        // lost key (it used to become "no longer trusts this Mac" a second in).
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "no-pin"), at: at(2)), [.attempt(after: 2)])
        XCTAssertEqual(machine.link, .offline(phone, .pairingsOff))
        XCTAssertEqual(machine.link.banner?.text, "Pixel 9 isn't accepting new pairings.")
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "pairing_off"), at: at(4)), [.attempt(after: 4)])
        XCTAssertEqual(machine.link.banner?.text, "Pixel 9 isn't accepting new pairings.")
    }

    func testASilentEarlyCloseNeedsPairingOnlyTheSecondTimeInARow() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        // One close may be the phone restarting: retry on the normal backoff.
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "closed-early"), at: at(1)), [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .connecting(phone))
        XCTAssertNil(machine.link.banner)
        // The second in a row is the phone refusing this Mac without a word.
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "closed-early"), at: at(3)), [.stopAttempts])
        XCTAssertEqual(machine.link, .needsPairing(phone))
    }

    func testAnEarlyCloseCounterStartsOverAfterASessionOrTryNow() {
        var onlineAgain = LinkMachine()
        onlineAgain.handle(.launch(phone), at: t0)
        onlineAgain.handle(.attemptFailed(reason: "closed-early"), at: at(1))
        onlineAgain.handle(.welcome(phone), at: at(3))
        XCTAssertEqual(onlineAgain.handle(.attemptFailed(reason: "closed-early"), at: at(5)), [.attempt(after: 1)])
        XCTAssertNotEqual(onlineAgain.link, .needsPairing(phone))

        var retried = LinkMachine()
        retried.handle(.launch(phone), at: t0)
        retried.handle(.attemptFailed(reason: "closed-early"), at: at(1))
        retried.handle(.tryNow, at: at(2))
        XCTAssertEqual(retried.handle(.attemptFailed(reason: "closed-early"), at: at(4)), [.attempt(after: 1)])
        XCTAssertNotEqual(retried.link, .needsPairing(phone))
    }

    /// [PAIR-13, PAIR-43] Three Macs are connected: said at once, retried on
    /// the normal backoff, so a place that comes free is taken in seconds.
    func testAFullPhoneSaysSoAtOnceAndRetriesOnTheBackoff() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "full:3"), at: at(2)), [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .offline(phone, .full(3)))
        XCTAssertEqual(machine.link.banner?.text, "Pixel 9 is already connected to 3 Macs.")
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "full:3"), at: at(4)), [.attempt(after: 2)])
        // A Mac leaves: any other failure reads as unreachable again.
        machine.handle(.attemptFailed(reason: "timeout"), at: at(20))
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
    }

    /// [PAIR-13, PAIR-21] `busy` to a paired Mac is its own older session still
    /// ending: no banner, the normal backoff.
    func testBusyToAPairedMacIsAPlainRetry() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "busy"), at: at(2)), [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .connecting(phone))
        XCTAssertNil(machine.link.banner)
        var dropped = online()
        XCTAssertEqual(dropped.handle(.attemptFailed(reason: "busy"), at: at(5)), [.attempt(after: 1)])
        XCTAssertEqual(dropped.link, .reconnecting(phone))
    }

    /// [PAIR-13, PAIR-45] While pairing, `busy` and `full` are the phone's
    /// answer to this Mac: the sheet says them, and nothing retries.
    func testAPairingHearsThatAnotherMacIsPairingOrThatThePhoneIsFull() {
        for reason in ["busy", "full:3"] {
            var machine = LinkMachine()
            machine.handle(.beginPairing(phone), at: t0)
            XCTAssertEqual(machine.handle(.attemptFailed(reason: reason), at: at(1)), [])
            XCTAssertEqual(machine.link, .pairing(phone, .refused(reason)))
        }
        // The places filled while the prompt waited: the Allow counted, and
        // the sheet still says why there is no connection.
        var late = LinkMachine()
        late.handle(.beginPairing(phone), at: t0)
        late.handle(.pairApproved, at: at(9))
        XCTAssertEqual(late.handle(.attemptFailed(reason: "full:3"), at: at(10)), [])
        XCTAssertEqual(late.link, .pairing(phone, .refused("full:3")))
    }

    func testConnectionsOffRetriesEveryThirtySeconds() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "connections_off"), at: at(5)),
                       [.attempt(after: 30)])
        XCTAssertEqual(machine.link, .offline(phone, .connectionsOff))
        XCTAssertEqual(machine.link.banner?.text, "Connections are turned off on Pixel 9.")
        XCTAssertNil(machine.link.banner?.action)
        // PAIR-35: the switch may come back, but a failing attempt never spins
        // faster than once per 30 s.
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "connections_off"), at: at(35)),
                       [.attempt(after: 30)])
    }

    func testPairingsOffNamesThePhoneAndKeepsTheBackoff() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "pairing_off"), at: at(5)),
                       [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .offline(phone, .pairingsOff))
        XCTAssertEqual(machine.link.banner?.text, "Pixel 9 isn't accepting new pairings.")
    }

    func testPairingRefusedByThePhoneStaysInTheSheet() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.attemptFailed(reason: "pairing_off"), at: at(2))
        XCTAssertEqual(machine.link, .pairing(phone, .refused("pairing_off")))
    }

    func testVersionMismatchStopsRetryingButTryNowRestarts() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "version"), at: at(5)), [.stopAttempts])
        XCTAssertEqual(machine.link, .offline(phone, .versionMismatch))
        XCTAssertNil(machine.link.banner?.action)
        XCTAssertEqual(machine.handle(.tryNow, at: at(9)), [.attempt(after: 0)])
    }

    func testLocalNetworkDeniedStopsAndExplains() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.localNetworkDenied, at: at(1)), [.stopAttempts])
        XCTAssertEqual(machine.link.banner?.action, .openSettings)
    }

    // MARK: Pairing

    func testPairingIsUserDrivenAndBlocksAutomaticAttempts() {
        var machine = LinkMachine()
        let actions = machine.handle(.beginPairing(phone), at: t0)
        XCTAssertEqual(actions, [.stopAttempts, .startPairing(phone)])
        XCTAssertEqual(machine.link, .pairing(phone, .contacting))
        XCTAssertNil(machine.link.chip)
    }

    func testComparingTheCodeToOnline() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.codeShown(phone, code: "123456"), at: at(1))
        XCTAssertEqual(machine.link, .pairing(phone, .comparing(code: "123456")))
        machine.handle(.pairApproved, at: at(30))
        XCTAssertEqual(machine.link, .pairing(phone, .verifying))
        machine.handle(.welcome(phone), at: at(30.2))
        XCTAssertEqual(machine.link, .online(phone))
    }

    func testWaitingForAPersonNeverTimesOutOnTheMac() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.codeShown(phone, code: "123456"), at: at(1))
        for second in stride(from: 2.0, through: 125.0, by: 1.0) {
            XCTAssertEqual(machine.handle(.tick, at: at(second)), [])
        }
        XCTAssertEqual(machine.link, .pairing(phone, .comparing(code: "123456")))
    }

    /// PAIR-5: a phone inside its cooldown answers with its own code, and the
    /// sheet can say to wait instead of repeating a denial.
    func testACooldownIsItsOwnStateWithItsOwnWords() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.codeShown(phone, code: "123456"), at: at(1))
        machine.handle(.attemptFailed(reason: "pair_cooldown"), at: at(2))
        XCTAssertEqual(machine.link, .pairing(phone, .coolingDown(until: at(32))))
        XCTAssertEqual(PairingCopy.coolingDown, "Wait a moment, then try again.")
        // PAIR-6: the 20 s hint appears exactly at the mark, not before.
        XCTAssertNil(PairingCopy.slowHint(after: 19.9))
        XCTAssertEqual(PairingCopy.slowHint(after: 20),
                       "Check your phone: Contigua's notifications may be turned off.")

        // A launch (no code on screen yet) that meets the same cooldown shows
        // the sheet too, instead of a silent offline link.
        var launch = LinkMachine()
        launch.handle(.launch(phone), at: t0)
        XCTAssertEqual(launch.handle(.attemptFailed(reason: "pair_cooldown"), at: at(1)), [.stopAttempts])
        XCTAssertEqual(launch.link, .pairing(phone, .coolingDown(until: at(31))))
    }

    func testDeniedTimedOutAndLostAreInlineStates() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.codeShown(phone, code: "123456"), at: at(1))
        machine.handle(.attemptFailed(reason: "pair_denied"), at: at(2))
        XCTAssertEqual(machine.link, .pairing(phone, .denied(until: at(32))))

        var timedOut = LinkMachine()
        timedOut.handle(.beginPairing(phone), at: t0)
        timedOut.handle(.codeShown(phone, code: "123456"), at: at(1))
        XCTAssertEqual(timedOut.handle(.attemptFailed(reason: "pair_timeout"), at: at(121)), [])
        XCTAssertEqual(timedOut.link, .pairing(phone, .timedOut))

        // A connection that drops is not "nobody answered": the person may be mid-tap.
        var lost = LinkMachine()
        lost.handle(.beginPairing(phone), at: t0)
        lost.handle(.codeShown(phone, code: "123456"), at: at(1))
        lost.handle(.attemptFailed(reason: "closed-by-peer"), at: at(5))
        XCTAssertEqual(lost.link, .pairing(phone, .unreachable))
    }

    func testUnreachableWhilePairing() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.attemptFailed(reason: "timeout"), at: at(6))
        XCTAssertEqual(machine.link, .pairing(phone, .unreachable))
    }

    func testPairingNeverRetriesOnItsOwn() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        for reason in ["closed-by-peer", "timeout", "pair_denied", "pair_timeout", "busy", "full:3"] {
            XCTAssertEqual(machine.handle(.attemptFailed(reason: reason), at: at(3)), [], reason)
        }
        XCTAssertEqual(machine.handle(.reachabilityHint, at: at(4)), [])
        XCTAssertEqual(machine.handle(.tryNow, at: at(4)), [])
    }

    func testTryAgainIsANewPairing() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.attemptFailed(reason: "pair_timeout"), at: at(16))
        XCTAssertEqual(machine.handle(.beginPairing(phone), at: at(20)), [.stopAttempts, .startPairing(phone)])
        XCTAssertEqual(machine.link, .pairing(phone, .contacting))
    }

    func testCancelReturnsToWhereTheUserWas() {
        var remembered = online()
        remembered.handle(.attemptFailed(reason: "pin-mismatch"), at: at(5))
        remembered.handle(.beginPairing(phone), at: at(6))
        XCTAssertEqual(remembered.handle(.cancelPairing, at: at(7)), [])
        XCTAssertEqual(remembered.link, .needsPairing(phone))

        var recovering = LinkMachine()
        recovering.handle(.launch(phone), at: t0)
        recovering.handle(.beginPairing(other), at: at(2))
        XCTAssertEqual(recovering.handle(.cancelPairing, at: at(3)), [.attempt(after: 0)])
        XCTAssertEqual(recovering.link, .connecting(phone))

        var fresh = LinkMachine()
        fresh.handle(.beginPairing(phone), at: t0)
        XCTAssertEqual(fresh.handle(.cancelPairing, at: at(1)), [])
        XCTAssertEqual(fresh.link, .idle)
    }

    func testAManualLaunchThatAsksForACodeBecomesPairing() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.codeShown(phone, code: "123456"), at: at(1)), [.stopAttempts])
        XCTAssertEqual(machine.link, .pairing(phone, .comparing(code: "123456")))
    }

    // MARK: Switching and forgetting

    func testForgetTheActivePhoneLeavesIdleAndStops() {
        var machine = online()
        XCTAssertEqual(machine.handle(.forget(deviceId: "aaa"), at: at(5)), [.stopAttempts])
        XCTAssertEqual(machine.link, .idle)
    }

    func testForgettingAnotherPhoneChangesNothing() {
        var machine = online()
        XCTAssertEqual(machine.handle(.forget(deviceId: "bbb"), at: at(5)), [])
        XCTAssertEqual(machine.link, .online(phone))
    }

    func testActivateConnectsToTheOtherPhone() {
        var machine = online()
        XCTAssertEqual(machine.handle(.activate(other), at: at(5)), [.attempt(after: 0)])
        XCTAssertEqual(machine.link, .connecting(other))
    }

    func testRetrySchedule() {
        XCTAssertEqual(ReconnectPolicy.delay(afterFailures: 0), 0)
        XCTAssertEqual((1...8).map { ReconnectPolicy.delay(afterFailures: $0) }, [1, 2, 4, 8, 15, 15, 15, 15])
    }


    // MARK: Trust lost (PAIR-30..33)

    func testForgottenIsTrustLostAtOnce() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "forgotten"), at: at(5)), [.stopAttempts])
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.trustLossKind, .told)
        XCTAssertEqual(machine.link.banner, Banner(text: "Pixel 9 no longer trusts this Mac.",
                                                   action: .pairAgain))
        XCTAssertEqual(machine.link.chip, Chip(text: "Pair again", style: .orange))
    }

    func testACertificateUnknownTwiceIsTrustLost() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "certificate_unknown"), at: at(5)),
                       [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .reconnecting(phone))
        XCTAssertNil(machine.trustLossKind)
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "certificate_unknown"), at: at(6)),
                       [.stopAttempts])
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.trustLossKind, .told)
    }

    func testABadCertificateCountsLikeACertificateUnknown() {
        var machine = online()
        _ = machine.handle(.attemptFailed(reason: "bad_certificate"), at: at(5))
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "bad_certificate"), at: at(6)), [.stopAttempts])
        XCTAssertEqual(machine.trustLossKind, .told)
    }

    func testOneCertificateUnknownRetries() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "certificate_unknown"), at: at(5)),
                       [.attempt(after: 1)])
        XCTAssertEqual(machine.handle(.welcome(phone), at: at(6)).count, 0)
        XCTAssertEqual(machine.link, .online(phone))
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "certificate_unknown"), at: at(7)),
                       [.attempt(after: 1)], "a session in between starts the count over")
    }

    func testAPinMismatchForAForeignPhoneKeepsRetrying() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "foreign-pin"), at: at(5)), [.attempt(after: 1)])
        XCTAssertEqual(machine.link, .reconnecting(phone))
        XCTAssertNil(machine.trustLossKind)
    }

    func testInferredTrustLostRechecksQuietlyAndClearsOnPinPass() {
        var machine = online()
        _ = machine.handle(.reachability(advertised: true, hasAddress: true, changed: false), at: at(4))
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "pin-mismatch"), at: at(5)), [])
        XCTAssertEqual(machine.link, .needsPairing(phone))
        XCTAssertEqual(machine.trustLossKind, .inferred)
        // The next re-check is the 60 s tick, not the 1/2/4 s reconnect loop.
        for second in 6...63 {
            XCTAssertEqual(machine.handle(.tick, at: at(Double(second))), [], "tick \(second)")
        }
        XCTAssertEqual(machine.handle(.tick, at: at(65)), [.attempt(after: 0)])
        // A passing pin ends it at once.
        _ = machine.handle(.welcome(phone), at: at(66))
        XCTAssertEqual(machine.link, .online(phone))
        XCTAssertNil(machine.trustLossKind)
    }

    func testAnAdvertisementChangeRechecksAnInferredPhoneAtOnce() {
        var machine = online()
        _ = machine.handle(.attemptFailed(reason: "pin-mismatch"), at: at(5))
        XCTAssertEqual(machine.trustLossKind, .inferred)
        XCTAssertEqual(machine.handle(.reachability(advertised: true, hasAddress: true, changed: true),
                                      at: at(6)), [.attempt(after: 0)])
        XCTAssertEqual(machine.handle(.reachability(advertised: true, hasAddress: true, changed: false),
                                      at: at(7)), [])
    }

    func testASpoofedAdvertisementCannotStopTheRealPhone() {
        var machine = online()
        _ = machine.handle(.reachability(advertised: true, hasAddress: true, changed: true), at: at(4))
        _ = machine.handle(.attemptFailed(reason: "pin-mismatch"), at: at(5))
        XCTAssertEqual(machine.trustLossKind, .inferred)
        // The real phone answers with the pinned certificate on a later re-check.
        _ = machine.handle(.tick, at: at(65))
        _ = machine.handle(.welcome(phone), at: at(66))
        XCTAssertEqual(machine.link, .online(phone))
        XCTAssertNil(machine.trustLossKind)
    }

    func testTheTrustLostBannerOffersPairAgainOnly() {
        let banner = Link.needsPairing(phone).banner
        XCTAssertEqual(banner?.text, "Pixel 9 no longer trusts this Mac.")
        XCTAssertEqual(banner?.action, .pairAgain)
        XCTAssertEqual(banner?.actionTitle, "Pair again")
        XCTAssertNil(Link.needsPairing(phone).windowDesiredDown, "no close leaves the windows down")
    }

    func testLaunchRestoresTrustLostWithoutAnAttempt() {
        var told = LinkMachine()
        XCTAssertEqual(told.handle(.restoreTrustLost(phone, .told), at: t0), [.stopAttempts])
        XCTAssertEqual(told.link, .needsPairing(phone))
        XCTAssertEqual(told.trustLossKind, .told)

        var inferred = LinkMachine()
        XCTAssertEqual(inferred.handle(.restoreTrustLost(phone, .inferred), at: t0), [])
        XCTAssertEqual(inferred.link, .needsPairing(phone))
        XCTAssertEqual(inferred.trustLossKind, .inferred)
        XCTAssertEqual(inferred.handle(.reachability(advertised: true, hasAddress: true, changed: true),
                                       at: at(1)), [.attempt(after: 0)])
    }

    func testInferredWithNoAdvertisementKeepsTheLastAddressOnTheBackoff() {
        // PAIR-31/35: with the record off the air and a last welcome address,
        // the quiet state still dials that address on the normal backoff.
        var machine = LinkMachine()
        _ = machine.handle(.restoreTrustLost(phone, .inferred), at: t0)
        XCTAssertEqual(machine.handle(.reachability(advertised: false, hasAddress: true, changed: false),
                                      at: at(1)), [])
        XCTAssertEqual(machine.handle(.tick, at: at(2)), [.attempt(after: 0)])
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "pin-mismatch"), at: at(3)),
                       [.attempt(after: 1)])
        XCTAssertEqual(machine.trustLossKind, .inferred)
        // With neither the record nor an address there is nothing to dial.
        var nowhere = LinkMachine()
        _ = nowhere.handle(.restoreTrustLost(phone, .inferred), at: t0)
        _ = nowhere.handle(.reachability(advertised: false, hasAddress: false, changed: false), at: at(1))
        XCTAssertEqual(nowhere.handle(.tick, at: at(70)), [])
    }

    func testWelcomeOrForgetEndsTrustLost() {
        var paid = LinkMachine()
        _ = paid.handle(.restoreTrustLost(phone, .told), at: t0)
        _ = paid.handle(.welcome(phone), at: at(1))
        XCTAssertNil(paid.trustLossKind)
        XCTAssertEqual(paid.link, .online(phone))

        var forgotten = LinkMachine()
        _ = forgotten.handle(.restoreTrustLost(phone, .inferred), at: t0)
        XCTAssertEqual(forgotten.handle(.forget(deviceId: "aaa"), at: at(1)), [.stopAttempts])
        XCTAssertNil(forgotten.trustLossKind)
        XCTAssertEqual(forgotten.link, .idle)
    }

    // MARK: Connections off and not found (PAIR-35)

    func testConnectionsOffShowsTheHintAndSlowsToThirtySeconds() {
        var machine = online()
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "connections_off"), at: at(5)),
                       [.attempt(after: 30)])
        XCTAssertEqual(machine.link, .offline(phone, .connectionsOff))
        XCTAssertEqual(machine.link.banner,
                       Banner(text: "Connections are turned off on Pixel 9.", action: nil,
                              detail: "Open Contigua on your phone and tap Turn on."))
        // A new advertisement retries now, then the next failure waits again.
        XCTAssertEqual(machine.handle(.reachability(advertised: true, hasAddress: true, changed: true),
                                      at: at(6)), [.attempt(after: 0)])
        XCTAssertEqual(machine.handle(.attemptFailed(reason: "connections_off"), at: at(7)),
                       [.attempt(after: 30)])
    }

    func testWelcomeClearsTheConnectionsOffBanner() {
        var machine = online()
        _ = machine.handle(.attemptFailed(reason: "connections_off"), at: at(5))
        XCTAssertNotNil(machine.link.banner)
        _ = machine.handle(.welcome(phone), at: at(6))
        XCTAssertNil(machine.link.banner)
    }

    func testNotFoundAfterThirtySecondsWithNoAdvertisementOrAddress() {
        var machine = LinkMachine()
        _ = machine.handle(.launch(phone), at: t0)
        _ = machine.handle(.reachability(advertised: false, hasAddress: false, changed: false), at: t0)
        for second in 1...29 { XCTAssertEqual(machine.handle(.tick, at: at(Double(second))), []) }
        XCTAssertEqual(machine.link, .connecting(phone))
        _ = machine.handle(.tick, at: at(30))
        XCTAssertEqual(machine.link, .offline(phone, .notFound))
        XCTAssertEqual(machine.link.banner,
                       Banner(text: "Can't find Pixel 9 on this network.",
                              action: nil,
                              detail: "Check that the phone is on the same Wi-Fi and Contigua is running."))
        XCTAssertEqual(machine.handle(.reachability(advertised: true, hasAddress: false, changed: true),
                                      at: at(31)), [.attempt(after: 0)])
    }

    func testANotFoundPhoneWithALastAddressOnlyEverSaysUnreachable() {
        var machine = LinkMachine()
        _ = machine.handle(.launch(phone), at: t0)
        _ = machine.handle(.reachability(advertised: false, hasAddress: true, changed: false), at: t0)
        _ = machine.handle(.tick, at: at(30))
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
    }

    func testBannersNeverMentionReasonCodes() {
        let links: [Link] = [.offline(phone, .unreachable), .offline(phone, .full(3)), .offline(phone, .versionMismatch),
                             .offline(phone, .localNetworkDenied), .needsPairing(phone)]
        for link in links {
            let text = link.banner?.text ?? ""
            for forbidden in ["closed-by-peer", "timeout", "pin-mismatch", "busy)", "(", "port"] {
                XCTAssertFalse(text.contains(forbidden), "\(link): \(text)")
            }
        }
    }
    // MARK: PAIR-36: the --connect launch's first pairing

    /// A first dial that met `busy`, or a phone not yet listening, is retried
    /// as a pairing dial: the launch's pairing is still unresolved.
    func testALaunchMayPairUntilItsFirstOutcome_PAIR36() {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertTrue(machine.launchPairing)
        machine.handle(.attemptFailed(reason: "busy"), at: at(1))
        XCTAssertTrue(machine.launchPairing, "busy")
        machine.handle(.attemptFailed(reason: "timeout"), at: at(16))
        XCTAssertTrue(machine.launchPairing, "timeout")
        machine.handle(.reachabilityHint, at: at(17))
        XCTAssertTrue(machine.launchPairing, "a hint")
    }

    /// After the launch's first pairing outcome only the person's Pair Again
    /// pairs: a cancelled sheet never leaves a quiet pairing dial (pairflow PF1).
    func testTheLaunchsPairingEndsAtItsFirstOutcome_PAIR36() {
        let outcomes: [(String, [LinkEvent])] = [
            ("welcome", [.welcome(phone)]),
            ("code shown", [.codeShown(phone, code: "123456")]),
            ("cooldown", [.attemptFailed(reason: "pair_cooldown")]),
            ("forgotten", [.attemptFailed(reason: "forgotten")]),
            ("no-pin", [.attemptFailed(reason: "no-pin")]),
            ("pin-mismatch", [.attemptFailed(reason: "pin-mismatch")]),
            ("a person's pairing", [.beginPairing(phone)]),
            ("a cancelled pairing", [.beginPairing(phone), .cancelPairing]),
            ("another activation", [.activate(other)]),
            ("forget", [.forget(deviceId: phone.id)]),
            ("trust lost on launch", [.restoreTrustLost(phone, .told)]),
        ]
        for (name, events) in outcomes {
            var machine = LinkMachine()
            machine.handle(.launch(phone), at: t0)
            for (n, event) in events.enumerated() { machine.handle(event, at: at(Double(n + 1))) }
            XCTAssertFalse(machine.launchPairing, name)
        }
    }

    func testALaunchWithNoPhoneNeverPairs_PAIR36() {
        var machine = LinkMachine()
        machine.handle(.launch(nil), at: t0)
        XCTAssertFalse(machine.launchPairing)
    }

    // MARK: PAIR-36: LaunchPairing, one test per transition

    private let both: [LaunchPairing] = [.open, .settled]
    /// A link that neither settles nor keeps anything by itself.
    private var neutral: Link { .connecting(phone) }

    func testALaunchWithAPhoneOpensTheLaunchsPairing_PAIR36() {
        for state in both {
            XCTAssertEqual(state.handle(.launch(phone), reaching: neutral), .open, "\(state)")
        }
    }

    func testALaunchWithNoPhoneSettlesTheLaunchsPairing_PAIR36() {
        for state in both {
            XCTAssertEqual(state.handle(.launch(nil), reaching: .idle), .settled, "\(state)")
        }
    }

    func testAnActivationAPersonsPairingOrAForgetSettlesIt_PAIR36() {
        let settling: [LinkEvent] = [.activate(other), .beginPairing(phone), .cancelPairing,
                                     .forget(deviceId: phone.id), .restoreTrustLost(phone, .told)]
        for event in settling {
            for state in both {
                XCTAssertEqual(state.handle(event, reaching: neutral), .settled, "\(event.token) from \(state)")
            }
        }
    }

    func testEveryOtherEventKeepsTheLaunchsPairing_PAIR36() {
        let keeping: [LinkEvent] = [.welcome(phone), .attemptFailed(reason: "busy"), .reachabilityHint,
                                    .reachability(advertised: true, hasAddress: false, changed: true),
                                    .tryNow, .codeShown(phone, code: "123456"), .pairApproved,
                                    .localNetworkDenied, .tick]
        for event in keeping {
            for state in both {
                XCTAssertEqual(state.handle(event, reaching: neutral), state, "\(event.token) from \(state)")
            }
        }
    }

    func testReachingOnlinePairingOrNeedsPairingSettlesIt_PAIR36() {
        let outcomes: [Link] = [.online(phone), .pairing(phone, .contacting), .needsPairing(phone)]
        for link in outcomes {
            for state in both {
                XCTAssertEqual(state.handle(.tick, reaching: link), .settled, "\(link) from \(state)")
                XCTAssertEqual(state.handle(.launch(phone), reaching: link), .settled, "launch into \(link)")
            }
        }
    }

    func testTheOtherLinkStatesKeepTheLaunchsPairing_PAIR36() {
        let keeping: [Link] = [.idle, .connecting(phone), .reconnecting(phone), .offline(phone, .full(3))]
        for link in keeping {
            for state in both {
                XCTAssertEqual(state.handle(.tick, reaching: link), state, "\(link) from \(state)")
            }
        }
    }

    func testTheMachineStartsSettled_PAIR36() {
        XCTAssertEqual(LinkMachine().launchPairingState, .settled)
        XCTAssertFalse(LinkMachine().launchPairing)
    }

    /// PAIR-6 (#379): the notifications-off hint counts only while a code is
    /// up. A dial that hangs in `contacting` never shows it, however long.
    func testTheSlowHintNeverShowsWhileContacting_PAIR6() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        let state: Pairing = .contacting
        let clock = PairingSlowHintClock.after(nil, state: state, now: t0)
        XCTAssertNil(clock, "no clock while dialling")
        XCTAssertNil(PairingSlowHintClock.hint(clock, state: state, at: at(60)))
        // Even a stale clock from an earlier code says nothing while dialling.
        let stale = PairingSlowHintClock(code: "123456", since: t0)
        XCTAssertNil(PairingSlowHintClock.hint(stale, state: .contacting, at: at(60)))
    }

    /// PAIR-6 (#379): the 20 s count starts when the code goes up, not when
    /// the sheet did, and holds while that same code is up.
    func testTheSlowHintCountsFromTheCode_PAIR6() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        var clock = PairingSlowHintClock.after(nil, state: .contacting, now: t0)
        // A 15 s dial, then the code.
        machine.handle(.codeShown(phone, code: "123456"), at: at(15))
        guard case .pairing(_, let comparing) = machine.link else { return XCTFail("\(machine.link)") }
        clock = PairingSlowHintClock.after(clock, state: comparing, now: at(15))
        XCTAssertEqual(clock, PairingSlowHintClock(code: "123456", since: at(15)))
        XCTAssertNil(PairingSlowHintClock.hint(clock, state: comparing, at: at(34.9)),
                     "20 s from the sheet, but only 19.9 s from the code")
        // The same code seen again keeps its clock.
        clock = PairingSlowHintClock.after(clock, state: comparing, now: at(30))
        XCTAssertEqual(clock?.since, at(15))
        XCTAssertEqual(PairingSlowHintClock.hint(clock, state: comparing, at: at(35)), PairingCopy.slowHint)
    }

    /// PAIR-5/PAIR-6 (#379): a failure clears the clock, and Try again's new
    /// dial and new code count from zero, not from the first attempt.
    func testARetryRestartsTheSlowHint_PAIR5_PAIR6() {
        var machine = LinkMachine()
        machine.handle(.beginPairing(phone), at: t0)
        machine.handle(.codeShown(phone, code: "123456"), at: at(1))
        var clock = PairingSlowHintClock.after(nil, state: .comparing(code: "123456"), now: at(1))
        machine.handle(.attemptFailed(reason: "timeout"), at: at(5))
        XCTAssertEqual(machine.link, .pairing(phone, .unreachable))
        clock = PairingSlowHintClock.after(clock, state: .unreachable, now: at(5))
        XCTAssertNil(clock, "leaving comparing stops the clock")

        // Try again at 40 s: dialling shows no hint, the new code starts fresh.
        machine.handle(.beginPairing(phone), at: at(40))
        XCTAssertEqual(machine.link, .pairing(phone, .contacting))
        clock = PairingSlowHintClock.after(clock, state: .contacting, now: at(40))
        XCTAssertNil(PairingSlowHintClock.hint(clock, state: .contacting, at: at(41)))
        machine.handle(.codeShown(phone, code: "654321"), at: at(42))
        clock = PairingSlowHintClock.after(clock, state: .comparing(code: "654321"), now: at(42))
        XCTAssertNil(PairingSlowHintClock.hint(clock, state: .comparing(code: "654321"), at: at(61)))
        XCTAssertEqual(PairingSlowHintClock.hint(clock, state: .comparing(code: "654321"), at: at(62)),
                       PairingCopy.slowHint)
        // A new code without a dial in between still restarts the count.
        let next = PairingSlowHintClock.after(clock, state: .comparing(code: "111111"), now: at(70))
        XCTAssertEqual(next?.since, at(70))
    }

    /// PAIR-14/PAIR-33/PAIR-34 (#380): only an unreachable dial to a
    /// remembered phone's last address offers Add Phone…; a discovered phone
    /// or a typed address keeps Cancel and Try again alone.
    func testOnlyAStaleLastAddressOffersAddPhone_PAIR14_PAIR33_PAIR34() {
        XCTAssertTrue(PairingDial.offersAddPhone(.lastAddress, state: .unreachable))
        XCTAssertEqual(PairingCopy.addPhone, "Add Phone…")
        for dial in [PairingDial.discovered, .typedAddress] {
            XCTAssertFalse(PairingDial.offersAddPhone(dial, state: .unreachable), "\(dial)")
        }
        XCTAssertFalse(PairingDial.offersAddPhone(nil, state: .unreachable))
        let others: [Pairing] = [.contacting, .comparing(code: "123456"), .verifying,
                                 .denied(until: t0), .coolingDown(until: t0), .refused("pairing_off"), .timedOut]
        for state in others {
            XCTAssertFalse(PairingDial.offersAddPhone(.lastAddress, state: state), state.token)
        }
        XCTAssertFalse(PairingDial.offersAddPhone(.lastAddress, state: nil))
    }

    // MARK: Setup (PAIR-41)

    private func settingUp(_ needs: SetupNeeds = .shizukuStopped) -> LinkMachine {
        var machine = LinkMachine()
        machine.handle(.launch(phone), at: t0)
        XCTAssertEqual(machine.handle(.setup(phone, needs), at: at(1)), [])
        XCTAssertEqual(machine.link, .settingUp(phone, needs))
        return machine
    }

    /// Every state a session can come from ends in the one setup state, and
    /// what was doubted about the phone is settled by its own answer.
    func testSetupIsReachedFromEveryLinkAndSettlesDoubt_PAIR41() {
        let links: [Link] = [.connecting(phone), .online(phone), .reconnecting(phone),
                             .offline(phone, .unreachable), .needsPairing(phone), .pairing(phone, .verifying)]
        for link in links {
            var machine = LinkMachine(link: link)
            XCTAssertEqual(machine.handle(.setup(phone, .starting), at: at(1)), [], "\(link)")
            XCTAssertEqual(machine.link, .settingUp(phone, .starting), "\(link)")
            XCTAssertEqual(machine.lastSeen, at(1), "\(link)")
        }
        var lost = LinkMachine()
        lost.handle(.restoreTrustLost(phone, .inferred), at: t0)
        lost.handle(.setup(phone, .shizukuStopped), at: at(1))
        XCTAssertNil(lost.trustLossKind)
    }

    func testSetupFollowsThePhoneToOnline_PAIR41() {
        var machine = settingUp()
        machine.handle(.setup(phone, .shizukuPermission), at: at(2))
        XCTAssertEqual(machine.link, .settingUp(phone, .shizukuPermission))
        machine.handle(.setup(phone, .starting), at: at(3))
        XCTAssertNil(machine.link.banner)
        machine.handle(.welcome(phone), at: at(4))
        XCTAssertEqual(machine.link, .online(phone))
    }

    /// The hand-over closes the connection: that is a new dial, never a refusal,
    /// however often it happens, and never an error on screen.
    func testAnEndedSetupDialsAgainAndIsNoTrustLoss_PAIR41() {
        var machine = settingUp()
        for round in 0..<3 {
            let now = at(Double(round) * 10 + 2)
            XCTAssertEqual(machine.handle(.attemptFailed(reason: "setup-ended"), at: now), [.attempt(after: 1)])
            XCTAssertEqual(machine.link, .connecting(phone))
            XCTAssertNil(machine.link.banner)
            machine.handle(.setup(phone, .shizukuStopped), at: now.addingTimeInterval(1))
        }
        // A phone that is gone for good is out of reach like any other.
        machine.handle(.reachability(advertised: true, hasAddress: false, changed: false), at: at(40))
        machine.handle(.attemptFailed(reason: "setup-ended"), at: at(40))
        machine.handle(.tick, at: at(55))
        XCTAssertEqual(machine.link, .offline(phone, .unreachable))
    }

    /// What the phone may still say on a setup connection means what it always means.
    func testRefusalsDuringSetupKeepTheirMeaning_PAIR41() {
        var forgotten = settingUp()
        XCTAssertEqual(forgotten.handle(.attemptFailed(reason: "forgotten"), at: at(2)), [.stopAttempts])
        XCTAssertEqual(forgotten.link, .needsPairing(phone))
        var off = settingUp()
        off.handle(.attemptFailed(reason: "connections_off"), at: at(2))
        XCTAssertEqual(off.link, .offline(phone, .connectionsOff))
    }

    /// The new advertisement (a hint) and Try now dial at once; ticks do nothing
    /// but keep the sighting.
    func testSetupRedialsOnAHintAndOtherwiseWaits_PAIR41() {
        var machine = settingUp()
        XCTAssertEqual(machine.handle(.reachabilityHint, at: at(2)), [.attempt(after: 0)])
        XCTAssertEqual(machine.handle(.tryNow, at: at(2)), [.attempt(after: 0)])
        XCTAssertEqual(machine.handle(.tick, at: at(600)), [])
        XCTAssertEqual(machine.link, .settingUp(phone, .shizukuStopped))
        XCTAssertEqual(machine.lastSeen, at(600))
        XCTAssertEqual(machine.handle(.activate(other), at: at(601)), [.attempt(after: 0)])
        XCTAssertEqual(machine.link, .connecting(other))
        var gone = settingUp()
        XCTAssertEqual(gone.handle(.forget(deviceId: phone.id), at: at(2)), [.stopAttempts])
        XCTAssertEqual(gone.link, .idle)
    }

    /// App windows show their down state, like every link without a session.
    func testNoWindowIsUpDuringSetup_PAIR41() {
        XCTAssertEqual(Link.settingUp(phone, .starting).windowDesiredDown, true)
    }

    func testEveryNeedIsOneShortLineAndAnUnknownOnePointsAtThePhone_PAIR41() {
        XCTAssertEqual(SetupNeeds(token: "shizuku_permission").line(phone: "Pixel 9"), "Allow Contigua in Shizuku on Pixel 9.")
        XCTAssertEqual(SetupNeeds(token: "something_new"), .shellFailed)
        XCTAssertEqual(SetupNeeds(token: nil), .shellFailed)
        XCTAssertEqual(SetupNeeds.allCases.filter { $0.line(phone: "Pixel 9") == nil }, [.starting])
    }
}
