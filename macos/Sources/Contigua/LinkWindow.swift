// A link stream: the phone picks the app (`link.open`) and the window follows.

import AppKit
import ContiguaCore
import ContiguaWindowHost

/// A window opened for a link: the phone picks the app (`link.open`), and the
/// title follows whichever app ends up on top of its display.
final class LinkWindowController: StreamWindowController {
    let url: String
    /// What the title names: the host, later the app the phone reported.
    private(set) var subject: String

    /// The package the phone displays for the link, once its `window.title`
    /// names it: the window's Dock identity stands for that app
    /// (docs/design/dock.md §Lifecycle). Even the style follows then.
    private(set) var pkg: String?

    /// The link wears the style the package remembers, once it is known.
    override var styleKey: String? { pkg.map { WindowStyleStore.key(forPackage: $0) } }

    /// And that package's Keep on Top (WIN-81); nothing before it is known.
    override var keepOnTopKey: String? { KeepOnTopStore.key(forPackage: pkg) }

    /// The bar names the app once the phone has reported its package; before
    /// that it shows nothing — never the host or the URL (WIN-68).
    override var barTitle: String? {
        BarTitleName.adoptedApp(pkg.flatMap { host.listedAppLabel($0) })
    }

    /// And its density override, under the same package key.
    override var densityPackage: String? { pkg }

    init(stream: UInt32, url: String, host: any StreamWindowHosting) {
        self.url = url
        subject = Self.title(for: url)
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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The host for web links ("example.com"), the whole link otherwise ("tel:+351…").
    static func title(for url: String) -> String {
        URLComponents(string: url)?.host.flatMap { $0.isEmpty ? nil : $0 } ?? url
    }

    /// The cover, once this window wears it (WIN-93): the app the phone named,
    /// else the link's own subject.
    override var openingName: String { pkg.flatMap { host.listedAppLabel($0) } ?? subject }
    override var openingIcon: NSImage? { pkg.flatMap { host.appIcon($0) } }

    /// The link; after its app went to another Mac, that app (WIN-93).
    override func sendOpen(take: Bool) {
        let pixels = displayPixels()
        if lostItsApp, let pkg {
            session.openApp(stream: stream, pkg: pkg, activity: nil,
                            width: Int(pixels.width), height: Int(pixels.height), dpi: dpi(),
                            newInstance: false, take: take)
            return
        }
        session.openLink(stream: stream, url: url,
                         width: Int(pixels.width), height: Int(pixels.height), dpi: dpi(), take: take)
    }

    override var frameKey: String { "link" }

    /// A new subject (the host, or the app title the phone reports).
    func setSubject(_ label: String) {
        subject = label
        window?.title = host.titled(label)
    }

    /// The phone reported the app that displays the link.
    func adopt(pkg: String) {
        guard self.pkg == nil, !pkg.isEmpty else { return }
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
}
