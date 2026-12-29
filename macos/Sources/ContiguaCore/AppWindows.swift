// Several windows of one app on one phone (docs/specs/app-windows.md
// WIN-24…WIN-36): the rules as values.
//
// Three things here have states the person reads:
//   * whether "New <App> Window" can act, and the one sentence that says why
//     not (WIN-25, WIN-27, WIN-32, WIN-34);
//   * how a window is named: the short form while the app has one window, the
//     task's label from the second on (WIN-3, WIN-28);
//   * the link's phase, which the New items and every window's pill follow
//     ("Reconnecting…" after 1 s, "Phone offline" after 15 s; WIN-16, WIN-34).
//
// Everything is a pure value over what the phone reported, so the menus, the
// Deck cell, the Dock shim and the tests all read the same answer.

import CoreGraphics
import Foundation

// MARK: - The link's phase

/// What the New items call the link while it is down. The windows' own pill
/// reads the same two sentences.
public enum PhoneLinkPhase: Equatable {
    case up
    /// The link dropped less than `offlineAfter` ago: "Reconnecting…".
    case reconnecting
    /// It has been down for `offlineAfter`: "Phone offline".
    case offline

    /// The sentence an item carries while it cannot act (nil when up).
    public var sentence: String? {
        switch self {
        case .up: return nil
        case .reconnecting: return "Reconnecting…"
        case .offline: return "Phone offline"
        }
    }
}

/// The one clock behind `PhoneLinkPhase`: pure, so the 1 s / 15 s rule is a
/// transition table rather than two timers that can drift.
public struct LinkPhaseClock: Equatable {
    /// The window's pill shows "Reconnecting…" after this long.
    public static let reconnectingAfter: TimeInterval = 1
    /// ...and says the phone is away after this long.
    public static let offlineAfter: TimeInterval = 15

    public private(set) var phase = PhoneLinkPhase.up
    /// When the link dropped; nil while it is up.
    public private(set) var downAt: TimeInterval?

    public init() {}

    /// The link dropped at `now`. A second drop while it is down changes
    /// nothing: the phase keeps counting from the first.
    public mutating func linkLost(at now: TimeInterval) -> PhoneLinkPhase {
        guard downAt == nil else { return phase }
        downAt = now
        phase = .reconnecting
        return phase
    }

    public mutating func linkRestored() -> PhoneLinkPhase {
        downAt = nil
        phase = .up
        return phase
    }

    /// Folds the elapsed time in: reconnecting becomes offline at 15 s.
    public mutating func tick(at now: TimeInterval) -> PhoneLinkPhase {
        guard let downAt, phase == .reconnecting,
              now - downAt >= Self.offlineAfter else { return phase }
        phase = .offline
        return phase
    }

    /// When the next phase change is due, for a one-shot timer (nil when up).
    public func nextChange(at now: TimeInterval) -> (phase: PhoneLinkPhase, at: TimeInterval)? {
        guard let downAt else { return nil }
        switch phase {
        case .up: return nil
        case .reconnecting: return (.offline, downAt + Self.offlineAfter)
        case .offline: return nil
        }
    }
}

// MARK: - The other Macs on this phone

/// Another Mac connected to the same phone (`state.others`, PAIR-46): its
/// paired name and how many app windows it has. Nothing else is known of it.
public struct OtherMac: Equatable, Sendable {
    public var name: String
    public var windows: Int

    public init(name: String, windows: Int) {
        self.name = name
        self.windows = windows
    }

    /// The wire's list; an entry without a name or a count is left out.
    public static func list(_ raw: Any?) -> [OtherMac] {
        ((raw as? [[String: Any]]) ?? []).compactMap { entry in
            guard let name = entry["name"] as? String, let windows = entry["windows"] as? Int else { return nil }
            return OtherMac(name: name, windows: max(0, windows))
        }
    }
}

/// The phone's cap on app windows, which every connected Mac shares (WIN-32).
public enum WindowCap {
    /// "<phone> runs 4 app windows at once. Close one here or on <Mac name>.",
    /// naming the Mac only when there is one to name.
    public static func line(phone: String, cap: Int, others: [OtherMac]) -> String {
        let holding = others.filter { $0.windows > 0 }
        let place: String
        switch holding.count {
        case 0: place = "here"
        case 1: place = "here or on \(holding[0].name)"
        default: place = "here or on another Mac"
        }
        let subject = phone.isEmpty ? "Your phone" : phone
        return "\(subject) runs \(cap) app window\(cap == 1 ? "" : "s") at once. Close one \(place)."
    }

