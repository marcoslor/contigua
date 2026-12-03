// The "Show phone files in Finder" controller (FilesDomainController.swift),
// with a fake domain manager: no NSFileProviderManager and no File Provider
// anywhere in these tests.

import Foundation
import XCTest
@testable import Contigua
@testable import ContiguaCore

@MainActor
private final class FakeDomainManager: FilesDomainManaging {
    var info: FilesDomainInfo?
    var addError: Error?
    var signalError: Error?
    var removeError: Error?
    private(set) var adds: [(identifier: String, displayName: String)] = []
    private(set) var removes: [String] = []
    private(set) var reconnects: [String] = []
    private(set) var disconnects: [(id: String, reason: String)] = []
    private(set) var signals: [String] = []

    func domain(identifier: String) -> FilesDomainInfo? {
        guard let info, info.identifier == identifier else { return nil }
        return info
    }

    func add(identifier: String, displayName: String, completion: @escaping (Error?) -> Void) {
        adds.append((identifier, displayName))
        if addError == nil {
            info = FilesDomainInfo(identifier: identifier, displayName: displayName,
                                   isDisconnected: false, userEnabled: false)
        }
        completion(addError)
    }

    func remove(identifier: String, completion: @escaping (Error?) -> Void) {
        removes.append(identifier)
        if removeError == nil { info = nil }
        completion(removeError)
    }

    func reconnect(identifier: String, completion: @escaping (Error?) -> Void) {
        reconnects.append(identifier)
        completion(nil)
    }

    func disconnect(identifier: String, reason: String,
                    completion: @escaping (Error?) -> Void) {
        disconnects.append((identifier, reason))
        completion(nil)
    }

    func signalWorkingSet(identifier: String, completion: @escaping (Error?) -> Void) {
        signals.append(identifier)
        completion(signalError)
    }

    var visibleRoot: URL?
    private(set) var rootAsks: [String] = []

    func userVisibleRoot(identifier: String) async -> URL? {
        rootAsks.append(identifier)
        return visibleRoot
    }
}

@MainActor
final class FilesDomainControllerTests: XCTestCase {
    private var profile: Profile!
    private var manager: FakeDomainManager!
    private var started: [String] = []
    private var stopped = 0
    private var openedSettings = 0
    private var openedURLs: [URL] = []
    private var controller: FilesDomainController!

    override func setUp() async throws {
        profile = try makeIsolatedProfile(prefix: "ftest")
        FilesDomainSetting.write(false, in: profile.defaults)
        // These tests model the current build: its bundle carries the extension
        // (the test runner's does not).
        RememberedPhones(profile: profile).removeAll()
        profile.defaults.removeObject(forKey: "phoneNicknames")
        manager = FakeDomainManager()
        started = []
        stopped = 0
        openedSettings = 0
        openedURLs = []
        rebuild()
    }

    /// A fresh controller over the same fakes: the setting is read at init, as
    /// it is at app launch.
    private func rebuild() {
        controller = FilesDomainController(
            profile: profile,
            manager: manager,
            socketPath: "/tmp/pd-files-test.sock",
            startBridge: { [unowned self] path in
                self.started.append(path)
                return "ok"
            },
            stopBridge: { [unowned self] in self.stopped += 1 },
            openSettings: { [unowned self] in self.openedSettings += 1 },
            openURL: { [unowned self] url in self.openedURLs.append(url) },
            supported: true)
    }

    override func tearDown() async throws {
        FilesDomainSetting.write(false, in: profile.defaults)
    }

    // MARK: Open in Finder (FILES-37)

