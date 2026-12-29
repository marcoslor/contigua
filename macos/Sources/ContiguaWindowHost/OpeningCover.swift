// The cover a stream window shows from the moment it opens until its first
// frame (docs/UX.md "Opening a window", the L1 design): the app's icon on a
// shape that keeps changing, and its name, on the shared cover (WIN-65). At 5 s
// a secondary line and Cancel join it; the phone's refusal or 20 s turns it
// yellow with "Can't open <app>" and a reason line, with Close alone. The phone
// window wears the same cover with its own wording.
//
// Two states park the window under the same cover (WIN-32, WIN-93): the phone
// has no room for one more app window, or its app went to another Mac. A parked
// window has no stream; one button asks the phone again, and nothing else does.
//
// One explicit machine: a closed set of states, the events it accepts and a
// pure transition that returns actions (AGENTS.md). The controller runs the
// actions, logs each transition and drives the view.

import AppKit
import CoreImage

public struct OpeningCover: Equatable, Sendable {
    /// What the cover shows now.
    enum Phase: Equatable {
        case opening
        case slow
        case failed(reason: String?)
        case noRoom(line: String)
        case moved(mac: String)
    }

    /// The machine's closed states. `live` and `closed` both mean the cover is
    /// over, but one is the first frame and the other the person's Cancel.
    enum State: Equatable {
        case opening
        case slow
        case failed(reason: String?)
        /// The phone runs all the app windows it can; `line` says where (WIN-32).
        case noRoom(line: String)
        /// The app went to the Mac called `mac` (WIN-93).
        case moved(mac: String)
        case live
        case closed
    }

    enum Event: Equatable {
        /// The clock moved.
        case tick(TimeInterval)
        /// The stream's first frame arrived.
        case firstFrame
        /// The phone refused the open with this `error` code.
        case refused(String)
        /// The person pressed Cancel.
        case cancel
        /// The phone has no room for this window.
        case noRoom(line: String)
        /// The phone gave this window's app to another Mac, or kept it there.
        case moved(mac: String)
        /// Try Again, Bring It Here, Return, or the person asked for the app.
        case askAgain
    }

    /// Side effects the caller runs; the transition performs none.
    enum Action: Equatable {
        case closeWindow
        /// One `window.open` that takes the app, at the window's own size.
        case reopen
    }

    static let slowAfter: TimeInterval = 5
    static let failAfter: TimeInterval = 20

    /// When the opening on screen began: a parked window's starts again.
    private(set) var startedAt: TimeInterval
    private(set) var state: State = .opening

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    public var isUp: Bool {
        switch state {
        case .opening, .slow, .failed, .noRoom, .moved: return true
        case .live, .closed: return false
        }
    }

    /// The window has no stream and waits for the person (WIN-32, WIN-93).
    public var isParked: Bool {
        switch state {
        case .noRoom, .moved: return true
        case .opening, .slow, .failed, .live, .closed: return false
        }
    }

    /// The Mac that has this window's app now, nil unless it moved.
    public var movedTo: String? {
        if case .moved(let mac) = state { return mac }
        return nil
    }

    /// The phase on screen, or nil once the cover is over. The clock-driven
    /// part is derived from `startedAt` as well as from the machine's ticks, so
    /// a state read between two ticks is never a stale phase.
    func phase(at time: TimeInterval) -> Phase? {
        switch state {
        case .opening, .slow:
            let elapsed = time - startedAt
            if elapsed >= Self.failAfter { return .failed(reason: nil) }
            if elapsed >= Self.slowAfter { return .slow }
            return .opening
        case .failed(let reason):
            return .failed(reason: reason)
        case .noRoom(let line):
            return .noRoom(line: line)
        case .moved(let mac):
            return .moved(mac: mac)
        case .live, .closed:
            return nil
        }
    }

    /// The machine's one transition. `nil` means the event is ignored in this
    /// state (the same state and no actions): the caller then logs nothing.
    @discardableResult
    mutating func handle(_ event: Event, at now: TimeInterval) -> [Action]? {
        let (next, actions) = Self.transition(state, event, startedAt: startedAt, now: now)
        guard next != state else { return nil }
        state = next
        if actions.contains(.reopen) { startedAt = now }
        return actions
    }

