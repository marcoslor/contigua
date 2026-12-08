// Background mode (`--background`, e2e only): the checks run while the person
// keeps typing in another app. The app never becomes the frontmost app, has no
// Dock icon or ⌘-Tab entry, and puts its windows on a display of its own
// (VirtualDisplay.swift) instead of the person's screens. Launch refuses it
// with the default profile, so the installed app never runs this way.

import AppKit

public enum BackgroundMode: Sendable {
    /// Set once at launch, before any window exists.
    nonisolated(unsafe) public static var isOn = false

    /// How activation happens. nil performs the real one; a test records it, so
    /// it can see the window order at the exact moment of activation and a test
    /// run never brings another app forward.
    @MainActor static var onActivateApp: (() -> Void)?

    /// Brings the app forward, except in background mode: there the person's
    /// frontmost app keeps the focus and windows are ordered without it.
    ///
    /// macOS 14 activation is single-window: it raises the window the app just
    /// ordered front, not every window of ours that was open. So a caller
    /// orders its target window front first, then calls this (DECK-10, WIN-2).
    public static func activateApp() {
        guard !isOn else { return }
        MainActor.assumeIsolated {
            guard let onActivateApp else {
                NSApp.activate()
                return
            }
            onActivateApp()
        }
    }
}

/// An app that is not active has no key window, yet the app behaves by its key
/// window: menu commands and ⌥⌘F act on it, Escape reaches only it, it never
/// pauses. In background mode the window last made key (as the app's own code
/// does when it opens a window, and the scripted input when it focuses one) is
/// reported as the key window, with the usual become/resign notifications,
/// while the app itself stays inactive.
public enum BackgroundKeyWindow: Sendable {
    private static weak var window: NSWindow?

    /// The emulated key window while it is on screen.
    static var current: NSWindow? {
        guard let window, window.isVisible, !window.isMiniaturized else { return nil }
        return window
    }

    @MainActor
    public static func install() {
        swap(NSWindow.self, #selector(NSWindow.makeKey), #selector(NSWindow.pdMakeKey))
        swap(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.pdMakeKeyAndOrderFront(_:)))
        swap(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.pdIsKeyWindow))
        swap(NSApplication.self, #selector(getter: NSApplication.keyWindow), #selector(getter: NSApplication.pdKeyWindow))
        // A real AppKit app hands the keyboard to another window when the key
        // one closes; the emulation must too, or the app behaves as if nothing
        // were key after ⌘W.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let closing = note.object as? NSWindow, closing === window else { return }
                window = nil
                // WIN-88: a key stream window that holds quiet lets no other
                // window take the keyboard while the hold is up. (One whose
                // app has another window already handed it over before
                // closing.)
                guard !CloseFocusHold.isHolding else { return }
                let next = NSApp.windows.first {
                    $0 !== closing && $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey
                }
                if let next { becomeKey(next) }
            }
        }
    }

    private static func swap(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(a, b)
    }

    fileprivate static func becomeKey(_ next: NSWindow) {
        guard next.canBecomeKey, next !== window else { return }
        let previous = current
        window = next
        if let previous { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: previous) }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: next)
    }
}

extension NSWindow {
    @objc fileprivate func pdMakeKey() {
        pdMakeKey()
        BackgroundKeyWindow.becomeKey(self)
    }

    @objc fileprivate func pdMakeKeyAndOrderFront(_ sender: Any?) {
        pdMakeKeyAndOrderFront(sender)
        BackgroundKeyWindow.becomeKey(self)
    }

    @objc fileprivate var pdIsKeyWindow: Bool { pdIsKeyWindow || BackgroundKeyWindow.current === self }
}

extension NSApplication {
    @objc fileprivate var pdKeyWindow: NSWindow? { pdKeyWindow ?? BackgroundKeyWindow.current }
}