    /// [FILES-37] While the switch is on, Open in Finder opens the domain's
    /// user-visible root, and the hint names the sidebar location.
    func testOpenInFinderOpensTheVisibleRootWhileOn() async {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        let root = URL(fileURLWithPath: "/tmp/pd-files-root")
        manager.visibleRoot = root
        rebuild()
        controller.start()
        XCTAssertEqual(.on, controller.state)
        let opened = await controller.openInFinder()
        XCTAssertTrue(opened)
        XCTAssertEqual([root], openedURLs)
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.rootAsks)
        XCTAssertEqual(controller.openInFinderHint,
                       "Find it in the Finder sidebar under Locations as \u{201C}Contigua\u{201D}.")
    }

    /// [FILES-37] Off, or waiting for the System Settings switch: nothing to
    /// open, and the system is not asked.
    func testOpenInFinderDoesNothingUnlessOn() async {
        manager.visibleRoot = URL(fileURLWithPath: "/tmp/pd-files-root")
        controller.start()
        let whileOff = await controller.openInFinder()
        XCTAssertFalse(whileOff)
        controller.setEnabled(true)
        XCTAssertEqual(.needsSwitch, controller.state)
        let whileSwitch = await controller.openInFinder()
        XCTAssertFalse(whileSwitch)
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertTrue(manager.rootAsks.isEmpty)
    }

    /// [FILES-37] A system that can't say where the root is opens nothing.
    func testOpenInFinderWithNoVisibleRootOpensNothing() async {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        rebuild()
        controller.start()
        let opened = await controller.openInFinder()
        XCTAssertFalse(opened)
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testTheSettingOffMeansNoDomain() {
        controller.start()
        XCTAssertEqual(.off, controller.state)
        XCTAssertFalse(controller.enabled)
        XCTAssertTrue(manager.adds.isEmpty)
        XCTAssertTrue(started.isEmpty)
    }

    func testEnablingAddsOnceAndShowsTheSwitchPrompt() {
        controller.setEnabled(true)
        XCTAssertTrue(controller.enabled)
        XCTAssertEqual(1, manager.adds.count)
        XCTAssertEqual(FilesDomain.identifier(profile: profile), manager.adds.first?.identifier)
        XCTAssertEqual(["/tmp/pd-files-test.sock"], started)
        // A fresh domain starts user-disabled.
        XCTAssertEqual(.needsSwitch, controller.state)
        XCTAssertTrue(controller.needsSwitch)
        // Enabling again changes nothing (the UI can re-send the same value).
        controller.setEnabled(true)
        XCTAssertEqual(1, manager.adds.count)
        XCTAssertEqual(1, started.count)
    }

    /// The extension reaches the app through a socket in the App Group
    /// container, and the socket dies with the process. A relaunch finds the
    /// domain still in place, so `start()` must start the bridge for an
    /// existing domain too: v103 returned before that and Finder showed
    /// "Your device couldn't connect to the server".
    func testARelaunchWithTheDomainInPlaceStartsTheBridge() {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        rebuild() // the relaunch: a fresh controller over the same domain
        controller.start()
        XCTAssertEqual(["/tmp/pd-files-test.sock"], started,
                       "an existing domain must still bring the bridge up")
        XCTAssertEqual(.on, controller.state)
        XCTAssertTrue(manager.adds.isEmpty, "the domain is not added again")
    }

    /// A phone-side change signals the working set — the only container a
    /// replicated extension may signal (design "S5 round 3") — and the answer's
    /// error is kept, not discarded.
    func testAPhoneSideChangeSignalsTheWorkingSet() {
        controller.setEnabled(true)
        manager.info?.userEnabled = true
        controller.signalWorkingSet()
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.signals)
        manager.signalError = NSError(domain: "com.apple.FileProvider", code: -2011)
        controller.signalWorkingSet()
        XCTAssertEqual(2, manager.signals.count)
    }

    func testASignalWithTheSettingOffDoesNothing() {
        controller.signalWorkingSet()
        XCTAssertTrue(manager.signals.isEmpty)
    }

    /// The VM hook (`--files-domain add`) adopts a domain without the stored
    /// setting: its phone-side changes must still signal the working set, or
    /// the mount never moves with no extension running (round 3's first VM
    /// run).
    func testAnAdoptedDomainSignalsWithTheSettingOff() {
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        controller.adopt()
        controller.signalWorkingSet()
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.signals)
    }

    func testTheSwitchTurningOnMovesTheStateToOn() {
        controller.setEnabled(true)
        manager.info?.userEnabled = true
        controller.refresh()
        XCTAssertEqual(.on, controller.state)
        XCTAssertFalse(controller.needsSwitch)
        controller.refresh()
        XCTAssertEqual(.on, controller.state)
    }

    func testSessionTransitionsReconnectAndDisconnectOnce() {
        controller.setEnabled(true)
        manager.info?.userEnabled = true
        controller.refresh()
        controller.sessionReady(true)
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.reconnects)
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.signals)
        controller.sessionReady(true)
        XCTAssertEqual(1, manager.reconnects.count)
        XCTAssertEqual(1, manager.signals.count)
        controller.sessionReady(false)
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.disconnects.map(\.id))
        XCTAssertEqual(["Phone not connected"], manager.disconnects.map(\.reason))
        controller.sessionReady(false)
        XCTAssertEqual(1, manager.disconnects.count)
    }

    func testASessionUpBeforeTheDomainIsAddedReconnectsAfterTheAdd() {
        controller.sessionReady(true)
        controller.setEnabled(true)
        XCTAssertEqual(1, manager.reconnects.count)
        XCTAssertEqual(1, manager.signals.count)
    }

    func testAnExistingEnabledDomainAtLaunchAddsNothing() {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        rebuild()
        controller.start()
        XCTAssertEqual(.on, controller.state)
        XCTAssertTrue(manager.adds.isEmpty)
    }

    func testAnOldStoredMapFormatDoesNotReplaceTheDomain() {
        // The old format key is ignored: only the current shape is read, so an
        // existing domain is adopted as it is.
        FilesDomainSetting.write(true, in: profile.defaults)
        profile.defaults.set(2, forKey: "files.idsFormat")
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        rebuild()
        controller.start()
        XCTAssertTrue(manager.removes.isEmpty)
        XCTAssertEqual(.on, controller.state)
        XCTAssertTrue(manager.adds.isEmpty)
    }

    func testAnExistingDisabledDomainAsksForTheSwitch() {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: false)
        rebuild()
        controller.start()
        XCTAssertEqual(.needsSwitch, controller.state)
        XCTAssertTrue(manager.adds.isEmpty)
    }

    func testTurningOffRemovesTheDomainAndStopsTheBridge() {
        controller.setEnabled(true)
        manager.info?.userEnabled = true
        controller.refresh()
        controller.setEnabled(false)
        XCTAssertFalse(controller.enabled)
        XCTAssertEqual(.off, controller.state)
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.removes)
        XCTAssertEqual(1, stopped)
        // Off again: no second remove.
        controller.setEnabled(false)
        XCTAssertEqual(1, manager.removes.count)
    }

    func testAnAdoptedDomainFollowsTheSessionWithTheSettingOff() {
        // The VM hook (`--files-domain add`) adds the domain itself; its app
        // process is the bridge, so session transitions must still reach it.
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        controller.adopt()
        controller.sessionReady(true)
        XCTAssertEqual(1, manager.reconnects.count)
        XCTAssertEqual(1, manager.signals.count)
        controller.sessionReady(false)
        XCTAssertEqual(1, manager.disconnects.count)
        XCTAssertEqual(["Phone not connected"], manager.disconnects.map(\.reason))
    }

    func testThePromptButtonOpensSystemSettings() {
        controller.setEnabled(true)
        XCTAssertEqual(.needsSwitch, controller.state)
        controller.openSystemSettings()
        XCTAssertEqual(1, openedSettings)
    }

    func testAFailedAddIsReported() {
        manager.addError = NSError(domain: "test", code: 1)
        controller.setEnabled(true)
        XCTAssertEqual(.failed, controller.state)
        XCTAssertTrue(controller.enabled)
    }

    func testNoBridgeWithoutAnAppGroup() {
        let bare = FilesDomainController(
            profile: profile, manager: manager, socketPath: nil,
            startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {},
            supported: true)
        // The test bundle has no PDFilesGroup: there is no socket to start.
        bare.setEnabled(true)
        XCTAssertEqual(.failed, bare.state)
    }

    // MARK: Bundle without the Files extension ("Fixes 10-20")

    // [FILES-4] A copy that carries the extension but runs unsigned or
    // translocated is the same honest off switch: nothing is added.
    func testAnUnsignedOrTranslocatedCopyNeverAddsADomain() {
        FilesDomainSetting.write(true, in: profile.defaults)
        for availability in [FilesBundleAvailability.unsigned, .translocated, .missingExtension] {
            let copy = FilesDomainController(
                profile: profile, manager: manager, socketPath: "/tmp/pd-files-test.sock",
                startBridge: { [unowned self] path in
                    self.started.append(path)
                    return "ok"
                }, stopBridge: {}, openSettings: {}, availability: availability)
            copy.start()
            XCTAssertEqual(copy.availability, availability)
            XCTAssertFalse(copy.supported, "\(availability)")
            XCTAssertFalse(copy.enabled, "\(availability)")
            copy.setEnabled(true)
            XCTAssertFalse(copy.enabled, "\(availability)")
            XCTAssertEqual(.off, copy.state)
        }
        XCTAssertTrue(manager.adds.isEmpty)
        XCTAssertTrue(started.isEmpty)
    }

    // [FILES-4] A copy without a Team ID never adds a domain, and removes the
    // one an earlier copy of this profile left behind at launch, so Finder
    // shows no dead location. Turning the dimmed switch on adds nothing.
    func testACopyWithoutATeamIDRemovesALeftoverDomainAndAddsNone() {
        for availability in [FilesBundleAvailability.noTeamAdHoc, .noTeamLocalCertificate] {
            FilesDomainSetting.write(true, in: profile.defaults)
            let leftover = FakeDomainManager()
            leftover.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                            displayName: "Contigua", isDisconnected: false, userEnabled: true)
            var bridges: [String] = []
            var stops = 0
            let copy = FilesDomainController(
                profile: profile, manager: leftover, socketPath: "/tmp/pd-files-test.sock",
                startBridge: { path in
                    bridges.append(path)
                    return "ok"
                }, stopBridge: { stops += 1 }, openSettings: {}, availability: availability)
            XCTAssertFalse(copy.supported, "\(availability)")
            XCTAssertFalse(copy.enabled, "\(availability)")
            copy.start()
            XCTAssertEqual(leftover.removes, [FilesDomain.identifier(profile: profile)], "\(availability)")
            XCTAssertNil(leftover.domain(identifier: copy.identifier), "\(availability)")
            XCTAssertEqual(.off, copy.state, "\(availability)")
            copy.setEnabled(true)
            copy.sessionReady(true)
            copy.refreshDisplayName()
            XCTAssertFalse(copy.enabled, "\(availability)")
            XCTAssertEqual(.off, copy.state, "\(availability)")
            XCTAssertTrue(leftover.adds.isEmpty, "\(availability)")
            XCTAssertTrue(leftover.reconnects.isEmpty, "\(availability)")
            XCTAssertTrue(bridges.isEmpty, "\(availability): no bridge, no group claim")
            XCTAssertEqual(leftover.removes.count, 1, "\(availability): removed once")
            // The stored setting is the person's: a Team-ID copy honours it later.
            XCTAssertTrue(FilesDomainSetting.isEnabled(in: profile.defaults), "\(availability)")
        }
    }

    // [FILES-4] With no leftover domain the launch removes nothing, and a
    // refused removal leaves the switch off without a failure line.
    func testACopyWithoutATeamIDWithNoLeftoverRemovesNothing() {
        let copy = FilesDomainController(
            profile: profile, manager: manager, socketPath: "/tmp/pd-files-test.sock",
            startBridge: { [unowned self] path in
                self.started.append(path)
                return "ok"
            }, stopBridge: {}, openSettings: {}, availability: .noTeamAdHoc)
        copy.start()
        XCTAssertTrue(manager.removes.isEmpty)
        XCTAssertTrue(manager.adds.isEmpty)
        XCTAssertEqual(.off, copy.state)

        manager.info = FilesDomainInfo(identifier: copy.identifier, displayName: "Contigua",
                                       isDisconnected: false, userEnabled: false)
        manager.removeError = NSError(domain: "test", code: 2)
        let refused = FilesDomainController(
            profile: profile, manager: manager, socketPath: "/tmp/pd-files-test.sock",
            startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {},
            availability: .noTeamLocalCertificate)
        refused.start()
        XCTAssertEqual(manager.removes, [copy.identifier])
        XCTAssertEqual(.off, refused.state, "the dimmed switch carries its reason, not a failure line")
        XCTAssertTrue(started.isEmpty)
    }

    // [FILES-4] Only the Team-ID states clean up: a missing extension, an
    // unsigned or a translocated copy leaves the domain alone (no
    // NSFileProviderManager call at all).
    func testOnlyACopyWithoutATeamIDTouchesALeftoverDomain() {
        for availability in [FilesBundleAvailability.missingExtension, .unsigned, .translocated] {
            let other = FakeDomainManager()
            other.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                         displayName: "Contigua", isDisconnected: false, userEnabled: true)
            let copy = FilesDomainController(
                profile: profile, manager: other, socketPath: "/tmp/pd-files-test.sock",
                startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {}, availability: availability)
            copy.start()
            XCTAssertTrue(other.removes.isEmpty, "\(availability)")
            XCTAssertTrue(other.adds.isEmpty, "\(availability)")
        }
    }

    // [FILES-4] The test-only `supported:` flag is the extension's presence.
    func testTheSupportedFlagMapsToTheAvailability() {
        XCTAssertEqual(FilesDomainController(profile: profile, supported: true).availability, .available)
        XCTAssertEqual(FilesDomainController(profile: profile, supported: false).availability, .missingExtension)
        XCTAssertTrue(FilesDomainController(profile: profile, availability: .available).supported)
    }

    func testABundleWithoutTheExtensionNeverAddsADomain() {
        FilesDomainSetting.write(true, in: profile.defaults)
        let bare = FilesDomainController(
            profile: profile, manager: manager, socketPath: "/tmp/pd-files-test.sock",
            startBridge: { [unowned self] path in
                self.started.append(path)
                return "ok"
            }, stopBridge: {}, openSettings: {}, supported: false)
        bare.start()
        XCTAssertFalse(bare.supported)
        XCTAssertFalse(bare.enabled)
        XCTAssertEqual(.off, bare.state)
        XCTAssertTrue(manager.adds.isEmpty)
        XCTAssertTrue(started.isEmpty)
        // Turning the (disabled) switch on by hand still adds nothing.
        bare.setEnabled(true)
        XCTAssertEqual(.off, bare.state)
        XCTAssertFalse(bare.enabled)
        XCTAssertTrue(manager.adds.isEmpty)
        XCTAssertTrue(started.isEmpty)
    }

    // MARK: The Finder location's name ("Fixes 10-20")

    func testTheLocationNameCarriesThePhoneName() {
        XCTAssertEqual("Contigua", FilesDomain.locationName(phoneName: ""))
        XCTAssertEqual("Contigua", FilesDomain.locationName(phoneName: "  "))
        XCTAssertEqual("Contigua (Pixel 9)", FilesDomain.locationName(phoneName: "Pixel 9"))
        XCTAssertEqual("Contigua (Nicky)", FilesDomain.locationName(phoneName: " Nicky "))
        XCTAssertEqual("Contigua", FilesDomain.displayName(profile: profile))
        let phones = RememberedPhones(profile: profile)
        phones.remember(PhoneRef(id: "p1", name: "Pixel 9", model: "pixel"))
        XCTAssertEqual("Contigua (Pixel 9)", FilesDomain.displayName(profile: profile))
        PhoneNicknames.write("Nicky", for: "p1", to: profile.defaults)
        XCTAssertEqual("Contigua (Nicky)", FilesDomain.displayName(profile: profile))
    }

    func testARenameUpdatesTheExistingDomainInPlace() {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        RememberedPhones(profile: profile).remember(PhoneRef(id: "p1", name: "Pixel 9", model: ""))
        rebuild()
        controller.start()
        // Same identifier, new display name: macOS updates the domain rather
        // than removing it (which would delete its folder and cache).
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.adds.map(\.identifier))
        XCTAssertEqual(["Contigua (Pixel 9)"], manager.adds.map(\.displayName))
        XCTAssertTrue(manager.removes.isEmpty)
    }

    func testTheNameIsNotReAddedWhenItAlreadyMatches() {
        FilesDomainSetting.write(true, in: profile.defaults)
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        rebuild()
        controller.start()
        XCTAssertTrue(manager.adds.isEmpty)
    }

    func testTheNameArrivingAfterTheAddUpdatesTheDomain() {
        // The e2e hook adds the domain at launch, before the phone is known;
        // the session then remembers the phone and its name.
        manager.info = FilesDomainInfo(identifier: FilesDomain.identifier(profile: profile),
                                       displayName: "Contigua", isDisconnected: false,
                                       userEnabled: true)
        controller.adopt()
        RememberedPhones(profile: profile).remember(PhoneRef(id: "p1", name: "FakePhone", model: ""))
        controller.sessionReady(true)
        XCTAssertEqual(["Contigua (FakePhone)"], manager.adds.map(\.displayName))
        XCTAssertEqual([FilesDomain.identifier(profile: profile)], manager.reconnects)
    }
}