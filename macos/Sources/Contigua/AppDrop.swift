// A file dropped on an app's icon (docs/specs/share-clipboard.md SHARE-27): the
// phone says which of the app's screens and chats take it, the person picks one
// here when there are several, the app's window opens and the file is shared to it.
// `AppDropMachine` decides; `ConnectionController` runs its actions.

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// What a drop in the window is for: an app, or the person of a row (SHARE-33).
struct AppDropGoal {
    struct Person: Equatable {
        /// The row it was dropped on.
        let row: String
        let name: String
        let chat: String
    }

    let app: AppInfo
    var person: Person?

    /// Who gets it, by name.
    var name: String { person?.name ?? app.displayLabel }
}

struct AppDropMachine: Equatable {
    enum State: Equatable {
        case idle
        /// `chat` is the person's it was dropped on.
        case asking(pkg: String, chat: String? = nil)
        case choosing(pkg: String, offer: ShareOffer)
        /// The app's window is on its way; the file goes once it is open.
        case opening(pkg: String, pick: SharePick)
    }

    enum Event: Equatable {
        case dropped(pkg: String, chat: String? = nil)
        /// The app and the place in it are already picked: the Mac's share sheet (SHARE-32).
        case chosen(pkg: String, pick: SharePick)
        case answered(ShareOffer)
        case picked(SharePick)
        case dismissed
        case windowReady(pkg: String)
        case timedOut
        /// The session or the phone in use went away.
        case lost
    }

    enum Action: Equatable {
        case ask(pkg: String)
        case open(pkg: String)
        case share(pkg: String, pick: SharePick)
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
        case .asking(let pkg, _), .choosing(let pkg, _), .opening(let pkg, _): pkg
        }
    }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.idle, .dropped(let pkg, let chat)):
            state = .asking(pkg: pkg, chat: chat)
            return [.ask(pkg: pkg), .wait(seconds: Self.answerWait)]
        case (.idle, .chosen(let pkg, let pick)):
            return open(pkg, pick)
        case (.asking, .dropped), (.choosing, .dropped), (.opening, .dropped),
             (.asking, .chosen), (.choosing, .chosen), (.opening, .chosen):
            return [.busy]
        case (.asking(let pkg, let chat), .answered(let offer)):
            guard !offer.isEmpty else {
                state = .idle
                return [.stopWaiting, .takesNoFile(pkg: pkg), .discard]
            }
            if let known = offer.chats.first(where: { $0.id == chat }) {
                return open(pkg, SharePick(way: known.way, chat: known.id))
            }
            // Not that chat, for this file: the person picks, here or in the app.
            if let only = offer.only { return open(pkg, only) }
            state = .choosing(pkg: pkg, offer: offer)
            return [.stopWaiting]
        case (.asking(let pkg, _), .timedOut):
            return open(pkg, SharePick())
        case (.choosing(let pkg, let offer), .picked(let pick)):
            guard offer.has(pick) else { return [] }
            return open(pkg, pick)
        case (.opening(let pkg, let pick), .windowReady(let ready)):
            guard ready == pkg else { return [] }
            state = .idle
            return [.stopWaiting, .share(pkg: pkg, pick: pick)]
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

    private mutating func open(_ pkg: String, _ pick: SharePick) -> [Action] {
        state = .opening(pkg: pkg, pick: pick)
        return [.wait(seconds: Self.openWait), .open(pkg: pkg)]
    }
}

extension ConnectionController {
    /// Whether a file from the Mac is over the window: the page steps back for it.
    var deckFileDragging: Bool {
        (deckDragHovering || deckDropPkg != nil || deckDropRow != nil) && !deckPhotoDragging && link.isOnline
    }

    /// Whether anything that an app or a person can take is under way.
    var deckDragging: Bool { deckFileDragging || deckPhotoDragging }

    /// The person of a row, while a drop can go to them (SHARE-33).
    func person(of row: WaitingRowItem) -> AppDropGoal? {
        guard link.isOnline, asksForChats, let chat = row.chat, row.item.phoneId == activePhone?.id,
              let app = apps.first(where: { $0.pkg == row.item.pkg }) else { return nil }
        return AppDropGoal(app: app, person: .init(row: row.id, name: row.title, chat: chat))
    }

    /// The row under a drag, or none.
    func setPersonDragHover(_ row: String, _ hovering: Bool) {
        if hovering { deckDropRow = row } else if deckDropRow == row { deckDropRow = nil }
    }

    /// Who a drag is over, by name, for the pill.
    var deckDropName: String? {
        if let row = deckDropRow, case .rows(let board) = waitingContent {
            return (board.first + board.more).first { $0.id == row }?.title
        }
        return apps.first { $0.pkg == deckDropPkg }?.displayLabel
    }

    /// A drop on an app's icon or line, or on a person's row. An app bundle still
    /// installs and a link still opens, wherever in the window they land.
    func dropApp(_ drag: DropDrag, on goal: AppDropGoal) {
        setAppDragHover(goal.app.pkg, false)
        if let row = goal.person?.row { setPersonDragHover(row, false) }
        guard !isPreview else { return }
        let routes = DeckDropRouter.actions(drag)
        guard !routes.files.isEmpty || routes.generated else { return dropDeck(drag) }
        guard link.isOnline else { return showTransient("Connect a phone to send files to it.") }
        guard appDrop.state == .idle, !dropSender.isBusy else { return dropSender.busy() }
        if routes.files.isEmpty {
            // An image or a promised file becomes a file first.
            pendingDropApp = goal
            resolveDrop(drag, target: nil, deck: true)
        } else {
            beginAppDrop(routes.files, goal: goal)
        }
    }

