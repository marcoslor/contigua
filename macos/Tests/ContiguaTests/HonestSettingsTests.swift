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

    /// The Settings row: the toggle carries the capability as its disabled
    /// condition, and the unsupported branch explains it without a restart.
    /// The sentences live in the pure model (FilesBundleAvailability, FILES-4)
    /// so every unavailable state is checked, not only the missing extension.
    func testTheFilesSwitchIsDisabledWithAReasonForABuildWithoutTheExtension() throws {
        let view = try source("FilesViews.swift")
        XCTAssertTrue(view.contains(".disabled(!controller.filesDomain.supported)"),
                      "the Finder-files toggle must be disabled when the build lacks the extension")
        XCTAssertTrue(view.contains(".help(controller.filesDomain.availability.tooltip"),
                      "the disabled toggle carries a help tag saying what macOS needs")
        let note = try XCTUnwrap(view.range(of: "FilesUnavailableNote(availability: controller.filesDomain.availability)"),
                                 "the unsupported branch must say why")
        let branchStart = try XCTUnwrap(view.range(of: "} else {", options: .backwards,
                                        range: view.startIndex..<note.lowerBound))
        let branch = view[branchStart.upperBound..<note.upperBound]
        XCTAssertFalse(branch.lowercased().contains("restart"),
                       "a missing build feature cannot be fixed by restarting")
        XCTAssertTrue(view.contains("Text(BundleSigning.withGuide(availability.reason"),
                      "the note shows the state's reason with the signing guide's link")
        XCTAssertEqual(FilesBundleAvailability.missingExtension.reason,
                       "This copy of Contigua was built without Finder files.")
        for state in FilesBundleAvailability.allCases where state != .available {
            let copy = (state.reason ?? "") + " " + (state.tooltip ?? "")
            XCTAssertFalse(copy.lowercased().contains("restart"),
                           "\(state): a build or signing state cannot be fixed by restarting")
        }
    }

    /// [FILES-4] [CONV-MAC-25] A copy whose signature has no Team ID (the
    /// download, or its local re-sign) keeps the switch visible, off and
    /// disabled, with its one reason, the help tag and the guide link, and
    /// nothing in its copy suggests a restart. The page renders it in Light
    /// and Dark.
    func testTheFilesSwitchIsDisabledWithItsReasonForACopyWithoutATeamID() throws {
        let view = try source("FilesViews.swift")
        XCTAssertTrue(view.contains("Toggle(\"Show phone files in Finder\""),
                      "the switch is always there, never hidden")
        XCTAssertTrue(view.contains(".disabled(!controller.filesDomain.supported)"))
        XCTAssertTrue(view.contains(".help(controller.filesDomain.availability.tooltip"))
        XCTAssertTrue(view.contains("Text(BundleSigning.withGuide(availability.reason"),
                      "the reason carries the signing guide link")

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
            XCTAssertFalse(files.supported, "\(availability): the switch is disabled")
            XCTAssertFalse(files.enabled, "\(availability): the switch is off even with the setting stored on")
            files.setEnabled(true)
            XCTAssertFalse(files.enabled, "\(availability)")
            XCTAssertEqual(files.state, .off, "\(availability)")

            let reason = try XCTUnwrap(availability.reason)
            XCTAssertTrue(reason.hasPrefix("Finder files needs a copy signed by an Apple developer team"), reason)
            XCTAssertTrue(reason.contains(signedAs), reason)
            XCTAssertTrue(reason.contains("later version"), reason)
            XCTAssertNotNil(availability.tooltip, "\(availability) has a help tag")
            let note = String(BundleSigning.withGuide(reason).characters)
            XCTAssertTrue(note.hasSuffix(BundleSigning.guideTitle), "the guide follows the reason: \(note)")
            let copy = reason + " " + (availability.tooltip ?? "")
            XCTAssertFalse(copy.lowercased().contains("restart"), copy)

            let controller = ConnectionController(options: LaunchOptions(), profile: profile)
            controller.filesDomain = files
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

    /// [SET-WIN-10] [CONV-MAC-25] Settings ▸ General's signing section shows
    /// every restricted feature, never hides one, keeps a switchable one as a
    /// dimmed switch with its reason and help tag, and links the guide once.
    func testTheSigningRestrictionsSectionIsHonest() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("SigningRestrictionsSection(capabilities: controller.signingCapabilities)"),
                      "General shows the section")
        XCTAssertTrue(view.contains("ForEach(SigningFeatureCapabilities.switchable"),
                      "every switchable restricted feature has a row, available or not")
        XCTAssertTrue(view.contains("Toggle(isOn: .constant(false))"))
        XCTAssertTrue(view.contains(".disabled(true)"))
        XCTAssertTrue(view.contains(".help(availability.tooltip"))
        XCTAssertTrue(view.contains("BundleSigning.withGuide(capabilities.summary)"),
                      "the section's sentence carries the guide while anything is restricted")
        XCTAssertTrue(view.contains("capabilities.showsGuide"))
        let files = try source("FilesViews.swift")
        XCTAssertTrue(files.contains("SwiftUI.Link(BundleSigning.guideTitle, destination: BundleSigning.guideURL)"),
                      "the Deck's guide is a native link to docs/TRY-IT.md")
        XCTAssertTrue(files.contains(".accessibilityHint(BundleSigning.guideHelp)"))
    }

    /// [SET-WIN-10] [CONV-MAC-20] The section, the unavailable Finder note and
    /// the Local Network advice render in Light and Dark. With
    /// `CONTIGUA_CAPTURE_DIR` set the two General pages are written there as
    /// PNGs for review (never into the repository).
    func testTheRestrictedRowsRenderInLightAndDark() throws {
        let controller = ConnectionController(options: LaunchOptions(), profile: profile)
        controller.signingCapabilities = SigningFeatureCapabilities(signing: .adHoc, hasControlsExtension: false)
        controller.filesDomain = FilesDomainController(profile: profile, availability: .translocated)
        let capture = ProcessInfo.processInfo.environment["CONTIGUA_CAPTURE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let capture {
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let page = GeneralSettings()
                .environment(controller)
                .frame(width: SettingsLayout.detailWidth, height: SettingsLayout.designHeight)
            let hosting = NSHostingView(rootView: page)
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
            XCTAssertGreaterThan(bitmap.pixelsWide, 0, name)
            XCTAssertGreaterThan(bitmap.pixelsHigh, 0, name)
            if let capture, let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: capture.appendingPathComponent("settings-\(name).png"))
            }
            window.close()
        }
    }

    /// MCP is off by default; while off, Settings offers the switch and the
    /// local-only explanation, and no client snippet pretends it is running.
    func testMCPOffMeansNoSnippetAndAnExplanation() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("if controller.mcp.enabled"),
                      "the client snippet must live behind the on state")
        XCTAssertTrue(view.contains("Everything is off while this is off."))
        XCTAssertTrue(view.contains("It listens only on a private local socket, never on the network."))
        let automation = MCPAutomation()
        automation.configure(profile: profile, forced: false)
        XCTAssertFalse(automation.enabled, "the automation server is off by default")
        automation.start()
        if let path = automation.socketPath {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path),
                           "while off no socket exists at \(path)")
        }
        XCTAssertEqual(automation.clientCount, 0)
    }

    /// Settings ▸ Input "Secondary click (two-finger click)" offers the three
    /// choices, explains the chosen one, and defaults to Long press.
    func testTheSecondaryClickSettingIsHonest() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("Secondary click (two-finger click)"))
        XCTAssertTrue(view.contains("ForEach(SecondaryClick.allCases)"))
        XCTAssertTrue(view.contains("secondaryChoice.explanation"),
                      "the picker explains the choice that is in force")
        XCTAssertEqual(SecondaryClick.allCases.map(\.label), ["Long press", "Back", "Nothing"])
        XCTAssertEqual(SecondaryClick.longPress.explanation,
                       "A two-finger click presses and holds at the pointer, so the app's context menu opens as a right-click does. A drag while it is held moves the touch.")
    }

    /// [SET-WIN-10] [SPOT-2] When CoreSpotlight refuses this launch's index,
    /// Settings ▸ General says so in the same section as the other restricted
    /// capabilities, with the one single-copy fix; a healthy index draws no row.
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
        XCTAssertTrue(settings.contains("controller.spotlight.state.settingsGuidance"),
                      "the section shows the index's own health")
        XCTAssertTrue(settings.contains("LabeledContent(\"Spotlight for phone apps\""),
                      "the row names the capability")
        let spotlight = try source("Spotlight.swift")
        XCTAssertTrue(spotlight.contains("SpotlightIndexer.unavailableGuidance"),
                      "the one sentence is shared by the log and the row")
    }

    /// [SET-WIN-12] [MCP-15] Settings ▸ Automation uses plain words, shows a
    /// start failure as one sentence (never the system error, which can carry
    /// a path), and the Copy button says "Copied" for two seconds.
    func testAutomationSettingsSpeakPlainlyAndResetCopied() throws {
        let view = try source("SettingsViews.swift")
        XCTAssertTrue(view.contains("LabeledContent(\"Agents connected\")"))
        XCTAssertFalse(view.contains("LabeledContent(\"Clients\")"),
                       "no infrastructure word for the people reading it")
        XCTAssertTrue(view.contains("Section(\"Connect an AI agent\")"))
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
        XCTAssertEqual(AutomationCopy.label(copied: false), "Copy")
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
