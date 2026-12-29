// Files dropped on an icon outside our windows (SHARE-34/35): Contigua's in the
// Dock and in the menu bar, and a phone app's in the Dock. They open the share
// sheet's own picker in a panel that comes out of the icon.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// What was dropped, and on what.
struct IconDrop {
    /// A phone app's own icon.
    struct App: Equatable {
        let deviceId: String
        let pkg: String
        let label: String
    }

    let names: [String]
    /// The files, open; a folder as its zip. Blocks: never on the main thread.
    let open: @Sendable () throws -> [FileHandle]
    var app: App?
    /// A picture the phone has: there is nothing to send it (SHARE-37).
    var photo: NewPhoto?
    var picture: NSImage?

    /// Why it can go nowhere, before the phone is asked.
    let refusal: ShareSheetFailure?

    /// On our own icon: files this app may read.
    init(files: [URL]) {
        names = files.map(ShareSheetFile.name(of:))
        open = { try files.map(ShareSheetFile.open) }
        refusal = files.count > ShareSheetWire.maxFiles ? .tooMany : nil
    }

    /// Not dropped at all: a new photo, from its menu.
    init(photo: NewPhoto, picture: NSImage?) {
        names = [photo.fileName]
        open = { [] }
        self.photo = photo
        self.picture = picture
        refusal = photo.size > DropLimits.current ? .tooBig : nil
    }

    /// On an app's icon: its Dock app opened them.
    init(names: [String], files: [FileHandle], app: App) {
        self.names = names
        self.app = app
        open = { files }
        refusal = names.count > ShareSheetWire.maxFiles ? .tooMany : names.isEmpty || files.count != names.count ? .unreadable : nil
    }
}

/// Where the panel stands, and where it comes from.
struct IconDropPlace: Equatable {
    static let margin: CGFloat = 8
    static let travel: CGFloat = 10

    let origin: CGPoint
    /// It starts this much nearer the icon.
    let from: CGPoint

    /// At the drop, as near as the screen lets it: over a Dock at the bottom,
    /// beside one at a side, under the menu bar.
    init(size: CGSize, point: CGPoint, visible: CGRect) {
        let room = visible.insetBy(dx: Self.margin, dy: Self.margin)
        origin = CGPoint(x: max(min(point.x - size.width / 2, room.maxX - size.width), room.minX),
                         y: max(min(point.y - size.height / 2, room.maxY - size.height), room.minY))
        let frame = CGRect(origin: origin, size: size)
        let dx: CGFloat = point.x < frame.minX ? -Self.travel : point.x > frame.maxX ? Self.travel : 0
        let dy: CGFloat = point.y < frame.minY ? -Self.travel : point.y > frame.maxY ? Self.travel : 0
        from = CGPoint(x: origin.x + dx, y: origin.y + dy)
    }
}

/// One panel at a time. A click outside or Esc puts it away, until the files are
/// on their way; then it goes by itself.
@MainActor
final class IconDropPanel: NSObject, NSWindowDelegate {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private weak var host: ShareSheetHost?
    private var drop: IconDrop?
    private var model: ShareSheetModel?
    private var panel: Panel?
    private var monitors: [Any] = []
    private var shown = ContinuousClock.now

    init(host: ShareSheetHost) { self.host = host }

    var isSending: Bool { model?.machine.isSending ?? false }

    func show(_ drop: IconDrop, files: [URL] = [], at point: CGPoint) {
        close(animated: false)
        let model = drop.photo.map { ShareSheetModel(onPhone: $0.fileName, picture: drop.picture) }
            ?? drop.app.map { ShareSheetModel(names: drop.names, app: $0.label) } ?? ShareSheetModel(files: files)
        self.drop = drop
        self.model = model
        model.cancel = { [weak self] in self?.close() }
        model.perform = { [weak self] in self?.perform($0) }
        model.askPicture = { [weak self] id in
            guard let reply = await self?.host?.picture(id), let picture = reply.picture else { return nil }
            return ShareSheetModel.Picture(image: NSImage(data: picture), badge: reply.badge.flatMap(NSImage.init(data:)))
        }
        present(ShareSheetView(model: model), size: drop.app == nil ? ShareSheetView.size : ShareSheetView.sizeForOneApp, at: point)
        model.handle(.started)
    }

