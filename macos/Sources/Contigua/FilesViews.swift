// The "Show phone files in Finder" surface: the Deck's one-time System Settings
// prompt and the Settings row (docs/design/files.md §1 "Product consequence").

import ContiguaCore
import SwiftUI

/// The Deck line for the one-time switch: a new domain stays user-disabled
/// until the person turns Contigua on in Login Items & Extensions.
struct FilesFinderPromptLine: View {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
            Text("Turn on Contigua in System Settings › Login Items & Extensions to show phone files in Finder.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Open System Settings") { controller.filesDomain.openSystemSettings() }
                .buttonStyle(LookButtonStyle(look: look, small: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .lookCard()
    }
}

/// Settings › General: when this build and signature can serve Finder, the
/// toggle, what it does, and the switch prompt with the deep link and a
/// re-check for after the person flips it (FILES-1, FILES-3, FILES-37). When
/// this copy can't serve Finder (FILES-4), the unified bottom section explains
/// why instead of keeping a disabled switch here.
struct FilesFinderSettings: View {
    @Environment(ConnectionController.self) private var controller

    var body: some View {
        if controller.filesDomain.supported {
            Section {
                Toggle("Show phone files in Finder", isOn: Binding(
                    get: { controller.filesDomain.enabled },
                    set: { controller.filesDomain.setEnabled($0) }))
                Text("The phone's storage appears as a location in Finder: browse, open, copy in and out, rename and delete. Deleting there deletes on the phone right away (no Trash). The phone stays awake only while you browse.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
