// An app's icon dragged out of the window (DECK-41): what leaves is the app's
// own Mac app, the one "Add to Applications" makes. On the Dock it becomes a
// Dock icon, on the desktop or in a folder a shortcut.

import AppKit
import ContiguaCore

extension DragOut {
    /// An app's Mac app under the pointer. One `made` for this drag that
    /// nothing took goes again: a drag that was let go leaves nothing behind.
    static func app(_ file: URL, image: NSImage, made: Bool, undo: @escaping () -> Void) -> DragOut {
        DragOut(item: file as NSURL, image: image, operations: [.link, .generic]) { operation in
            if made, operation.isEmpty { undo() }
        }
    }
}

extension ConnectionController {
    /// The pointer rests on an app: ask for the icon its Mac app is drawn with,
    /// so it is here when a drag starts.
    func prepareAppDrag(_ app: AppInfo) {
        guard canAddToApplications, let id = link.phone?.id, !hasMacApp(app, deviceId: id) else { return }
        askForDockIcon(app.pkg)
    }

    /// The app as a file, made now when there is none.
    func appDrag(_ app: AppInfo) -> DragOut? {
        guard canAddToApplications, let id = link.phone?.id else { return nil }
        let had = hasMacApp(app, deviceId: id)
        guard let file = macApp(app) else { return nil }
        let image = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { [icon = deckIcons[app.pkg]] rect in
            (icon ?? NSWorkspace.shared.icon(forFile: file.path)).draw(in: rect)
            return true
        }
        return .app(file, image: image, made: !had) { [weak self] in self?.removeFromApplications(app) }
    }
}