    private func perform(_ action: ShareSheetMachine.Action) {
        guard let drop, let model, let host else { return }
        switch action {
        case .ask:
            if let refusal = drop.refusal { return model.handle(.refused(refusal)) }
            Task {
                let reply = await host.targets(drop.names, app: drop.app)
                if let targets = reply.targets { model.handle(.listed(targets)) } else { model.handle(.refused(reply.failure ?? .offline)) }
            }
        case .send(let target):
            Task {
                if let photo = drop.photo {
                    let failure = await host.send(photo, to: target)
                    return model.handle(failure.map { .refused($0) } ?? .taken)
                }
                let open = drop.open
                guard let files = await Task.detached(operation: { try? open() }).value else { return model.handle(.refused(.unreadable)) }
                if let failure = await host.send(ShareSheetRequest(op: .send, names: drop.names, target: target.id), files) {
                    model.handle(.refused(failure))
                } else {
                    model.handle(.taken)
                }
            }
        case .finish:
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                // Another drop may have its own panel by now.
                if self?.model === model { self?.close() }
            }
        }
    }

    // MARK: The window

    private var reduceMotion: Bool { Motion.reduce(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }

    private func present(_ view: some View, size: CGSize, at point: CGPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let place = IconDropPlace(size: size, point: point, visible: screen?.visibleFrame ?? CGRect(origin: .zero, size: size))
        let panel = Panel(contentRect: CGRect(origin: reduceMotion ? place.origin : place.from, size: size),
                          styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Share with your phone"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isMovable = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let ground = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        ground.material = .popover
        ground.state = .active
        let content = NSHostingView(rootView: view.ignoresSafeArea())
        content.frame = ground.bounds
        content.autoresizingMask = [.width, .height]
        ground.addSubview(content)
        panel.contentView = ground
        panel.setFrame(CGRect(origin: panel.frame.origin, size: size), display: false)
        panel.delegate = self
        panel.alphaValue = reduceMotion ? 1 : 0
        self.panel = panel
        shown = .now
        panel.orderFrontRegardless()
        panel.makeKey()
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(CGRect(origin: place.origin, size: size), display: true)
            }
        }
        watchClicks()
    }

    /// The drop also brings our windows forward, and one of them takes the keys.
    func windowDidResignKey(_ notification: Notification) {
        guard NSApp.isActive, ContinuousClock.now - shown < .seconds(1), !isSending else { return }
        Task { [weak self] in self?.panel?.makeKey() }
    }

    private func watchClicks() {
        let down: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: down, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }) { monitors.append(elsewhere) }
        if let ours = NSEvent.addLocalMonitorForEvents(matching: down, handler: { [weak self] event in
            MainActor.assumeIsolated { if event.window !== self?.panel { self?.clickedOutside() } }
            return event
        }) { monitors.append(ours) }
    }

    private func clickedOutside() {
        if !isSending { close() }
    }

    func close(animated: Bool = true) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        drop = nil
        model = nil
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        guard animated, !reduceMotion else { return panel.orderOut(nil) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
    }
}

/// The menu bar icon as a place to drop files: lit while they are over it. Its
/// window hands a drag to its delegate, so nothing lies over the button.
@MainActor
final class MenuBarIconDrop: NSObject, NSWindowDelegate, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let dropped: ([URL]) -> Void

    init(dropped: @escaping ([URL]) -> Void) { self.dropped = dropped }

    func watch(_ button: NSStatusBarButton) {
        self.button = button
        button.window?.registerForDraggedTypes([.fileURL])
        button.window?.delegate = self
    }

    /// Files alone, and never a photo of our own window: that one is on the phone.
    private func files(_ sender: any NSDraggingInfo) -> [URL] {
        guard !(sender.draggingSource is DropDragSource), DropDragReader.takes(sender) else { return [] }
        return DropDragReader.read(sender)?.files ?? []
    }

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let takes = !files(sender).isEmpty
        button?.highlight(takes)
        return takes ? .copy : []
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) { button?.highlight(false) }

    func draggingEnded(_ sender: any NSDraggingInfo) { button?.highlight(false) }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let files = files(sender)
        guard !files.isEmpty else { return false }
        dropped(files)
        return true
    }
}

extension ConnectionController {
    /// Files on Contigua's own icon. An app bundle installs and a link opens, as in the window.
    func droppedOnIcon(_ files: [URL], at point: CGPoint) {
        guard !isPreview else { return }
        let routes = DeckDropRouter.actions(DropDrag(files: files))
        if let app = routes.install { installApk(app) }
        for link in routes.links { openLink(OpenLinkRequest(url: link.absoluteString)) }
        guard !routes.files.isEmpty else { return }
        // The drop can be what started the app: the sheet's end is not up yet.
        guard let shareSheet else { return iconDropsWaiting = (routes.files, point) }
        shareSheet.dropped(routes.files, at: point)
    }

    func shareSheetStarted(_ sheet: ShareSheetHost) {
        shareSheet = sheet
        guard let (files, point) = iconDropsWaiting else { return }
        iconDropsWaiting = nil
        sheet.dropped(files, at: point)
    }
}