    static func transition(_ state: State, _ event: Event,
                           startedAt: TimeInterval, now: TimeInterval) -> (State, [Action]) {
        switch state {
        case .closed:
            // A finished window has no cover to move.
            return (state, [])
        case .live:
            switch event {
            case .moved(let mac):
                return (.moved(mac: mac), [])
            case .noRoom(let line):
                // A window opening again after a dropped link (WIN-34) found
                // the other Macs' windows in its place.
                return (.noRoom(line: line), [])
            case .tick, .firstFrame, .refused, .cancel, .askAgain:
                return (state, [])
            }
        case .noRoom, .moved:
            // No stream: a late frame, a second refusal or the clock changes
            // nothing. Only the person moves it.
            switch event {
            case .askAgain:
                return (.opening, [.reopen])
            case .tick, .firstFrame, .refused, .cancel, .noRoom, .moved:
                return (state, [])
            }
        case .failed:
            switch event {
            case .moved(let mac):
                return (.moved(mac: mac), [])
            case .noRoom(let line):
                return (.noRoom(line: line), [])
            case .askAgain:
                return (state, [])
            case .firstFrame:
                // The picture came after all: the cover goes.
                return (.live, [])
            case .refused:
                // The first refusal is the one the window reports.
                return (state, [])
            case .tick, .cancel:
                return (state, [])
            }
        case .opening:
            switch event {
            case .tick(let time):
                let elapsed = time - startedAt
                if elapsed >= failAfter { return (.failed(reason: nil), []) }
                if elapsed >= slowAfter { return (.slow, []) }
                return (state, [])
            case .firstFrame:
                return (.live, [])
            case .refused(let code):
                return (.failed(reason: reason(for: code)), [])
            case .cancel:
                return (.closed, [.closeWindow])
            case .noRoom(let line):
                return (.noRoom(line: line), [])
            case .moved(let mac):
                return (.moved(mac: mac), [])
            case .askAgain:
                return (state, [])
            }
        case .slow:
            switch event {
            case .tick(let time):
                if time - startedAt >= failAfter { return (.failed(reason: nil), []) }
                return (state, [])
            case .firstFrame:
                return (.live, [])
            case .refused(let code):
                return (.failed(reason: reason(for: code)), [])
            case .cancel:
                return (.closed, [.closeWindow])
            case .noRoom(let line):
                return (.noRoom(line: line), [])
            case .moved(let mac):
                return (.moved(mac: mac), [])
            case .askAgain:
                return (state, [])
            }
        }
    }

    /// The reason line for a phone `error` code, or nil when the code is not
    /// one the cover can explain (no reason line, never a raw code).
    static func reason(for code: String) -> String? {
        switch code {
        case "app_disabled": return "The app is disabled on the phone."
        case "app_missing", "not_installed": return "The app isn't installed any more."
        case "mirror_unavailable": return "This phone can't share its screen with Contigua."
        // WIN-74: the phone would have put the window in its own screen's
        // display group, so it refused the window instead.
        case "windows_unsupported": return "This phone can't give app windows a screen of their own."
        case "launch_failed", "bad_request", "bad_size", "no_stream", "internal": return nil
        default: return nil
        }
    }

    /// The cover's headline: the app, or the phone for its own screen.
    static func title(name: String, phone: String, phoneMode: Bool) -> String {
        guard phoneMode else { return name }
        return phone.isEmpty ? "Your phone" : phone
    }

    /// "<App> — opening on <phone>": what VoiceOver reads for the headline.
    static func spokenTitle(name: String, phone: String, phoneMode: Bool) -> String {
        let subject = phoneMode ? "Phone" : name
        let place = phone.isEmpty ? "your phone" : phone
        return "\(subject) — opening on \(place)"
    }

    /// The failure's one sentence, in the app's or the mirror's wording.
    static func lead(name: String, phoneMode: Bool) -> String {
        phoneMode ? "Can't show your phone" : "Can't open \(name)"
    }

    /// What a state shows, as the view draws it. nil once the cover is over.
    struct Display: Equatable {
        var phase: Phase
        var title: String
        var spokenTitle: String
        var secondary: String?
        var lead: String?
        var reason: String?
        var showsCancel: Bool
        var showsClose: Bool
        /// The parked window's one button, nil elsewhere.
        var askAgain: String?
    }

    static let tryAgain = "Try Again"
    static let bringHere = "Bring It Here"
    /// Why a parked window's button cannot act now (CONV-PD-09).
    static let offlineHelp = "Connect your phone to use this."

    /// The other Mac by name, as a sentence needs it.
    static func macName(_ mac: String) -> String { mac.isEmpty ? "another Mac" : mac }

    /// What VoiceOver hears when the window is parked, once.
    static func announcement(_ phase: Phase?, name: String) -> String? {
        switch phase {
        case .noRoom(let line): return "No room for \(name) yet. \(line)"
        case .moved(let mac): return "\(name) moved to \(macName(mac))."
        case .opening, .slow, .failed, nil: return nil
        }
    }

    static func display(_ phase: Phase?, name: String, phone: String, phoneMode: Bool) -> Display? {
        guard let phase else { return nil }
        switch phase {
        case .opening:
            return Display(phase: phase, title: title(name: name, phone: phone, phoneMode: phoneMode),
                           spokenTitle: spokenTitle(name: name, phone: phone, phoneMode: phoneMode),
                           secondary: nil, lead: nil, reason: nil, showsCancel: false, showsClose: false)
        case .slow:
            return Display(phase: phase, title: title(name: name, phone: phone, phoneMode: phoneMode),
                           spokenTitle: spokenTitle(name: name, phone: phone, phoneMode: phoneMode),
                           secondary: "Taking longer than usual", lead: nil, reason: nil,
                           showsCancel: true, showsClose: false)
        case .failed(let reason):
            return Display(phase: phase, title: title(name: name, phone: phone, phoneMode: phoneMode),
                           spokenTitle: spokenTitle(name: name, phone: phone, phoneMode: phoneMode),
                           secondary: nil,
                           lead: lead(name: name, phoneMode: phoneMode),
                           reason: reason, showsCancel: false, showsClose: true)
        case .noRoom(let line):
            let words = "No room for \(name) yet"
            return Display(phase: phase, title: words, spokenTitle: words, secondary: line, lead: nil,
                           reason: nil, showsCancel: false, showsClose: false, askAgain: tryAgain)
        case .moved(let mac):
            return Display(phase: phase, title: "Moved to \(macName(mac))",
                           spokenTitle: "\(name) moved to \(macName(mac))", secondary: nil, lead: nil,
                           reason: nil, showsCancel: false, showsClose: false, askAgain: bringHere)
        }
    }