    /// The app windows the other Macs have.
    public static func elsewhere(_ others: [OtherMac]) -> Int { others.reduce(0) { $0 + $1.windows } }
}

// MARK: - Whether a New Window item can act

/// Why a New Window item is disabled. Each case owns one sentence, because the
/// help tag, the VoiceOver hint and the Deck's banner must read the same words
/// (WIN-27, WIN-32, CONV-PD-09).
public enum NewWindowBlocker: Equatable {
    /// The phone says this app opens one window (WIN-27).
    case oneWindow
    /// The phone is already at its window cap (WIN-27, WIN-32).
    case atCap
    /// A window of this app is still opening (WIN-27).
    case opening
    /// The link is down (WIN-34).
    case link(PhoneLinkPhase)
    /// Nothing to name: no phone, or no app window key (MENU-2).
    case noApp

    /// The exact sentence, or nil while the item may act.
    public func sentence(app: String) -> String? {
        switch self {
        case .oneWindow: return "\(app) opens one window at a time."
        case .atCap: return "Close a \(app) window to open another."
        case .opening: return "Opening on your phone…"
        case .link(let phase): return phase.sentence
        case .noApp: return nil
        }
    }
}

/// The File ▸ New <App> Window item (and the Dock and Deck menus' first row):
/// its words, whether it may act, and the sentence when it may not.
public struct NewWindowItem: Equatable {
    public var title: String
    public var enabled: Bool
    public var help: String?
    /// Why it cannot act, for the callers that must tell the cap apart from
    /// the silent blocks (an adopted task at the cap shows the Deck's notice).
    public var blocker: NewWindowBlocker? = nil

    /// The item for the key app, `app` being its label ("Chrome") or nil when
    /// no app window is key (then it reads "New Window").
    ///
    /// Precedence, in the order the person needs it: no app → nothing to open;
    /// link down → nothing can be sent; the app cannot do it at all → the
    /// permanent reason; a window is still opening → the temporary one; the
    /// phone is at its cap → open another only after closing one.
    ///
    /// `windowCount` is every Mac's app windows on the phone. `capLine` is the
    /// sentence at the cap WHILE another Mac has some of them (WIN-32).
    public static func make(app: String?, windowCount: Int, multi: Bool, opening: Bool,
                     cap: Int, link: PhoneLinkPhase, capLine: String? = nil) -> NewWindowItem {
        guard let app else {
            return NewWindowItem(title: "New Window", enabled: false, help: nil, blocker: .noApp)
        }
        let blocker: NewWindowBlocker?
        if link != .up {
            blocker = .link(link)
        } else if !multi {
            blocker = .oneWindow
        } else if opening {
            blocker = .opening
        } else if windowCount >= cap {
            blocker = .atCap
        } else {
            blocker = nil
        }
        return NewWindowItem(title: "New \(app) Window",
                             enabled: blocker == nil,
                             help: blocker == .atCap ? capLine ?? blocker?.sentence(app: app)
                                 : blocker?.sentence(app: app),
                             blocker: blocker)
    }

    public init(title: String, enabled: Bool, help: String? = nil, blocker: NewWindowBlocker? = nil) {
        self.title = title
        self.enabled = enabled
        self.help = help
        self.blocker = blocker
    }
}

// MARK: - A task the phone reports

/// What the Mac does with one `window.task` (WIN-45, WIN-89): the phone says
/// an app started a task while one of its windows streamed, or another app's
/// task arrived in that window. Pure: the caller hands in what it sees.
public enum TaskArrivalDecision: Equatable {
    /// Nothing: no window, no message.
    case ignore
    /// Raise the window that already shows the app; no `window.adopt`.
    case raise
    /// WIN-45: one more cascaded window of the same app, and one `window.adopt`.
    case adoptAnother
    /// WIN-89: the arriving app's first window (its own remembered frame),
    /// and one `window.adopt`, even when the app opens one window at a time.
    case adoptFirst
    /// At the Mac's cap: no window; the Deck's banner reads the sentence.
    case atCap(String)
}

