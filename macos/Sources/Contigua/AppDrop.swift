// A file dropped on an app's icon (docs/specs/share-clipboard.md SHARE-27): the
// phone says which of the app's screens take it, the person picks one here when
// there are several, the app's window opens and the file is shared to it.
// `AppDropMachine` decides; `ConnectionController` runs its actions.

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// One of an app's own screens that take a shared file.
struct ShareWay: Identifiable, Equatable, Sendable {
    /// `package/class`, given back to the phone as it came.
    let id: String
    let label: String
}

struct AppDropMachine: Equatable {
    enum State: Equatable {
        case idle
        case asking(pkg: String)
        case choosing(pkg: String, ways: [ShareWay])
        /// The app's window is on its way; the file goes once it is open.
        case opening(pkg: String, way: String?)
    }

    enum Event: Equatable {
        case dropped(pkg: String)
        case answered([ShareWay])
        case picked(String)
        case dismissed
        case windowReady(pkg: String)
        case timedOut
        /// The session or the phone in use went away.
        case lost
    }

    enum Action: Equatable {
        case ask(pkg: String)
        case open(pkg: String)
        case share(pkg: String, way: String?)
        case wait(seconds: Double)
        case stopWaiting
        case takesNoFile(pkg: String)
        case didNotOpen(pkg: String)
        case busy
        /// The files are not needed any more.
        case discard
    }

    /// A phone that does not answer still shares: it asks in the window then.
    static let answerWait: Double = 3
    static let openWait: Double = 20

    private(set) var state = State.idle

    /// The app whose picker is up.
    var choosing: String? { if case .choosing(let pkg, _) = state { pkg } else { nil } }

    /// The app the drop is for, until its window has it.
    var pkg: String? {
        switch state {
        case .idle: nil
        case .asking(let pkg), .choosing(let pkg, _), .opening(let pkg, _): pkg
        }
    }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.idle, .dropped(let pkg)):
            state = .asking(pkg: pkg)
            return [.ask(pkg: pkg), .wait(seconds: Self.answerWait)]
        case (.asking, .dropped), (.choosing, .dropped), (.opening, .dropped):
            return [.busy]
        case (.asking(let pkg), .answered(let ways)):
            guard let first = ways.first else {
                state = .idle
                return [.stopWaiting, .takesNoFile(pkg: pkg), .discard]
            }
            if ways.count > 1 {
                state = .choosing(pkg: pkg, ways: ways)
                return [.stopWaiting]
            }
            return open(pkg, way: first.id)
        case (.asking(let pkg), .timedOut):
            return open(pkg, way: nil)
        case (.choosing(let pkg, let ways), .picked(let id)):
            guard ways.contains(where: { $0.id == id }) else { return [] }
            return open(pkg, way: id)
        case (.opening(let pkg, let way), .windowReady(let ready)):
            guard ready == pkg else { return [] }
            state = .idle
            return [.stopWaiting, .share(pkg: pkg, way: way)]
        case (.opening(let pkg, _), .timedOut):
            state = .idle
            return [.didNotOpen(pkg: pkg), .discard]
        case (.asking, .dismissed), (.choosing, .dismissed), (.opening, .dismissed),
             (.asking, .lost), (.choosing, .lost), (.opening, .lost):
            state = .idle
            return [.stopWaiting, .discard]
        case (.idle, .answered), (.idle, .picked), (.idle, .dismissed), (.idle, .windowReady), (.idle, .timedOut),
             (.idle, .lost), (.asking, .picked), (.asking, .windowReady), (.choosing, .answered),
             (.choosing, .windowReady), (.choosing, .timedOut), (.opening, .answered), (.opening, .picked):
            return []
        }
    }

    private mutating func open(_ pkg: String, way: String?) -> [Action] {
        state = .opening(pkg: pkg, way: way)
        return [.wait(seconds: Self.openWait), .open(pkg: pkg)]
    }
}

extension ConnectionController {
    /// A drop on an app's icon or line. An app bundle still installs and a link
    /// still opens, wherever in the window they land.
    func dropApp(_ drag: DropDrag, on app: AppInfo) {
        setAppDragHover(app.pkg, false)
        guard !isPreview else { return }
        let routes = DeckDropRouter.actions(drag)
        guard !routes.files.isEmpty || routes.generated else { return dropDeck(drag) }
        guard link.isOnline else { return showTransient("Connect a phone to send files to it.") }
        guard appDrop.state == .idle, !dropSender.isBusy else { return dropSender.busy() }
        if routes.files.isEmpty {
            // An image or a promised file becomes a file first.
            pendingDropApp = app
            resolveDrop(drag, target: nil, deck: true)
        } else {
            beginAppDrop(routes.files, app: app)
        }
    }

    func beginAppDrop(_ files: [URL], app: AppInfo) {
        appDropFiles = files
        appDropped(.dropped(pkg: app.pkg))
    }

    func appDropped(_ event: AppDropMachine.Event) {
        for action in appDrop.handle(event) { perform(action) }
        syncAppDropPill()
    }

    /// The picker's popover went away, by a pick or without one.
    func appDropChooserClosed() {
        if appDrop.choosing != nil { appDropped(.dismissed) }
    }

