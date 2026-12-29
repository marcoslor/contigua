// Settings (⌘,): the sidebar window (docs/specs/settings.md) and the Mac-wide
// pages it hosts: General, Input and AI agents. The phones live in the
// sidebar, so there is no Devices tab any more.

import Accessibility
import AppKit
import ContiguaCore
import ContiguaWindowHost
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        SettingsSidebarView()
            .frame(width: SettingsLayout.width)
            // A grouped Form reports its content's ideal height, and the Settings
            // window took it: on a short screen the rows below the fold were
            // clipped and could not scroll. The cap makes the window fit the
            // screen, so the page inside it scrolls; a shorter page keeps its
            // own natural height.
            .frame(maxHeight: SettingsLayout.maxContentHeight(for: NSScreen.main?.visibleFrame.height ?? 800))
            .background(SettingsWindowTag())
    }
}

/// Sizes and places the Settings window: SwiftUI opens it at its own 450 pt
/// default wherever it likes (a long tab was cropped
/// while the top of the screen was free), and it remembered nothing, so it
/// turned up in a corner. The window takes the screen's room (SettingsLayout),
/// opens at the origin this profile saved, centred on the screen when there is
/// none, and remembers where the person moves it (SET-WIN-07, SET-WIN-09).
private struct SettingsWindowTag: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            coordinator.attach(to: window)
            // The source list takes the keyboard, so ↑/↓ work the moment the
            // window opens (SET-WIN-08).
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                if !SettingsSidebarFocus.take(in: window) {
                    try? await Task.sleep(for: .milliseconds(250))
                    SettingsSidebarFocus.take(in: window)
                }
            }
        }
        return view
    }

    /// A cached window is shown again without a new view: its next render is
    /// the open, and places it once (a no-op while it is up).
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.placeIfNeeded()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// The window's placement lifecycle: placed once per open (the first show
    /// and every open after a close), saved when the person moves it or closes
    /// it. Nothing is placed while it is up, so a person's drag is never undone;
    /// a window whose screen went away is re-centred on the open after that.
    @MainActor
    final class Coordinator {
        private weak var window: NSWindow?
        private var notices: [NSObjectProtocol] = []
        private var saveTask: Task<Void, Never>?
        /// The window has been placed since it was last shown or closed.
        private var placed = false

        func attach(to window: NSWindow) {
            guard self.window !== window else { return }
            detach()
            self.window = window
            let centre = NotificationCenter.default
            notices.append(centre.addObserver(forName: NSWindow.didMoveNotification,
                                             object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveSoon() }
            })
            notices.append(centre.addObserver(forName: NSWindow.willCloseNotification,
                                             object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.saveSoon(now: true)
                    self?.placed = false
                }
            })
            // SwiftUI builds the window's content before it shows the window, so
            // placing here is placing before the person sees it.
            placeIfNeeded()
        }

        func detach() {
            saveSoon(now: true)
            for notice in notices { NotificationCenter.default.removeObserver(notice) }
            notices = []
            window = nil
        }

        /// Place the window once per open. A no-op after the first placement
        /// since the last close, so a person's drag is never undone.
        func placeIfNeeded() {
            guard !placed, let window else { return }
            placed = true
            let screen = window.screen ?? NSScreen.main
            // One compact header row: the page's title beside the sidebar
            // toggle (the default style put the title above an empty row).
            window.toolbarStyle = .unifiedCompact
            window.setContentSize(NSSize(width: SettingsLayout.width,
                                         height: SettingsLayout.maxContentHeight(for: screen?.visibleFrame.height ?? 800)))
            let size = window.frame.size
            let saved = SettingsPlacement.saved(in: Profile.active.defaults)
            let frames = screenFrames(around: window)
            let origin = SettingsPlacement.origin(saved: saved, screens: frames, size: size)
            Log.app.notice("settings placement: screens=\(frames.count, privacy: .public) origin=\(Int(origin.x), privacy: .public),\(Int(origin.y), privacy: .public)")
            // Size and origin in one frame change: the window is drawn once,
            // where it belongs, instead of jumping after it appears.
            window.setFrame(NSRect(origin: origin, size: size), display: false)
        }

        /// The visible frames, the one to centre on first: the screen macOS gave
        /// this window (the key window's screen, the way a new window is placed),
        /// else the main screen. Moving a window to another screen this way is
        /// what SwiftUI undoes, so the window is centred where it opened.
        private func screenFrames(around window: NSWindow) -> [CGRect] {
            let screens = NSScreen.screens
            let home = window.screen ?? NSScreen.main ?? screens.first
            var frames = screens.map(\.visibleFrame)
            if let home, let index = screens.firstIndex(where: { $0 === home }), index < frames.count {
                frames.insert(frames.remove(at: index), at: 0)
            }
            return frames
        }

        private func saveSoon(now: Bool = false) {
            guard let window else { return }
            saveTask?.cancel()
            saveTask = nil
            if now {
                SettingsPlacement.save(window.frame.origin, in: Profile.active.defaults)
                return
            }
            // A drag sends a move per frame; one write when it settles is enough.
            saveTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let window = self.window else { return }
                SettingsPlacement.save(window.frame.origin, in: Profile.active.defaults)
            }
        }
    }
}


