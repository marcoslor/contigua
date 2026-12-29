// Settings tell the truth about what this build can do (docs/NFR.md, AGENTS.md
// "honest settings"): a control whose capability is missing is disabled and
// says why, and no error copy suggests a restart unless a restart can change
// the state. The capability models are pure and injectable; the copy checks
// read the views' own source so a new sentence cannot slip past.

import AppKit
import SwiftUI
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

@MainActor
final class HonestSettingsTests: XCTestCase {
    private var profile: Profile!

    override func setUp() async throws {
        profile = try makeIsolatedProfile(prefix: "honest-test")
    }

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // ContiguaTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // macos
            .appendingPathComponent("Sources/Contigua", isDirectory: true)
    }

    /// A source by name: the app's folder, else the pure core's
    /// (Sources/ContiguaCore). A name in neither throws.
    private func source(_ name: String) throws -> String {
        let app = sources.appendingPathComponent(name)
        let core = sources.deletingLastPathComponent()
            .appendingPathComponent("ContiguaCore", isDirectory: true)
            .appendingPathComponent(name)
        let url = FileManager.default.fileExists(atPath: app.path) ? app : core
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The build variants are the pure support predicate's inputs: a bundle
    /// with the group and the appex, one without either, and one with the group
    /// but a missing appex.
    func testTheFilesExtensionCapabilityIsAHonestVariantModel() {
        let info = [filesGroupInfoKey: "group.app.contigua.test"]
        XCTAssertTrue(FilesBundleSupport.supports(info: info, extensionExists: true))
        XCTAssertFalse(FilesBundleSupport.supports(info: info, extensionExists: false))
        XCTAssertFalse(FilesBundleSupport.supports(info: nil, extensionExists: true))
        XCTAssertFalse(FilesBundleSupport.supports(info: [:], extensionExists: true))

        let unsupported = FilesDomainController(profile: profile, supported: false)
        XCTAssertFalse(unsupported.supported)
        XCTAssertFalse(unsupported.enabled)
        unsupported.setEnabled(true)
        XCTAssertFalse(unsupported.enabled, "an unsupported build never turns the switch on")
        XCTAssertEqual(unsupported.state, .off)
    }

    /// [FILES-4] [SET-WIN-10] When this copy cannot serve Finder (missing
    /// extension or missing signature/location), Finder files leaves the top
    /// section completely and appears inside "Not available in this build"
    /// without a disabled switch or a second guide link, and without suggesting
    /// a restart.
    func testTheFilesSwitchIsDisabledWithAReasonForABuildWithoutTheExtension() throws {
        let view = try source("FilesViews.swift")
        XCTAssertTrue(view.contains("if controller.filesDomain.supported"),
                      "the top Finder-files section renders only when supported")
        XCTAssertFalse(view.contains(".disabled(!controller.filesDomain.supported)"),
                       "unavailable Finder files must move to the unified bottom section instead of showing a disabled switch")
        XCTAssertFalse(view.contains("FilesUnavailableNote"),
                       "the separate Finder unavailable note with a duplicate guide link must be gone")

        let settings = try source("SettingsViews.swift")
        XCTAssertTrue(settings.contains("filesAvailability: controller.filesDomain.availability"),
                      "GeneralSettings feeds Finder availability into the unified bottom section")

        let items = SigningFeatureCapabilities(signing: .developerID)
            .unavailableItems(filesAvailability: .missingExtension)
        let finder = try XCTUnwrap(items.first)
        XCTAssertEqual(finder.title, "Show phone files in Finder")
        XCTAssertEqual(finder.status, "Not included")
        XCTAssertEqual(finder.reason, "This copy of Contigua was built without Finder files.")
        XCTAssertEqual(finder.tooltip, FilesBundleAvailability.missingExtension.tooltip)

        for state in FilesBundleAvailability.allCases where state != .available {
            let copy = (state.statusLabel ?? "") + " " + (state.reason ?? "") + " " + (state.tooltip ?? "")
            XCTAssertFalse(copy.lowercased().contains("restart"),
                           "\(state): a build or signing state cannot be fixed by restarting")
        }
    }

    /// [FILES-4] [SET-WIN-10] [CONV-MAC-25] A copy whose signature has no Team ID
    /// (the download, or its local re-sign) omits the active Finder section at
    /// the top, refuses to enable the controller, and shows "Show phone files in
    /// Finder" (`Needs Team ID`) inside the bottom "Not available in this build"
    /// section with its one reason, help tag and the single footer guide link,
    /// without suggesting a restart. The page renders it in Light and Dark.
    func testTheFilesSwitchIsDisabledWithItsReasonForACopyWithoutATeamID() throws {
        let view = try source("FilesViews.swift")
        XCTAssertTrue(view.contains("Toggle(\"Show phone files in Finder\""),
                      "the working toggle stays in FilesViews when Finder files are supported")
        XCTAssertTrue(view.contains("if controller.filesDomain.supported"),
                      "Finder files are hidden from the top section when unavailable")
        XCTAssertFalse(view.contains("BundleSigning.withGuide("),
                       "FilesViews must not render a duplicate signing guide link")

        let expected: [(FilesBundleAvailability, String)] = [
            (.noTeamAdHoc, "this copy is signed ad hoc."),
            (.noTeamLocalCertificate, "this copy is signed with a local certificate."),
        ]
        for (availability, signedAs) in expected {
            FilesDomainSetting.write(true, in: profile.defaults)
            let files = FilesDomainController(profile: profile, manager: FilesDomainSeenManager(identifier: "none"),
                                              socketPath: "/tmp/pd-honest-files.sock",
                                              startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {},
                                              availability: availability)
            XCTAssertFalse(files.supported, "\(availability): the copy cannot serve Finder")
            XCTAssertFalse(files.enabled, "\(availability): the switch stays off even with the setting stored on")
            files.setEnabled(true)
            XCTAssertFalse(files.enabled, "\(availability)")
            XCTAssertEqual(files.state, .off, "\(availability)")

            let reason = try XCTUnwrap(availability.reason)
            XCTAssertTrue(reason.hasPrefix("Finder files needs a copy signed by an Apple developer team"), reason)
            XCTAssertTrue(reason.contains(signedAs), reason)
            XCTAssertTrue(reason.contains("later version"), reason)
            XCTAssertEqual(availability.statusLabel, "Needs Team ID")
            XCTAssertNotNil(availability.tooltip, "\(availability) has a help tag")
            let copy = (availability.statusLabel ?? "") + " " + reason + " " + (availability.tooltip ?? "")
            XCTAssertFalse(copy.lowercased().contains("restart"), copy)

            let capabilities = SigningFeatureCapabilities(
                signing: availability == .noTeamAdHoc ? .adHoc : .localCertificate)
            XCTAssertTrue(capabilities.showsGuide(filesAvailability: availability))
            let items = capabilities.unavailableItems(filesAvailability: availability)
            XCTAssertEqual(items.first?.title, "Show phone files in Finder")
            XCTAssertEqual(items.first?.status, "Needs Team ID")
            XCTAssertEqual(items.first?.reason, reason)

            let controller = ConnectionController(options: LaunchOptions(), profile: profile)
            controller.filesDomain = files
            controller.signingCapabilities = capabilities
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let page = GeneralSettings()
                    .environment(controller)
                    .frame(width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight)
                let hosting = NSHostingView(rootView: page)
                hosting.appearance = NSAppearance(named: appearance)
                hosting.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailWidth,
                                       height: SettingsLayout.designHeight)
                hosting.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                XCTAssertGreaterThan(bitmap.pixelsWide, 0, "\(availability) \(appearance.rawValue)")
                // With CONTIGUA_CAPTURE_DIR set the page is written there for
                // review (never into the repository).
                if let dir = ProcessInfo.processInfo.environment["CONTIGUA_CAPTURE_DIR"],
                   let png = bitmap.representation(using: .png, properties: [:]) {
                    let capture = URL(fileURLWithPath: dir, isDirectory: true)
                    try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
                    let shade = appearance == .aqua ? "light" : "dark"
                    try png.write(to: capture.appendingPathComponent("settings-files-\(availability.rawValue)-\(shade).png"))
                }
            }
        }
    }

    /// [SET-WIN-10] [CONV-MAC-21] [CONV-MAC-25] Settings ▸ General groups all
    /// unavailable capabilities under "Not available in this build" as uniform
    /// non-toggle status rows with reasons, help tags and VoiceOver grouping,
    /// and links the signing guide once in the footer.
    func testTheSigningRestrictionsSectionIsHonest() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("if controller.filesDomain.supported {\n                FilesFinderSettings()"),
                      "General shows the Finder section only while supported")
        XCTAssertTrue(view.contains("SigningRestrictionsSection("),
                      "General shows the section")
        XCTAssertTrue(view.contains("filesAvailability: controller.filesDomain.availability"))
        XCTAssertTrue(view.contains("spotlightGuidance: controller.spotlight.state.settingsGuidance"))
        XCTAssertTrue(view.contains("Text(\"Not available in this build\")"),
                      "all unavailable items live under one uniform header")
        XCTAssertTrue(view.contains("UnavailableFeatureRow(item: item)"))
        XCTAssertTrue(view.contains("LabeledContent(item.title, value: item.status)"))
        XCTAssertTrue(view.contains("Text(item.reason)"))
        XCTAssertTrue(view.contains(".help(item.tooltip ?? \"\")"))
        XCTAssertTrue(view.contains(".accessibilityElement(children: .combine)"))
        XCTAssertFalse(view.contains("Toggle(isOn: .constant(false))"),
                       "unavailable build capabilities must not use fake disabled switches")
        XCTAssertFalse(view.contains("RestrictedFeatureRow"),
                       "the old per-feature disabled-switch row must be gone")
        XCTAssertTrue(view.contains("BundleSigning.withGuide(capabilities.summary)"),
                      "the section's sentence carries the guide while anything is restricted")
        XCTAssertTrue(view.contains("capabilities.showsGuide(filesAvailability: filesAvailability)"))
        let files = try source("FilesViews.swift")
        XCTAssertTrue(files.contains("SwiftUI.Link(BundleSigning.guideTitle, destination: BundleSigning.guideURL)"),
                      "the Deck's guide is a native link to docs/TRY-IT.md")
        XCTAssertTrue(files.contains(".accessibilityHint(BundleSigning.guideHelp)"))
    }

    /// [SET-WIN-10] [CONV-MAC-20] The unified "Not available in this build"
    /// section (with Finder + Spotlight unavailable, ad-hoc footer-only, and
    /// fully supported Developer ID variants) renders cleanly in Light and
    /// Dark. With `CONTIGUA_CAPTURE_DIR` set the pages are written there as
    /// PNGs for review (never into the repository).
    func testTheRestrictedRowsRenderInLightAndDark() throws {
        let controller = ConnectionController(options: LaunchOptions(), profile: profile)
        controller.signingCapabilities = SigningFeatureCapabilities(signing: .adHoc)
        controller.filesDomain = FilesDomainController(profile: profile, manager: FilesDomainSeenManager(identifier: "none"),
                                                       socketPath: "/tmp/pd-honest-files-render.sock",
                                                       startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {},
                                                       availability: .translocated)
        let capture = ProcessInfo.processInfo.environment["CONTIGUA_CAPTURE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let capture {
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
        }
        func render(_ root: some View, fileName: String) throws {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                hosting.displayIfNeeded()
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                XCTAssertGreaterThan(bitmap.pixelsWide, 0, "\(fileName) \(name)")
                XCTAssertGreaterThan(bitmap.pixelsHigh, 0, "\(fileName) \(name)")
                if let capture, let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: capture.appendingPathComponent("\(fileName)-\(name).png"))
                }
                window.close()
            }
        }
        try render(
            GeneralSettings()
                .environment(controller)
                .frame(width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight),
            fileName: "settings")

        // Finder Needs Team ID + Spotlight Unavailable in the unified section.
        let bothUnavailable = Form {
            SigningRestrictionsSection(
                capabilities: SigningFeatureCapabilities(signing: .localCertificate),
                filesAvailability: .noTeamLocalCertificate,
                spotlightGuidance: SpotlightIndexer.unavailableGuidance)
        }
        .formStyle(.grouped)
        .frame(width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight)
        try render(bothUnavailable, fileName: "settings-both-unavailable")

        // Supported Finder files at the top with a fully signed Developer ID
        // build (nothing unavailable at the bottom).
        let supportedController = ConnectionController(options: LaunchOptions(), profile: profile)
        supportedController.signingCapabilities = SigningFeatureCapabilities(signing: .developerID)
        supportedController.filesDomain = FilesDomainController(
            profile: profile, manager: FilesDomainSeenManager(identifier: "none"),
            socketPath: "/tmp/pd-honest-files-supported.sock",
            startBridge: { _ in "ok" }, stopBridge: {}, openSettings: {},
            availability: .available)
        try render(
            GeneralSettings()
                .environment(supportedController)
                .frame(width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight),
            fileName: "settings-finder-supported")
    }

    /// MCP is off by default; while off, Settings offers the switch and the
    /// one line that says what it gives away, and no client snippet pretends it is running.
    func testMCPOffMeansNoSnippetAndAnExplanation() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("if controller.mcp.enabled"),
                      "the client snippet must live behind the on state")
        XCTAssertTrue(view.contains("Agents on this Mac can see and use your phone's apps, and send it links and files."),
                      "the switch says what it gives away")
        let automation = MCPAutomation()
        automation.configure(profile: profile, forced: false)
        XCTAssertFalse(automation.enabled, "the automation server is off by default")
        automation.start()
        if let path = automation.socketPath {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path),
                           "while off no socket exists at \(path)")
        }
        XCTAssertEqual(automation.clientCount, 0)
        XCTAssertFalse(automation.readsNotifications, "[SET-WIN-15] agents read no notification by default")
        XCTAssertFalse(automation.readsClipboard, "[SET-WIN-15] agents read no clipboard by default")
    }

    /// Settings ▸ Input "Secondary click" offers the three
    /// choices, explains the chosen one, and defaults to Long press.
    func testTheSecondaryClickSettingIsHonest() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("Secondary click"))
        XCTAssertTrue(view.contains("ForEach(SecondaryClick.allCases)"))
        XCTAssertTrue(view.contains("secondaryChoice.explanation"),
                      "the picker's help tag explains the choice that is in force")
        XCTAssertEqual(SecondaryClick.allCases.map(\.label), ["Long press", "Back", "Nothing"])
        XCTAssertEqual(SecondaryClick.longPress.explanation,
                       "A two-finger click presses and holds at the pointer, so the app's context menu opens as a right-click does. A drag while it is held moves the touch.")
    }

    /// [SET-WIN-13] The Mac-wide pages carry three lines of help, each about
    /// data or access; every other row stands on its label.
    func testTheMacWidePagesKeepOnlyTheLinesThatProtectSomething() throws {
        let view = try source("SettingsViews.swift")
        let files = try source("FilesViews.swift")
        XCTAssertTrue(view.contains("Text(\"Text and images you copy on either one are sent to the other.\")"))
        XCTAssertTrue(files.contains("Text(\"Deleting in Finder deletes on the phone, with no Trash.\")"))
        XCTAssertFalse(view.contains("Text(secondaryChoice.explanation)"))
        XCTAssertFalse(view.contains("Every tool call is logged"))
        let sections = ["Toggle(\"Open at login\"", "Toggle(\"Share clipboard with your phone\"",
                        "FilesFinderSettings()", "Section(\"Windows\")", "SigningRestrictionsSection("]
        let places = try sections.map { try XCTUnwrap(view.range(of: $0), $0).lowerBound }
        XCTAssertEqual(places, places.sorted(), "General's groups keep their order")
    }

    /// [SET-DEV-29] A phone's page says nothing a label already says: no footer,
    /// and a caption only for something that is wrong or out of reach.
    func testAPhonesPageStandsOnItsLabels() throws {
        let page = try source("PhoneSettingsPage.swift")
        XCTAssertFalse(page.contains("footer:"))
        XCTAssertEqual(page.components(separatedBy: ".font(.caption)\n                .foregroundStyle(.orange)").count - 1, 2,
                       "no access on the phone, and notifications off on this Mac")
        XCTAssertTrue(page.contains("if let hint = setting.hint"), "an away phone's Browser switch says why")
        XCTAssertTrue(page.contains("Private tabs are never read."))
        XCTAssertTrue(page.contains("Text(\"Keep the phone screen off\")"))
        XCTAssertTrue(page.contains("com.apple.Focus-Settings.extension"), "[SET-DEV-33] the filter lives in System Settings")
    }

    /// [SET-WIN-10] [SPOT-2] When CoreSpotlight refuses this launch's index,
    /// Settings ▸ General says so in the same "Not available in this build"
    /// section as the other unavailable capabilities, with the one single-copy
    /// fix; a healthy index draws no row.
    func testTheSpotlightUnavailableRowIsHonest() throws {
        let guidance = SpotlightIndexer.unavailableGuidance
        XCTAssertTrue(guidance.contains("remove the other copies of Contigua.app"), guidance)
        XCTAssertFalse(guidance.lowercased().contains("restart"),
                       "removing a copy is the fix, not restarting")
        XCTAssertEqual(SpotlightIndexState.unavailable(announced: true).settingsGuidance, guidance)
        XCTAssertEqual(SpotlightIndexState.unavailable(announced: false).settingsGuidance, guidance)
        XCTAssertNil(SpotlightIndexState.idle.settingsGuidance)
        XCTAssertNil(SpotlightIndexState.verified(found: 2).settingsGuidance)

        let settings = try source("SettingsViews.swift")
        XCTAssertTrue(settings.contains("spotlightGuidance: controller.spotlight.state.settingsGuidance"),
                      "the unified section receives the index's own health")
        let capabilities = SigningFeatureCapabilities(signing: .developerID)
        let withSpotlightError = capabilities.unavailableItems(
            filesAvailability: .available,
            spotlightGuidance: SpotlightIndexState.unavailable(announced: true).settingsGuidance)
        XCTAssertEqual(withSpotlightError, [
            UnavailableFeatureItem(
                id: "spotlight",
                title: "Spotlight for phone apps",
                status: "Unavailable",
                reason: guidance,
                tooltip: nil),
        ])
        XCTAssertTrue(capabilities.unavailableItems(
            filesAvailability: .available,
            spotlightGuidance: SpotlightIndexState.verified(found: 2).settingsGuidance).isEmpty)
        let spotlight = try source("Spotlight.swift")
        XCTAssertTrue(spotlight.contains("SpotlightIndexer.unavailableGuidance"),
                      "the one sentence is shared by the log and the row")
    }

    /// [SET-WIN-12] [MCP-15] Settings ▸ AI agents uses plain words, shows a
    /// start failure as one sentence (never the system error, which can carry
    /// a path), and the Copy setup button says "Copied" for two seconds.
    func testAutomationSettingsSpeakPlainlyAndResetCopied() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("LabeledContent(\"Agents connected\")"))
        XCTAssertFalse(view.contains("LabeledContent(\"Clients\")"),
                       "no infrastructure word for the people reading it")
        XCTAssertTrue(view.contains("LabeledContent(\"Connect an AI agent\")"))
        XCTAssertFalse(view.contains("MCP client configuration"))
        XCTAssertTrue(view.contains("AutomationCopy.label(copied: copied)"))
        XCTAssertTrue(view.contains("AutomationCopy.resetDelay)"),
                      "the copied label resets after the model's own delay")
        XCTAssertTrue(view.contains("AccessibilityNotification.Announcement(AutomationCopy.announcement).post()"),
                      "VoiceOver hears the copy once")
        XCTAssertTrue(view.contains("if controller.mcp.enabled, let error = controller.mcp.lastError"),
                      "a failure left over from when it was off stays hidden")

        for failure in AutomationFailure.allCases {
            XCTAssertFalse(failure.message.isEmpty, "\(failure)")
            XCTAssertFalse(failure.message.contains("/"), "\(failure): no path")
            XCTAssertFalse(failure.message.contains("Application Support"), "\(failure): no folder name")
            XCTAssertFalse(failure.message.lowercased().contains("restart"), "\(failure)")
        }
        XCTAssertEqual(AutomationFailure.from(MCPServerError.pathTooLong("/tmp/x.sock")), .socketPathTooLong)
        XCTAssertEqual(AutomationFailure.from(MCPServerError.socket("bind /tmp/x.sock: 1")), .listener)
        XCTAssertEqual(AutomationFailure.from(CocoaError(.fileNoSuchFile)), .listener)

        let automation = try source("MCPAutomation.swift")
        XCTAssertFalse(automation.contains("error.localizedDescription"),
                       "the system error's text never reaches the page or a log")
        XCTAssertTrue(automation.contains("reason=\\(failure.rawValue"),
                      "the log carries a closed reason token")

        XCTAssertEqual(AutomationCopy.label(copied: true), "Copied")
        XCTAssertEqual(AutomationCopy.label(copied: false), "Copy setup")
        XCTAssertEqual(AutomationCopy.resetDelay, .seconds(2))
    }

    /// Error copy may say "restart" only where a restart changes the state.
    /// [FILES-4] None does today: a refused add or remove suggests the switch
    /// off and on again, and no Finder-files copy mentions a restart.
    func testRestartCopyIsOnlyWhereRestartCanHelp() throws {
        let files = try source("FilesViews.swift")
        let lines = files.components(separatedBy: .newlines)
        let restartLines = lines.filter { $0.lowercased().contains("restart") }
        XCTAssertTrue(restartLines.isEmpty, "FilesViews.swift suggests a restart: \(restartLines)")
        let failed = try XCTUnwrap(files.range(of: "if controller.filesDomain.state == .failed"),
                                   "a refused add or remove has its line")
        let branch = files[failed.upperBound...].prefix(400)
        XCTAssertTrue(branch.contains("Text(\"Finder files could not be turned on. Turn the switch off and on again.\")"),
                      "the failed line names the next step: \(branch)")

        // The other views: no restart advice at all.
        for name in ["SettingsViews.swift", "DeckViews.swift", "ConnectionFailure.swift",
                     "LinkWindow.swift", "HandoffWindow.swift"] {
            let text = try source(name)
            let userFacing = text.components(separatedBy: .newlines).filter {
                $0.contains("Text(\"") && $0.lowercased().contains("restart")
            }
            XCTAssertTrue(userFacing.isEmpty, "\(name) suggests a restart: \(userFacing)")
        }
    }
}