    /// The icon under a drag, or none.
    func setAppDragHover(_ pkg: String, _ hovering: Bool) {
        if hovering { deckDropPkg = pkg } else if deckDropPkg == pkg { deckDropPkg = nil }
    }

    /// The phone opened a window: a share that waits for it can go.
    func appDropWindowOpened() {
        if case .opening(let pkg, _) = appDrop.state, windows.isOpenOnThePhone(pkg) {
            appDropped(.windowReady(pkg: pkg))
        }
    }

    func shareWaysReplied(seq: Int, ways: [ShareWay]) {
        if seq == shareWaysSeq { appDropped(.answered(ways)) }
    }

    private func perform(_ action: AppDropMachine.Action) {
        switch action {
        case .ask(let pkg):
            shareWaysSeq += 1
            askShareWays(seq: shareWaysSeq, pkg: pkg)
        case .open(let pkg):
            guard let app = apps.first(where: { $0.pkg == pkg }) else { return }
            openApp(app)
            // Already open: no `window.opened` will follow.
            Task { @MainActor [weak self] in self?.appDropWindowOpened() }
        case .share(let pkg, let way):
            let files = appDropFiles
            appDropFiles = []
            shareAppDrop(files, target: pkg, way: way)
        case .wait(let seconds):
            appDropWait?.cancel()
            appDropWait = Task { @MainActor [weak self] in
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                self?.appDropped(.timedOut)
            }
        case .stopWaiting:
            appDropWait?.cancel()
        case .takesNoFile(let pkg):
            showTransient("\(label(of: pkg)) can't take this file.")
        case .didNotOpen(let pkg):
            showTransient("\(label(of: pkg)) didn't open. Nothing was sent.")
        case .busy:
            dropSender.busy()
        case .discard:
            appDropFiles = []
            discardResolvedDrop()
        }
    }

    private func label(of pkg: String) -> String { apps.first { $0.pkg == pkg }?.displayLabel ?? "The app" }

    private func syncAppDropPill() {
        switch appDrop.state {
        case .idle, .choosing: stageAppDrop(nil)
        case .asking(let pkg), .opening(let pkg, _): stageAppDrop("Opening \(label(of: pkg))…")
        }
    }
}

/// An app as a thing to hold: a click opens it, a drag takes it out as a Mac
/// app (DECK-41), and a file dropped on it is shared with it (SHARE-27), the
/// picker opening from it.
struct AppHandle: ViewModifier {
    @Environment(ConnectionController.self) private var controller
    let app: AppInfo
    let help: String
    @Binding var hovering: Bool
    @Binding var pressed: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                DragSource(help: help,
                           onClick: { controller.openApp(app) },
                           onPress: { pressed = $0 },
                           onHover: { over in
                               hovering = over
                               if over { controller.prepareAppDrag(app) }
                           },
                           drag: { controller.appDrag(app) },
                           onDrop: { controller.dropApp($0, on: app) },
                           onDropHover: { controller.setAppDragHover(app.pkg, $0) })
                    .accessibilityHidden(true)
            }
            .popover(isPresented: chooses, arrowEdge: .top) {
                if case .choosing(_, let ways) = controller.appDrop.state {
                    ShareWayPicker(app: app, ways: ways, look: controller.link.look) {
                        controller.appDropped(.picked($0))
                    }
                }
            }
    }

    private var chooses: Binding<Bool> {
        Binding {
            controller.appDrop.choosing == app.pkg
        } set: { shown in
            if !shown { controller.appDropChooserClosed() }
        }
    }
}

/// The app's own share screens, by their own names.
struct ShareWayPicker: View {
    let app: AppInfo
    let ways: [ShareWay]
    let look: CoLook
    let pick: (String) -> Void

    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Share with \(app.displayLabel)")
                .font(.system(size: 12, weight: .semibold))
                .opacity(0.85)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(ways.enumerated()), id: \.element.id) { index, way in
                Button { pick(way.id) } label: {
                    HStack {
                        Text(way.label).font(.system(size: 14.5, weight: .bold)).lineLimit(1)
                        Spacer(minLength: 12)
                        if index == selected {
                            Image(systemName: "return").font(.system(size: 12, weight: .bold)).accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .contentShape(.rect)
                }
                .buttonStyle(AppLineStyle(look: look, selected: index == selected))
                .onHover { if $0 { selected = index } }
                .accessibilityAddTraits(index == selected ? .isSelected : AccessibilityTraits())
            }
        }
        .padding(12)
        .frame(minWidth: 220, maxWidth: 320)
        .foregroundStyle(look.inkColor)
        .environment(\.coLook, look)
        .environment(\.colorScheme, look.scheme)
        // It stands on the window's own colour: the ink's edge sets it apart.
        .background { RoundedRectangle(cornerRadius: 13).strokeBorder(look.inkColor, lineWidth: 2).padding(3) }
        .presentationBackground(look.groundColor)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
            pick(ways[selected].id)
            return .handled
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        selected = min(max(selected + step, 0), ways.count - 1)
        return .handled
    }
}
