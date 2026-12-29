// One phone's settings page (docs/specs/settings.md): a header with the phone's
// icon, name, state and Use This Phone, then plain sections — Phone (model,
// Rename…, the low-battery warning, New photos), Notifications (sharing,
// click target, Muted apps), Browser (the
// mirrored page-read switch, SET-DEV-27), Applications, Screen (the keep-off
// option) and Forget. It reads and writes only that phone's stores
// (`notify.<deviceId>`, the click target, the muted set, its panel preference),
// so the page is the same wherever it is hosted. The phone's name appears in
// the header and the window title, never in a section heading.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// The page header's one action (SET-DEV-26): nothing for the phone in use,
/// Pair Again… for a phone that no longer trusts this Mac, Use This Phone
/// otherwise. Pure, so the three cases are unit-tested.
enum PhonePageHeaderAction: Equatable {
    case inUse
    case useThisPhone
    case pairAgain

    static func of(presence: DevicePresence, inUse: Bool) -> Self {
        // Trust lost always offers the way out, even on the phone in use: the
        // In Use mark says which phone is current, not that it can be reached
        // (PAIR-34/SET-DEV-26).
        if presence == .pairAgain { return .pairAgain }
        if inUse { return .inUse }
        return .useThisPhone
    }

    var title: String? {
        switch self {
        case .inUse: return nil
        case .useThisPhone: return "Use This Phone"
        case .pairAgain: return PairAgainCopy.sheet
        }
    }
}

/// The page's section headings, in reading order. Plain on purpose: the page is
/// already that phone's (K2 asserts none carries the phone's name).
enum PhonePageSection: String, CaseIterable {
    case phone = "Phone"
    case notifications = "Notifications"
    case browser = "Browser"
    case applications = "Applications"
    case hotspot = "Hotspot"
    case screen = "Screen"
    case forget = "Forget"
}

struct PhoneSettingsPage: View {
    let deviceId: String
    let onRename: (RememberedPhone) -> Void
    let onForget: (RememberedPhone) -> Void

    @Environment(ConnectionController.self) private var controller
    @State private var shareOn = false
    @State private var lowBatteryOn = true
    @State private var newPhotosOn = false
    @State private var shareChatsOn = false
    @State private var mutedOpen = false
    @State private var query = ""
    @State private var apps: [AppInfo] = []
    @State private var muted: Set<String> = []
    @FocusState private var searchFocused: Bool
    /// Esc and ⌘F while the muted list is open: a local monitor scoped to this
    /// Settings window, so a stream window's ⌘F still belongs to the phone.
    @State private var keyMonitor: Any?

    private var phone: RememberedPhone? {
        controller.rememberedPhones.first { $0.id == deviceId }
    }

    private var profileDefaults: UserDefaults { Profile.active.defaults }
    /// One trailing column: the header and every checkbox share its width.
    private let mutedColumnWidth: CGFloat = 52

    var body: some View {
        Group {
            if let phone {
                content(phone)
            }
        }
        .task(id: deviceId) { syncFromStores() }
        .onChange(of: controller.rememberedPhones.map(\.id)) { _, _ in syncFromStores() }
        .onChange(of: controller.settingsReportRequest) { _, _ in
            if let phone { writeReport(phone) }
        }
        .onChange(of: mutedOpen) { _, _ in updateKeyMonitor() }
        .onDisappear {
            if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
            keyMonitor = nil
        }
    }

