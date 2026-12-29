// The picker in the Mac's own share sheet (SHARE-30) and of a drop on an icon
// (SHARE-34/35): the phone's chats, then its apps. It uses the system's materials,
// because it stands in Finder's window or alone on the desktop, not in a window
// of ours. Built into the app and into the extension.

import AppKit
#if canImport(ContiguaCore)
    import ContiguaCore
#endif
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ShareSheetModel {
    struct Picture {
        var image: NSImage?
        var badge: NSImage?
    }

    private(set) var machine: ShareSheetMachine
    private(set) var pictures: [String: Picture] = [:]
    var query = ""
    /// The files as they are named here, and their picture.
    let names: [String]
    let icon: NSImage
    let zips: Bool
    /// Where they go: "your phone", or the app whose icon they were dropped on.
    let place: String
    /// A picture the phone has already, and sends itself (SHARE-37).
    let onPhone: Bool

    @ObservationIgnored var perform: (ShareSheetMachine.Action) -> Void = { _ in }
    @ObservationIgnored var askPicture: (String) async -> Picture? = { _ in nil }
    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored private var asked: Set<String> = []

    init(files: [URL]) {
        machine = ShareSheetMachine()
        names = files.map(\.lastPathComponent)
        icon = NSWorkspace.shared.icon(forFile: files.first?.path ?? "/")
        zips = files.contains(where: ShareSheetFile.isFolder)
        place = "your phone"
        onPhone = false
    }

    init(onPhone name: String, picture: NSImage?) {
        machine = ShareSheetMachine()
        names = [name]
        icon = picture ?? NSWorkspace.shared.icon(for: .image)
        zips = false
        place = "your phone"
        onPhone = true
    }

    /// Files that came open from an app's Dock icon, a folder already as its zip.
    init(names: [String], app: String) {
        machine = ShareSheetMachine(forOneApp: true)
        self.names = names
        let ending = names.first.map { ($0 as NSString).pathExtension } ?? ""
        icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ending) ?? .data)
        zips = false
        place = app
        onPhone = false
    }

    func handle(_ event: ShareSheetMachine.Event) {
        for action in machine.handle(event) { perform(action) }
    }

    /// Once per target, when its tile is seen.
    func loadPicture(_ id: String) async {
        guard asked.insert(id).inserted, let picture = await askPicture(id) else { return }
        pictures[id] = picture
    }
}

struct ShareSheetView: View {
    static let size = CGSize(width: 400, height: 484)
    /// One app's chats and its own row, without the empty half under them.
    static let sizeForOneApp = CGSize(width: 400, height: 300)

    private static let margin: CGFloat = 12
    /// As tight as the Mac's own share sheet: a row is only as tall as its names.
    private static let columns = 5
    private static let tileWidth: CGFloat = 72

