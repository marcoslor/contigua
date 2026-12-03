// The "Show phone files in Finder" surface: the Deck's one-time System Settings
// prompt and the Settings row (docs/design/files.md §1 "Product consequence").

import ContiguaCore
import SwiftUI

/// The Deck line for the one-time switch: a new domain stays user-disabled
/// until the person turns Contigua on in Login Items & Extensions.
struct FilesFinderPromptLine: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(.secondary)
            Text("Turn on Contigua in System Settings › Login Items & Extensions to show phone files in Finder.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Open System Settings") { controller.filesDomain.openSystemSettings() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Settings › General: the toggle, what it does, and the switch prompt with the
/// deep link and a re-check for after the person flips it. A copy that can't
/// serve Finder keeps the switch, dimmed and off, with its one reason, a help
/// tag that says what macOS needs, and the guide to sign or build it (FILES-4).
struct FilesFinderSettings: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        Section {
            Toggle("Show phone files in Finder", isOn: Binding(
                get: { controller.filesDomain.enabled },
                set: { controller.filesDomain.setEnabled($0) }))
                .disabled(!controller.filesDomain.supported)
                .help(controller.filesDomain.availability.tooltip ?? "")
            if controller.filesDomain.supported {
                Text("The phone's storage appears as a location in Finder: browse, open, copy in and out, rename and delete. Deleting there deletes on the phone right away (no Trash). The phone stays awake only while you browse.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                FilesUnavailableNote(availability: controller.filesDomain.availability)
            }
            if controller.filesDomain.state == .on {
                FilesOpenInFinderRow(hint: controller.filesDomain.openInFinderHint) {
                    Task { await controller.filesDomain.openInFinder() }
                }
            }
            if controller.filesDomain.needsSwitch {
                Text("Turn on Contigua in System Settings › Login Items & Extensions, then come back. Finder stays empty until then.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Open System Settings") { controller.filesDomain.openSystemSettings() }
                    Button("Check again") { controller.filesDomain.refresh() }
                }
            }
            if controller.filesDomain.state == .failed {
                Text("Finder files could not be turned on. Turn the switch off and on again.")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// While the switch is on: where the phone appears and the one button that
/// goes there (FILES-37).
struct FilesOpenInFinderRow: View {
    let hint: String
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(hint)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Open in Finder", action: open)
                .help("Open the phone's files in a Finder window.")
        }
    }
}

/// The unavailable switch's reason with the guide as an inline link, under
/// the switch (CONV-MAC-26); one line, so General still fits (SET-WIN-07).
/// Takes the state as a value so a test can render each one.
struct FilesUnavailableNote: View {
    let availability: FilesBundleAvailability

    var body: some View {
        Text(BundleSigning.withGuide(availability.reason ?? ""))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .help(availability.tooltip ?? "")
    }
}

/// The one way out of a signing or build restriction, as a row of its own
/// (the Deck's Local Network denial): the guide in docs/TRY-IT.md. A native
/// link (hover, pressed and focus states are the system's) with a help tag
/// and a VoiceOver hint naming where it goes.
struct SigningGuideLink: View {
    var font: Font = .subheadline

    var body: some View {
        SwiftUI.Link(BundleSigning.guideTitle, destination: BundleSigning.guideURL)
            .font(font)
            .help(BundleSigning.guideHelp)
            .accessibilityHint(BundleSigning.guideHelp)
    }
}