    /// The state's name for the transition log.
    static func label(_ state: State) -> String {
        switch state {
        case .opening: return "opening"
        case .slow: return "slow"
        case .failed: return "failed"
        case .noRoom: return "no_room"
        case .moved: return "moved"
        case .live: return "live"
        case .closed: return "closed"
        }
    }
}
/// The L1 cover drawn by the shared cover (FrostedCover, WIN-65): the app's
/// icon on a shape that keeps changing, its name, and the slow or refused words. A click
/// that is not a button is swallowed: the phone sees nothing while it is up.
public final class OpeningCoverView: FrostedCoverView {
    var onCancel: (() -> Void)?
    var onClose: (() -> Void)?
    var onAskAgain: (() -> Void)?

    private var display: OpeningCover.Display?
    private var failureLead = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    /// Shows what the machine says, or takes the cover away (nil: the picture
    /// is in or the person closed it). `heldFrame` is the picture displayed
    /// when the cover arrives; the shared view blurs it.
    /// A parked window's button is dimmed while the phone is `offline`.
    func show(_ display: OpeningCover.Display?, icon: NSImage?, heldFrame: CVPixelBuffer? = nil,
              offline: Bool = false) {
        self.display = display
        guard let display else {
            failureLead = ""
            super.show(nil)
            return
        }
        if let askAgain = display.askAgain {
            failureLead = ""
            var moved = false
            if case .moved = display.phase { moved = true }
            // What moved is told over the last picture, like a stall; no room
            // is this window's own news, in the colour of what needs you.
            super.show(FrostedCoverContent(title: display.title,
                                           line: display.secondary,
                                           button: askAgain,
                                           buttonHelp: offline ? OpeningCover.offlineHelp : nil,
                                           icon: icon ?? NSImage(systemSymbolName: "app.dashed",
                                                                 accessibilityDescription: nil),
                                           showsIcon: true,
                                           look: moved ? nil : .needsYou,
                                           spokenTitle: display.spokenTitle), heldFrame: heldFrame)
            onPrimary = { [weak self] in self?.onAskAgain?() }
            return
        }
        var failed = false
        if case .failed = display.phase { failed = true }
        // Before the app's icon has arrived (or for an app with none), a
        // generic app mark keeps the cover's one large picture.
        let picture: NSImage? = icon ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        if failed {
            failureLead = display.lead ?? ""
            // A real app icon keeps its shape without its colour; a symbol is
            // a template and greys with its tint instead.
            let shown = picture?.isTemplate == false ? picture?.greyed() : picture
            super.show(FrostedCoverContent(title: display.lead ?? "",
                                           line: display.reason,
                                           button: display.showsClose ? "Close" : nil,
                                           icon: shown,
                                           showsIcon: true,
                                           iconIsDimmed: true,
                                           look: .needsYou), heldFrame: heldFrame)
            onPrimary = { [weak self] in self?.onClose?() }
        } else {
            failureLead = ""
            super.show(FrostedCoverContent(title: display.title,
                                           line: display.secondary,
                                           button: display.showsCancel ? "Cancel" : nil,
                                           icon: picture,
                                           showsIcon: true,
                                           showsWaitingShape: true,
                                           look: .looking,
                                           spokenTitle: display.spokenTitle), heldFrame: heldFrame)
            onPrimary = { [weak self] in self?.onCancel?() }
        }
    }

    /// The sentence on screen: the e2e's proof that the failure is the
    /// documented one, not a generic message.
    var displayedMessage: String { failureLead }
    var displayedTitle: String { failureLead.isEmpty ? titleText : "" }
    var displayedSecondary: String { display?.secondary ?? "" }
    var displayedReason: String { display?.reason ?? "" }

    /// The sentence's drawn frame and the buttons that are up: the layout tests
    /// read them (a failure's sentence wraps, and Close alone is centred).
    var messageFrame: NSRect { titleFrame }
    var messageText: String { failureLead }
    var visibleButtonFrames: [NSRect] { buttonFrame.map { [$0] } ?? [] }
}

extension NSImage {
    /// The failure's grey icon: the same picture without its colour.
    fileprivate func greyed() -> NSImage {
        guard let tiff = tiffRepresentation, let input = CIImage(data: tiff),
              let filter = CIFilter(name: "CIColorControls") else { return self }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(0, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return self }
        return NSImage(cgImage: cgImage, size: size)
    }
}