/// Settings' window size rules (docs/specs/settings.md, SET-WIN-07): the
/// smallest supported screen is 1280×800, and the whole window fits it.
enum SettingsLayout {
    /// The window: a 240 pt source list and a 480 pt detail (today's tab width).
    static let width: CGFloat = 720
    static let sidebarWidth: CGFloat = 240
    static var detailWidth: CGFloat { width - sidebarWidth }
    /// The design's height; tall enough for General's usual rows, short enough
    /// for a 1280x800 screen with the menu bar and margins.
    static let designHeight: CGFloat = 560
    /// The title bar, the menu bar and a margin: the room a window must leave.
    static let chromeAllowance: CGFloat = 120
    static let minimumHeight: CGFloat = 320

    /// The tallest the tab content may be on a screen whose visible height is
    /// `visibleHeight` (no scrolling until the content is actually taller).
    static func maxContentHeight(for visibleHeight: CGFloat) -> CGFloat {
        max(min(designHeight, visibleHeight - chromeAllowance), minimumHeight)
    }
}

/// Settings › AI agents: the automation server's gate (docs/design/mcp.md).
/// Off by default; while it is on, Settings copies the one setup line an
/// AI agent app needs and says how many agents are connected (SET-WIN-12).
struct AutomationSettings: View {
    @Environment(ConnectionController.self) private var controller
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Toggle("Allow AI agents to control your phone", isOn: Binding(
                    get: { controller.mcp.enabled },
                    set: { controller.mcp.setEnabled($0) },
                ))
                // The one line this page keeps: what turning it on gives away.
                Text("Agents on this Mac can see and use your phone's apps, and send it links and files.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if controller.mcp.enabled {
                Section {
                    Toggle("Let agents read notifications", isOn: Binding(
                        get: { controller.mcp.readsNotifications },
                        set: { controller.mcp.setReadsNotifications($0) },
                    ))
                    .help("The notifications your phone shares with this Mac, codes and messages included.")
                    Toggle("Let agents read the phone's clipboard", isOn: Binding(
                        get: { controller.mcp.readsClipboard },
                        set: { controller.mcp.setReadsClipboard($0) },
                    ))
                    .help("Text you copied on the phone. What an app marks private stays there.")
                }
                Section {
                    LabeledContent("Agents connected") {
                        HStack(spacing: 8) {
                            Text("\(controller.mcp.clientCount)")
                            Button("Disconnect") { controller.mcp.disconnectAgents() }
                                .disabled(controller.mcp.clientCount == 0)
                                .accessibilityLabel("Disconnect agent")
                        }
                    }
                    LabeledContent("Connect an AI agent") {
                        Button(AutomationCopy.label(copied: copied)) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(controller.mcp.configSnippet, forType: .string)
                            copied = true
                            AccessibilityNotification.Announcement(AutomationCopy.announcement).post()
                        }
                        .help("Paste it into your AI agent app's settings.")
                    }
                }
            }
            if controller.mcp.enabled, let error = controller.mcp.lastError {
                Section {
                    Text(error).font(.subheadline).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: AutomationCopy.resetDelay)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

struct GeneralSettings: View {
    @Environment(ConnectionController.self) private var controller
    @AppStorage("showMenuBar", store: Profile.active.defaults) private var showMenuBar = true
    @AppStorage(ClipboardSync.enabledKey, store: Profile.active.defaults) private var shareClipboard = false
    @AppStorage(WindowDensity.key, store: Profile.active.defaults) private var density = 1.0
    @AppStorage(DockAutoSetting.key, store: Profile.active.defaults) private var showAppsInDock = true
    @AppStorage(RevealDelay.key, store: Profile.active.defaults) private var revealDelay: RevealDelay = .short
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Show in menu bar", isOn: $showMenuBar)
                Toggle("Show phone apps in the Dock", isOn: $showAppsInDock)
                    .onChange(of: showAppsInDock) { _, _ in controller.showAppsInDockChanged() }
            }
            Section {
                Toggle("Share clipboard with your phone", isOn: $shareClipboard)
                    .onChange(of: shareClipboard) { _, on in controller.clipboardSettingChanged(on) }
                // Personal data: the row says what travels, on or off (SHARE-13).
                Text("Text and images you copy on either one are sent to the other.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if controller.filesDomain.supported {
                FilesFinderSettings()
            }
            Section("Windows") {
                Picker("Density", selection: $density) {
                    ForEach(WindowDensity.options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .pickerStyle(.menu)
                .onChange(of: density) { _, value in controller.setDefaultDensity(value) }
                Picker("Show controls after", selection: $revealDelay) {
                    ForEach(RevealDelay.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .onChange(of: revealDelay) { _, delay in controller.setRevealDelay(delay) }
            }
            if !controller.densityOverrides.isEmpty {
                Section("Density by app") {
                    ForEach(controller.densityOverrides) { row in
                        LabeledContent(controller.displayName(forPackage: row.pkg)) {
                            HStack(spacing: 8) {
                                Text(DensityRules.percentLabel(row.value)).foregroundStyle(.secondary)
                                Button("Reset") { controller.clearDensityOverride(forPackage: row.pkg) }
                            }
                        }
                    }
                    Button("Reset all") { controller.clearAllDensityOverrides() }
                }
            }
            SigningRestrictionsSection(
                capabilities: controller.signingCapabilities,
                filesAvailability: controller.filesDomain.availability,
                spotlightGuidance: controller.spotlight.state.settingsGuidance)
        }
        .formStyle(.grouped)
    }
}

/// Settings ▸ General: what this copy of Contigua can do (SET-WIN-10). Every
/// shipped capability unavailable in this build or launch (Finder files when
/// missing an extension, signature, Team ID or moved from quarantine; and
/// Spotlight when CoreSpotlight refuses this launch) is grouped under "Not
/// available in this build" as one uniform status row with its reason
/// underneath and a help tag — no disabled switches. One footer carries the
/// signature's Local Network sentence and the single guide link when anything
/// is restricted. When everything is available and signed with a certificate,
/// nothing extra is shown. Compact on purpose: General must fit 560 pt
/// (SET-WIN-07).
struct SigningRestrictionsSection: View {
    let capabilities: SigningFeatureCapabilities
    let filesAvailability: FilesBundleAvailability
    let spotlightGuidance: String?

    private var unavailableItems: [UnavailableFeatureItem] {
        capabilities.unavailableItems(
            filesAvailability: filesAvailability,
            spotlightGuidance: spotlightGuidance)
    }

    private var showsGuide: Bool {
        capabilities.showsGuide(filesAvailability: filesAvailability)
    }

    private var footerText: AttributedString {
        showsGuide
            ? BundleSigning.withGuide(capabilities.summary)
            : AttributedString(capabilities.summary)
    }

    var body: some View {
        if !unavailableItems.isEmpty {
            Section {
                ForEach(unavailableItems) { item in
                    UnavailableFeatureRow(item: item)
                }
            } header: {
                Text("Not available in this build")
            } footer: {
                footerView
            }
        } else if showsGuide {
            Section {
                EmptyView()
            } footer: {
                footerView
            }
        }
    }

    private var footerView: some View {
        Text(footerText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .help(capabilities.availability(of: .localNetworkPersistence).tooltip ?? "")
    }
}

/// One uniform status row inside "Not available in this build": title on the
/// left, short status on the right, concise reason caption underneath, and a
/// help tag explaining what macOS needs (SET-WIN-10, FILES-4, SPOT-2).
struct UnavailableFeatureRow: View {
    let item: UnavailableFeatureItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(item.title, value: item.status)
            Text(item.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(item.tooltip ?? "")
        .accessibilityElement(children: .combine)
    }
}

/// Settings ▸ Input: how the Mac's pointer and keyboard reach the phone.
struct InputSettings: View {
    @AppStorage(WindowManager.hoverKey, store: Profile.active.defaults) private var hover = true
    @AppStorage(SecondaryClick.key, store: Profile.active.defaults)
    private var secondary = SecondaryClick.longPress.rawValue

    private var secondaryChoice: SecondaryClick {
        SecondaryClick(rawValue: secondary) ?? .longPress
    }

    var body: some View {
        Form {
            Picker("Secondary click", selection: $secondary) {
                ForEach(SecondaryClick.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            .help(secondaryChoice.explanation)
            Toggle("Hover over Android apps", isOn: $hover)
                .help("Apps react to the pointer before you click.")
        }
        .formStyle(.grouped)
    }
}

/// The Forget confirmation (SET-DEV-07): names the phone, says the pairing
/// goes, and keeps the destructive button off the Return key.
struct ForgetConfirmation: View {
    let name: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Forget \(name)?")
                .font(.headline)
            Text("Removes this Mac's pairing with \(name). You'll need to pair it again to use it here.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Forget", role: .destructive, action: onConfirm)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Per-phone notify toggle storage (privacy: default OFF, docs/design/notify.md).
enum NotifyToggle {
    static func key(deviceId: String) -> String { "notify.\(deviceId)" }

    /// A phone has no stored value until a person opted in: off until then.
    static func isEnabled(deviceId: String, defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: key(deviceId: deviceId))
    }
}

