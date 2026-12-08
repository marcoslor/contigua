// What the View, Navigate and Phone menus show about the key window. SwiftUI's
// menu commands cannot see AppKit windows, so the window controllers publish
// through their host (the app's `StreamMenuState`). The key window is one
// explicit machine: only a stream window has the per-window values the
// stream-only items show, and any other key window drops them whole, so a value
// cannot outlive the window it described (MENU-4, MENU-6, MENU-9).

import ContiguaCore
import CoreGraphics

// MARK: - The values of a key stream window

/// Everything the stream-only menu items show about the key stream window.
/// Only a key stream window carries these: becoming key replaces the whole set
/// and any other key window drops it (ISS-88).
public struct StreamMenuValues: Equatable, Sendable {
    /// The stream, so a late resign from another window cannot clear this one.
    let stream: UInt32
    public var style: WindowStyle = .standard
    public var liveText = false
    public var frozen = false
    public var phoneOffline = false
    public var phoneWindow = false
    public var panelOff = false
    public var densityPackage: String?
    public var densityOverride: Double?
    /// The window shows an app the phone reports as a browser (WIN-84): Phone ▸
    /// Open Page on Mac can act on it (MENU-21).
    public var browser = false
    /// Window ▸ Keep on Top: the window's own choice (WIN-81, MENU-19).
    public var keepOnTop = false
    /// Phone ▸ Continue on Phone may act on this window: a live app, link or
    /// handoff window, not frozen, online, nothing in flight (WIN-83, MENU-20).
    public var continueOnPhone = false

    init(stream: UInt32, style: WindowStyle = .standard, liveText: Bool = false,
         frozen: Bool = false, phoneOffline: Bool = false, phoneWindow: Bool = false,
         panelOff: Bool = false, densityPackage: String? = nil,
         densityOverride: Double? = nil, browser: Bool = false, keepOnTop: Bool = false,
         continueOnPhone: Bool = false) {
        self.stream = stream
        self.style = style
        self.liveText = liveText
        self.frozen = frozen
        self.phoneOffline = phoneOffline
        self.phoneWindow = phoneWindow
        self.panelOff = panelOff
        self.densityPackage = densityPackage
        self.densityOverride = densityOverride
        self.browser = browser
        self.keepOnTop = keepOnTop
        self.continueOnPhone = continueOnPhone
    }
}

// MARK: - The machine

/// Which window the stream-only menu items follow. Closed states, one pure
/// `(state, event) -> (state, actions)` with an exhaustive switch: the menus
/// correct their items whenever a transition returns `.correctMenu`.
public struct StreamMenuKeyMachine: Equatable, Sendable {
    enum Key: Equatable {
        /// No window, or one that is not a stream window: the Deck, Settings, a
        /// sheet, the panel. The stream-only items are off and disabled.
        case noStream
        /// A stream window is key, with the values its items show.
        case stream(StreamMenuValues)
    }

    public enum Event: Equatable, Sendable {
        case streamBecameKey(StreamMenuValues)
        /// The key window's own values moved (style, Live Text, a phone report,
        /// an override). Ignored unless the event names the key stream window.
        case streamValuesChanged(StreamMenuValues)
        case streamResigned(stream: UInt32)
        case otherWindowBecameKey
        case appDeactivated
        case reset
    }

    public enum Action: Equatable, Sendable {
        /// Write the key window's values onto the menu's existing items.
        case correctMenu
    }

    private(set) var key: Key = .noStream

    public init() {}

    public var values: StreamMenuValues? {
        if case .stream(let values) = key { return values }
        return nil
    }

    public var hasStream: Bool { values != nil }

    /// The state's name for the transition log: a closed set, never a value.
    public var name: String {
        switch key {
        case .noStream: "no stream"
        case .stream: "stream key"
        }
    }

    /// The event's name for the transition log.
    public static func name(of event: Event) -> String {
        switch event {
        case .streamBecameKey: "streamBecameKey"
        case .streamValuesChanged: "streamValuesChanged"
        case .streamResigned: "streamResigned"
        case .otherWindowBecameKey: "otherWindowBecameKey"
        case .appDeactivated: "appDeactivated"
        case .reset: "reset"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (key, event) {
        case (.noStream, .streamBecameKey(let values)):
            key = .stream(values)
        case (.stream(let current), .streamBecameKey(let values)):
            // The key moved between stream windows (or came back to this one):
            // the new window's values replace the old set whole.
            guard values != current else { return [] }
            key = .stream(values)
        case (.stream(let current), .streamValuesChanged(let values)):
            // Another window's values never reach the key window's items.
            guard values.stream == current.stream, values != current else { return [] }
            key = .stream(values)
        case (.stream(let current), .streamResigned(let stream)):
            guard stream == current.stream else { return [] }
            key = .noStream
        case (.noStream, .streamValuesChanged),
             (.noStream, .streamResigned),
             (_, .otherWindowBecameKey),
             (_, .appDeactivated),
             (_, .reset):
            // A window that is not a stream window took the key (or there is
            // none): every per-window value leaves with the window.
            guard hasStream else { return [] }
            key = .noStream
        }
        return [.correctMenu]
    }
}