    func beginAppDrop(_ files: [URL], goal: AppDropGoal) {
        appDropFiles = files
        appDropGoal = goal
        appDropped(.dropped(pkg: goal.app.pkg, chat: goal.person?.chat))
    }

    func appDropped(_ event: AppDropMachine.Event) {
        for action in appDrop.handle(event) { perform(action) }
        if appDrop.choosing == nil { forgetChatPictures() }
        if appDrop.state == .idle { appDropGoal = nil }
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

    func shareWaysReplied(seq: Int, offer: ShareOffer) {
        guard shareSheet?.waysReplied(seq: seq, offer: offer) != true, seq == shareWaysSeq else { return }
        // The switch may have gone off since the question.
        appDropped(.answered(asksForChats ? offer : ShareOffer(ways: offer.ways)))
    }

    private func perform(_ action: AppDropMachine.Action) {
        switch action {
        case .ask(let pkg):
            shareWaysSeq = nextShareWays()
            askShareWays(seq: shareWaysSeq, pkg: pkg, files: appDropFiles)
        case .open(let pkg):
            guard let app = apps.first(where: { $0.pkg == pkg }) else { return }
            openApp(app)
            // Already open: no `window.opened` will follow.
            Task { @MainActor [weak self] in self?.appDropWindowOpened() }
        case .share(let pkg, let pick):
            if let photo = appDropPhoto {
                appDropPhoto = nil
                return newPhotos.send(photo, to: pkg, pick: pick) { [weak self] in self?.settleSheet($0) }
            }
            let files = appDropFiles
            appDropFiles = []
            // A drop into a window may have begun while this one opened.
            let free = link.isOnline && !dropSender.isBusy
            shareAppDrop(files, target: pkg, pick: pick)
            settleSheet(free ? nil : .notOpened)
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
            appDropPhoto = nil
            discardResolvedDrop()
            settleSheet(.notOpened)
        }
    }

    private func label(of pkg: String) -> String { apps.first { $0.pkg == pkg }?.displayLabel ?? "The app" }

    private func syncAppDropPill() {
        switch appDrop.state {
        case .idle, .choosing: stageAppDrop(nil)
        case .asking(let pkg, _), .opening(let pkg, _): stageAppDrop("Opening \(label(of: pkg))…")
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
                           onDrop: { controller.dropApp($0, on: AppDropGoal(app: app)) },
                           onDropHover: { controller.setAppDragHover(app.pkg, $0) })
                    .accessibilityHidden(true)
            }
            .modifier(SharePickerPopover(app: app))
    }
}

/// The picker, at the app or the row the drop landed on.
struct SharePickerPopover: ViewModifier {
    @Environment(ConnectionController.self) private var controller
    let app: AppInfo?
    var row: String?

    func body(content: Content) -> some View {
        content.popover(isPresented: chooses, arrowEdge: row == nil ? .top : .bottom) {
            if let app, case .choosing(_, let offer) = controller.appDrop.state {
                SharePicker(app: app, offer: offer, look: controller.link.look) {
                    controller.appDropped(.picked($0))
                }
                .environment(controller)
            }
        }
    }

    private var chooses: Binding<Bool> {
        Binding {
            app != nil && controller.appDrop.choosing == app?.pkg && controller.appDropGoal?.person?.row == row
        } set: { shown in
            if !shown { controller.appDropChooserClosed() }
        }
    }
}

/// A person's row while something is dragged (SHARE-33): its own dotted area,
/// which gives the drop to their chat. A row that is nobody's steps back.
struct PersonDrop: ViewModifier {
    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let row: WaitingRowItem
    let look: CoLook

    func body(content: Content) -> some View {
        // Read first, whoever the row is: a drag looks again at the switch.
        let dragged = controller.deckDragging
        let goal = controller.person(of: row)
        let dragging = goal != nil && dragged
        // Marked until the app's window has the file, as an app's icon is.
        let taking = controller.deckDropRow == row.id || controller.deckDropTakerRow == row.id
        content
            .compositingGroup()
            .opacity(goal == nil && controller.deckFileDragging ? DeckMotion.steppedBack : 1)
            .background {
                ZStack {
                    if dragging || taking {
                        DropArea(look: look, taking: taking, corner: 18)
                            .padding(.vertical, 1)
                            .transition(Motion.reduce(system: systemReduceMotion) ? .opacity : .opacity.combined(with: .scale(scale: 1.03)))
                    }
                    if let goal {
                        DeckDropCatcher(onDrop: { controller.dropApp($0, on: goal) },
                                        onHoverChanged: { controller.setPersonDragHover(row.id, $0) }, takesOwn: true)
                    }
                }
                .padding(.horizontal, -8)
            }
            .modifier(SharePickerPopover(app: goal?.app, row: row.id))
            .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: dragged)
            // The phone can take the row away under its picker.
            .onDisappear {
                controller.setPersonDragHover(row.id, false)
                if controller.appDropGoal?.person?.row == row.id { controller.appDropChooserClosed() }
            }
    }
}

extension View {
    /// What takes no file is quiet while one is over the window.
    func stepsBack(_ back: Bool) -> some View { modifier(StepsBack(back: back)) }
}

private struct StepsBack: ViewModifier {
    let back: Bool

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func body(content: Content) -> some View {
        // As one picture: parts that overlap must not show through each other.
        content.compositingGroup().opacity(back ? DeckMotion.steppedBack : 1)
            .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: back)
    }
}
