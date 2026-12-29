// NSEvent -> protocol message mapping. Nothing is coalesced except typed text
// (plain keys and an input method's commits, WIN-82), which is batched for up
// to 8 ms so a fast typist produces one `text` frame instead of one per
// character, and the moves of the coarse pinch emulation,
// which are held to at most one per display refresh. Touch/scroll/keys are sent
// immediately.

import AppKit
import ContiguaCore

public final class InputMapper {
    public enum Command {
        case touch(TouchEvent)
        case scroll(ScrollEvent)
        case hover(HoverEvent)
        case key(KeyEvent)
        case text(String)
        case nav(String)
        case adjustDensity(Double)
        case resetDensity
    }

    static let textBatchInterval: TimeInterval = 0.008

    /// Android KEYCODE_* for the non-printable keys we forward.
    static let keyMap: [UInt16: UInt32] = [
        36: 66,   // Return
        51: 67,   // Delete (backspace)
        117: 112, // Forward delete
        48: 61,   // Tab
        123: 21,  // Left
        124: 22,  // Right
        125: 20,  // Down
        126: 19,  // Up
        115: 122, // Home
        119: 123, // End
        116: 92,  // Page Up
        121: 93,  // Page Down
    ]

    /// Command-key combos forwarded as KEY with meta 0x3000.
    static let metaKeyMap: [UInt16: UInt32] = [
        0: 29, // A
        8: 31, // C
        3: 34, // F (the phone app's find in page)
        7: 52, // X
        6: 54, // Z
    ]

    static let metaStateCommand: UInt32 = 0x3000 // META_CTRL_ON | META_CTRL_LEFT_ON
    static let metaStateShift: UInt32 = 0x41 // META_SHIFT_ON | META_SHIFT_LEFT_ON

    /// The physical keys an unmapped ⌘ or ⌃ chord reaches the phone with
    /// (WIN-15): the letters, the digits, the punctuation the shortcut table
    /// does not own and the non-printable keys, as Android KEYCODE_*. A chord
    /// on any other key stays on the Mac.
    static let chordKeyMap: [UInt16: UInt32] = keyMap.merging(chordOnlyKeys) { mapped, _ in mapped }

    /// The printable half of `chordKeyMap` (macOS key code → Android KEYCODE_*).
    private static let chordOnlyKeys: [UInt16: UInt32] = [
        0: 29, 11: 30, 8: 31, 2: 32, 14: 33, 3: 34, 5: 35, 4: 36, 34: 37, 38: 38,
        40: 39, 37: 40, 46: 41, 45: 42, 31: 43, 35: 44, 12: 45, 15: 46, 1: 47, 17: 48,
        32: 49, 9: 50, 13: 51, 7: 52, 16: 53, 6: 54,             // A–Z
        29: 7, 18: 8, 19: 9, 20: 10, 21: 11, 23: 12, 22: 13, 26: 14, 28: 15, 25: 16, // 0–9
        30: 72,  // ]
        42: 73,  // \
        41: 74,  // ;
        39: 75,  // '
        44: 76,  // /
        47: 56,  // .
        43: 55,  // ,
        49: 62,  // Space
    ]

    /// The ⌘ chords that stay Contigua's even when no enabled menu item takes
    /// them (a disabled item, a window-scoped key; WIN-15, UX.md's table):
    /// File, Window, View, Phone and the app menu's own keys, by the key they
    /// type. ⇧ chords on these letters are the table's too (⇧⌘N, ⇧⌘H, ⇧⌘C).
    static let localCommandKeys: Set<String> = ["w", "m", "q", ",", "h", "n", "`", "p", "k",
                                                 "+", "=", "-", "0", "["]
    /// ⇧⌘ chords the table owns on keys that are the phone's unshifted
    /// (⇧⌘T Live Text, ⇧⌘C Open on Mac, ⇧⌘V Share Instead, ⇧⌘↩ Continue on
    /// Phone: Return types "\r").
    static let localShiftCommandKeys: Set<String> = ["t", "c", "v", "\r"]
    /// ⌃ keys that stay the Mac's: ⌃Tab moves the keyboard to the bar (MIRROR-13).
    static let localControlKeys: Set<UInt16> = [48]

    /// The KEY an unmapped ⌘ or ⌃ chord sends (WIN-15), or nil when the chord
    /// stays on the Mac: META_CTRL_ON (⇧ adds META_SHIFT_ON), so ⌘T and ⌃T both
    /// reach the app as Ctrl+T. A chord with ⌥, or with ⌃ and ⌘ together
    /// (⌃⌘F is full screen), a key the table owns and an unmapped key are
    /// never sent. Pure: the menu's claim comes before it (MENU-15).
    static func chordKey(keyCode: UInt16, characters: String?,
                         flags: NSEvent.ModifierFlags) -> KeyEvent? {
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        guard command || control, !(command && control), !flags.contains(.option) else { return nil }
        let shift = flags.contains(.shift)
        let typed = characters?.lowercased() ?? ""
        if command {
            if localCommandKeys.contains(typed) { return nil }
            if shift, localShiftCommandKeys.contains(typed) { return nil }
        } else if localControlKeys.contains(keyCode) {
            return nil
        }
        guard let code = chordKeyMap[keyCode] else { return nil }
        return KeyEvent(action: 0, keycode: code,
                        metaState: metaStateCommand | (shift ? metaStateShift : 0))
    }

