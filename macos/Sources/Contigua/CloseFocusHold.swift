// WIN-88's platform side: the hold on AppKit's key promotion while a key
// window that yields is closing, the watch on the other Mac apps, and the
// yield of activation back to the one used before. The rule and the machine
// are ContiguaCore's (CloseFocus.swift); `StreamWindow.close()` feeds them.

import AppKit
import ContiguaCore

/// While true, no stream window may become key or main (`StreamWindow`), and
/// background mode's emulated key window is handed to no other window. Set
/// and cleared only by the close-focus machine's actions, around one close.
@MainActor
enum CloseFocusHold {
    static var isHolding = false
}

extension WindowManager {
    /// Follows which other Mac app is active and which quit, so an app's last
    /// window can give activation back to the app used before. `yields`
    /// installs the platform's yield; background mode passes false: there the
    /// person's own app is already front, and the e2e run never activates or
    /// deactivates anything. Called once at launch.
    @MainActor
    func watchExternalApps(yields: Bool) {
        let workspace = NSWorkspace.shared
        let own = ProcessInfo.processInfo.processIdentifier
        if let front = workspace.frontmostApplication, front.processIdentifier != own {
            noteExternalApp(activated: front.processIdentifier)
        }
        let center = workspace.notificationCenter
        _ = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            guard pid != own else { return }
            MainActor.assumeIsolated { self?.noteExternalApp(activated: pid) }
        }
        _ = center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.noteExternalApp(terminated: pid) }
        }
        guard yields else { return }
        yieldActivation = { pid in
            MainActor.assumeIsolated { WindowManager.yieldPlatformActivation(to: pid) }
        }
    }

    /// Cooperative activation (macOS 14+): Contigua yields to the app used
    /// before and asks it to activate, bringing only its own front window.
    /// With none known (or it quit), Contigua steps back and the system picks;
    /// no other Contigua window is raised either way.
    @MainActor
    private static func yieldPlatformActivation(to pid: Int32?) {
        if let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            NSApp.yieldActivation(to: app)
            _ = app.activate(from: NSRunningApplication.current, options: [])
        } else {
            NSApp.deactivate()
        }
    }
}
