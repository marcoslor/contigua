// The window "Open Current App on Mac" opens (docs/ROADMAP.md #9): the phone moved the
// app that was in the foreground on its own screen onto this window's virtual
// display. Never dockable — it stands for "whatever was in front on the
// phone", not for one app.

import AppKit
import ContiguaCore
import ContiguaWindowHost

final class HandoffWindowController: StreamWindowController {
    /// The window's subject until the phone reports the top app ("Open Current App on Mac").
    private(set) var subject: String

    /// The app the phone reports on this display (`window.title`). A later
    /// re-open (after a reconnect; the old display is gone) launches that app
    /// instead of moving whatever is in the foreground then.
    private(set) var pkg: String?

    init(stream: UInt32, host: any StreamWindowHosting) {
        subject = FrontAppRow.fallbackTitle
        super.init(stream: stream, contentSize: AppWindowController.defaultContentSize, host: host, styleKey: nil)
        window?.title = host.titled(subject)
        window?.minSize = minimumWindowSize()
    }

    /// One-click Back beside Live Text (WIN-22), and Open Page on Mac once
    /// the adopted app is a browser (WIN-84).
    override func headerActions() -> [HeaderAction] {
        isBrowserWindow ? [backAction(), pageAction()] : [backAction()]
    }

    /// The adopted package, once the phone named it.
    override var pagePackage: String? { pkg }
    /// A drop is shared with the app that was picked up, as in its own window (SHARE-17).
    override var dropTargetPackage: String? { pkg }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The handoff window shows one app once the phone names it; that app's
    /// remembered style applies.
    override var styleKey: String? { pkg.map { WindowStyleStore.key(forPackage: $0) } }

    /// And that package's Keep on Top (WIN-81); nothing before it is known.
    override var keepOnTopKey: String? { KeepOnTopStore.key(forPackage: pkg) }

    /// The bar names the adopted app once the phone reports one; before that
    /// it shows nothing — never the placeholder subject (WIN-68).
    override var barTitle: String? {
        BarTitleName.adoptedApp(pkg.flatMap { host.listedAppLabel($0) })
    }

    /// And its density override.
    override var densityPackage: String? { pkg }

    /// The cover, once this window wears it (WIN-93).
    override var openingName: String { pkg.flatMap { host.listedAppLabel($0) } ?? subject }
    override var openingIcon: NSImage? { pkg.flatMap { host.appIcon($0) } }

    override func sendOpen(take: Bool) {
        let pixels = displayPixels()
        if let pkg {
            // Reopened after a reconnect: the display is gone and the task with
            // it; put the app back rather than moving whatever is foreground now.
            session.openApp(stream: stream, pkg: pkg, activity: nil,
                            width: Int(pixels.width), height: Int(pixels.height), dpi: dpi(),
                            newInstance: false, take: take)
        } else {
            session.continueTask(stream: stream,
                                 width: Int(pixels.width), height: Int(pixels.height), dpi: dpi())
        }
    }

    override var frameKey: String { "handoff" }

    /// A new subject: the app label the phone reports (WindowManager appends the phone).
    func setSubject(_ label: String) {
        subject = label
        window?.title = host.titled(label)
    }

    /// The phone reported the app that ended up on this display: even the
    /// style follows the package's remembered choice.
    func adopt(pkg: String) {
        guard self.pkg == nil, !pkg.isEmpty, pkg != "app.contigua" else { return }
        self.pkg = pkg
        host.noteAdoptedPackage(pkg, stream: stream)
        reapplyStoredStyle()
        reapplyStoredDensity()
        reapplyStoredKeepOnTop()
        refreshBarTitle()
        refreshHeaderActions()
    }

    override func retitle() {
        window?.title = host.titled(subject)
        refreshBarTitle()
    }

    // MARK: The fresh note (SHARE-10)

    /// The words the window says when the phone had to relaunch the app
    /// instead of moving it (SHARE-10).
    static let freshNoticeText = "Opened fresh: the app couldn't be moved"

    /// The note is five seconds old news; a test shortens it.
    var freshNoticeHold: Duration = .seconds(5)
    /// The hold's clock, injected (PasteFlow's pattern): tests do not wait.
    var freshNoticeSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    private(set) var freshNoticePill: GlassPillView?
    private var freshNoticeTask: Task<Void, Never>?

    /// Whether the note is up, so Esc can tell (and a test can read it).
    var isFreshNoticeVisible: Bool { freshNoticePill?.fadeTarget == 1 }

    private var reduceMotion: Bool {
        Motion.reduce(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// The fallback launched the app fresh: a note in the window for five
    /// seconds, or until Esc (docs/PROTOCOL.md window.opened `started:"fresh"`).
    func showFreshNotice() {
        let pill = freshNoticePill ?? GlassPillView(text: Self.freshNoticeText,
                                                    showsProgress: false)
        if freshNoticePill == nil {
            freshNoticePill = pill
            videoView.addSubview(pill)
            pill.alphaValue = 0
        }
        layoutFreshNotice()
        pill.fade(to: 1, reduceMotion: reduceMotion)
        scheduleFreshNoticeHide()
    }

    /// Esc, the note's own five seconds, or the window closing: the note goes.
    func dismissFreshNotice() {
        freshNoticeTask?.cancel()
        freshNoticeTask = nil
        guard let pill = freshNoticePill else { return }
        freshNoticePill = nil
        pill.fade(to: 0, reduceMotion: reduceMotion) { [weak self, weak pill] in
            guard let pill, self?.freshNoticePill !== pill else { return }
            pill.removeFromSuperview()
        }
    }

    /// Esc over the note: it goes before it can become the phone's Back.
    /// With no note up, the window's own Open Page on Mac notice (WIN-84).
    override func handleOverlayEscape() -> Bool {
        guard isFreshNoticeVisible else { return super.handleOverlayEscape() }
        dismissFreshNotice()
        return true
    }

    private func scheduleFreshNoticeHide() {
        freshNoticeTask?.cancel()
        let hold = freshNoticeHold
        freshNoticeTask = Task { [weak self] in
            guard let self else { return }
            await self.freshNoticeSleep(hold)
            guard !Task.isCancelled else { return }
            self.dismissFreshNotice()
        }
    }

    private func layoutFreshNotice() {
        guard let freshNoticePill else { return }
        let size = freshNoticePill.fittingSize
        freshNoticePill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2, y: 24,
                                       width: size.width, height: size.height)
        freshNoticePill.autoresizingMask = [.minXMargin, .maxXMargin]
    }

    override func windowWillClose(_ notification: Notification) {
        freshNoticeTask?.cancel()
        freshNoticeTask = nil
        // The window is going: the note goes with it, no fade to wait out.
        freshNoticePill?.removeFromSuperview()
        freshNoticePill = nil
        super.windowWillClose(notification)
    }

    deinit {
        freshNoticeTask?.cancel()
    }
}