    /// Which Android nav action a mouse-button press maps to (NSEvent
    /// buttonNumber for otherMouseDown): the middle button (2) is home, the
    /// usual side Back button (3) is back. Forward (4) and anything else do
    /// nothing. Only the down event maps, so one press is one Back — never
    /// repeated while held and nothing on mouse-up.
    static func navAction(forButton button: Int) -> String? {
        switch button {
        case 2: return "home"
        case 3: return "back"
        default: return nil
        }
    }

    /// Which Android nav action a swipe event maps to: mouse utilities (e.g.
    /// Logi Options+) deliver a Back button as NSEvent type .swipe instead of
    /// otherMouseDown, with deltaX = +1 for back and −1 for forward. Forward
    /// stays inert.
    static func navAction(forSwipeDeltaX deltaX: CGFloat) -> String? {
        deltaX > 0 ? "back" : nil
    }

    let stream: UInt32
    /// The protocol message sender.
    var send: ((Command) -> Void)?
    /// ⌘V's source. Injected so a file copy can be tested without the person's
    /// real pasteboard.
    var pasteboard: PasteboardReader = SystemPasteboardReader()
    /// ⌘V with files or one image is the window's flow (SHARE-16/17). Returns
    /// true when the key was taken; a window without a flow leaves it to text.
    var onPaste: ((PasteboardPaste) -> Bool)?
    /// ⇧⌘V: share the same content instead of pasting it (SHARE-16's fallback).
    var onShareInstead: ((PasteboardPaste) -> Void)?
    /// A Dock shim's window: ⌘V (true for ⇧⌘V) is the host's to read, so the
    /// mapper never touches `pasteboard` (SHARE-2). Nil reads it here.
    var pasteIntent: ((Bool) -> Void)?
    var videoRectProvider: () -> CGRect = { .zero }
    var locationProvider: (NSEvent) -> CGPoint = { _ in .zero }
    var viewIsFlipped: () -> Bool = { false }
    /// Phone-mode windows add ⇧⌘H (home) and ⌘↑ (recents).
    public var isPhoneMode = false
    /// Esc reaches the phone only from the focused window with no sheet open.
    var escapeAllowed: () -> Bool = { true }
    /// Video pixel size; the gesture geometry keeps its aspect ratio.
    var videoSizeProvider: () -> CGSize = { .zero }
    /// Live Text mode (LiveTextMode.swift): while it is on, nothing goes to the
    /// phone — pointer, keys, scroll, hover, trackpad. Esc leaves the mode
    /// instead of reaching Android.
    var inputSuspended: () -> Bool = { false }
    var onLiveTextEscape: (() -> Void)?
    /// Return on a frozen picture: a parked window's one button (WIN-32, WIN-93).
    var onFrozenReturn: (() -> Void)?
    /// ⌥⌘F, the window's style switch (View ▸ Framed/Compact). The menu item
    /// carries the shortcut for display; while that pair is disabled (no stream
    /// window was key when the commands were built) the item cannot take it, so
    /// the key window does — it must never reach the phone (⌘F is the phone's).
    var onStyleToggle: (() -> Void)?
    private var suspended: Bool { inputSuspended() }
    /// A mouse button in use (a click-drag) wins: gestures are ignored then.
    var mouseButtonIsDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    /// Schedules the coalesced gesture move. The default waits one display
    /// refresh on the main run loop; tests and the scripted-input driver drive
    /// it by hand.
    var scheduleGestureMove: (@escaping () -> Void) -> Void = { work in
        InputMapper.onMainRunLoop(after: InputMapper.displayRefreshInterval, work)
    }
    /// Schedules the second tap of a smart zoom a moment after the first, so
    /// the phone's tap detector counts two taps.
    var scheduleSecondTap: (@escaping () -> Void) -> Void = { work in
        InputMapper.onMainRunLoop(after: InputMapper.doubleTapInterval, work)
    }