    @ViewBuilder
    private func content(_ phone: RememberedPhone) -> some View {
        let presence = DevicesPreview.presence(of: phone, in: controller)

        header(phone, presence: presence)
        Section {
            LabeledContent("Model") {
                Text(phone.model.isEmpty ? "Unknown" : phone.model)
            }
            Button("Rename…") { onRename(phone) }
                .help("Give this phone a name only this Mac uses.")
            Toggle("Warn when the battery is low", isOn: Binding(
                get: { lowBatteryOn },
                set: {
                    lowBatteryOn = $0
                    controller.setLowBatteryWarning($0, for: phone.ref)
                },
            ))
            Toggle("New photos", isOn: Binding(
                get: { newPhotosOn },
                set: {
                    newPhotosOn = $0
                    controller.setNewPhotos($0, for: phone.ref)
                },
            ))
            .help("Show this phone's newest photos and screenshots in the Mac window.")
            Toggle("Chats when sharing", isOn: Binding(
                get: { shareChatsOn },
                set: {
                    shareChatsOn = $0
                    controller.setShareChats($0, for: phone.ref)
                },
            ))
            .help("Drop a file on an app to choose one of its chats.")
        } header: {
            Text(PhonePageSection.phone.rawValue)
        }

        Section {
            notifications(phone)
        } header: {
            Text(PhonePageSection.notifications.rawValue)
        }

        browser(phone)

        Section {
            Toggle(isOn: Binding(
                get: { controller.saveAllShortcuts(deviceId: phone.id) },
                set: { controller.setSaveAllShortcuts($0, for: phone.id) },
            )) {
                Text("Save all apps as shortcuts")
            }
            .disabled(!controller.canMakeShortcuts)
            .help("Give every app on this phone its own Mac app in Applications. Turning it off keeps the ones you added yourself.")
        } header: {
            Text(PhonePageSection.applications.rawValue)
        }

        Section {
            Toggle(HotspotSetting.label, isOn: Binding(
                get: { controller.hotspotAllowed(deviceId: phone.id) },
                set: { controller.setHotspotAllowed($0, for: phone.id) },
            ))
            .help(HotspotSetting.help)
            if controller.hotspotLocationDenied {
                Text(HotspotSetting.denied)
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        } header: {
            Text(PhonePageSection.hotspot.rawValue)
        }

        Section {
            Toggle(isOn: Binding(
                get: { PhonePanelIgnorePowerSetting.read(from: profileDefaults, deviceId: phone.id) },
                set: { PhonePanelIgnorePowerSetting.write($0, for: phone.id, to: profileDefaults) },
            )) {
                Text("Keep the phone screen off")
            }
            .help("After Turn Off Phone Screen, the phone's power button lights the screen only for a moment.")
        } header: {
            Text(PhonePageSection.screen.rawValue)
        }

        Section {
            Button("Forget This Phone…") { onForget(phone) }
                .foregroundStyle(.red)
        } header: {
            Text(PhonePageSection.forget.rawValue)
        }
    }

    /// SET-DEV-27: the phone's own "read the browser's page" switch, mirrored.
    /// It changes only while that phone is connected and in use (the phone
    /// holds it, so a change goes to it as `page.enable` and the switch shows
    /// its `page.state` answer); otherwise it shows the last reported value,
    /// disabled, with the one line that says how to change it.
    private func browser(_ phone: RememberedPhone) -> some View {
        let setting = pageSetting(phone)
        return Section {
            Toggle(isOn: Binding(
                get: { controller.pageReadingEnabled(deviceId: phone.id) },
                set: { controller.setPageReading($0, for: phone.id) },
            )) {
                Text(PageSettingState.label)
            }
            .disabled(!setting.isEnabled)
            .help("Let the menu-bar card offer the page open on the phone. Private tabs are never read.")
            if let hint = setting.hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(PhonePageSection.browser.rawValue)
        }
    }

    private func pageSetting(_ phone: RememberedPhone) -> PageSettingState {
        PageSettingState(isOn: controller.pageReadingEnabled(deviceId: phone.id),
                         connected: controller.canSetPageReading(deviceId: phone.id))
    }

    /// The page header: the phone's icon and name, its state in words (and when
    /// it was last seen), the In Use mark, and the one action the page needs
    /// (SET-WIN-06).
    private func header(_ phone: RememberedPhone, presence: DevicePresence) -> some View {
        let inUse = controller.activePhone?.id == phone.id
        return HStack(alignment: .center, spacing: 12) {
            DeviceGlyph(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName(phone))
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    DeviceStatusLabel(presence: presence)
                    if !presence.isLive {
                        Text("· \(phone.lastSeen.formatted(.relative(presentation: .named)))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            if inUse {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("In Use")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("In use")
            }
            switch PhonePageHeaderAction.of(presence: presence, inUse: inUse) {
            case .inUse:
                EmptyView()
            case .pairAgain:
                Button(PairAgainCopy.sheet) { controller.pairAgain(for: phone, source: .settings) }
                    .help("Forget the old pairing and pair this phone again.")
            case .useThisPhone:
                Button("Use This Phone") { controller.use(phone) }
                    .help("Show this phone's apps, screen and notifications on this Mac.")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func notifications(_ phone: RememberedPhone) -> some View {
        Toggle(isOn: $shareOn) {
            Text("Share notifications and Now Playing")
        }
        .onChange(of: shareOn) { _, on in
            controller.notifySettingChanged(deviceId: phone.id, on: on)
            muted = controller.mutedPackages(deviceId: phone.id)
        }
        if let hint = DevicesTabModel.accessHint(noAccess: controller.notifyAccessMissing(deviceId: phone.id)) {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.orange)
        }
        if let denied = DevicesTabModel.notificationsDeniedHint(
            denied: controller.notifyAuthorization == .denied) {
            Text(denied)
                .font(.caption)
                .foregroundStyle(.orange)
            HStack(spacing: 8) {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Check Again") { controller.checkNotificationAuthorization() }
            }
            .controlSize(.small)
        }
        LabeledContent("When I click a notification") {
            Picker("", selection: Binding(
                get: { controller.notifyClickTarget(deviceId: phone.id) },
                set: { controller.notifyClickSettingChanged(deviceId: phone.id, target: $0) },
            )) {
                ForEach(NotifyClickTarget.allCases) { target in
                    Text(clickLabel(target)).tag(target)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .disabled(!shareOn)
        .help("What a click on this phone's notification does.")
        Button {
            mutedOpen.toggle()
            if mutedOpen { loadMutedApps() }
        } label: {
            HStack(spacing: 6) {
                Text("Muted apps")
                Spacer()
                Text(DevicesTabModel.mutedCountText(mutedCount(phone)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Image(systemName: mutedOpen ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!shareOn)
        .help("Apps whose notifications are not shown on this Mac.")
        if mutedOpen, shareOn {
            mutedList(phone)
        }
        Toggle(DevicesTabModel.labels.shareDnd, isOn: Binding(
            get: { controller.sharesDnd(deviceId: phone.id) },
            set: { controller.setSharesDnd($0, deviceId: phone.id) },
        ))
        .help("Do Not Disturb on the phone keeps its banners off this Mac, and a Focus on this Mac can silence the phone.")
        Button(DevicesTabModel.labels.focusSettings) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
        .disabled(!controller.sharesDnd(deviceId: phone.id))
        .help("In System Settings, open a Focus and add the Contigua filter: it can silence the phone, let priority or alarms through, or leave the phone alone.")
    }

    private func mutedList(_ phone: RememberedPhone) -> some View {
        let seen = controller.seenPackages(deviceId: phone.id)
        let rows = mutedRows(phone, seen: seen)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("App")
                Spacer()
                Text(DevicesTabModel.labels.mutedColumn)
                    .frame(width: mutedColumnWidth, alignment: .trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(DevicesTabModel.labels.searchField, text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel(DevicesTabModel.labels.searchField)
            }
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    AppRowIcon(image: icon(row.pkg, phone: phone))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title)
                        if let pkg = row.packageBelow {
                            Text(pkg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if row.seen {
                        Image(systemName: "bell.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help(DevicesTabModel.labels.sent(row.title))
                            .accessibilityLabel(DevicesTabModel.labels.sent(row.title))
                    }
                    Spacer(minLength: 6)
                    Toggle(DevicesTabModel.labels.mutedColumn, isOn: muteBinding(row.pkg, phone: phone))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .frame(width: mutedColumnWidth, alignment: .trailing)
                        .accessibilityLabel(DevicesTabModel.labels.mute(row.title))
                }
                ForEach(row.kinds) { kind in
                    HStack(spacing: 8) {
                        Text(kind.channel.name).lineLimit(1)
                        Spacer(minLength: 6)
                        Toggle(DevicesTabModel.labels.mutedColumn, isOn: Binding(
                            get: { row.muted || kind.muted },
                            set: { controller.notifyMuteChanged(deviceId: phone.id, pkg: row.pkg, kind: kind.channel, muted: $0) },
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .frame(width: mutedColumnWidth, alignment: .trailing)
                        .accessibilityLabel(DevicesTabModel.labels.mute(kind: kind.channel.name, of: row.title))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 34)
                    // The whole app is muted: its kinds have nothing to add.
                    .disabled(row.muted)
                }
            }
            if rows.isEmpty {
                Text(query.isEmpty
                     ? "No app has sent a notification yet. Muted apps you already chose stay here."
                     : "No apps match “\(query)”.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func mutedRows(_ phone: RememberedPhone, seen: Set<String>) -> [MutedAppRow] {
        DevicesTabModel.mutedRows(apps: apps, seen: seen, muted: muted, names: controller.notifyNames[phone.id] ?? [:],
                                  mutedKinds: controller.mutedKinds(deviceId: phone.id),
                                  seenKinds: controller.seenKinds(deviceId: phone.id), query: query)
    }

    /// Apps, and kinds of the apps that are not muted whole.
    private func mutedCount(_ phone: RememberedPhone) -> Int {
        muted.count + controller.mutedKinds(deviceId: phone.id).filter { !muted.contains($0.key) }.values.reduce(0) { $0 + $1.count }
    }

    // MARK: keyboard

    /// While the list is open the tab owns ⌘F (focus and select the search) and
    /// Esc (close it). A local monitor is scoped to the key window and checked
    /// against this Settings window, so a stream window keeps its own ⌘F.
    private func updateKeyMonitor() {
        if mutedOpen, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { handleKey(event) }
            }
        } else if !mutedOpen, let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard mutedOpen, let window = NSApp.keyWindow,
              window === SettingsProbe.settingsWindow() else { return event }
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            searchFocused = true
            Task { @MainActor in
                await Task.yield()
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
            return nil
        }
        if event.keyCode == 53 {
            mutedOpen = false
            return nil
        }
        return event
    }

    // MARK: stores

    private func syncFromStores() {
        guard phone != nil else { return }
        shareOn = controller.notificationsEnabled(deviceId: deviceId)
        lowBatteryOn = controller.lowBatteryWarningOn(deviceId: deviceId)
        newPhotosOn = controller.newPhotosOn(deviceId: deviceId)
        shareChatsOn = controller.shareChatsOn(deviceId: deviceId)
        muted = controller.mutedPackages(deviceId: deviceId)
        mutedOpen = DevicesPreview.openMutedList
        if mutedOpen { loadMutedApps() }
    }

    private func loadMutedApps() {
        apps = controller.cachedApps(deviceId: deviceId)
        muted = controller.mutedPackages(deviceId: deviceId)
        query = ""
    }

    private func muteBinding(_ pkg: String, phone: RememberedPhone) -> Binding<Bool> {
        Binding(
            get: { muted.contains(pkg) },
            set: { on in
                if on { muted.insert(pkg) } else { muted.remove(pkg) }
                controller.notifyMuteChanged(deviceId: phone.id, pkg: pkg, muted: on)
            },
        )
    }

    // MARK: strings

    private func displayName(_ phone: RememberedPhone) -> String {
        controller.displayName(for: phone.ref)
    }

    private func clickLabel(_ target: NotifyClickTarget) -> String {
        switch target {
        case .mac: return "Open on this Mac"
        case .phone: return "Open on the phone"
        case .none: return "Do nothing"
        }
    }

    private func icon(_ pkg: String, phone: RememberedPhone) -> NSImage? {
        controller.icons[pkg] ?? IconCache.shared.load(pkg: pkg, deviceId: phone.id)
    }

    // MARK: the e2e's read

    /// What this page renders, from the same values the rows above use (the e2e
    /// `settings` check reads it; the view stays the source). The sidebar writes
    /// the report for every page that is not a phone's.
    private func writeReport(_ phone: RememberedPhone) {
        guard let path = controller.settingsReportPath else { return }
        let rows = SettingsPhoneRows.rows(in: controller)
        let name = displayName(phone)
        var lines = SettingsReport.base(selection: .phone(phone.id), title: name, rows: rows)
        lines.append("page=phone")
        lines.append("inuse=\(rows.first { $0.inUse }?.name ?? "-")")
        let presence = DevicesPreview.presence(of: phone, in: controller)
        let inUse = controller.activePhone?.id == phone.id
        lines.append("header.name=\(name)")
        lines.append("header.state=\(presence.text)")
        lines.append("header.lastSeen=\(row(of: phone, presence: presence)?.lastSeenText ?? "")")
        lines.append("header.inUse=\(inUse ? 1 : 0)")
        lines.append("header.action=\(headerAction(presence: presence, inUse: inUse))")
        lines.append("header.model=\(phone.model)")
        lines.append("title.phone=\(PhonePageSection.phone.rawValue)")
        lines.append("title.notifications=\(PhonePageSection.notifications.rawValue)")
        lines.append("title.browser=\(PhonePageSection.browser.rawValue)")
        lines.append("title.applications=\(PhonePageSection.applications.rawValue)")
        lines.append("title.screen=\(PhonePageSection.screen.rawValue)")
        lines.append("title.forget=\(PhonePageSection.forget.rawValue)")
        lines.append("share=\(shareOn ? 1 : 0)")
        lines.append("lowBattery=\(lowBatteryOn ? 1 : 0)")
        lines.append("newPhotos=\(newPhotosOn ? 1 : 0)")
        lines.append("shareChats=\(shareChatsOn ? 1 : 0)")
        let page = pageSetting(phone)
        lines.append("pageRead=\(page.isOn ? 1 : 0)")
        lines.append("pageReadEnabled=\(page.isEnabled ? 1 : 0)")
        lines.append("saveAllShortcuts=\(controller.saveAllShortcuts(deviceId: phone.id) ? 1 : 0)")
        let missingAccess = controller.notifyAccessMissing(deviceId: phone.id)
        lines.append("accessHint=\(DevicesTabModel.accessHint(noAccess: missingAccess) ?? "")")
        let denied = DevicesTabModel.notificationsDeniedHint(denied: controller.notifyAuthorization == .denied)
        lines.append("notificationsDenied=\(denied == nil ? 0 : 1)")
        lines.append("notificationsHint=\(denied ?? "")")
        lines.append("click=\(clickLabel(controller.notifyClickTarget(deviceId: phone.id)))")
        lines.append("mutedCount=\(DevicesTabModel.mutedCountText(mutedCount(phone)))")
        lines.append("shareDnd=\(controller.sharesDnd(deviceId: phone.id) ? 1 : 0)")
        lines.append("mutedOpen=\(mutedOpen ? 1 : 0)")
        lines.append("query=\(query)")
        lines.append("focused=\(searchFocused ? "search" : "none")")
        let forgetting = controller.rememberedPhones.first { $0.id == controller.forgettingDeviceId }
        lines.append("forgetDialog=\(forgetting.map(displayName) ?? "")")
        if let sheet = controller.sheet { lines.append("sheet=\(SettingsReport.sheetName(sheet))") }
        if mutedOpen {
            let seen = controller.seenPackages(deviceId: phone.id)
            for row in mutedRows(phone, seen: seen) {
                lines.append(["muted", row.title, row.packageBelow ?? "", row.seen ? "1" : "0",
                              row.muted ? "1" : "0"].joined(separator: "|"))
            }
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func row(of phone: RememberedPhone, presence: DevicePresence) -> DevicePhoneRow? {
        DevicesTabModel.phoneRow(
            id: phone.id, name: displayName(phone), model: phone.model, presence: presence,
            lastSeen: phone.lastSeen.formatted(.relative(presentation: .named)),
            inUse: controller.activePhone?.id == phone.id)
    }

    /// The header's one action: nothing for the phone in use, Pair Again… for a
    /// phone whose key is gone, Use This Phone otherwise.
    private func headerAction(presence: DevicePresence, inUse: Bool) -> String {
        PhonePageHeaderAction.of(presence: presence, inUse: inUse).title ?? "-"
    }
}