    @Bindable var model: ShareSheetModel
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    var body: some View {
        VStack(spacing: 8) {
            header
            ZStack {
                switch model.machine.state {
                case .asking:
                    status {
                        ProgressView().controlSize(.small)
                        Text("Asking your phone…").foregroundStyle(.secondary)
                    }
                case .choosing(let targets):
                    browser(targets.matching(model.query), none: targets.isEmpty).transition(.opacity)
                case .sending(let target):
                    outcome(target, "Opening \(target.app)…", done: false)
                case .opened(let target):
                    outcome(target, "In \(target.app)", done: true)
                case .failed(let why):
                    status {
                        Image(systemName: "iphone.slash").font(.largeTitle).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(why.text).multilineTextAlignment(.center)
                        if why.canRetry { Button("Try Again") { model.handle(.retried) }.buttonStyle(PillStyle()) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(Self.margin)
        .frame(width: size.width, height: size.height)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: model.machine)
    }

    private var size: CGSize { model.machine.forOneApp ? Self.sizeForOneApp : Self.size }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: model.icon).resizable().scaledToFill().frame(width: 32, height: 32)
                .clipShape(.rect(cornerRadius: model.onPhone ? 8 : 0)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.names.count == 1 ? model.names[0] : "\(model.names.count) files")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text(model.onPhone ? "from \(model.place)" : model.zips ? "to \(model.place), as a zip" : "to \(model.place)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { model.cancel() }.buttonStyle(PillStyle()).keyboardShortcut(.cancelAction)
        }
    }

    private func browser(_ shown: [ShareSheetTarget], none: Bool) -> some View {
        let people = shown.filter(\.person)
        let apps = shown.filter { !$0.person }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !people.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        title("People").padding(.horizontal, Self.margin).softens(at: .top)
                        ScrollView(.horizontal) { LazyHStack(alignment: .top, spacing: 4) { ForEach(people) { tile($0) } } }
                            .scrollIndicators(.never)
                            .contentMargins(.horizontal, Self.margin, for: .scrollContent)
                            .softens(at: .top, within: SoftEdge.tileSpan)
                    }
                }
                if !apps.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        title("Apps").softens(at: .top)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: Self.columns), spacing: 4) {
                            ForEach(apps) { tile($0).softens(at: .top, within: SoftEdge.tileSpan) }
                        }
                    }
                    .padding(.horizontal, Self.margin)
                }
                if shown.isEmpty {
                    Text(none ? (model.machine.forOneApp ? "\(model.place) can't take this." : "No app on your phone takes this.") : "Nothing called “\(model.query)”.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 48)
                }
            }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.bottom, Self.margin, for: .scrollContent)
        .softEdges()
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $model.query).textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let first = shown.first { model.handle(.picked(id: first.id)) } }
            }
            .padding(.horizontal, 10).padding(.vertical, 6).background(.quaternary, in: .capsule)
            .padding(.horizontal, Self.margin).padding(.bottom, 8)
        }
        .padding(.horizontal, -Self.margin).padding(.bottom, -Self.margin)
        .onAppear { searching = true }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }

    private func tile(_ target: ShareSheetTarget) -> some View {
        Button { model.handle(.picked(id: target.id)) } label: {
            VStack(spacing: 4) {
                picture(target, 48).matchedGeometryEffect(id: target.id, in: space)
                Text(target.label).font(.caption).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: Self.tileWidth).padding(.vertical, 6).contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(TileStyle())
        .help(target.label == target.app ? target.label : "\(target.label), \(target.app)")
        .accessibilityLabel(target.label == target.app ? target.label : "\(target.label), \(target.app)")
        .task { await model.loadPicture(target.id) }
    }

    /// The picture, or the first letter until there is one.
    private func picture(_ target: ShareSheetTarget, _ size: CGFloat) -> some View {
        let found = model.pictures[target.id]
        return ZStack {
            if let image = found?.image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill().transition(.opacity)
            } else {
                Text(target.label.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.secondary).frame(width: size, height: size).background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: target.person ? size / 2 : size * 0.24))
        .overlay(alignment: .bottomTrailing) {
            if let badge = found?.badge {
                Image(nsImage: badge).resizable().interpolation(.high).frame(width: size * 0.4, height: size * 0.4)
                    .clipShape(.rect(cornerRadius: size * 0.1)).offset(x: 4, y: 4)
            }
        }
        .animation(.easeOut(duration: 0.15), value: found?.image == nil)
        .accessibilityHidden(true)
    }

    private func outcome(_ target: ShareSheetTarget, _ line: String, done: Bool) -> some View {
        status {
            picture(target, 80).matchedGeometryEffect(id: target.id, in: space)
            HStack(spacing: 8) {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : AnyTransition(.symbolEffect(.drawOn)))
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(line).contentTransition(.opacity)
            }
        }
    }

    private func status(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12) { content() }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Drawn like the search field: the system's glass button all but vanishes on
/// this material while the window has no keys.
private struct PillStyle: ButtonStyle {
    @State private var over = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.quaternary, in: .capsule)
            .background(.quaternary.opacity(configuration.isPressed ? 1 : over ? 0.6 : 0), in: .capsule)
            .contentShape(.capsule)
            .onHover { over = $0 }
            .animation(.smooth(duration: 0.15), value: over)
    }
}

private struct TileStyle: ButtonStyle {
    @State private var over = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.quaternary.opacity(configuration.isPressed ? 1 : over ? 0.6 : 0), in: .rect(cornerRadius: 12))
            .onHover { over = $0 }
            .animation(.smooth(duration: 0.15), value: over)
    }
}