public enum TaskArrivalPolicy {
    /// The Deck's sentence when another app's task arrives at the cap (WIN-89).
    public static func crossAppCapSentence(app: String) -> String {
        "Close a window to open \(app)."
    }

    /// - Parameters:
    ///   - taskId: the reported task; 0 or less is no task.
    ///   - sourcePkg: the app of the window that reported the task (`stream`),
    ///     nil when that window is gone.
    ///   - pkg: the task's app.
    ///   - app: the task's app's name, for the cap's sentence.
    ///   - targetOpen: nil when the message has no `targetStream`; else
    ///     whether that window is open on the Mac.
    ///   - appWindowCount: the open windows of `pkg` on this phone.
    ///   - newWindow: `pkg`'s New item (WIN-25, WIN-27, WIN-32, WIN-34).
    ///   - windowCount: every app window on this phone.
    ///   - cap: the phone's window cap (WIN-32).
    ///   - link: the link's phase (WIN-34).
    ///   - capLine: the cap's sentence while another Mac has windows (WIN-32).
    /// - Returns: what the Mac does with the report.
    public static func decide(taskId: Int, sourcePkg: String?, pkg: String, app: String,
                              targetOpen: Bool?, appWindowCount: Int, newWindow: NewWindowItem,
                              windowCount: Int, cap: Int, link: PhoneLinkPhase,
                              capLine: String? = nil) -> TaskArrivalDecision {
        guard taskId > 0, !pkg.isEmpty else { return .ignore }
        if let targetOpen {
            // The phone already put the task in the window that shows its
            // app: that window comes forward, nothing is adopted.
            return targetOpen || appWindowCount > 0 ? .raise : .ignore
        }
        let sameApp = sourcePkg == pkg || (sourcePkg == nil && appWindowCount > 0)
        if sameApp {
            if newWindow.enabled { return .adoptAnother }
            if newWindow.blocker == .atCap, let sentence = newWindow.help {
                return .atCap(sentence)
            }
            return .ignore
        }
        // Another app's task: its own window, raised when it has one.
        if appWindowCount > 0 { return .raise }
        guard link == .up else { return .ignore }
        if windowCount >= cap { return .atCap(capLine ?? crossAppCapSentence(app: app)) }
        return .adoptFirst
    }
}

/// Where another app's first window opens when it has no remembered frame yet
/// (WIN-89): on the source window's screen rather than jumping to the main
/// display, and beside a floating (Keep on Top, WIN-81) source window when room
/// exists so it is not buried underneath it.
public enum TaskArrivalPlacement {
    public static let cascadeOffset: CGFloat = 28
    public static let sideGap: CGFloat = 16

    public static func frame(size: CGSize, source: CGRect, screen: CGRect,
                             sourceFloating: Bool) -> CGRect {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        let fitted = CGSize(width: width, height: height)
        let origin: CGPoint
        if sourceFloating {
            let rightX = source.maxX + sideGap
            let leftX = source.minX - sideGap - width
            let y = min(max(source.maxY - height, screen.minY), screen.maxY - height)
            if rightX + width <= screen.maxX {
                origin = CGPoint(x: rightX, y: y)
            } else if leftX >= screen.minX {
                origin = CGPoint(x: leftX, y: y)
            } else {
                origin = cascadedOrigin(size: fitted, source: source, screen: screen)
            }
        } else {
            origin = cascadedOrigin(size: fitted, source: source, screen: screen)
        }
        return CGRect(origin: origin, size: fitted)
    }

