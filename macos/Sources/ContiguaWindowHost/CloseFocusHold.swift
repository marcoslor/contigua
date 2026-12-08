// WIN-88's platform side: the hold on AppKit's key promotion while a key
// window that holds quiet is closing. The rule and the machine are
// ContiguaCore's (CloseFocus.swift); `StreamWindow.close()` feeds them and
// `WindowManager` performs their actions.
//
// AppKit picks the next key and main window inside `-[NSWindow close]` by
// asking each window's `canBecomeKeyWindow` / `canBecomeMainWindow`. The hold
// answers no for every window of the app, whatever its class: stream windows,
// SwiftUI's Deck and Settings windows, the menu bar panel. NSWindow's getters
// are gated once, on the first hold; a subclass that answers on its own
// (without asking NSWindow) is gated too, the first time one of its windows is
// on screen while a hold goes up. A gated getter answers as before whenever no
// hold is up.

import AppKit
import ObjectiveC

/// While true, no window of the app may become key or main, and background
/// mode's emulated key window is handed to no other window. Set and cleared
/// only by the close-focus machine's actions, around one close.
@MainActor
public enum CloseFocusHold: Sendable {
    /// Read by the gated getters. Written only on the main actor; AppKit asks
    /// a window whether it can become key or main on the main thread.
    nonisolated(unsafe) private static var held = false

    /// The classes whose own getters are gated, per getter.
    private static var gated: [Selector: Set<ObjectIdentifier>] = [:]

    private static let getters = [#selector(getter: NSWindow.canBecomeKey),
                                  #selector(getter: NSWindow.canBecomeMain)]

    static var isHolding: Bool { held }

    /// Puts the hold up or takes it down. Putting it up first gates NSWindow
    /// and the classes of the windows now open, each class once.
    public static func setHolding(_ on: Bool) {
        if on {
            gate(NSWindow.self)
            for window in NSApp?.windows ?? [] { gateOwnGetters(of: window) }
        }
        held = on
    }

    /// Gates every class between the window's own class and NSWindow that
    /// answers a getter itself.
    private static func gateOwnGetters(of window: NSWindow) {
        var cls: AnyClass? = object_getClass(window)
        while let current = cls, current != NSWindow.self {
            let superclass: AnyClass? = class_getSuperclass(current)
            for selector in getters {
                guard let own = class_getInstanceMethod(current, selector) else { continue }
                let inherited = superclass.flatMap { class_getInstanceMethod($0, selector) }
                if own != inherited { gate(current, selector) }
            }
            cls = superclass
        }
    }

    private static func gate(_ cls: AnyClass) {
        for selector in getters { gate(cls, selector) }
    }

    /// Replaces the class's own getter, once, with one that answers no while
    /// the hold is up and asks the original otherwise.
    private static func gate(_ cls: AnyClass, _ selector: Selector) {
        let id = ObjectIdentifier(cls)
        guard gated[selector]?.contains(id) != true,
              let method = class_getInstanceMethod(cls, selector) else { return }
        gated[selector, default: []].insert(id)
        method_setImplementation(method, gatedImplementation(of: method, selector: selector))
    }

    /// Built outside the main actor so the block AppKit calls carries no
    /// actor isolation of its own.
    nonisolated private static func gatedImplementation(of method: Method, selector: Selector) -> IMP {
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let block: @convention(block) (AnyObject) -> Bool = { window in
            held ? false : original(window, selector)
        }
        return imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self))
    }
}
