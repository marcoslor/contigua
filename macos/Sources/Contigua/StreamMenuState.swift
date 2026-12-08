// What the View, Navigate and Phone menus read about the key window: the app's
// one published copy of the key-window machine (StreamMenuKey.swift in
// ContiguaWindowHost). Stream windows reach it through their host's
// `performMenuKey`, never directly.

import ContiguaCore
import ContiguaWindowHost
import CoreGraphics
import Observation

// MARK: - What the app publishes

@Observable
final class StreamMenuState {
    static let shared = StreamMenuState()

    /// The key-window machine (MENU-4, MENU-6, MENU-9). Its values exist only
    /// while a stream window is key, so no read can see the last window's.
    private(set) var machine = StreamMenuKeyMachine()

    /// The settings every key window shares: Show Touches is one choice for
    /// every stream window, the reveal delay one for the menu, and the Deck's
    /// icon size is stored (DECK-6). They stay whether a stream window is key;
    /// the stream-only items still read them only with a key stream window.
    var showTouches = false
    /// Settings → General "Reveal controls after", for the Immersive submenu's
    /// checkmark (one value for every window).
    var revealDelay: RevealDelay = .short
    /// Settings → General "Default window density", for the Default item's
    /// label and for deciding what "Default" restores.
    var settingsDensity = 1.0
    /// The Deck's stored icon size (DECK-6), for View ▸ Icon Size's checkmark.
    /// Read from the profile when a menu opens, so the mark follows ⌘+ at once.
    var deckZoom: CGFloat = DeckZoom.defaultValue

    /// The app uses `shared`; a test builds its own to drive the menu rules.
    init() {}

    // MARK: Reading the key window

    var hasStream: Bool { machine.hasStream }
    /// The key stream window's style; the Deck's own default with none, so a
    /// "Framed" check can never come from a window that is no longer key.
    var style: WindowStyle { machine.values?.style ?? .standard }
    var liveText: Bool { machine.values?.liveText ?? false }
    var frozen: Bool { machine.values?.frozen ?? false }
    var phoneOffline: Bool { machine.values?.phoneOffline ?? false }
    var phoneWindow: Bool { machine.values?.phoneWindow ?? false }
    var panelOff: Bool { machine.values?.panelOff ?? false }
    var densityPackage: String? { machine.values?.densityPackage }
    var densityOverride: Double? { machine.values?.densityOverride }
    var browser: Bool { machine.values?.browser ?? false }
    /// Phone ▸ Open Page on Mac for the key window (MENU-21).
    var openPage: MenuModel.OpenPageItem {
        MenuModel.openPage(hasStream: hasStream, browser: browser, frozen: frozen,
                           offline: phoneOffline)
    }
    var keepOnTop: Bool { machine.values?.keepOnTop ?? false }
    /// Off with no stream window key: the Deck, Settings and sheets carry no
    /// task to move (MENU-20).
    var continueOnPhone: Bool { machine.values?.continueOnPhone ?? false }

    // MARK: Driving the machine

    /// One transition, logged as `menu key: <from> --<event>--> <to>`. The
    /// caller runs the returned actions; `.correctMenu` is `MenuMarks.apply`.
    @discardableResult
    func handle(_ event: StreamMenuKeyMachine.Event) -> [StreamMenuKeyMachine.Action] {
        let before = machine.name
        var next = machine
        let actions = next.handle(event)
        guard next != machine else { return [] }
        machine = next
        Log.app.notice("menu key: \(before, privacy: .public) --\(StreamMenuKeyMachine.name(of: event), privacy: .public)--> \(self.machine.name, privacy: .public)") // log-ok: closed machine state and event names, never a value
        return actions
    }
}