    private static func cascadedOrigin(size: CGSize, source: CGRect, screen: CGRect) -> CGPoint {
        let rawX = source.minX + cascadeOffset
        let rawY = source.maxY - cascadeOffset - size.height
        let x = min(max(rawX, screen.minX), screen.maxX - size.width)
        let y = min(max(rawY, screen.minY), screen.maxY - size.height)
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Titles

/// How a window and a menu row are named (WIN-3, WIN-26, WIN-28, WIN-29).
public enum WindowTitles {
    /// "<App> (<phone>)"; the phone part is left out while no name is known.
    public static func short(_ app: String, phone: String) -> String {
        phone.isEmpty ? app : "\(app) (\(phone))"
    }

    /// "<App> — <task label> (<phone>)": the task's label when the phone
    /// reported one, the app's own label when it did not (WIN-28).
    public static func task(_ app: String, label: String?, phone: String) -> String {
        taskOnly(app, label: label).appending(phone.isEmpty ? "" : " (\(phone))")
    }

    /// "<App> — <task label>", the Dock shim's and the Deck cell's wording
    /// (WIN-26; those menus are per phone already).
    public static func taskOnly(_ app: String, label: String?) -> String {
        let task = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(app) — \(task.isEmpty ? app : task)"
    }

    /// The window's title: its task while the app has two or more windows, the
    /// short form when it is alone (WIN-28).
    /// `over`: another app's screen on top of the window's task is named
    /// whatever the count, because the picture is not the app's own (WIN-91).
    public static func title(app: String, label: String?, over: String? = nil, phone: String, windowCount: Int) -> String {
        if let over, !over.isEmpty { return task(app, label: over, phone: phone) }
        return windowCount > 1 ? task(app, label: label, phone: phone) : short(app, phone: phone)
    }
}

// MARK: - The Dock shim's and the Deck cell's menu

/// One row of an app's window menu, as a value. The Dock shim's `NSMenu` and
/// the Deck cell's SwiftUI menu both render this list, so they cannot disagree
/// (WIN-26).
public struct AppWindowMenuRow: Equatable {
    public enum Action: Equatable {
        case newWindow
        case raise(stream: UInt32)
    }

    public var title: String
    public var action: Action
    public var checked = false
    public var enabled = true
    /// The sentence a disabled row carries as help tag and VoiceOver hint.
    public var help: String?
    /// The item's key, for the menus that can carry one (⌘N).
    public var key: String?

    public var stream: UInt32? {
        if case .raise(let stream) = action { return stream }
        return nil
    }

    public init(
        title: String,
        action: Action,
        checked: Bool = false,
        enabled: Bool = true,
        help: String? = nil,
        key: String? = nil
    ) {
        self.title = title
        self.action = action
        self.checked = checked
        self.enabled = enabled
        self.help = help
        self.key = key
    }
}

public enum AppWindowMenu {
    /// New <App> Window ⌘N, then the open windows front to back, the front one
    /// checked. No separator is part of the value: the menus draw one between
    /// the New item and the list only when there is a list.
    public static func rows(app: String, windows: [(stream: UInt32, label: String?)],
                     newWindow: NewWindowItem) -> [AppWindowMenuRow] {
        var rows = [AppWindowMenuRow(title: newWindow.title, action: .newWindow,
                                     enabled: newWindow.enabled, help: newWindow.help,
                                     key: newWindow.enabled ? "n" : nil)]
        for (index, window) in windows.enumerated() {
            var row = AppWindowMenuRow(title: WindowTitles.taskOnly(app, label: window.label),
                                       action: .raise(stream: window.stream))
            row.checked = index == 0
            rows.append(row)
        }
        return rows
    }

    /// The row a pick runs: the first row with that title. A disabled row is
    /// not a pick at all (it sends nothing — WIN-27).
    public static func pick(_ title: String, in rows: [AppWindowMenuRow]) -> AppWindowMenuRow? {
        guard let row = rows.first(where: { $0.title == title }), row.enabled else { return nil }
        return row
    }
}

// MARK: - The row as a message

// The host builds the rows and the Dock shim renders them, so the one shape
// they exchange is here, next to the rules (it is compiled into both programs).

extension AppWindowMenuRow {
    /// The dictionary a shim receives: property-list types only, because it
    /// travels in a distributed notification's userInfo.
    public var message: [String: Any] {
        var message: [String: Any] = ["title": title, "enabled": enabled, "checked": checked]
        switch action {
        case .newWindow:
            message["action"] = "new"
            message["stream"] = 0
        case .raise(let stream):
            message["action"] = "raise"
            message["stream"] = Int(stream)
        }
        if let help { message["help"] = help }
        if let key { message["key"] = key }
        return message
    }

    public init?(message: [String: Any]) {
        guard let title = message["title"] as? String,
              let action = message["action"] as? String else { return nil }
        let stream = UInt32(max(0, message["stream"] as? Int ?? 0))
        self.init(title: title,
                  action: action == "new" ? .newWindow : .raise(stream: stream),
                  checked: message["checked"] as? Bool ?? false,
                  enabled: message["enabled"] as? Bool ?? false,
                  help: message["help"] as? String,
                  key: message["key"] as? String)
    }
}