    /// A one-shot timer, not a main-queue block: timers still fire while the
    /// scripted driver runs a nested run loop between gesture steps, dispatch
    /// blocks queued on the busy main queue do not.
    static func onMainRunLoop(after delay: TimeInterval, _ work: @escaping () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in work() }
        RunLoop.main.add(timer, forMode: .common)
    }

    static let keyCodeEscape: UInt16 = 53
    /// Return and the keypad's Enter.
    static let returnKeyCodes: Set<UInt16> = [36, 76]
    static let keyCodeDelete: UInt16 = 51
    static let keyCodeF: UInt16 = 3
    static let keyCodeH: UInt16 = 4
    static let keyCodeUpArrow: UInt16 = 126

    /// The mirror's bar has the keyboard (MIRROR-13): these keys are its own and
    /// never the phone's. Returns true when the bar took the event.
    var barKey: ((NSEvent) -> Bool)?
    /// The release of a key `barKey` took: consumed so the phone never sees an
    /// up without its down.
    var barKeyUp: ((NSEvent) -> Bool)?
    /// A transient overlay's own key before the phone's (the paste pill's Esc):
    /// true consumes it.
    var overlayKey: ((NSEvent) -> Bool)?
    /// The menu bar's chance at a chord before the phone gets it (MENU-15):
    /// true when one of Contigua's own items took it. The window passes the
    /// main menu's `performKeyEquivalent`; nil asks nothing.
    var menuKeyEquivalent: ((NSEvent) -> Bool)?
    /// The forwarded chords still down, by the Mac key: the release sends the
    /// same Android key and meta, even after ⌘ was let go first.
    private var heldChords: [UInt16: KeyEvent] = [:]

    private var scrollMapping = ScrollMapping()
    private var gestures = TrackpadGestures()

    /// The pointers a trackpad gesture is holding on the phone, for the Show
    /// Touches overlay (normalized video coordinates). Empty when none is down.
    var touchPointsChanged: (([TouchPoint]) -> Void)?
    private var livePointers: [UInt8: TouchPoint] = [:]
    /// The mouse-made touch the phone is holding (a click-drag in progress).
    private var mouseTouch: (nx: Float, ny: Float)?

    struct TouchPoint: Equatable {
        var id: UInt8
        var nx: Float
        var ny: Float
    }
    private var pendingText = ""
    private var textFlush: DispatchWorkItem?  // gcd: the text batch flush, cancelled when the next key arrives

    init(stream: UInt32) { self.stream = stream }

    // MARK: Geometry

    func normalized(_ point: CGPoint) -> (nx: Float, ny: Float) {
        Letterbox.normalized(point: point, videoRect: videoRectProvider(), flipped: viewIsFlipped())
    }

    // MARK: Mouse

    func mouseDown(_ event: NSEvent) {
        guard !suspended else { return }
        flushText()
        cancelTrackpadGestures()
        // A button down ends the hover before the touch starts.
        hoverExit()
        let (nx, ny) = normalized(locationProvider(event))
        LatencyLog.shared.noteTouchDown(stream: stream)
        mouseTouch = (nx, ny)
        send?(.touch(TouchEvent(action: .down, nx: nx, ny: ny)))
    }

    func mouseDragged(_ event: NSEvent) {
        guard !suspended else { return }
        let (nx, ny) = normalized(locationProvider(event))
        mouseTouch = (nx, ny)
        send?(.touch(TouchEvent(action: .move, nx: nx, ny: ny)))
    }

    func mouseUp(_ event: NSEvent) {
        guard !suspended else { return }
        let (nx, ny) = normalized(locationProvider(event))
        mouseTouch = nil
        send?(.touch(TouchEvent(action: .up, nx: nx, ny: ny)))
    }

    // MARK: Hover

    /// Settings ▸ Input "Hover over Android apps". Off sends no hover frames.
    var hoverEnabled: () -> Bool = { true }
    /// At most one hover move per this interval; the latest point wins.
    static let hoverMoveInterval: TimeInterval = 0.016
    /// Schedules the coalesced hover move; tests and the scripted driver drive
    /// it by hand.
    var scheduleHoverMove: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        InputMapper.onMainRunLoop(after: delay, work)
    }
    /// Monotonic clock for the 16 ms window; tests replace it.
    var hoverClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private var hoverActive = false
    private var hoverLastPoint: (nx: Float, ny: Float) = (0, 0)
    private var hoverPending: (nx: Float, ny: Float)?
    private var hoverMoveScheduled = false
    private var hoverLastSent: TimeInterval = 0
    private var hoverGeneration = 0

    /// The pointer is over the video (a move, not a drag): the first one sends
    /// ENTER, the rest are MOVEs held to one per 16 ms.
    func hoverMove(at point: CGPoint) {
        guard !suspended else { return }
        guard hoverEnabled() else {
            // Off means no hover frames at all; the phone keeps whatever it
            // had until the setting comes back and a move sends ENTER again.
            hoverActive = false
            hoverPending = nil
            hoverGeneration += 1
            return
        }
        let (nx, ny) = normalized(point)
        guard hoverActive else {
            hoverActive = true
            hoverLastSent = hoverClock()
            hoverPending = nil
            sendHover(.enter, nx: nx, ny: ny)
            return
        }
        hoverPending = (nx, ny)
        let elapsed = hoverClock() - hoverLastSent
        if elapsed >= Self.hoverMoveInterval {
            flushHoverMove()
        } else if !hoverMoveScheduled {
            hoverMoveScheduled = true
            hoverGeneration += 1
            let generation = hoverGeneration
            scheduleHoverMove(Self.hoverMoveInterval - elapsed) { [weak self] in
                guard let self, generation == self.hoverGeneration else { return }
                self.flushHoverMove()
            }
        }
    }

    /// The pointer left the video (or the window), a button went down, the
    /// window lost key or closed, or it entered Mac UI drawn over the video.
    public func hoverExit() {
        guard !suspended else { return }
        hoverPending = nil
        hoverMoveScheduled = false
        hoverGeneration += 1
        guard hoverActive else { return }
        hoverActive = false
        sendHover(.exit, nx: hoverLastPoint.nx, ny: hoverLastPoint.ny)
    }

    private func flushHoverMove() {
        hoverMoveScheduled = false
        guard hoverActive, let pending = hoverPending else { return }
        hoverPending = nil
        hoverLastSent = hoverClock()
        sendHover(.move, nx: pending.nx, ny: pending.ny)
    }

    private func sendHover(_ action: HoverAction, nx: Float, ny: Float) {
        hoverLastPoint = (nx, ny)
        send?(.hover(HoverEvent(action: action, nx: nx, ny: ny)))
    }

    /// Settings ▸ Input "Secondary click" (SecondaryClick).
    var secondaryClick: () -> SecondaryClick = { .longPress }
    /// Android's long-press timeout (500 ms) plus a margin: the touch must
    /// stay down that long for the phone to open its context menu.
    static let secondaryLongPressDelay: TimeInterval = 0.6
    /// Schedules the end of the minimum hold; tests call the block directly.
    var scheduleSecondaryLongPress: (@escaping () -> Void) -> Void = { work in
        InputMapper.onMainRunLoop(after: InputMapper.secondaryLongPressDelay, work)
    }
    private var secondaryTouch: (nx: Float, ny: Float)?
    private var secondaryPendingMove: (nx: Float, ny: Float)?
    private var secondaryReleased = false
    private var secondaryReady = false

    func rightMouseDown(_ event: NSEvent) {
        guard !suspended else { return }
        flushText()
        cancelTrackpadGestures()
        hoverExit()
        switch secondaryClick() {
        case .back:
            send?(.nav("back"))
        case .nothing:
            break
        case .longPress:
            let (nx, ny) = normalized(locationProvider(event))
            startSecondaryTouch(nx: nx, ny: ny)
        }
    }

    /// The secondary button moved while held: after the long press it moves
    /// the touch; before it, the point is held for the long-press moment (a
    /// move in the first 600 ms would cancel Android's own detector).
    func rightMouseDragged(_ event: NSEvent) {
        guard !suspended, secondaryTouch != nil else { return }
        let (nx, ny) = normalized(locationProvider(event))
        secondaryTouch = (nx, ny)
        if secondaryReady {
            send?(.touch(TouchEvent(action: .move, nx: nx, ny: ny)))
        } else {
            secondaryPendingMove = (nx, ny)
        }
    }

    /// The button came up: a quick two-finger click still becomes a long press
    /// (the touch is held to the timeout), a held one ends at once.
    func rightMouseUp(_ event: NSEvent) {
        guard !suspended, secondaryTouch != nil else { return }
        let (nx, ny) = normalized(locationProvider(event))
        secondaryTouch = (nx, ny)
        if secondaryReady {
            finishSecondaryTouch()
        } else {
            // The point is in `secondaryTouch`: the hold ends there, with no
            // move of its own.
            secondaryReleased = true
        }
    }

    private func startSecondaryTouch(nx: Float, ny: Float) {
        secondaryTouch = (nx, ny)
        secondaryPendingMove = nil
        secondaryReleased = false
        secondaryReady = false
        LatencyLog.shared.noteTouchDown(stream: stream)
        send?(.touch(TouchEvent(action: .down, nx: nx, ny: ny)))
        scheduleSecondaryLongPress { [weak self] in self?.secondaryLongPressReached() }
    }

    private func secondaryLongPressReached() {
        guard secondaryTouch != nil else { return }
        secondaryReady = true
        if let pending = secondaryPendingMove {
            secondaryPendingMove = nil
            send?(.touch(TouchEvent(action: .move, nx: pending.nx, ny: pending.ny)))
        }
        if secondaryReleased { finishSecondaryTouch() }
    }

    private func finishSecondaryTouch() {
        guard let point = secondaryTouch else { return }
        secondaryTouch = nil
        secondaryPendingMove = nil
        secondaryReleased = false
        secondaryReady = false
        send?(.touch(TouchEvent(action: .up, nx: point.nx, ny: point.ny)))
    }

    /// Middle button -> home, side button 3 -> back (button 4, Forward, is inert).
    func otherMouseDown(_ event: NSEvent) {
        guard !suspended else { return }
        flushText()
        cancelTrackpadGestures()
        hoverExit()
        if let action = Self.navAction(forButton: Int(event.buttonNumber)) {
            send?(.nav(action))
        }
    }

    /// A swipe-back NSEvent from mouse utilities -> one Back, exactly like the
    /// button press. The delta is the seam: NSEvent cannot synthesize a .swipe,
    /// so unit tests drive this directly.
    func swipe(deltaX: CGFloat) {
        guard !suspended else { return }
        flushText()
        cancelTrackpadGestures()
        if let action = Self.navAction(forSwipeDeltaX: deltaX) {
            send?(.nav(action))
        }
    }

    /// Two-finger swipe from the window's left edge (see EdgeSwipeClassifier).
    func edgeSwipeBack() {
        guard !suspended else { return }
        flushText()
        send?(.nav("back"))
    }

    func scrollWheel(_ event: NSEvent) {
        scroll(ScrollSample(phase: event.phase, momentum: event.momentumPhase,
                            precise: event.hasPreciseScrollingDeltas,
                            deltaX: Double(event.scrollingDeltaX), deltaY: Double(event.scrollingDeltaY)),
               at: locationProvider(event))
    }

    /// A wheel stays a SCROLL frame; a two-finger trackpad scroll becomes a
    /// one-finger drag (see ScrollDrag and TrackpadGestures).
    func scroll(_ sample: ScrollSample, at point: CGPoint) {
        guard !suspended else { return }
        flushText()
        let output = gestures.scroll(sample, cursor: point, space: gestureSpace)
        if output.wheel {
            guard let units = scrollMapping.map(deltaX: sample.deltaX, deltaY: sample.deltaY,
                                                precise: sample.precise, phase: sample.phase) else { return }
            let (nx, ny) = normalized(point)
            send?(.scroll(ScrollEvent(nx: nx, ny: ny, hscroll: units.hscroll, vscroll: units.vscroll)))
        }
        sendTrackpad(output.touches)
    }

    // MARK: Raw trackpad fingers

    private var gestureSpace: TrackpadGestures.Space {
        TrackpadGestures.Space(videoRect: videoRectProvider(), flipped: viewIsFlipped())
    }

    /// The fingers on the trackpad (NSTouch, resting ones left out), with the
    /// cursor in view points.
    func trackpadFingers(_ fingers: [TrackpadFinger], surface: TrackpadSurface, cursor: CGPoint) {
        guard !suspended else { return }
        if gestures.fingerCount < 2, fingers.count >= 2 { flushText() }
        sendTrackpad(gestures.fingersChanged(fingers, surface: surface, cursor: cursor, space: gestureSpace))
    }

    /// A click, a key window change or anything else that takes the stream
    /// from a trackpad gesture: Android is told to drop the touch.
    func cancelTrackpadGestures() {
        guard !suspended else { return }
        sendTrackpad(gestures.cancel())
        if pointerGesture != nil { finishGesture(cancelled: true) }
    }

    /// Trackpad-made touches go through here so the overlay knows what the
    /// phone is holding.
    private func sendTrackpad(_ events: [TouchEvent]) {
        guard !events.isEmpty else { return }
        for event in events {
            if event.action == .down, event.pointerId == 0 { LatencyLog.shared.noteTouchDown(stream: stream) }
            send?(.touch(event))
            switch event.action {
            case .down, .move:
                livePointers[event.pointerId] = TouchPoint(id: event.pointerId, nx: event.nx, ny: event.ny)
            case .up, .cancel:
                livePointers[event.pointerId] = nil
            }
        }
        touchPointsChanged?(livePointers.values.sorted { $0.id < $1.id })
    }

    // MARK: Trackpad gestures

    /// One gesture move per display refresh at most, like the mouse-drag stream
    /// AppKit already coalesces.
    public static var displayRefreshInterval: TimeInterval {
        let fps = NSScreen.main?.maximumFramesPerSecond ?? 60
        return fps > 0 ? 1 / TimeInterval(fps) : 1.0 / 60.0
    }

    /// Between the two taps of a smart zoom: above a tap detector's minimum
    /// double-tap time, well below its timeout.
    static let doubleTapInterval: TimeInterval = 0.05

    private enum GestureComponent { case magnify, rotate }

    private var pointerGesture: PointerGesture?
    /// Gesture kinds seen in the active gesture; it ends when they all have.
    private var gestureComponents: Set<GestureComponent> = []
    private var pendingGestureMove: (zero: (nx: Float, ny: Float), one: (nx: Float, ny: Float))?
    private var gestureMoveScheduled = false

    func magnify(phase: NSEvent.Phase, magnification: CGFloat, at point: CGPoint) {
        guard !suspended, !fingersOwnPinch() else { return }
        gesture(.magnify, phase: phase, delta: Double(magnification), at: point)
    }

    func rotate(phase: NSEvent.Phase, rotation: CGFloat, at point: CGPoint) {
        guard !suspended, !fingersOwnPinch() else { return }
        gesture(.rotate, phase: phase, delta: Double(rotation), at: point)
    }

    /// With two raw fingers on the trackpad the pointers come from them, not
    /// from the magnify and rotate events that describe the same gesture; the
    /// events only settle a pinch the fingers have not classified yet. Without
    /// raw fingers (no trackpad, or a view that gets no touches) the coarse
    /// emulation below stays the way a pinch reaches the phone.
    private func fingersOwnPinch() -> Bool {
        guard gestures.fingerCount >= 2 else { return false }
        sendTrackpad(gestures.pinchHinted(space: gestureSpace))
        return true
    }

    private func gesture(_ component: GestureComponent, phase: NSEvent.Phase,
                         delta: Double, at point: CGPoint) {
        if phase.contains(.cancelled) {
            finishGesture(cancelled: true)
            return
        }
        if phase.contains(.ended) {
            guard pointerGesture != nil else { return }
            gestureComponents.remove(component)
            if gestureComponents.isEmpty { finishGesture(cancelled: false) }
            return
        }
        guard phase.contains(.began) || phase.contains(.changed) else { return }
        if pointerGesture == nil {
            // An ongoing mouse drag owns the stream; a pinch during it is not ours.
            guard phase.contains(.began), !mouseButtonIsDown() else { return }
            startGesture(at: point)
        }
        guard pointerGesture != nil else { return }
        // Magnify and rotate run as separate began/ended sequences over one
        // pair of pointers.
        gestureComponents.insert(component)
        switch component {
        case .magnify: pointerGesture?.add(magnification: delta)
        case .rotate: pointerGesture?.add(rotation: delta)
        }
        if phase.contains(.changed) { queueGestureMove() }
    }

    private func startGesture(at point: CGPoint) {
        flushText()
        let (nx, ny) = normalized(point)
        pointerGesture = PointerGesture(anchorNx: Double(nx), anchorNy: Double(ny),
                                        videoSize: videoSizeProvider())
        gestureComponents = []
        pendingGestureMove = nil
        guard let points = pointerGesture?.points else { return }
        sendTrackpad([TouchEvent(action: .down, pointerId: 0, nx: points.zero.nx, ny: points.zero.ny),
                      TouchEvent(action: .down, pointerId: 1, nx: points.one.nx, ny: points.one.ny)])
    }

    /// Holds the latest geometry until the next display refresh; a burst of
    /// changed events still costs one move per pointer.
    private func queueGestureMove() {
        guard let gesture = pointerGesture else { return }
        pendingGestureMove = gesture.points
        guard !gestureMoveScheduled else { return }
        gestureMoveScheduled = true
        scheduleGestureMove { [weak self] in self?.flushGestureMove() }
    }

    private func flushGestureMove() {
        gestureMoveScheduled = false
        guard let points = pendingGestureMove else { return }
        pendingGestureMove = nil
        sendTrackpad([TouchEvent(action: .move, pointerId: 0, nx: points.zero.nx, ny: points.zero.ny),
                      TouchEvent(action: .move, pointerId: 1, nx: points.one.nx, ny: points.one.ny)])
    }

    private func finishGesture(cancelled: Bool) {
        guard let gesture = pointerGesture else { return }
        let points = gesture.points
        pointerGesture = nil
        gestureComponents = []
        flushGestureMove() // the last changed move may still be pending; it precedes the ups
        let action: TouchAction = cancelled ? .cancel : .up
        sendTrackpad([TouchEvent(action: action, pointerId: 1, nx: points.one.nx, ny: points.one.ny),
                      TouchEvent(action: action, pointerId: 0, nx: points.zero.nx, ny: points.zero.ny)])
    }

    /// Two-finger double tap: down/up/down/up at the cursor.
    func smartMagnify(at point: CGPoint) {
        guard !suspended else { return }
        flushText()
        let (nx, ny) = normalized(point)
        tap(nx: nx, ny: ny)
        scheduleSecondTap { [weak self] in self?.tap(nx: nx, ny: ny) }
    }

    private func tap(nx: Float, ny: Float) {
        send?(.touch(TouchEvent(action: .down, nx: nx, ny: ny)))
        send?(.touch(TouchEvent(action: .up, nx: nx, ny: ny)))
    }

    // MARK: Keyboard

    func keyDown(_ event: NSEvent) {
        if localKeyDown(event) { return }
        phoneKeyDown(event)
    }

    /// The window's own keys, before the phone or an input method sees one.
    /// True when the key was taken (or dropped) here.
    func localKeyDown(_ event: NSEvent) -> Bool {
        // The bar's own keys first (MIRROR-13): ⌃Tab takes the keyboard to the
        // bar, and while it has it the bar's keys never reach the phone. They
        // are local UI, so a frozen picture (Live Text, stall, link down) must
        // not kill them. The paste pill's Esc is the same: it dismisses the
        // overlay, not the phone's Back.
        if barKey?(event) == true { return true }
        if overlayKey?(event) == true { return true }
        if suspended {
            // Esc is the mode's own key: it leaves, and nothing reaches the
            // phone. Every other key is dropped while the frame is frozen.
            if event.keyCode == Self.keyCodeEscape { onLiveTextEscape?() }
            if Self.returnKeyCodes.contains(event.keyCode), !event.isARepeat,
               event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) { onFrozenReturn?() }
            return true
        }
        return false
    }

    /// The direct key path (WIN-15, WIN-82): the key map, the chords and the
    /// shortcuts, and plain characters as batched text. The stream view sends
    /// a key here when no input method takes it.
    func phoneKeyDown(_ event: NSEvent) {
        let flags = event.modifierFlags
        // The window's own ⌥⌘F (View ▸ Framed/Compact), before the phone's
        // ⌘F: a disabled menu item does not consume its key equivalent, so the
        // key arrives here when the style pair is disabled.
        if flags.contains(.command), flags.contains(.option), event.keyCode == Self.keyCodeF {
            onStyleToggle?()
            return
        }
        if flags.contains(.command), flags.contains(.control) {
            // ⌃⌘F (full screen) and the system's ⌃⌘ chords stay the Mac's: the
            // menu may take one, the phone never sees it (WIN-15).
            _ = menuKeyEquivalent?(event)
            return
        }
        if flags.contains(.command) {
            // Phone mode: ⇧⌘H = home, ⌘↑ = recents. ⇧⌘H is not ⌘H: no clash
            // with the app menu's Hide.
            if flags.contains(.shift), event.keyCode == Self.keyCodeH {
                if isPhoneMode {
                    flushText()
                    send?(.nav("home"))
                }
                return
            }
            if event.keyCode == Self.keyCodeUpArrow {
                if isPhoneMode {
                    flushText()
                    send?(.nav("recents"))
                }
                return
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "[":
                // One Back per press: a held ⌘[ fires keyDown repeats that
                // must not repeat the nav. `[` is not in metaKeyMap, so this
                // is consumed as Back, never also forwarded as a KEY, and the
                // keyUp below has nothing to release.
                guard !event.isARepeat else { return }
                flushText()
                send?(.nav("back"))
            case "v" where pasteIntent != nil:
                // The host reads its own pasteboard and answers for this window.
                flushText()
                pasteIntent?(flags.contains(.shift))
            case "v":
                // A Finder copy puts the file's name on the pasteboard as text;
                // typing it into the app pastes the name, not the file
                // (SHARE-2). The file itself goes through a drop (SHARE-17).
                if pasteboard.isFileCopy() {
                    if flags.contains(.shift) {
                        let files = pasteboard.fileURLs()
                        if !files.isEmpty { onShareInstead?(.files(files)) }
                    } else {
                        let files = pasteboard.fileURLs()
                        if !files.isEmpty { _ = onPaste?(.files(files)) }
                    }
                    return
                }
                if flags.contains(.shift) {
                    // ⇧⌘V shares the image instead of pasting it (SHARE-16).
                    if let image = pasteboard.image() {
                        onShareInstead?(.image(image.data, image.mime))
                    }
                    return
                }
                if let text = pasteboard.text(), !text.isEmpty {
                    flushText()
                    send?(.text(text))
                    return
                }
                if let image = pasteboard.image() {
                    flushText()
                    _ = onPaste?(.image(image.data, image.mime))
                }
            case "a", "c", "f", "x", "z":
                if let code = Self.metaKeyMap[event.keyCode] {
                    flushText()
                    send?(.key(KeyEvent(action: 0, keycode: code, metaState: Self.metaStateCommand)))
                }
            case "+", "=":
                flushText()
                send?(.adjustDensity(0.25))
            case "-":
                flushText()
                send?(.adjustDensity(-0.25))
            case "0":
                flushText()
                send?(.resetDensity)
            default:
                forwardChord(event)
            }
            return
        }
        if event.keyCode == Self.keyCodeEscape { // Esc
            guard escapeAllowed() else { return }
            flushText()
            send?(.nav("back"))
            return
        }
        if flags.contains(.control) {
            // ⌃C, ⌃D, ⌃Z in a terminal or an editor: the phone's (WIN-15).
            forwardChord(event)
            return
        }
        if let code = Self.keyMap[event.keyCode] {
            flushText()
            send?(.key(KeyEvent(action: 0, keycode: code)))
            return
        }
        guard !flags.contains(.control), let chars = event.characters, !chars.isEmpty else { return }
        let printable = chars.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
        if printable { appendText(chars) }
    }

    func keyUp(_ event: NSEvent) {
        // The bar's releases are local UI too: a frozen picture must not leave
        // a bar key stuck down.
        if barKeyUp?(event) == true { return }
        guard !suspended else { return }
        // A forwarded chord releases exactly what went down (WIN-15).
        if let down = heldChords.removeValue(forKey: event.keyCode) {
            send?(.key(KeyEvent(action: 1, keycode: down.keycode, metaState: down.metaState)))
            return
        }
        // A ⌃⌘ chord, or ⌃Tab, never went down on the phone, so it has nothing
        // to release.
        if event.modifierFlags.contains(.command), event.modifierFlags.contains(.control) { return }
        if event.modifierFlags.contains(.control), Self.localControlKeys.contains(event.keyCode) { return }
        // The style switch's key never reached the phone on the way down, so
        // its release must not either.
        if event.modifierFlags.contains(.command), event.modifierFlags.contains(.option),
           event.keyCode == Self.keyCodeF { return }
        if let code = Self.keyMap[event.keyCode] {
            send?(.key(KeyEvent(action: 1, keycode: code)))
        } else if event.modifierFlags.contains(.command), let code = Self.metaKeyMap[event.keyCode] {
            send?(.key(KeyEvent(action: 1, keycode: code, metaState: Self.metaStateCommand)))
        }
    }

    /// An unmapped ⌘ or ⌃ chord (WIN-15): Contigua's menu items take theirs
    /// first (MENU-15), the table's local keys stay on the Mac, and the rest
    /// reach the phone as Ctrl chords. A held key repeats its down.
    private func forwardChord(_ event: NSEvent) {
        if heldChords[event.keyCode] == nil, menuKeyEquivalent?(event) == true { return }
        guard let key = heldChords[event.keyCode]
                ?? Self.chordKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                 flags: event.modifierFlags) else { return }
        flushText()
        heldChords[event.keyCode] = key
        send?(.key(key))
    }

    // MARK: Input-method text (WIN-82)

    /// An input method's final text: the same batched `text` message as a
    /// plain key's characters, so typed and composed text keep their order.
    func typeCommitted(_ text: String) {
        guard !suspended, !text.isEmpty else { return }
        appendText(text)
    }

    /// The characters an input method replaces (the accent menu's): one
    /// Backspace down and up each, after the text before them.
    func deleteBackward(_ count: Int) {
        guard !suspended, count > 0, let code = Self.keyMap[Self.keyCodeDelete] else { return }
        flushText()
        for _ in 0..<count {
            send?(.key(KeyEvent(action: 0, keycode: code)))
            send?(.key(KeyEvent(action: 1, keycode: code)))
        }
    }

    // MARK: Text batching

    func flushText() {
        textFlush?.cancel()
        textFlush = nil
        guard !pendingText.isEmpty else { return }
        guard !suspended else {
            pendingText = ""
            return
        }
        let text = pendingText
        pendingText = ""
        send?(.text(text))
    }

    /// The mode was just entered. A pending text batch and a queued hover move
    /// are forgotten; what the phone is already holding (a touch, a gesture's
    /// fingers, a hover) is cancelled, or Android would keep a finger down
    /// under the frozen frame.
    public func dropPendingInput() {
        if let touch = mouseTouch {
            send?(.touch(TouchEvent(action: .cancel, nx: touch.nx, ny: touch.ny)))
            mouseTouch = nil
        }
        sendTrackpad(gestures.cancel())
        if pointerGesture != nil { finishGesture(cancelled: true) }
        if hoverActive { sendHover(.exit, nx: hoverLastPoint.nx, ny: hoverLastPoint.ny) }
        // A chord still down is released, or the app would keep Ctrl held.
        for down in heldChords.values {
            send?(.key(KeyEvent(action: 1, keycode: down.keycode, metaState: down.metaState)))
        }
        heldChords.removeAll()
        textFlush?.cancel()
        textFlush = nil
        pendingText = ""
        hoverPending = nil
        hoverMoveScheduled = false
        hoverGeneration += 1
        hoverActive = false
        gestures = TrackpadGestures()
        pointerGesture = nil
        gestureComponents = []
        pendingGestureMove = nil
        gestureMoveScheduled = false
        if !livePointers.isEmpty {
            livePointers.removeAll()
            touchPointsChanged?([])
        }
    }

    private func appendText(_ text: String) {
        pendingText += text
        guard textFlush == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.flushText() }  // gcd: the text batch flush, cancelled when the next key arrives
        textFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.textBatchInterval, execute: work)  // gcd: the text batch flush, cancelled when the next key arrives
    }
}
