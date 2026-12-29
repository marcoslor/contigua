// Shared behaviour for the two window kinds: video routing, resize debounce,
// pause/resume on occlusion, close, the ⌘+/⌘-/⌘0 density control and the
// window chrome (StreamChrome.swift).

import AppKit
import ContiguaCore

/// A stream window whose zoom the app can run itself. AppKit's zoom animation
/// holds the main run loop for its whole length; while it runs no decoded
/// frame reaches the display layer, the phone's sender backs up and re-attaches
/// its encoder when the backlog clears (measured). The
/// controller animates the same frame sequence from its display link instead,
/// as a live resize, and the window keeps streaming.
final class StreamWindow: NSWindow {
    /// Returns true when the window handled the zoom itself.
    var customZoom: (() -> Bool)?

    /// WIN-88: AppKit's close brackets. Before it, the window is still on
    /// screen and still key, so the host decides where the keyboard goes
    /// (the same app's next window takes it now, or the hold goes up and no
    /// window of the app may take it); AppKit then orders the window out and
    /// looks for a new key window under the hold, finding none; after it, the
    /// hold is released. No other Mac app is activated either way. Every close comes through here: ⌘W and the close
    /// light (`performClose`), the cover's buttons and the phone's close.
    override func close() {
        guard let controller = windowController as? StreamWindowController, !controller.hasClosed else {
            super.close()
            return
        }
        let host = controller.host
        let stream = controller.stream
        host.closeFocusWillClose(controller)
        super.close()
        host.closeFocusDidClose(stream)
    }

    override func zoom(_ sender: Any?) {
        (windowController as? StreamWindowController)?.agentShapeEvent(.zoom)
        if customZoom?() == true { return }
        super.zoom(sender)
    }

    /// AppKit's titlebar pass can put the standard buttons back in its own
    /// slot; the chrome re-places them where it owns them (WIN-11). Where
    /// AppKit owns them (Compact, full screen) nothing is touched: asking
    /// AppKit for another pass from here would never settle.
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        guard let chrome = (windowController as? StreamWindowController)?.chrome,
              !chrome.lightsManagedByAppKit else { return }
        chrome.placeTrafficLights()
    }
}

open class StreamWindowController: NSWindowController, NSWindowDelegate {
    /// The stream this window shows.
    public nonisolated let stream: UInt32
    public let videoView: VideoLayerView
    public let chrome: StreamChromeView
    public let host: any StreamWindowHosting

    /// This window's chrome style: read from the profile's per-package key on
    /// open (WindowStyleStore); a window with nothing remembered opens framed.
    public private(set) var style: WindowStyle
    /// This window's stream strategy (ISS-40), read when it opens and again
    /// when it resizes. Every key defaults to today's behaviour.
    private(set) var strategy = MacStreamStrategy()
    /// The Immersive dwell pill: pure state until its pill view exists (this
    /// file feeds it; the scripted driver's hover reaches the same path).
    private(set) var dwell = DwellPill()
    
    /// The app whose density override this window follows; nil for the phone
    /// window (its dpi keeps the phone's dp width) and for a link or handoff
    /// window before the phone names its package.
    open var densityPackage: String? { nil }

    /// The package a drop on this window shares to (SHARE-17): an app's window
    /// and a picked-up one have it; elsewhere a drop is only saved.
    open var dropTargetPackage: String? { nil }

    /// Whether this is the Phone Mirror (`PhoneWindowController`, which lives
    /// in the app): it shows display 0 and keeps the phone's shape.
    open var isPhoneMirror: Bool { false }
    /// The Phone Mirror's "Turn Off Phone Screen" state for the menu values.
    open var mirrorPanelOff: Bool { false }
    /// The Phone Mirror's e2e panel timings for the chrome-state line.
    open var mirrorPanelTimings: (clickedAtMs: Int, glyphAtMs: Int, requests: Int) { (0, 0, 0) }

    /// This window's ⌘V image flow (SHARE-16); one per window.
    private(set) var pasteFlow: PasteFlow?

    /// Esc over one of this window's standing overlays, after the paste pill
    /// (SHARE-16). Returns true when the window took the key, so Esc does not
    /// become the phone's Back. The Open Page on Mac notice is every window's
    /// (WIN-84); the handoff's "Opened fresh" notice comes first (SHARE-10).
    open func handleOverlayEscape() -> Bool {
        guard isPageNoticeVisible else { return false }
        dismissPageNotice()
        return true
    }

    /// Where this window's density override lives (WindowDensityStore).
    var densityKey: String? { densityPackage.flatMap { WindowDensityStore.key(forPackage: $0) } }

    /// The app's stored override; nil means the Settings default applies.
    public var densityOverride: Double? { host.densityStore.override(forKey: densityKey) }

    /// Whether the window's dpi follows the density setting at all. The phone
    /// window's does not.
    open var usesDensity: Bool { true }

    /// UI scale: dpi = 160 × backingScale × density (0.75…1.5). The app's
    /// override, else Settings → General's default.
    var density: Double { DensityRules.effective(override: densityOverride, settings: host.defaultDensity) }

    private(set) var isPaused = false

    /// The opening cover (OpeningCover, docs/UX.md): from the window's open
    /// until the stream's first frame, then for the retry/failure wording.
    public private(set) var opening = OpeningCover(startedAt: 0)
    private var openingTimer: Timer?
    /// The phase on screen, so the timer only redraws when it changes.
    private var openingPhase: OpeningCover.Phase?

    /// The kinds with an opening cover; a link or handoff window has no icon
    /// or name to show before its first frame.
    open var showsOpeningCover: Bool { false }
    open var openingName: String { "" }
    open var openingIcon: NSImage? { nil }
    open var openingIsPhone: Bool { false }
    /// A window that was parked wears the cover whatever its kind (WIN-93).
    private var wasParked = false
    var wearsCover: Bool { showsOpeningCover || wasParked }
    /// The window lost its app to another Mac once: a link or handoff window
    /// asks for that app from then on, never for the link again (WIN-93).
    @ObservationIgnored public private(set) var lostItsApp = false
    /// What VoiceOver hears when the window is parked; a test reads it here.
    @ObservationIgnored var announceParked: (String) -> Void = { BannerAnnouncer.postToVoiceOver($0) }

    /// The cover is over the window: no input to the phone, and no live
    /// picture for the watchdog to call stale yet.
    public var isOpening: Bool { wearsCover && opening.isUp }

    /// MCP-21: whether the stream has had its first frame, cover or not.
    private(set) var firstFrameNoted = false

    /// What freezes the phone-side actions: Live Text (the frame is frozen),
    /// a stalled picture, the opening cover, a dropped link (WIN-16/PATH-17:
    /// input is dropped, not queued), or, in the phone window, a cover over
    /// the mirror. One predicate for the shortcuts, the bar's buttons, the
    /// Navigate menu and the input mapper.
    open var frozen: Bool { liveText.isActive || isStalled || isOpening || isLinkDown }

    /// The mirror's bar from the keyboard (MIRROR-13): picture ↔ bar(index).
    /// One machine decides, one place applies it, and every transition is
    /// logged so a field log shows the path.
    private(set) var barFocus = BarFocus()

    /// The window's appearance, by name, for the chrome state: the shot check
    /// and the review read whether a capture really was dark.
    public var barAppearanceName: String {
        guard let match = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) else {
            return "aqua"
        }
        return match == .darkAqua ? "darkAqua" : "aqua"
    }

    /// The bar's focused button for the chrome state (`none` on the picture).
    var barFocusState: String {
        barFocus.index.map(String.init) ?? "none"
    }

    /// The picture watchdog (FrameWatchdog): frames counted from the session
    /// queue, the decision on the main thread. `window.still` messages are a
    /// second heartbeat for encoders that drop the repeat on a still screen.
    @ObservationIgnored public nonisolated let frameClock = FrameClockStore()
    /// The agent hold (MCP-22): unpaused while an agent uses the window.
    @ObservationIgnored private(set) var agentHold = AgentHold.State.released
    /// On screen, or opened hidden by an agent and not shown yet (MCP-127).
    @ObservationIgnored public var agentVisibility = AgentWindowVisibility.State.shown
    /// MCP-127: an agent's hidden window, never ordered on screen until Show.
    public var isAgentHidden: Bool { agentVisibility == .hidden }
    /// The window has started closing (MCP-21's `closed`).
    @ObservationIgnored public private(set) var hasClosed = false
    /// This window's stats window (ISS-40): frames in, frames shown, freezes,
    /// delays and the phone's latest counters. Fed from the video and main
    /// queues; the 5 s line reads it.
    public let stats: StreamStatsRecorder
    private var statsTimer: Timer?
    private var watchdog = FrameWatchdog()
    /// `window.still` messages seen for this stream: a count, never content.
    private(set) var stills = 0
    /// When the last `window.still` (PHONE-21) arrived, and the window's frame
    /// count at that moment: the phone then said the window has not changed
    /// since that frame (MCP-60's still route).
    private(set) var lastStillAt: TimeInterval?
    private var stillsAtSeq = 0
    /// The last still that came after the newest counted frame, if any.
    public var stillAfterFrame: TimeInterval? {
        guard let lastStillAt, stillsAtSeq >= frameClock.newest else { return nil }
        return lastStillAt
    }
    private var stallTimer: Timer?
    /// The local key monitor that gives the bar its keys before AppKit's own
    /// Tab handling (see `handleBarKey`).
    private var barKeyMonitor: Any?
    /// The picture's state (WIN-39): live, stalled, or the link's two down
    /// steps. One machine, whose presentation is the disconnection overlay.
    private(set) var picture = PictureState()
    var isStalled: Bool { picture.isStalled }
    /// The link is down: the bar's phone-side controls are dimmed, with the
    /// reason, so a click cannot vanish into a dead session (M3, item 8).
    public private(set) var phoneControlsOffline = false

    /// Phone ▸ Continue on Phone's request for this window (WIN-83): one
    /// `task.release` in flight at most, its deadline, and its refusal line.
    /// The driving code is StreamWindow+ContinueOnPhone.swift.
    @ObservationIgnored var continueOnPhone = ContinueOnPhoneMachine()
    @ObservationIgnored var continueOnPhoneTimeout: Task<Void, Never>?
    @ObservationIgnored var continueOnPhoneNotice: GlassPillView?
    @ObservationIgnored var continueOnPhoneNoticeTask: Task<Void, Never>?
    /// The refusal line is five seconds old news; a test shortens it.
    @ObservationIgnored var continueOnPhoneNoticeHold: Duration = .seconds(5)
    /// The deadline and the line's hold share one injected clock (PasteFlow's
    /// pattern): tests do not wait.
    @ObservationIgnored final var continueOnPhoneSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Read by the manager's per-window reconcile, so one window that missed
    /// the broadcast is fixed without touching the others.
    public var isLinkDown: Bool { picture.isLinkDown }

    /// The watchdog's rule: a live session, the window on screen, and a picture
    /// that is wanted (not paused, not Live Text, no cover). While it is false
    /// the clock is idle and any stall is dropped: a covered or paused picture
    /// has no "live" claim to be wrong about.
    open var expectsFrames: Bool {
        guard !isPaused, !liveText.isActive, !isLinkDown, !isOpening,
              let window, window.isVisible, !window.isMiniaturized,
              !isWindowOccluded else { return false }
        return true
    }

    /// Tests and the e2e replace the WindowServer's occlusion state (a test
    /// process cannot cover its own window, and the quiet e2e run may not put
    /// another app's window over it). nil means the real state.
    var occlusionVisibleOverride: Bool?

    /// The WindowServer's answer, with the test override on top. A covered
    /// window keeps its last frame on screen but is not a live picture: AppKit
    /// throttles an occluded app, so its silence says nothing about the phone.
    var isWindowOccluded: Bool {
        if let occlusionVisibleOverride { return !occlusionVisibleOverride }
        guard let window else { return true }
        return !window.occlusionState.contains(.visible)
    }

    /// The e2e's `occlude` command: the WindowServer state a quiet run cannot
    /// produce. Tests set `occlusionVisibleOverride` and drive the clock.
    public func setOcclusionVisible(_ visible: Bool?) {
        occlusionVisibleOverride = visible
        tickFrameWatchdog()
    }

    /// The mode was active at the last change, and the phone is paused for it.
    private var liveTextWasActive = false
    private var liveTextPaused = false
    /// The standard buttons' slots before the chrome moved them, as an x and a
    /// distance from the window's top edge (the titlebar's anchor).
    private var standardLightSlots: [NSWindow.ButtonType: (x: CGFloat, fromTop: CGFloat, size: NSSize)] = [:]
    /// The windowed frame to come back to: AppKit restores a standard
    /// titlebar's 28 pt even though this window's titlebar is hidden and clear,
    /// which would grow the window and its stream on every full-screen exit.
    private var windowedFrame: NSRect?
    private var resizeWork: DispatchWorkItem?  // gcd: the resize debounce, cancelled by the next resize
    private var closingFromRemote = false
    /// Folds the Immersive pill's dwell in; `pointerMoved` also schedules a hide.
    private var dwellTimer: Timer?
    /// The last pointer point in window coordinates: when the pill appears
    /// under a pointer that is resting in the hot zone, the hover over the
    /// phone ends without waiting for the next move.
    private var lastPointerWindowPoint: CGPoint?
    /// Rewrites the chrome state when the picture's own size changes, so the
    /// e2e's `video=` rect is the settled one, not the pre-answer rectangle.
    private var videoSizeObserver: NSObjectProtocol?

    public init(stream: UInt32, contentSize: NSSize, host: any StreamWindowHosting, styleKey: String?) {
        self.stream = stream
        self.stats = StreamStatsRecorder(stream: stream)
        self.host = host
        self.style = host.styleStore.style(forKey: styleKey)
        self.videoView = VideoLayerView(frame: NSRect(origin: .zero, size: contentSize))
        // `contentSize` is the stream's; the window adds the style's chrome
        // (WindowStyle.swift): Compact's AppKit title bar above the content,
        // or Framed's frame and Immersive's pill inside a content view that
        // fills the window under a transparent title bar.
        let window = StreamWindow(contentRect: NSRect(origin: .zero, size: style.contentSize(stream: contentSize)),
                                  styleMask: style.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The app sets this window's frame itself (a stream's size, a phone's
        // turn): the backstop leaves those frames to the delegate above.
        WindowFrameLimit.owns(window)
        window.acceptsMouseMovedEvents = true
        window.isOpaque = false
        window.setFrame(NSRect(origin: window.frame.origin, size: style.windowSize(stream: contentSize)), display: false)
        chrome = StreamChromeView(video: videoView, style: style)
        super.init(window: window)
        // The phone's encoder limits decide how the picture is drawn and what
        // the window asks for (ISS-39).
        videoView.encoder = host.phone?.encoder
        // The Mac strategy switches (ISS-40): read once when the window opens,
        // and again when it resizes. No key set is today's path.
        let openedWith = host.streamStrategy
        strategy = openedWith
        videoView.strategy = openedWith
        Log.video.notice("\(openedWith.windowLine(stream: stream), privacy: .public)")  // log-ok: closed strategy tokens and a stream id
        // The view's pending-fill rule must compare the phone's answer with the
        // same request `window.resize` carries, panel cap included (M2).
        videoView.requestedPixelsOverride = { [weak self] in self?.displayPixels() ?? .zero }
        videoSizeObserver = NotificationCenter.default.addObserver(
            forName: VideoLayerView.videoSizeDidChange, object: videoView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeChromeState() }
        }
        window.delegate = self
        window.customZoom = { [weak self] in self?.zoomAsLiveResize() ?? false }
        window.contentView = chrome
        // The cover's coming or going changes the windowed chrome's geometry
        // (WIN-11); the chrome already relaid out, the Immersive dwell follows.
        chrome.onCoverVisibilityChange = { [weak self] in
            self?.configureDwell()
            self?.writeChromeState()
        }
        // Where AppKit put the standard buttons before the chrome moves them;
        // the system's title bar gives them back (applyChromeConfig).
        captureStandardLights()
        applyChromeConfig(fullScreen: false)
        chrome.onBarPress = { [weak self] in
            self?.barPresses += 1
            self?.writeChromeState()
        }
        chrome.onLiveTextToggle = { [weak self] in self?.toggleLiveText() }
        chrome.liveTextDragProvider = { [weak self] in self?.liveText.dragFileURL() }
        chrome.setActions(barActions())
        chrome.handOverStrip.onDone = { [weak self] in self?.handOverDone() }
        refreshBarTitle()
        // The drop target and its hint ride over the picture (SHARE-11); z
        // above the stream, below the chrome's own controls.
        dropTargetBorder.isHidden = true
        videoView.layer?.addSublayer(dropTargetBorder)
        dropHintPill.alphaValue = 0
        videoView.addSubview(dropHintPill)
        // The overlay's setting before the first state write: the file reports it.
        videoView.showsTouches = host.showTouches
        opening = OpeningCover(startedAt: now())
        stateFile = host.chromeStateFile
        // `stateFile`'s observer does not run during init: start the e2e
        // refresh here as well, or the file stays at its first-line values.
        startStateRefresh()
        startOpeningCover()
        // Keep on Top: the choice remembered for this window's app (or the
        // Phone Mirror's), and the e2e's float hook (WIN-81).
        keepOnTopMachine = KeepOnTopMachine(forced: host.floatWindows)
        runKeepOnTop(.opened(keepOnTop: host.keepOnTopStore.isOn(forKey: keepOnTopKey)))
        writeChromeState()
        let mapper = InputMapper(stream: stream)
        mapper.videoRectProvider = { [weak self] in self?.videoView.videoRect() ?? .zero }
        mapper.locationProvider = { [weak self] event in
            self?.videoView.convert(event.locationInWindow, from: nil) ?? .zero
        }
        mapper.viewIsFlipped = { [weak self] in self?.videoView.isFlipped ?? false }
        mapper.videoSizeProvider = { [weak self] in self?.videoView.videoSize ?? .zero }
        mapper.escapeAllowed = { [weak self] in
            guard let window = self?.window else { return false }
            return window.isKeyWindow && window.attachedSheet == nil
        }
        // Live Text mode receives nothing: pointer, keys, scroll, hover and
        // trackpad all stop at the mapper (Esc leaves the mode instead).
        mapper.inputSuspended = { [weak self] in self?.frozen ?? false }
        mapper.onLiveTextEscape = { [weak self] in self?.exitLiveText(.escape) }
        mapper.onFrozenReturn = { [weak self] in self?.askAgain() }
        mapper.onStyleToggle = { [weak self] in self?.toggleStyle() }
        // Contigua's own menu items take their chords before the phone does
        // (MENU-15); an unclaimed ⌘ or ⌃ chord is the phone's (WIN-15).
        mapper.menuKeyEquivalent = { event in NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false }
        mapper.send = { [weak self] command in self?.handle(command) }
        // The bar's own keys, before the phone's: ⌃Tab takes the keyboard to
        // the bar, and while it is there the bar's keys never reach the phone
        // (MIRROR-13).
        mapper.barKey = { [weak self] event in self?.handleBarKey(event) ?? false }
        mapper.barKeyUp = { [weak self] event in self?.handleBarKey(event) ?? false }
        mapper.touchPointsChanged = { [weak self] points in self?.videoView.showTouchPoints(points) }
        mapper.hoverEnabled = { [weak self] in self?.host.hoverEnabled ?? false }
        // ⌘V's image flow: the phone writes the clip, one paste key, a pill.
        let paste = PasteFlow()
        paste.sendImage = { [weak self, weak paste] id, data, mime in
            guard let self else { return }
            if ClipImageSend.run(data, mime: mime, session: self.session, id: id, paste: true) {
                paste?.sent(id)
            } else {
                paste?.handle(.sendFailed(id))
            }
        }
        paste.sendKey = { [weak self] event in
            guard let self else { return }
            self.personSession().key(event, stream: self.stream)
        }
        paste.cancelImage = { [weak self] id in self?.session.clipImageAbort(id: id) }
        paste.share = { [weak self] data, mime in self?.sharePastedImage(data, mime: mime) }
        paste.pill = { [weak self] state in self?.setPastePill(state) }
        self.pasteFlow = paste

        // ⌘V with files is the drop path with this window's app as the target
        // (SHARE-17); an image takes the paste flow above.
        mapper.onPaste = { [weak self] paste in
            guard let self else { return false }
            switch paste {
            case .files(let urls):
                self.host.filesDropped(urls, targetPackage: self.dropTargetPackage)
                return true
            case .image(let data, let mime):
                guard !data.isEmpty, ClipImagePolicy.valid(mime: mime),
                      data.count <= ClipImagePolicy.maxBytes else { return false }
                self.startPaste(data: data, mime: mime)
                return true
            }
        }
        // ⇧⌘V shares the same content through the drop path (SHARE-16/17).
        mapper.onShareInstead = { [weak self] paste in
            guard let self else { return }
            switch paste {
            case .files(let urls):
                self.host.filesDropped(urls, targetPackage: self.dropTargetPackage)
            case .image(let data, let mime):
                self.sharePastedImage(data, mime: mime)
            }
        }
        // Esc leaves the paste pill before it can become the phone's Back.
        mapper.overlayKey = { [weak self] event in
            guard let self, event.keyCode == InputMapper.keyCodeEscape else { return false }
            if self.pasteFlow?.isPillVisible == true {
                self.pasteFlow?.dismiss()
                return true
            }
            // Continue on Phone's refusal line (WIN-83) goes before Back too.
            if self.isContinueOnPhoneNoticeVisible {
                self.dismissContinueOnPhoneNotice()
                return true
            }
            // The window's own standing notice (the handoff's "Opened fresh",
            // SHARE-10) takes Esc next; only a window that draws one answers.
            return self.handleOverlayEscape()
        }
        // A Dock shim's window: ⌘V is the host's pasteboard (SHARE-2). The
        // flow keeps its pills and its one paste key; the image goes from the
        // host and its progress comes back as `window.clipImageDone`.
        if host.handlesPasteRemotely {
            mapper.pasteIntent = { [weak self] share in self?.requestRemotePaste(share: share) }
            paste.shareRemotely = { [weak self] in self?.requestRemotePaste(share: true) }
        }
        mapper.secondaryClick = { [weak self] in self?.host.secondaryClick ?? .longPress }
        videoView.onDroppedFiles = { [weak self] urls in
            guard let self else { return }
            self.host.filesDropped(urls, targetPackage: self.dropTargetPackage)
        }
        videoView.takesOwnDrags = { [weak self] in self?.dropTargetPackage != nil }
        videoView.onDroppedDrag = { [weak self] drag in
            guard let self else { return }
            self.host.dropDragged(drag, targetPackage: self.dropTargetPackage)
        }
        // The target follows the drag (SHARE-11): the window draws it, and a
        // drop or an exit takes it away.
        videoView.onDragHoverChanged = { [weak self] hovering in
            self?.setDragHover(hovering)
        }
        videoView.onPointerDown = { [weak self] in self?.resetBarFocus() }
        videoView.onTouchDotsChanged = { [weak self] in self?.writeChromeState() }
        videoView.inputMapper = mapper
        videoView.macUIAtWindowPoint = { [weak self] point in
            guard let self else { return false }
            // Window point to the chrome's own space: the chrome decides for
            // clicks (hitTest) and hover alike (WIN-61).
            return self.chrome.ownsPoint(self.chrome.convert(point, from: nil))
        }
        videoView.onRequestKeyframe = { [weak self] in
            guard let self else { return }
            self.session.requestKeyframe(stream: self.stream)
        }
        videoView.onFrameEnqueued = { [weak self] ptsUs in
            guard let self else { return }
            self.stats.noteEnqueued(now: ProcessInfo.processInfo.systemUptime,
                                    ptsUs: ptsUs, offsetUs: self.host.clockOffsetUs)
            self.readBandIfDue()
        }
        videoView.onFrameDiscarded = { [weak self] reason in
            self?.stats.noteDiscarded(reason, now: ProcessInfo.processInfo.systemUptime)
        }
        videoView.onChainFed = { [weak self] in
            self?.stats.noteChainFed(now: ProcessInfo.processInfo.systemUptime)
        }
        videoView.onKeyFrame = { [weak self] nalTypes, codec in
            self?.stats.noteKeyFrame(nalTypes: nalTypes, codec: codec)
        }
        videoView.onCodecRefused = { [weak self] token in
            self?.codecRefused(token)
        }
        // One notice line per visible window every 5 s (ISS-40). Numbers only.
        let statsTimer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.logStats() }
        }
        RunLoop.main.add(statsTimer, forMode: .common)
        self.statsTimer = statsTimer
        videoView.liveText.onStateChange = { [weak self] state, reason in
            self?.liveTextChanged(state, reason)
        }
        // The picture watchdog's clock.
        let stall = Timer(timeInterval: FrameWatchdog.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickFrameWatchdog() }
        }
        RunLoop.main.add(stall, forMode: .common)
        stallTimer = stall
        startBarKeyMonitor()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only, never decoded from an archive

    deinit {
        densityPillTimer?.invalidate()
        stallTimer?.invalidate()
        openingTimer?.invalidate()
        settleTimer?.invalidate()
        stateTimer?.cancel()
        pageTimerTask?.cancel()
        pageNoticeTask?.cancel()
        if let barKeyMonitor { NSEvent.removeMonitor(barKeyMonitor) }
    }

    /// The defaults key this window's style is remembered under; nil while the
    /// window does not know the app it shows (a link window before the phone
    /// reports it). Written by every switch the window itself makes.
    open var styleKey: String? { nil }

    /// The defaults key this window's Keep on Top choice is remembered under
    /// (WIN-81): the app's package, the Phone Mirror's own key, or nil while
    /// the window does not know its app (nothing is remembered then).
    open var keepOnTopKey: String? { nil }

    /// The window kind's actions, at the bar's right end (the phone window's
    /// Back/Home/Recents, an app window's Back and "+"), also inside the
    /// immersive pill.
    open func headerActions() -> [HeaderAction] { [] }

    /// What the bar shows: the agent marker first while an agent owns the
    /// window (so Keep is reachable for as long as the agent's end would close
    /// it) or holds it (WIN-90), then the window kind's own actions.
    /// While a hand-over waits for the person (MCP-126) the marker is the
    /// waiting marker, whoever owns the window.
    public func barActions() -> [HeaderAction] {
        let waiting = host.handOverReason(stream) != nil
        guard waiting || AgentHold.isHeld(agentHold) || host.canKeep(stream) else { return headerActions() }
        return [.agent(waiting: waiting) { [weak self] in self?.showAgentMenu() }] + headerActions()
    }

    /// MCP-126: the band's "Your turn" strip and the bar's marker follow the
    /// window's hand-over.
    public func refreshHandOver() {
        guard !hasClosed else { return }
        chrome.setHandOver(host.handOverReason(stream))
        refreshHeaderActions()
    }

    /// The strip's Done: the person gives the window back (MCP-126).
    func handOverDone() {
        host.handOverDone(stream)
    }

    /// The agent marker's menu (WIN-90). On a window an agent owns: what
    /// happens when the agent is done, and Keep. On the person's window (theirs,
    /// the app's, or kept): that it stays, and no Keep.
    func agentMenu() -> NSMenu {
        let menu = NSMenu(title: "AI agent")
        menu.autoenablesItems = false
        let owned = host.canKeep(stream)
        let first = host.handOverReason(stream) != nil ? HandOverCopy.waitingLine : AgentMarker.usingLine
        for title in [first, owned ? AgentMarker.closesLine : AgentMarker.yoursLine] {
            let line = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
        }
        if owned {
            let keep = NSMenuItem(title: "Keep", action: #selector(keepFromAgent(_:)), keyEquivalent: "")
            keep.target = self
            keep.toolTip = "Keep this window open when the agent is done."
            menu.addItem(keep)
        }
        return menu
    }

    /// A click on the marker: its menu, under the marker.
    private func showAgentMenu() {
        guard let button = chrome.headerButton(for: .agent) else { return }
        agentMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
    }

    /// WIN-90: the person takes the window out of the agent's task.
    @objc func keepFromAgent(_ sender: Any?) {
        host.keep(stream)
    }

    /// One-click Back beside Live Text (WIN-22): the same action as ⌘[ and
    /// Navigate ▸ Back, so the same policy freezes it (frozen or offline).
    public func backAction() -> HeaderAction {
        .back { [weak self] in self?.navigateBack(nil) }
    }

    /// The bar's actions follow what they depend on (an app window's "+"
    /// follows its app's New item, WIN-27; a browser window's page capsule
    /// follows the app list and its request, WIN-84); the bar rebuilds only on
    /// a change, and the window's minimum follows a bar that grew or shrank.
    public func refreshHeaderActions() {
        let actions = barActions()
        guard HeaderBar.ordered(actions).map(\.signature) != chrome.actionSignatures else { return }
        let countChanged = actions.count != chrome.actionSignatures.count
        chrome.setActions(actions)
        if countChanged, !isPhoneMirror {
            window?.minSize = minimumWindowSize()
        }
        refreshMenuState()
        writeChromeState()
    }

    /// The window's minimum size in its style: the 320×240 stream floor,
    /// widened to fit the bar's controls beside the lights (WIN-22).
    public func minimumWindowSize() -> NSSize {
        HeaderBar.minimumWindowSize(floor: style.windowSize(stream: NSSize(width: 320, height: 240)),
                                    actions: barActions())
    }

    /// What the bars name (Compact, Framed, full screen): an app window's app, the Mirror's phone, or
    /// an adopted app for a link/handoff; nil hides the title (WIN-68).
    open var barTitle: String? { nil }

    /// The bar's name follows every retitle path (the phone's nickname, the
    /// app list, a task, an adopted package). The active phone's display name
    /// rides it as a suffix: "<App> (<phone>)".
    public func refreshBarTitle() {
        chrome.setBarTitle(barTitle, phone: host.phoneName)
    }

    // MARK: Opening cover

    /// The cover is up from the open: its clock moves it from the opening
    /// state to the slow one at 5 s and to the failure at 20 s; the first
    /// frame, the phone's refusal and Cancel are the other events.
    private func startOpeningCover() {
        guard wearsCover else { return }
        chrome.openingCover.onCancel = { [weak self] in self?.cancelOpening() }
        chrome.openingCover.onClose = { [weak self] in self?.window?.close() }
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
        // The cover is a frozen mode from the open (WIN-11): the bar's
        // phone-side controls (an app window's Back and "+") start dimmed.
        chrome.setFrozen(frozen)
        startOpeningTimer()
    }

    private func startOpeningTimer() {
        openingTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickOpeningCover() }
        }
        RunLoop.main.add(timer, forMode: .common)
        openingTimer = timer
    }

    private func tickOpeningCover() {
        guard isOpening else {
            openingTimer?.invalidate()
            openingTimer = nil
            return
        }
        guard let actions = opening.handle(.tick(now()), at: now()) else { return }
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
        writeChromeState()
        run(actions)
    }

    /// The title and the failure's wording use the phone's display name.
    private var openingPhone: String { host.phoneName }

    /// The app's label or the phone's name arrived while the cover is up: the
    /// title says it now instead of at the next phase change.
    public func refreshOpeningCover() {
        guard wearsCover, opening.isUp else { return }
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
    }

    private func showOpeningPhase() {
        let display = OpeningCover.display(openingPhase, name: openingName,
                                           phone: openingPhone, phoneMode: openingIsPhone)
        // No frame is held before the first one, so the shared cover uses its
        // last picture's colours (none yet) or black (WIN-65).
        chrome.openingCover.show(display, icon: openingIcon, heldFrame: videoView.copyDisplayedFrame(),
                                 offline: parkedOffline)
        // The cover is a frozen mode: the bar's phone-side controls dim with
        // it, from the first moment to a refusal (WIN-22, item M9).
        updateFrozen()
    }

    /// The stream's first frame arrived (WindowManager); once per window.
    /// Every window notes it, whether or not it wears the opening cover: a
    /// link window has none, and MCP-21's `opening` is "no first frame yet"
    /// (#255).
    public func noteFirstFrame() {
        guard !firstFrameNoted else { return }
        firstFrameNoted = true
        // A live picture is what lets Phone ▸ Continue on Phone act (WIN-83);
        // a window without a cover never passes through `updateFrozen` here.
        if window?.isKeyWindow ?? false { refreshMenuState() }
        let at = now()
        guard wearsCover, let actions = opening.handle(.firstFrame, at: at) else { return }
        openingTimer?.invalidate()
        openingTimer = nil
        openingPhase = nil
        showOpeningPhase()
        let ms = max(0, at - opening.startedAt) * 1000
        Log.video.notice("stream \(self.stream, privacy: .public): first frame \(String(format: "%.1f", ms), privacy: .public) ms after open, opening cover off")
        updateFrozen()
        tickFrameWatchdog()
        run(actions)
        // A window that has stopped opening frees its app's "+" on every
        // window of that app (WIN-27's "Opening on your phone…").
        host.refreshNewWindowActions()
    }

    /// Cancel on the slow cover: closing the window cancels the open on the
    /// phone too (its `window.close`), so the phone does not keep launching.
    func cancelOpening() {
        guard wearsCover, let actions = opening.handle(.cancel, at: now()) else { return }
        Log.video.notice("stream \(self.stream, privacy: .public): opening cancelled by the person")
        run(actions)
    }

    /// The phone refused the open (an `error` code): the cover greys out, says
    /// why once and offers Close alone. A code the cover cannot explain has no
    /// reason line; nothing is resent.
    public func refuseOpening(_ code: String) {
        guard wearsCover, let actions = opening.handle(.refused(code), at: now()) else { return }
        openingTimer?.invalidate()
        openingTimer = nil
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
        writeChromeState()
        updateFrozen()
        Log.video.notice("stream \(self.stream, privacy: .public): opening refused")
        run(actions)
    }

    /// The window has no stream any more, or never got one, and stays under the
    /// cover for the person (StreamWindow+Parked.swift). What a dropped link
    /// ends, this ends too: Live Text, a page request, a release.
    func park(_ event: OpeningCover.Event) {
        guard !hasClosed, let actions = opening.handle(event, at: now()) else { return }
        wasParked = true
        if opening.movedTo != nil { lostItsApp = true }
        chrome.openingCover.onAskAgain = { [weak self] in self?.askAgain() }
        openingTimer?.invalidate()
        openingTimer = nil
        liveText.exit(.disconnect)
        stepPage(.disconnected)
        runContinueOnPhone(.linkDown)
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
        tickFrameWatchdog()
        let state = OpeningCover.label(opening.state)
        Log.video.notice("stream \(self.stream, privacy: .public): parked \(state, privacy: .public)")  // log-ok: a closed state token
        if let words = OpeningCover.announcement(openingPhase, name: openingName) { announceParked(words) }
        run(actions)
        host.refreshNewWindowActions()
    }

    /// The parked window asks the phone again: the opening cover from its
    /// first second, on the same stream id (`askAgain`).
    func reopenParked() -> Bool {
        guard let actions = opening.handle(.askAgain, at: now()) else { return false }
        Log.video.notice("stream \(self.stream, privacy: .public): asked for again")
        firstFrameNoted = false
        host.streamReopens(stream)
        chrome.openingCover.onCancel = { [weak self] in self?.cancelOpening() }
        chrome.openingCover.onClose = { [weak self] in self?.window?.close() }
        openingPhase = opening.phase(at: now())
        showOpeningPhase()
        startOpeningTimer()
        run(actions)
        host.refreshNewWindowActions()
        return true
    }

    /// One `window.open` for a stream the phone does not have: nothing of the
    /// ended one is owed an answer, and the new one starts unpaused.
    private func reopenStream() {
        resizes = ResizeCoalescer()
        resizeSentAt = nil
        settleTimer?.invalidate()
        settleTimer = nil
        if isPaused {
            isPaused = false
            videoView.isPaused = false
            stats.notePaused(false, now: ProcessInfo.processInfo.systemUptime)
        }
        sendOpen(take: true)
        reevaluatePause()
    }

    /// A VIDEO_CONFIG named a codec this Mac cannot decode (WIN-60). The
    /// bytes never reach a decoder; the window shows its existing refusal:
    /// the opening cover while it opens, a closed window once the picture is
    /// live. Never the stall overlay: the phone is not stuck.
    func codecRefused(_ token: String) {
        Log.video.notice("stream \(self.stream, privacy: .public) codec \(token, privacy: .public) refused")  // log-ok: closed codec token
        if isOpening {
            refuseOpening("codec_unsupported")
        } else {
            window?.close()
        }
    }

    /// Runs the machine's actions: the transition never touches a window.
    private func run(_ actions: [OpeningCover.Action]) {
        for action in actions {
            switch action {
            case .closeWindow:
                window?.close()
            case .reopen:
                reopenStream()
            }
        }
    }

    /// The chrome state's `loading=`: 1 while the cover is up, failed when it
    /// gave up or the phone refused, 0 once the frame is in (or for a window
    /// with no cover).
    private var openingState: String {
        guard wearsCover else { return "0" }
        switch opening.phase(at: now()) {
        case .opening?, .slow?: return "1"
        case .failed?: return "failed"
        case .noRoom?: return "no_room"
        case .moved?: return "moved"
        case nil: return "0"
        }
    }

    /// The cover's buttons, as the view shows them: `none`, `cancel`, `close`,
    /// `try_again` or `bring_here`. The e2e's proof that a failure cannot be asked again.
    private var openingButtons: String {
        guard wearsCover, let phase = opening.phase(at: now()) else { return "none" }
        switch phase {
        case .opening: return "none"
        case .slow: return "cancel"
        case .failed: return "close"
        case .noRoom: return "try_again"
        case .moved: return "bring_here"
        }
    }

    /// The cover's phase on screen: opening, slow, failed, no_room, moved, 0
    /// for no cover.
    private var openingCoverPhase: String {
        guard wearsCover, let phase = opening.phase(at: now()) else { return "0" }
        switch phase {
        case .opening: return "opening"
        case .slow: return "slow"
        case .failed: return "failed"
        case .noRoom: return "no_room"
        case .moved: return "moved"
        }
    }

    // MARK: Bar keyboard focus

    /// ⌃Tab, ←/→, Tab, Return, Space and Esc while the bar has the keyboard
    /// (MIRROR-13). True when the bar took the event: it never reaches the
    /// phone. Keys the machine ignores in that state are still the bar's, so a
    /// focused bar cannot type on the phone by accident.
    ///
    /// Called from a local key monitor, before AppKit's own Tab and key-view
    /// handling (a Mac with Full Keyboard Access on takes Tab in the window's
    /// focus machinery, so it never reaches the view's keyDown), and from the
    /// mapper for an event the monitor let through.
    func handleBarKey(_ event: NSEvent) -> Bool {
        guard let barEvent = BarFocus.event(keyCode: event.keyCode,
                                            control: event.modifierFlags.contains(.control),
                                            shift: event.modifierFlags.contains(.shift))
        else { return false }
        // A release is the bar's only while the bar has the focus: the phone
        // must never see an up without its down.
        if event.type == .keyUp { return barFocus.isOnBar }
        let before = barFocus
        let routing = barFocus.route(barEvent, focusable: chrome.focusableBarIndices)
        if barFocus != before {
            let fromIndex = before.index ?? -1
            let toIndex = barFocus.index ?? -1
            Log.video.notice("bar focus: from=\(fromIndex, privacy: .public) to=\(toIndex, privacy: .public)")
        }
        applyBarFocus(routing.action)
        return routing.consumed
    }

    /// The local monitor that sees the bar's keys first (MIRROR-13).
    private func startBarKeyMonitor() {
        guard barKeyMonitor == nil else { return }
        barKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
            [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow else { return event }
            return self.handleBarKey(event) ? nil : event
        }
    }

    /// The ring follows the machine, and Return/Space run the button it names
    /// (the action the mouse runs, through the same policy gate).
    private func applyBarFocus(_ action: BarFocus.Action?) {
        switch action {
        case .focus(let index):
            chrome.setBarFocus(index)
            writeChromeState()
        case .picture:
            chrome.setBarFocus(nil)
            writeChromeState()
        case .press(let index):
            guard let action = chrome.barAction(at: index),
                  HeaderActionPolicy.state(action, frozen: frozen,
                                           offline: phoneControlsOffline).enabled else { return }
            Log.video.notice("bar focus: press \(index, privacy: .public)")
            action.perform()
        case nil:
            // No transition: the ring is where the machine already put it.
            chrome.setBarFocus(barFocus.index)
        }
    }

    /// A click on the picture, or the window losing the keyboard, gives it back
    /// to the phone: the bar's ring goes.
    func resetBarFocus() {
        guard barFocus.isOnBar else { return }
        barFocus = BarFocus()
        chrome.setBarFocus(nil)
        writeChromeState()
        Log.video.notice("bar focus: from=\(-1, privacy: .public) to=\(-1, privacy: .public) (reset)")
    }

    // MARK: Compact's band (WIN-69, #147)

    /// When the band is read: on shown frames, at most once a second.
    private var bandClock = BandSampleClock()
    private static let bandQueue = DispatchQueue(label: "contigua.band", qos: .utility)  // gcd: one Core Image read off the main thread

    /// A frame was shown: read the band's mean when it is due, off the main
    /// thread, and hand it to the chrome. Frames are the clock: a still
    /// picture is never read again, and no band (another style, full screen,
    /// the cover) reads nothing.
    private func readBandIfDue() {
        let fraction = chrome.bandSampleFraction
        guard fraction > 0, bandClock.shouldSample(now: ProcessInfo.processInfo.systemUptime) else { return }
        guard let buffer = videoView.copyDisplayedFrame() else {
            bandClock.finished()
            return
        }
        let width = CGFloat(CVPixelBufferGetWidth(buffer))
        let rows = max(CGFloat(CVPixelBufferGetHeight(buffer)) * fraction, 1)
        let rect = CGRect(x: 0, y: 0, width: width, height: rows.rounded(.up))
        Self.bandQueue.async { [weak self] in
            let sample = BandReader.sample(buffer, rect: rect)
            DispatchQueue.main.async {  // gcd: the chrome is main-thread only
                guard let self else { return }
                self.bandClock.finished()
                if let sample, self.chrome.bandSampleFraction > 0 { self.chrome.applyBandSample(sample) }
            }
        }
    }

    /// A new picture under the band (a style, size or config change): the
    /// next shown frame is read at once.
    private func bandPictureChanged() {
        bandClock.reset()
    }

    // MARK: Style switching

    /// View ▸ Window Style's switch (and the scripted driver's toggle): the
    /// window grows or shrinks by the bar above the stream (the stream keeps its place;
    /// `WindowStyle.frame` nudges it down when the bar would poke above the
    /// screen), the choice is remembered under this window's key. In full
    /// screen only the memory moves: the layout applies on exit (no bar there
    /// in either style).
    public func setStyle(_ next: WindowStyle) {
        guard let window, next != style else { return }
        let fullScreen = isFullScreen
        let previous = style
        style = next
        if !fullScreen {
            let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect.zero
            let target = previous.frame(switchedTo: next, current: window.frame, visible: visible)
            applyChromeConfig(fullScreen: false)
            window.setFrame(target, display: true)
        }
        if let key = styleKey { host.styleStore.set(style, forKey: key) }
        refreshMenuState()
        chrome.setStyle(style)
        if !fullScreen { applyChromeConfig(fullScreen: false) }
        bandPictureChanged()
        configureDwell()
        layoutDropTarget()
        writeChromeState()
    }

    /// The menu selectors (View ▸ Window Style's radio items).
    @objc func useFramedStyle(_ sender: Any?) { setStyle(.framed) }
    @objc func useCompactStyle(_ sender: Any?) { setStyle(.compact) }
    @objc func useImmersiveStyle(_ sender: Any?) { setStyle(.immersive) }

    /// View ▸ Toggle Window Style (⌥⌘F); the scripted driver's toggle is the
    /// same action. The cycle walks the picker's order: Framed, Compact,
    /// Immersive, then Framed again.
    @objc public func toggleStyleMenuAction(_ sender: Any?) { toggleStyle() }

    public func toggleStyle() {
        setStyle(style.next)
    }
    /// A link or handoff window learned the app it shows: the stored choice
    /// for that package now applies (a no-op when it agrees).
    public func reapplyStoredStyle() {
        guard let key = styleKey else { return }
        let stored = host.styleStore.style(forKey: key)
        if stored != style { setStyle(stored) }
    }

    // MARK: Keep on Top (WIN-81)

    /// The window's level: its choice, the float hook and full screen.
    private(set) var keepOnTopMachine = KeepOnTopMachine()

    /// Window ▸ Keep on Top's check for this window.
    var keepOnTop: Bool { keepOnTopMachine.keepOnTop }

    /// One transition; the level is written only when it changes, and the
    /// log line carries closed tokens and the stream id (R-PRIV-1).
    private func runKeepOnTop(_ event: KeepOnTopMachine.Event) {
        let before = keepOnTopMachine.name
        for action in keepOnTopMachine.handle(event) {
            switch action {
            case .applyLevel(let level):
                window?.level = level == .floating ? .floating : .normal
            }
        }
        guard keepOnTopMachine.name != before else { return }
        Log.video.notice("stream \(self.stream, privacy: .public) level: \(before, privacy: .public) --\(KeepOnTopMachine.name(of: event), privacy: .public)--> \(self.keepOnTopMachine.name, privacy: .public)")  // log-ok: a stream id and closed machine tokens
    }

    /// Window ▸ Keep on Top (⌥⌘T): this window floats above the Mac's other
    /// windows, or stops; the choice is remembered for its app (or the Phone
    /// Mirror) for the next open. Other open windows of the app keep theirs.
    func setKeepOnTop(_ on: Bool) {
        guard on != keepOnTop else { return }
        runKeepOnTop(.setKeepOnTop(on))
        host.keepOnTopStore.set(on, forKey: keepOnTopKey)
        refreshMenuState()
    }

    public func toggleKeepOnTop() { setKeepOnTop(!keepOnTop) }

    /// A link or handoff window learned the app it shows: that package's
    /// stored Keep on Top applies (a no-op when it agrees). Nothing is
    /// written: the choice made before is the window's own.
    public func reapplyStoredKeepOnTop() {
        guard let key = keepOnTopKey else { return }
        let stored = host.keepOnTopStore.isOn(forKey: key)
        guard stored != keepOnTop else { return }
        runKeepOnTop(.setKeepOnTop(stored))
        refreshMenuState()
    }

    // MARK: Dwell (the Immersive pill's driver)

    /// The pointer feed that watches the window for the Immersive hot zone.
    private var dwellMonitors: [Any] = []
    private var lastPillShown = false
    /// The chrome stays up by the Always Visible choice (not by a dwell).
    private var chromeAlwaysVisible = false

    /// Only an Immersive non-fullscreen window with no cover dwells; the feed
    /// stops otherwise and any shown pill is taken away. With Always Visible
    /// there is no dwell at all: the lights and the capsules stay up.
    private func configureDwell() {
        let immersive = style == .immersive && !isFullScreen && !chrome.openingCover.isShowing
        let always = ImmersiveChrome.alwaysVisible(host.revealDelay)
        chromeAlwaysVisible = immersive && always
        if immersive && ImmersiveChrome.usesDwell(alwaysVisible: always) {
            dwell = DwellPill(zone: CGRect(origin: .zero, size: DwellChrome.hotZone), pill: chrome.pillStreamRect,
                              dwell: host.revealDelay.seconds)
            startDwellFeed()
            chrome.setPill(false)
            lastPillShown = false
        } else if chromeAlwaysVisible {
            stopDwellFeed()
            dwell = DwellPill(dwell: host.revealDelay.seconds)
            lastPillShown = true
            chrome.setPill(true)
        } else {
            stopDwellFeed()
            dwell = DwellPill(dwell: host.revealDelay.seconds)
            chrome.setPill(false)
            lastPillShown = false
        }
        chrome.placeTrafficLights()
    }

    func startDwellFeed() {
        guard dwellMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.pointerMoved(toScreen: NSEvent.mouseLocation)
            return event
        }) { dwellMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.pointerMoved(toScreen: NSEvent.mouseLocation)
        }) { dwellMonitors.append(global) }
    }

    func stopDwellFeed() {
        dwellMonitors.forEach(NSEvent.removeMonitor)
        dwellMonitors = []
        dwellTimer?.invalidate()
        dwellTimer = nil
    }

    public func pointerMoved(toScreen point: NSPoint) {
        guard let window, window.isVisible, style == .immersive, !isFullScreen,
              !chrome.openingCover.isShowing else { return }
        pointerMoved(toWindowPoint: window.convertPoint(fromScreen: point))
    }

    /// Settings → General "Show controls after" / View ▸ Hide Controls
    /// changed: a switch into or out of Always Visible reconfigures the
    /// Immersive chrome; another delay re-times a rest already running (a
    /// shorter one can show the pill at once). Only Immersive dwells.
    public func setRevealDelay(_ delay: RevealDelay) {
        if style == .immersive {
            let always = ImmersiveChrome.alwaysVisible(delay)
            // Into or out of Always Visible: whether a dwell exists at all
            // changed, so reconfigure. Another delay only re-times the rest.
            if always || chromeAlwaysVisible {
                configureDwell()
                return
            }
            guard dwell.dwell != delay.seconds else { return }
            dwell.setDwell(delay.seconds)
            refreshDwell()
        }
    }

    /// Folds the dwell's time in now; also what the show/hide timers call.
    private func refreshDwell() {
        dwell.update(now: now())
        dwellTimer?.invalidate()
        dwellTimer = nil
        if let hideAt = dwell.hideAt {
            let timer = Timer(timeInterval: max(hideAt - now(), 0), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDwell() }
            }
            RunLoop.main.add(timer, forMode: .common)
            dwellTimer = timer
        } else if !dwell.shown, let start = dwell.restStart {
            let timer = Timer(timeInterval: max(start + dwell.dwell - now(), 0), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDwell() }
            }
            RunLoop.main.add(timer, forMode: .common)
            dwellTimer = timer
        }
        if dwell.shown != lastPillShown {
            lastPillShown = dwell.shown
            chrome.setPill(dwell.shown)
            // The pill came up under a pointer that has not moved: it is Mac
            // UI now, so the phone's hover ends here rather than at the next
            // move (ISS-49).
            if dwell.shown, let point = lastPointerWindowPoint {
                videoView.hoverPointerMoved(toWindowPoint: point)
            }
        }
        writeChromeState()
    }

    // MARK: Full screen (WIN-14)

    /// Tests and the chrome state can drive full screen without a Space
    /// switch (a test process must not change the person's Space).
    var fullScreenOverride: Bool?

    /// True in native full screen, or its test override.
    private var isFullScreen: Bool {
        fullScreenOverride ?? (window?.styleMask.contains(.fullScreen) ?? false)
    }

    /// The unit tests' path into full screen: the delegate's own calls,
    /// without AppKit's Space switch.
    func simulateFullScreenForTesting(_ on: Bool) {
        fullScreenOverride = on
        let note = Notification(name: on ? NSWindow.willEnterFullScreenNotification : NSWindow.willExitFullScreenNotification)
        if on {
            windowWillEnterFullScreen(note)
            windowDidEnterFullScreen(note)
        } else {
            windowWillExitFullScreen(note)
            windowDidExitFullScreen(note)
        }
    }

    // MARK: The agent's phone shape (MCP-100, MCP-101)

    /// The phone shape an agent's open gave this window; nil for a person's
    /// window and from the hand-back on.
    public private(set) var agentShape: AgentWindowShape?
    private(set) var agentShapeHold = AgentShapeHold.ordinary
    /// The app's own resize to the shape: not the person's.
    private var applyingAgentShape = false

    /// MCP-100: open at the phone's shape. Called before `present()`, so the
    /// window neither reads nor writes the package's remembered frame.
    public func takeAgentShape(_ shape: AgentWindowShape) {
        agentShape = shape
        agentShapeHold = .phone
        guard let window else { return }
        applyingAgentShape = true
        defer { applyingAgentShape = false }
        let size = style.windowSize(stream: shape.points)
        let top = window.frame.maxY
        window.setFrame(NSRect(x: window.frame.minX, y: top - size.height,
                               width: size.width, height: size.height), display: false)
    }

    /// MCP-101: one event into the hand-back machine.
    public func agentShapeEvent(_ event: AgentShapeHold.Event) {
        let (next, actions) = AgentShapeHold.step(agentShapeHold, event)
        agentShapeHold = next
        for action in actions {
            switch action {
            case .handBack:
                agentShape = nil
                Log.video.info("stream \(self.stream, privacy: .public): phone shape handed back")  // log-ok: an id
            }
        }
    }

    // MARK: Sizing

    /// Where this window's sends go: nowhere while it is parked, because the
    /// phone has no such stream (WIN-93: nothing is sent, a close included).
    public var session: any StreamSessionSink { isParked ? SilentSessionSink.shared : host.session }

    /// The stream in points: the window minus the style's bar, whether the bar
    /// shows or not. This is what the virtual display is sized from.
    public func videoBounds() -> CGSize {
        guard let window, let chrome = window.contentView as? StreamChromeView else { return .zero }
        return style.streamSize(content: chrome.bounds.size, fullScreen: isFullScreen)
    }

    /// Virtual-display pixels for the video area: the window's exact backing
    /// pixels inside the phone's encoder limits (ISS-39), or at most the panel's
    /// pixels on a scaled display when `stream.pixels=panel` (M2).
    open func displayPixels() -> CGSize {
        // MCP-100: a phone-shape window asks for the phone's shape.
        if let agentShape { return agentShape.pixels }
        guard let window else { return .zero }
        let cap = strategy.pixels == .panel ? panelFactor(for: window.screen) : 1
        return VideoSize.displayPixels(bounds: videoBounds(), backingScale: Double(window.backingScaleFactor),
                                       encoder: host.phone?.encoder, panelFactor: cap)
    }

    /// The display's cap, cached per display and backing size: `requestedPixels`
    /// asks during a live resize, and the mode list must not be rebuilt then.
    private var panelCache: (displayID: CGDirectDisplayID, backingWidth: Int, factor: Double)?

    private func panelFactor(for screen: NSScreen?) -> Double {
        guard let values = PanelCap.values(for: screen) else { return 1 }
        if let panelCache, panelCache.displayID == values.displayID,
           panelCache.backingWidth == values.backingWidth {
            return panelCache.factor
        }
        let factor = PanelCap.factor(panelWidth: values.panelWidth, backingWidth: values.backingWidth)
        panelCache = (values.displayID, values.backingWidth, factor)
        return factor
    }

    open func dpi() -> Double {
        if let agentShape { return Double(agentShape.dpi) }
        guard window != nil else { return 160 * density }
        return VideoSize.dpi(pixels: displayPixels(), bounds: videoBounds(), density: density)
    }

    /// Asks the phone for this window's stream. `take`: a person wants the app
    /// here, so the phone may move it from another Mac's window (WIN-92, WIN-94).
    open func sendOpen(take: Bool) {}
    public final func sendOpen() { sendOpen(take: true) }
    /// The window closed: what the phone is told, before it is forgotten.
    func sendClose() { session.closeWindow(stream: stream) }
    /// Reapply the window's title after the phone's display name changed.
    open func retitle() {}

    /// The window's resize requests, coalesced: one in flight, at most one
    /// waiting (ResizeCoalescer). A person's burst of ⌘+/⌘- presses used to
    /// send every value, and every request re-attaches the phone's encoder.
    private var resizes = ResizeCoalescer()

    /// How long the Mac waits for the phone to answer one resize before it
    /// counts it settled (ResizeCoalescer `.settleTimeout`). The NFR stall limit
    /// (`density_burst_stall_ms`), the same 1.5 s the window's own "Not
    /// responding" rule uses. A bound on a protocol wait, not a debounce of
    /// layout input: a request still goes out the moment the machine allows.
    static let resizeSettleTimeout: TimeInterval = FrameWatchdog.staleAfter

    /// Posts `.settleTimeout` while a request is in flight; restarted by every
    /// send and dropped when nothing is in flight.
    private var settleTimer: Timer?
    /// The stall was said once for this window: a phone that never answers must
    /// not fill the log with the same line.
    private var resizeStallLogged = false
    /// When the in-flight resize request went out, for the ack's own latency.
    private var resizeSentAt: TimeInterval?

    private func resizeRequest() -> ResizeRequest {
        let pixels = displayPixels()
        return ResizeRequest(w: Int(pixels.width), h: Int(pixels.height),
                             dpi: Int(dpi().rounded()))
    }

    func sendResize() {
        #if PD_TEST_HOOKS
        // Every coalescer event is applied on main (WindowManager.handleVideo
        // hops): the window's view state is main-thread state.
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
        // A resize is the other moment the switches are read (ISS-40).
        refreshStreamStrategy()
        send(resizes.apply(.request(resizeRequest())))
    }

    /// Reads the profile's strategy keys again and hands them to the view: the
    /// presenter (M1) and the pixel cap (M2) apply from the next request. No key
    /// set is today's path.
    private func refreshStreamStrategy() {
        strategy = host.streamStrategy
        videoView.strategy = strategy
    }

    /// The phone answered a resize: its `window.resize.ack`, or the
    /// VIDEO_CONFIG that follows one. The value that waited goes out now.
    public func resizeSettled(_ request: ResizeRequest? = nil) {
        #if PD_TEST_HOOKS
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
        guard let settled = request ?? resizes.inFlight else { return }
        send(resizes.apply(.settled(settled)))
    }

    private func send(_ actions: [ResizeCoalescer.Action]) {
        for action in actions {
            switch action {
            case .send(let request):
                resizeSentAt = now()
                session.resizeWindow(stream: stream, width: request.w, height: request.h,
                                     dpi: Double(request.dpi))
                armSettleTimer()
            }
        }
        if resizes.inFlight == nil {
            settleTimer?.invalidate()
            settleTimer = nil
        }
    }

    /// The ms from the resize request this ack settles to the ack; nil when
    /// none is in flight. The ack's log line reads it once.
    public func takeResizeAckMs() -> Double? {
        guard let sent = resizeSentAt else { return nil }
        resizeSentAt = nil
        return max(0, now() - sent) * 1000
    }

    private func armSettleTimer() {
        settleTimer?.invalidate()
        let timer = Timer(timeInterval: Self.resizeSettleTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settleTimedOut() }
        }
        RunLoop.main.add(timer, forMode: .common)
        settleTimer = timer
    }

    /// The phone did not answer in time: the machine counts the request as
    /// settled and sends what waited (a phone that predates the ack sends none,
    /// and a paused or refused resize carries no new CONFIG either).
    private func settleTimedOut() {
        settleTimer = nil
        guard resizes.inFlight != nil else { return }
        resizeSentAt = nil
        if !resizeStallLogged {
            resizeStallLogged = true
            Log.video.notice("stream \(self.stream, privacy: .public): resize unanswered, moving on")
        }
        send(resizes.apply(.settleTimeout))
    }

    /// Programmatic stream size change (test hook); the top-left stays put.
    public func setContentSize(_ streamSize: NSSize) {
        guard let window else { return }
        let size = style.windowSize(stream: streamSize)
        let top = window.frame.maxY
        window.setFrame(NSRect(x: window.frame.minX, y: top - size.height, width: size.width, height: size.height),
                        display: true)
    }

    // MARK: Presence

    /// Where this window opens: the frame it had last time, else a cascade
    /// step from the previous stream window (never on top of the Deck). An
    /// added window of an app opens where the caller placed it, 28 pt from the
    /// app's front window (WIN-13).
    public func present(activate: Bool = true) {
        if let window {
            if let placed = placementOverride {
                window.setFrame(host.clampedToScreen(placed), display: false)
            } else if remembersFrame,
                      let saved = host.savedFrame(forKey: frameKey),
                      saved.size.width >= 240, saved.size.height >= 160 {
                window.setFrame(openingFrame(host.clampedToScreen(saved)), display: false)
            } else {
                window.setFrameTopLeftPoint(host.nextCascadeOrigin(for: window))
            }
        }
        // MCP-127: an agent's hidden open is never ordered on screen; the
        // agent hold keeps it live through the call that opens it.
        agentVisibility = AgentWindowVisibility.opened(hidden: host.openHidden, asker: host.frontAsker)
        if isAgentHidden { agentCalled() }
        // WIN-2: a person's open makes the window key and activates; an
        // agent's (MCP-125) only orders it in front.
        let front = isAgentHidden ? []
            : WindowFront.steps(asker: host.frontAsker, miniaturized: false, activate: activate)
        host.bringFront(self, steps: front.filter { $0 != .activateApp })
        if let forced = ProcessInfo.processInfo.environment["PD_APPEARANCE"], let window {
            // Debug-only (bisect/screenshot runs): force the window's look.
            window.appearance = NSAppearance(named: forced == "light" ? .aqua : .darkAqua)
        }
        captureStandardLights()
        chrome.placeTrafficLights()
        configureDwell()
        if host.floatWindows, !isAgentHidden { window?.orderFrontRegardless() }
        window?.makeFirstResponder(videoView)
        if front.contains(.activateApp) { host.bringFront(self, steps: [.activateApp]) }
        // M2 with the switch on: what the display reports and what the cap did,
        // once per window. Numbers only (R-PRIV-1).
        if strategy.pixels == .panel, let screen = window?.screen,
           let values = PanelCap.values(for: screen) {
            let cap = panelFactor(for: screen)
            Log.video.info("stream \(self.stream, privacy: .public) mac pixels: panel=\(values.panelWidth, privacy: .public) backing=\(values.backingWidth, privacy: .public) cap=\(String(format: "%.3f", cap), privacy: .public)")  // log-ok: sizes and a ratio
        }
    }

    /// Frames are remembered per app (or "phone") in the profile's defaults.
    open var frameKey: String { "stream" }

    /// The frame a window opens at from its remembered one. A window kind whose
    /// shape belongs to the phone re-shapes it (the mirror, ISS-63).
    open func openingFrame(_ frame: NSRect) -> NSRect { frame }

    /// Whether this window's frame is remembered for its subject. Only an
    /// app's first window is: an added window cascades from it and forgets its
    /// own place (WIN-13).
    var remembersFrame: Bool { agentShape == nil }

    /// Where this window opens when a caller placed it relative to another (an
    /// added window of an app): read by `present()` (WIN-13).
    var placementOverride: NSRect? { nil }

    public func windowDidMove(_ notification: Notification) { rememberFrame() }

    private func rememberFrame() {
        // Never the screen-sized frame full screen moves the window to: the
        // next open would come back too big. A resize in progress (a drag's
        // steps, a zoom's animation) is not a frame to come back to either:
        // its end remembers the settled one. An added window of an app is not
        // the app's frame either (WIN-13).
        guard remembersFrame, let window, window.isVisible, !closingFromRemote, !isLiveResizing,
              !window.styleMask.contains(.fullScreen), windowedFrame == nil else { return }
        host.saveFrame(window.frame, forKey: frameKey)
    }

    /// Why this window is closing, for WIN-88's focus rule: the person
    /// unless the phone or a close of every window says otherwise.
    @ObservationIgnored public var closeFocusCause: CloseFocusCause = .person

    /// The phone closed the stream (`cause` `.remote`), or every window closes
    /// at once (`.bulk`): the window closes without sending `window.close`.
    public func closeFromRemote(cause: CloseFocusCause = .remote) {
        closingFromRemote = true
        closeFocusCause = cause
        window?.close()
    }

    open func windowWillClose(_ notification: Notification) {
        hasClosed = true
        runHold(.windowClosed)
        stepPage(.windowClosed)
        closePageNotice()
        // A release in flight ends with the window, whatever closed it: a late
        // answer finds the machine closed (WIN-83).
        continueOnPhoneWindowClosed()
        liveText.exit(.close)
        stopZoomAnimation()
        openingTimer?.invalidate()
        openingTimer = nil
        // One complete line for the window's whole life, whatever its state:
        // the bench reads these, not the 5 s samples (WIN-55/56).
        logStatsTotal()
        statsTimer?.invalidate()
        statsTimer = nil
        stopDwellFeed()
        resizeWork?.cancel()
        settleTimer?.invalidate()
        settleTimer = nil
        if let videoSizeObserver { NotificationCenter.default.removeObserver(videoSizeObserver) }
        videoSizeObserver = nil
        host.noteKeyLost(stream)
        // A closed window is not a key window, whether or not AppKit sent a
        // resign first.
        performMenuKey(.streamResigned(stream: stream))
        if !closingFromRemote {
            host.recordClose(stream, cause: .mac(closedBy.map { .client($0) } ?? .person))  // MCP-52
            host.macClosed(stream, by: closedBy)  // MCP-83: a call on it answers `closed`
            sendClose()
        }
        let count = stills
        Log.video.notice("stream \(self.stream, privacy: .public): closed, stills=\(count, privacy: .public)")
        // AppKit keeps a closed window in `NSApp.windows`, and with it the whole
        // layer tree under its content view — including the display layer and
        // the picture it holds. A closed window holds no picture (WIN-33).
        chrome.releaseGraphics()
        videoView.releasePicture()
        window?.contentView = nil
        window?.delegate = nil
        host.remove(stream: stream)
    }

    // MARK: Zoom

    /// Whether this window's zoom runs as an app-driven live resize. Every
    /// stream window does — an app, a link, a handoff or the phone mirror —
    /// because all of them show a live picture that AppKit's own zoom would
    /// freeze for the animation's whole length. The target is the delegate's
    /// standard frame: the screen's visible frame, or the phone's fit.
    var zoomsAsLiveResize: Bool { true }

    /// The standard frame the window is showing, and the frame a second zoom
    /// returns to (WindowZoom).
    private(set) var zoom = WindowZoom.State.normal
    private var zoomLink: CADisplayLink?
    /// A display link pauses with its screen: the timer finishes the animation
    /// even when no frame drives it (a hidden or occluded window).
    private var zoomTimer: Timer?
    private var zoomFrom: NSRect = .zero
    private var zoomTo: NSRect = .zero
    private var zoomStarted: CFTimeInterval = 0
    /// AppKit's own zoom takes about a third of a second; the app-driven one
    /// keeps that so a double-click feels the same.
    private static let zoomDuration: CFTimeInterval = 0.3

    /// The window's own zoom path (double-click on the bar, the green light,
    /// Window ▸ Zoom): animate the frame from the display link as a live
    /// resize, so the picture keeps arriving. Returns false when the window
    /// does not run its own zoom.
    func zoomAsLiveResize() -> Bool {
        guard zoomsAsLiveResize, zoomLink == nil, !isLiveResizing,
              let window, let screen = window.screen else { return false }
        let standard = zoomStandardFrame(on: screen)
        let (state, target) = WindowZoom.onZoom(zoom, frame: window.frame, standard: standard)
        zoom = state
        agentShapeEvent(.zoom)
        // The state is a closed set; no person data.
        Log.app.notice("window zoom: \(state.name, privacy: .public)")  // log-ok: closed state set
        guard !sameFrame(window.frame, target) else { return true }
        zoomFrom = window.frame
        zoomTo = target
        beginLiveResize()
        zoomStarted = CACurrentMediaTime()
        let link = window.contentView?.displayLink(target: self, selector: #selector(zoomTick(_:)))
        link?.add(to: .main, forMode: .common)
        zoomLink = link
        if link == nil {
            finishZoom()
            return true
        }
        let timer = Timer(timeInterval: Self.zoomDuration + 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishZoom() }
        }
        zoomTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    /// The frame AppKit would zoom to: the screen's visible frame, or what the
    /// window's delegate makes of it (the phone window's phone-shaped fit).
    private func zoomStandardFrame(on screen: NSScreen) -> NSRect {
        var frame = screen.visibleFrame
        if let window, let delegate = window.delegate,
           delegate.responds(to: #selector(NSWindowDelegate.windowWillUseStandardFrame(_:defaultFrame:))) {
            frame = delegate.windowWillUseStandardFrame?(window, defaultFrame: frame) ?? frame
        }
        return frame
    }

    /// One animation step, driven by the display link: the same delegate calls
    /// a person's live drag makes, with AppKit's ease-out curve.
    @objc private func zoomTick(_ link: CADisplayLink) {
        guard let window else {
            finishZoom()
            return
        }
        let raw = min(1, max(0, (CACurrentMediaTime() - zoomStarted) / Self.zoomDuration))
        let t = 1 - pow(1 - raw, 3)
        let frame = NSRect(x: zoomFrom.minX + (zoomTo.minX - zoomFrom.minX) * t,
                           y: zoomFrom.minY + (zoomTo.minY - zoomFrom.minY) * t,
                           width: zoomFrom.width + (zoomTo.width - zoomFrom.width) * t,
                           height: zoomFrom.height + (zoomTo.height - zoomFrom.height) * t)
        liveResizeFrame(frame)
        if raw >= 1 { finishZoom() }
    }

    private func finishZoom() {
        stopZoomAnimation()
        if let window {
            // A display link that never ticked (no link, or a hidden window
            // whose link paused) still owes the zoom its frame.
            if !sameFrame(window.frame, zoomTo) { liveResizeFrame(zoomTo) }
            zoom = WindowZoom.settled(zoom, at: window.frame)
        }
        // The same delegate call a drag's end makes, so a kind with its own
        // end work (the phone mirror's rotation) runs it.
        if let window {
            windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        } else {
            endLiveResize()
        }
    }

    private func stopZoomAnimation() {
        zoomLink?.invalidate()
        zoomLink = nil
        zoomTimer?.invalidate()
        zoomTimer = nil
    }

    private func sameFrame(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
            && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
    }

    // MARK: Resize

    /// The person is dragging a corner: only the drag sets the frame until it
    /// ends. A stream event (a rotation) must not move the window under the
    /// hand; it waits for `windowDidEndLiveResize`. The same state covers the
    /// app's own zoom animation: both are one shape change the phone hears
    /// about once, at the end.
    public private(set) var isLiveResizing = false

    open func windowWillStartLiveResize(_ notification: Notification) {
        // A hand on the window takes over from a zoom animation in flight.
        stopZoomAnimation()
        beginLiveResize()
    }

    /// A drag's or the zoom's first frame: the last picture starts filling the
    /// window before the first size change, so no letterbox frame shows.
    private func beginLiveResize() {
        isLiveResizing = true
        videoView.isWindowLiveResizing = true
        videoView.liveResizeBegan()
        liveText.exit(.resize)
    }

    /// The shape change is over: the phone is asked once, now, and the settled
    /// frame is the one to come back to.
    private func endLiveResize() {
        // MCP-101: the person's drag (or Zoom's animation) hands the shape
        // back before the resize below asks at WIN-5's size.
        agentShapeEvent(.personResize)
        isLiveResizing = false
        videoView.isWindowLiveResizing = false
        videoView.liveResizeEnded()
        scheduleResize(after: 0)
        rememberFrame()
    }

    /// The proposed size a person's drag or an Accessibility resize asks for,
    /// kept inside the screen the window is on (CONV-MAC-12). The app's own
    /// `setFrame` — a stream's size, the phone's turn — does not come through
    /// here and keeps its size on the e2e's virtual display.
    open func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let size = WindowFrameLimit.size(frameSize, for: sender)
        // The next size's picture layers go down before the window takes it:
        // WindowServer can composite the new frame against the previous
        // surface, which must already cover the new size (WIN-58).
        if isLiveResizing {
            let fullScreen = sender.styleMask.contains(.fullScreen)
            videoView.prepareLiveResize(to: style.streamSize(window: size, fullScreen: fullScreen))
        }
        return size
    }

    /// One step of the e2e's scripted drag: the same delegate call AppKit makes
    /// for a mouse move, then the frame it returns.
    public func liveResizeStep(to proposed: NSSize) {
        guard let window else { return }
        let snapped = windowWillResize(window, to: proposed)
        window.setFrame(NSRect(origin: window.frame.origin, size: snapped), display: true)
    }

    /// One step of the zoom animation: the size is the person's drag rule, the
    /// origin moves with it (a zoom centres the window on the screen).
    private func liveResizeFrame(_ frame: NSRect) {
        guard let window else { return }
        let size = windowWillResize(window, to: frame.size)
        window.setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    /// The e2e's scripted drag (`--debug-control resize-drag`). A quiet run
    /// cannot post real mouse events without moving the person's pointer, so
    /// the frame view's own live-resize sequence runs here instead: the same
    /// beginLiveResize, one windowWillResize/setFrame a display refresh, then
    /// endLiveResize. `edge` is the edge the person grabs; `amount` is how far
    /// it moves.
    public func debugResizeDrag(edge: String, amount: CGFloat, steps: Int, stepMs: Int) -> String? {
        guard let window else { return "no window" }
        guard steps > 0, stepMs > 0, amount != 0, ["right", "bottom", "top"].contains(edge) else {
            return "resize-drag needs right|bottom|top AMOUNT STEPS STEP_MS"
        }
        let start = window.frame
        beginLiveResize()
        var step = 0
        let timer = Timer(timeInterval: Double(stepMs) / 1000, repeats: true) {
            [weak self] timer in
            guard let self, let window = self.window else {
                timer.invalidate()
                return
            }
            step += 1
            let fraction = CGFloat(step) / CGFloat(steps)
            var frame = start
            switch edge {
            case "right":
                frame.size.width = start.width + amount * fraction
            case "bottom":
                // The bottom edge moves down: the top edge stays where it is.
                frame.origin.y = start.origin.y - amount * fraction
                frame.size.height = start.height + amount * fraction
            default:
                // The top edge moves up: AppKit's origin is the bottom-left,
                // so the origin stays and the height grows.
                frame.size.height = start.height + amount * fraction
            }
            let size = self.windowWillResize(window, to: frame.size)
            window.setFrame(NSRect(origin: frame.origin, size: size), display: true)
            if step >= steps {
                timer.invalidate()
                self.endLiveResize()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return nil
    }

    public func windowDidResize(_ notification: Notification) {
        // MCP-101: a resize the app did not make and no drag is running
        // (a tiling action) hands the shape back; a style switch keeps the
        // stream area and so the shape.
        // The app's own resize to the shape happens before the window is
        // shown or opened on the phone: `window.open` already carries it.
        if applyingAgentShape { return }
        if let agentShape, !isLiveResizing,
           abs(videoBounds().width - agentShape.points.width) > 0.5
            || abs(videoBounds().height - agentShape.points.height) > 0.5 {
            agentShapeEvent(.tile)
        }
        // A stream window changing shape cannot keep a frozen frame: the new
        // picture would be a different size under the same overlay.
        liveText.exit(.resize)
        chrome.placeTrafficLights()
        layoutDropTarget()
        scheduleResize(after: 0.3)
        writeChromeState()
    }

    open func windowDidEndLiveResize(_ notification: Notification) {
        endLiveResize()
    }

    private func scheduleResize(after delay: TimeInterval) {
        // The window's shape changed: until the phone's frame at that size
        // arrives the last one fills it (VideoLayerView's pending rule). The
        // message itself is debounced below; the fill starts with the drag.
        videoView.noteResizeRequested()
        resizeWork?.cancel()
        if delay <= 0 {
            sendResize()
            videoView.needsLayout = true
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.sendResize() }  // gcd: the resize debounce, cancelled by the next resize
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)  // gcd: the resize debounce, cancelled by the next resize
        videoView.needsLayout = true
    }

    // MARK: Occlusion / minimize

    /// A minimised window pauses by StreamPause's rule, which an agent's hold
    /// overrides (MCP-22).
    public func windowDidMiniaturize(_ notification: Notification) { setPaused(shouldPause) }
    public func windowDidDeminiaturize(_ notification: Notification) { setPaused(shouldPause) }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        let w = window
        let sp = shouldPause
        Log.video.info("occlusion changed: visible=\(w?.isVisible ?? false) mini=\(w?.isMiniaturized ?? false) occl.hasVisible=\(w?.occlusionState.contains(.visible) ?? false) raw=\(String(describing: w?.occlusionState.rawValue)) -> pause=\(sp)")  // log-ok: window states only
        setPaused(sp)
        // The watchdog's clock must not carry the covered time across: the
        // notification also reaches a window whose timer AppKit has throttled.
        tickFrameWatchdog()
    }

    /// Minimized windows are never "visible", and AppKit can briefly report a
    /// visible occlusion state while miniaturizing; both fold into one flag.
    /// `occlusionState` can spuriously report !visible for the frontmost window,
    /// which would detach its encoder; the key/main window never pauses.
    private var shouldPause: Bool {
        guard let window else { return false }
        return StreamPause.shouldPause(miniaturized: window.isMiniaturized,
                                       key: window.isKeyWindow,
                                       main: window.isMainWindow,
                                       occludedVisible: window.occlusionState.contains(.visible),
                                       menuTracking: host.menuTracking,
                                       agentHold: AgentHold.isHeld(agentHold),
                                       hidden: isAgentHidden)
    }

    func setPaused(_ paused: Bool) {
        let changed = paused != self.isPaused
        Log.video.info("setPaused paused=\(paused) was=\(self.isPaused) changed=\(changed) mini=\(self.window?.isMiniaturized ?? false) key=\(self.window?.isKeyWindow ?? false)")  // log-ok: window states only
        guard !host.shuttingDown, !closingFromRemote else { return }
        guard changed else { return }
        self.isPaused = paused
        // Paced presentation's display link follows the picture's liveness:
        // a hidden or covered window stops it with the phone.
        videoView.isPaused = paused
        stats.notePaused(paused, now: ProcessInfo.processInfo.systemUptime)
        if paused { session.pauseWindow(stream: stream) } else { session.resumeWindow(stream: stream) }
    }

    /// Re-decides pause (a menu stopped tracking, or the app came back): the
    /// caller has no new state of its own.
    public func reevaluatePause() {
        setPaused(shouldPause)
    }

    // MARK: The agent hold (MCP-22)

    /// A tool naming this window started or ended: hold its stream unpaused
    /// until 15 s from now, resuming a covered or minimised window.
    public func agentCalled(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !hasClosed else { return }
        runHold(.agentCall(now: now))
    }

    private func runHold(_ event: AgentHold.Event) {
        let (next, actions) = AgentHold.next(agentHold, event)
        let wasHeld = AgentHold.isHeld(agentHold)
        agentHold = next
        // The bar's agent marker follows the hold (WIN-90).
        if wasHeld != AgentHold.isHeld(next), !hasClosed { refreshHeaderActions() }
        for action in actions {
            switch action {
            case .reevaluatePause: reevaluatePause()
            }
        }
    }

    /// MCP-21: the window's lifecycle for the closed state token. A window
    /// with no first frame yet is `opening` whether or not it wears the opening
    /// cover: a link window has none, and its answer must still say opening
    /// until its picture arrives (#255). A closed or offline window keeps its
    /// own token, and a live window that is stalled or paused still says so.
    public var mcpLifecycle: MCPWindowState.Lifecycle {
        if hasClosed { return .closed }
        if movedTo != nil { return .moved }
        if isLinkDown { return .offline }
        if isOpening || !firstFrameNoted { return .opening }
        if isStalled { return .stalled }
        if isPaused { return .paused }
        return .live
    }

    // MARK: Focus

    /// The values the stream-only menu items show for this window (MENU-4,
    /// MENU-6, MENU-9).
    public var menuValues: StreamMenuValues {
        StreamMenuValues(stream: stream, style: style, liveText: liveText.isActive,
                         frozen: frozen, phoneOffline: phoneControlsOffline,
                         phoneWindow: isPhoneMirror,
                         panelOff: mirrorPanelOff,
                         densityPackage: densityPackage, densityOverride: densityOverride,
                         browser: isBrowserWindow, keepOnTop: keepOnTop,
                         continueOnPhone: canContinueOnPhone)
    }

    /// Publishes this window's values after one of them moved. The machine
    /// ignores them unless this is the key stream window, so a change in a
    /// window behind the Deck cannot reach the menu.
    public func refreshMenuState() {
        performMenuKey(.streamValuesChanged(menuValues))
    }

    private func performMenuKey(_ event: StreamMenuKeyMachine.Event) {
        host.performMenuKey(event)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        host.noteFront(stream)
        host.noteKey(stream)
        // From now on a click on the picture is a touch (WIN-86).
        videoView.windowBecameKey()
        // The key window changed: its values replace whatever the last stream
        // window left, whole.
        performMenuKey(.streamBecameKey(menuValues))
        // Becoming key re-runs AppKit's titlebar layout.
        chrome.placeTrafficLights()
    }

    public func windowDidResignKey(_ notification: Notification) {
        // The keyboard left the window: the bar's ring goes with it, and its
        // keys are the phone's again when the window comes back.
        host.noteKeyLost(stream)
        resetBarFocus()
        // No stream window is key now (the Deck or another window took it):
        // every stream-only item is off and disabled until one is.
        performMenuKey(.streamResigned(stream: stream))
        videoView.windowResignedKey()
        chrome.placeTrafficLights()
    }

    // MARK: View menu

    /// View → Show Touches: one setting for every stream window.
    @objc func toggleShowTouches(_ sender: Any?) {
        host.showTouches.toggle()
    }

    // MARK: Live Text

    public var liveText: LiveTextSession { videoView.liveText }

    /// View ▸ Live Text (⌘⇧T) and the bar button: enter from idle, leave from
    /// any other state.
    @objc func toggleLiveTextMenuAction(_ sender: Any?) { toggleLiveText() }

    func toggleLiveText() {
        if liveText.isActive { liveText.exit(.toggle) } else { enterLiveText() }
    }

    /// Enter the mode. False when there is no displayed frame yet (the window
    /// keeps showing live video) or it is already on.
    @discardableResult
    public func enterLiveText() -> Bool {
        liveText.enter()
    }

    public func exitLiveText(_ reason: LiveTextExitReason) {
        liveText.exit(reason)
    }

    /// The mode's state moves the phone and the chrome: the stream pauses at
    /// the phone while the frame is frozen, and the status pill and menu check
    /// follow. A close or a lost link resumes nothing: the stream is gone.
    private func liveTextChanged(_ state: LiveTextState, _ reason: LiveTextExitReason?) {
        let active = state.isActive
        if active, !liveTextWasActive {
            videoView.inputMapper?.dropPendingInput()
        }
        if state == .analyzing, !liveTextPaused {
            // The frame is frozen and the overlay is up: the picture can stop
            // arriving. (While capturing, the keyframe route is still asking
            // the phone for that frame, so the stream keeps running.)
            if !isPaused { session.pauseWindow(stream: stream) }
            liveTextPaused = true
        } else if !active, liveTextPaused {
            let streamEnded = reason == .close || reason == .disconnect
            if !streamEnded, !isPaused { session.resumeWindow(stream: stream) }
            liveTextPaused = false
        }
        liveTextWasActive = active
        chrome.setLiveText(active: active)
        refreshMenuState()
        updateFrozen()
    }

    /// Applies `frozen` everywhere it is read: the bar's action buttons, the
    /// Navigate menu, and the chrome state file. The cover (phone window) and
    /// Live Text both call it.
    public func updateFrozen() {
        chrome.setFrozen(frozen)
        // A frozen picture takes no input: marked text goes unsent (WIN-82).
        if frozen { videoView.cancelComposition(isLinkDown ? .offline : .frozen) }
        if window?.isKeyWindow ?? false {
            refreshMenuState()
        }
        writeChromeState()
    }

    /// The pointer moved to a point in the window (also the scripted driver's
    /// hover): the Immersive dwell's feed, and the phone's mouse hover, unless
    /// the point is Mac UI (WIN-61).
    public func pointerMoved(toWindowPoint point: CGPoint) {
        lastPointerWindowPoint = point
        if style == .immersive, !chromeAlwaysVisible, !isFullScreen, !chrome.openingCover.isShowing {
            // DwellChrome's zone is in stream coordinates, top-left origin: in
            // Immersive the window is exactly the stream.
            let height = chrome.bounds.height
            dwell.pointerMoved(to: CGPoint(x: point.x, y: height - point.y), now: now())
            refreshDwell()
        }
        if videoView.bounds.contains(videoView.convert(point, from: nil)) {
            videoView.hoverPointerMoved(toWindowPoint: point)
        } else {
            videoView.inputMapper?.hoverExit()
        }
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Chrome state (e2e)

    private var barPresses = 0

    /// The scripted check reads what the chrome is doing here; `--debug-chrome-state
    /// FILE` puts the file on the host.
    private var stateTimer: DispatchSourceTimer?
    var stateFile: URL? { didSet { startStateRefresh() } }

    /// The state is e2e evidence: a stale line must never pass the liveness
    /// test (frame_age_ms under a second, the cover gone), so it is refreshed
    /// a few times a second while `--debug-chrome-state` is set. A dispatch
    /// source, not a run-loop Timer, so the refresh is not tied to the modes
    /// an AppKit loop happens to run in.
    private func startStateRefresh() {
        stateTimer?.cancel()
        stateTimer = nil
        guard stateFile != nil else { return }
        writeChromeState()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 0.25)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.writeChromeState() }
        }
        stateTimer = timer
        timer.resume()
    }

    public func writeChromeState() {
        guard let stateFile else { return }
        // The state reports the picture as the window is now: the view must
        // have taken the new size before the gap is measured (a did-resize
        // notification can arrive before AppKit's layout pass).
        videoView.layoutSubtreeIfNeeded()
        let lights = window?.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
        let titleUp = window?.titleVisibility == .visible
        let managed = chrome.lightsManagedByAppKit ? "appkit" : "us"
        let fullScreen = isFullScreen
        // The disconnection overlay is the visible part of a stall or a
        // dropped link: it must be in the view tree, with its icon and its
        // lines (the state's `stall=` is only the flag). The e2e asserts this,
        // so a window that stops the picture without telling the person fails.
        let overlay = chrome.stallOverlay
        // The picture's drawn rect in window points, top-left origin: the band
        // check reads the screenshot inside it.
        let picture = videoView.convert(videoView.videoRect(), to: nil)
        let pictureTop = (window?.frame.height ?? 0) - picture.maxY
        // One append per field: a single 40-term `+` chain ran into the
        // type checker's time limit on a loaded machine.
        var line = "style=\(style.debugName) lights=\(lights ? "shown" : "hidden")"
        line += " pill=\(chrome.showsPill ? "shown" : "hidden")"
        line += " title_visible=\(titleUp ? "yes" : "no") lights_managed=\(managed)"
        line += " fullscreen=\(fullScreen ? "yes" : "no") clicks=\(barPresses)"
        line += " touches=\(videoView.showsTouches ? "on" : "off") dot_count=\(chrome.touchDotCount)"
        line += " collection=\(window?.collectionBehavior.rawValue ?? 0)"
        line += " collection_none=\(window?.collectionBehavior.contains(.fullScreenNone) == true ? 1 : 0)"
        line += " can_fullscreen=\(FullScreenMenu.allowsFullScreen(window) ? 1 : 0)"
        line += " screen=\(chrome.phoneOverlay.cover == .screenOff ? "off" : "on")"
        line += " overlay=\(chrome.phoneOverlay.cover == nil ? 0 : 1)"
        line += " secure=\(chrome.phoneOverlay.cover == .secure ? 1 : 0)"
        line += " panel_off=\(chrome.panelOff ? 1 : 0) panel_pill=\(chrome.showsPanelStatus ? 1 : 0)"
        line += " panel_pill_failed=\(chrome.showsPanelStatus && chrome.panelPillText == PhoneScreenOverlay.panelFailedText ? 1 : 0)"
        let panel = mirrorPanelTimings
        line += " panel_click_at=\(panel.clickedAtMs)"
        line += " panel_glyph_at=\(panel.glyphAtMs)"
        line += " panel_requests=\(panel.requests)"
        line += " stall=\(isStalled ? 1 : 0) stall_overlay=\(overlay.isShowing ? 1 : 0)"
        line += " stall_mark=\(overlay.markState == .gone ? "gone" : overlay.markState == nil ? "none" : "apart") stills=\(stills)"
        line += " paused=\(isPaused ? 1 : 0) expecting=\(expectsFrames ? 1 : 0) opening=\(isOpening ? 1 : 0)"
        line += " frame_age_ms=\(frameClock.lastFrame.map { Int(((now() - $0) * 1000).rounded()) } ?? -1)"
        line += " drop_pill=\(dropPill?.fadeTarget == 1 ? "shown" : "hidden")"
        line += " drop_hint=\(dragHintShown ? "shown" : "hidden")"
        line += " drop_refusal=\(dropFailure ?? "none")"
        line += " paste_pill=\(pastePillState) paste_button=\(pasteButtonShown ? 1 : 0)"
        line += " loading=\(openingState)"
        line += " cover_phase=\(openingCoverPhase) cover_buttons=\(openingButtons)"
        line += " cover_visible=\(chrome.openingCover.isVisiblyShowing ? 1 : 0)"
        line += " bar_offline=\(phoneControlsOffline ? 1 : 0)"
        line += " bar_enabled=\(chrome.enabledHeaderKinds.isEmpty ? "none" : chrome.enabledHeaderKinds.joined(separator: ","))"
        line += " bar_focus=\(barFocusState)"
        line += " bar_title=\(chrome.barTitleVisible ? 1 : 0)"
        line += " bar_title_rect=\(barTitleRectState())"
        line += " key=\(window?.isKeyWindow == true ? 1 : 0)"
        line += " responder_video=\(window?.firstResponder === videoView ? 1 : 0)"
        line += " frame=\(Int((window?.frame.width ?? 0).rounded()))x\(Int((window?.frame.height ?? 0).rounded()))"
        line += " geom=\(geometryLine())"
        line += " video_gap=\(Int(videoView.videoGap().rounded()))"
        line += " video=\(Int(picture.minX.rounded())),\(Int(pictureTop.rounded())),\(Int(picture.width.rounded())),\(Int(picture.height.rounded()))\n"
        try? Data(line.utf8).write(to: stateFile, options: .atomic)
    }

    /// The title's rect in window points, top-left origin (the e2e maps it
    /// onto the capture); none while hidden. The text itself is never here.
    private func barTitleRectState() -> String {
        guard let window, let rect = chrome.barTitleRect else { return "none" }
        let inWindow = chrome.convert(rect, to: nil)
        return "\(Int(inWindow.minX.rounded())),\(Int((window.frame.height - inWindow.maxY).rounded())),\(Int(inWindow.width.rounded())),\(Int(inWindow.height.rounded()))"
    }

    /// The e2e's geometry: the window, the content and the chrome, the video
    /// and the titlebar, so a check can see which band a click lands in.
    private func geometryLine() -> String {
        func rect(_ r: NSRect) -> String {
            "\(Int(r.minX.rounded())),\(Int(r.minY.rounded())),\(Int(r.width.rounded()))x\(Int(r.height.rounded()))"
        }
        guard let window else { return "none" }
        let titlebar = window.standardWindowButton(.closeButton)?.superview?.frame ?? .zero
        return "win:\(rect(window.frame)) content:\(rect(window.contentView?.frame ?? .zero))"
            + " chrome:\(rect(chrome.frame))"
            + " video:\(rect(chrome.contentRect)) layout:\(rect(window.contentLayoutRect))"
            + " tb:\(rect(titlebar)) mask:\(window.styleMask.rawValue)"
            + " bar:\(Int(chrome.barHeight.rounded()))"
            + " tone:\(chrome.barTone?.rawValue ?? "none") band:\(chrome.bandGlass.isHidden ? 0 : 1)"
    }

    /// The standard buttons' slots before the chrome moved them. AppKit lays
    /// them out at the window's top-left; only their distance from the top
    /// edge survives a window that grows to the screen.
    private func captureStandardLights() {
        guard let window else { return }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
        where standardLightSlots[type] == nil {
            guard let light = window.standardWindowButton(type), let superview = light.superview,
                  light.frame.width > 0, light.frame.height > 0 else { continue }
            let inWindow = superview.convert(light.frame, to: nil)
            standardLightSlots[type] = (inWindow.minX, window.frame.height - inWindow.maxY, inWindow.size)
        }
    }

    private func restoreStandardLights() {
        guard let window else { return }
        for (type, slot) in standardLightSlots {
            guard let light = window.standardWindowButton(type), let superview = light.superview else { continue }
            let frame = NSRect(x: slot.x, y: window.frame.height - slot.fromTop - slot.size.height,
                               width: slot.size.width, height: slot.size.height)
            light.frame = superview.convert(frame, from: nil)
            light.isHidden = false
            light.alphaValue = 1
        }
    }

    /// The window's mask, titlebar and buttons by state (ChromeConfig): the
    /// system's own title bar in full screen, AppKit's transparent one over
    /// Compact's band, or the chrome's (Framed's frame, Immersive's pill).
    private func applyChromeConfig(fullScreen: Bool) {
        guard let window else { return }
        if !fullScreen {
            // The style's own mask (Compact's real title bar or a full-size
            // content view), keeping the frame: the caller sets the size.
            let frame = window.frame
            window.styleMask = style.styleMask
            window.setFrame(frame, display: false)
            // Compact's band and stream fill the window under AppKit's
            // transparent title bar, on an opaque ground; the others draw
            // their window edge themselves on a clear ground.
            window.backgroundColor = style == .compact ? .windowBackgroundColor : .clear
        }
        let config = ChromeConfig.forState(style: style, fullScreen: fullScreen)
        window.titleVisibility = config.titleVisible ? .visible : .hidden
        window.titlebarAppearsTransparent = config.titlebarTransparent
        chrome.lightsManagedByAppKit = config.lightsManagedByAppKit
        if config.lightsManagedByAppKit { restoreStandardLights() }
        chrome.placeTrafficLights()
        bandPictureChanged()
    }

    /// Before the transition: the windowed chrome goes and the window's own
    /// title bar takes over, so the system's reveal with the menu bar is the
    /// only chrome in full screen (WIN-14).
    public func windowWillEnterFullScreen(_ notification: Notification) {
        agentShapeEvent(.fullScreen)
        // A full-screen Space carries no floating window (WIN-81).
        runKeepOnTop(.willEnterFullScreen)
        if let window, !window.styleMask.contains(.fullScreen) {
            windowedFrame = window.frame
        }
        chrome.fullScreenOverride = true
        applyChromeConfig(fullScreen: true)
        chromeLayoutChanged()
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        chromeLayoutChanged()
    }

    public func windowWillExitFullScreen(_ notification: Notification) {
        // The titlebar goes back to the style's before the window starts
        // back; waiting for did-exit would flash the standard title.
        let windowed = ChromeConfig.forState(style: style, fullScreen: false)
        window?.titleVisibility = windowed.titleVisible ? .visible : .hidden
        window?.titlebarAppearsTransparent = windowed.titlebarTransparent
        chrome.fullScreenOverride = false
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        applyChromeConfig(fullScreen: false)
        if let window, let frame = windowedFrame, window.frame != frame {
            window.setFrame(frame, display: true)
        }
        windowedFrame = nil
        chromeLayoutChanged()
        // Back in a normal Space: the window's own Keep on Top (WIN-81).
        runKeepOnTop(.didExitFullScreen)
    }

    public func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        windowedFrame = nil
        chrome.fullScreenOverride = false
        applyChromeConfig(fullScreen: false)
        runKeepOnTop(.didFailToEnterFullScreen)
        chromeLayoutChanged()
    }

    public func windowDidFailToExitFullScreen(_ window: NSWindow) {
        chrome.fullScreenOverride = true
        applyChromeConfig(fullScreen: true)
        chromeLayoutChanged()
    }

    /// Full screen drops the windowed chrome in every style and leaving
    /// restores it; the dwell runs only in a windowed Immersive window.
    private func chromeLayoutChanged() {
        chrome.layoutChrome()
        chrome.placeTrafficLights()
        chrome.setPill(false)
        lastPillShown = false
        configureDwell()
        scheduleResize(after: 0)
        writeChromeState()
    }

    // MARK: Picture watchdog

    /// One watchdog tick: fold in any frame the clock saw, then ask whether the
    /// silence has lasted long enough to call the picture stalled.
    private func tickFrameWatchdog() {
        tickFrameWatchdog(at: ProcessInfo.processInfo.systemUptime)
    }

    /// `window.still` from the phone (PHONE-21): the stream is live and its
    /// encoder has produced nothing for a second. It counts as a heartbeat and
    /// ends a shown stall; it is not a frame, so the opening cover stays up.
    public func noteStill() {
        noteStill(at: ProcessInfo.processInfo.systemUptime)
    }

    /// The clock-explicit half, so a test drives it without waiting.
    func noteStill(at now: TimeInterval) {
        stills += 1
        lastStillAt = now
        stillsAtSeq = frameClock.newest
        if watchdog.still(at: now) { setStalled(false) }
        writeChromeState()
    }

    /// ISS-40: one numbers-only `notice` line per visible window every 5 s.
    /// A paused (hidden, minimized or covered) window logs nothing: no frame
    /// flow means no picture to describe.
    func logStats() {
        guard let window, window.isVisible, !window.isMiniaturized, !isPaused else { return }
        let stats = stats.snapshot(now: ProcessInfo.processInfo.systemUptime,
                                   tcpInfo: host.currentTCPInfo())
        let line = StreamStatsLine.text(stream: stream,
                                        size: videoView.framePixelSize,
                                        view: videoView.backingPixelSize,
                                        place: videoView.placementName,
                                        stats: stats)
        Log.video.notice("\(line, privacy: .public)")  // log-ok: counts, sizes, rates and timings only; no content
    }

    /// The closing line: complete counters over the window's whole life, so a
    /// short run is not described by its last 2 s sample.
    private func logStatsTotal() {
        let total = stats.total(now: ProcessInfo.processInfo.systemUptime,
                                tcpInfo: host.currentTCPInfo())
        let line = StreamStatsLine.totalText(stream: stream, total: total)
        Log.video.notice("\(line, privacy: .public)")  // log-ok: counts and timings only; no content
    }

    /// The tick with the clock passed in, so a test can drive the window's
    /// rule (expectation changes included) without waiting in real time.
    func tickFrameWatchdog(at now: TimeInterval) {
        // The hold's release re-decides pause by WIN's rule (MCP-22).
        runHold(.tick(now: now))
        if let last = frameClock.lastFrame {
            if watchdog.frame(at: last) { setStalled(false) }
        }
        let expecting = expectsFrames
        if !expecting {
            // Paused, covered, Live Text or the link down: the picture is not
            // presented as live, so there is nothing to call stale.
            setStalled(false)
        }
        if watchdog.tick(at: now, expecting: expecting) { setStalled(true) }
        tickPicture(at: now)
    }

    /// The link's clock: the same 0.25 s tick moves "Reconnecting…" and "Phone
    /// offline", so a test drives them without waiting (WIN-16).
    func tickPicture(at now: TimeInterval) {
        applyPicture(.tick(now), at: now)
    }

    /// The phone reported `power.locked` (its own power press with our streams
    /// up): the VD group re-lights and the picture can be quiet for a moment.
    /// Hold the last frame — no "Reaching…" cover, no input block — for
    /// the watchdog's grace; a real stall after it still says so.
    public func powerLocked() {
        powerLocked(at: ProcessInfo.processInfo.systemUptime)
    }

    /// The clock-explicit half, so a test drives the rule without waiting.
    func powerLocked(at now: TimeInterval) {
        setStalled(false)
        watchdog.powerLocked(at: now)
        writeChromeState()
    }

    /// The picture stopped (or came back): the machine's stall event. A stall
    /// is a frozen mode: input and the phone-side actions stop too.
    private func setStalled(_ stalled: Bool) {
        applyPicture(.stall(stalled), at: now())
    }

    /// One transition of the picture's machine: log the path, run its actions
    /// and let the frozen state and the chrome state follow.
    private func applyPicture(_ event: PictureState.Event, at time: TimeInterval) {
        let from = PictureState.label(picture.state)
        guard let actions = picture.handle(event, at: time) else { return }
        let state = "\(from) --\(event)--> \(PictureState.label(picture.state))"
        Log.video.notice("picture: \(state, privacy: .public)")
        for action in actions { run(action) }
        // `updateFrozen` writes the chrome state, so the transition lands there
        // once.
        updateFrozen()
    }

    /// The overlay came or went (WIN-39).
    private func run(_ action: PictureState.Action) {
        switch action {
        case .present(let kind):
            // A parked window has no picture to be out of reach (WIN-93).
            guard !isParked else { return }
            let display = StallOverlayDisplay(kind: kind, phone: host.phoneName)
            // The shared cover blurs the picture held at the moment it comes up.
            chrome.stallOverlay.show(display, heldFrame: videoView.copyDisplayedFrame())
            chrome.layoutChrome()
            Log.video.notice("stream \(self.stream, privacy: .public): stall=1")
        case .dismiss:
            chrome.stallOverlay.hide()
            chrome.layoutChrome()
            Log.video.notice("stream \(self.stream, privacy: .public): stall=0")
        }
    }

    // MARK: Link state

    /// The link dropped or came back: the overlay says so after 1 s (a blip
    /// shows nothing), and "Out of reach" 15 s after the drop.
    public func setLinkDown(_ down: Bool) {
        setLinkDown(down, at: now())
    }

    /// The clock-explicit half, so a test drives the two steps without waiting.
    public func setLinkDown(_ down: Bool, at time: TimeInterval) {
        phoneControlsOffline = down
        chrome.setOffline(down)
        if down {
            // A request out to a phone that is away is answered by nobody: it
            // ends without a notice (WIN-84).
            stepPage(.disconnected)
            // A release's answer may never come; the offline cover says why,
            // so no refusal line (WIN-83).
            runContinueOnPhone(.linkDown)
            liveText.exit(.disconnect)
            applyPicture(.linkDown, at: time)
        } else {
            applyPicture(.linkUp, at: time)
        }
        // A drop is not sent to a phone that is away (SHARE-11): the target
        // goes with the link.
        refreshDropTarget()
        // A parked window's button needs the phone.
        if isParked { refreshOpeningCover() }
        writeChromeState()
    }

    // MARK: File-drop pill (docs/design/dragdrop.md)

    private var dropPill: GlassPillView?
    private var dropFailure: String?
    /// A transfer runs (or its outcome is up): the drop hint never takes this
    /// pill's place (FILES-14).
    private var dropPillState: DropPillState?
    /// The target's border, over the picture's own rounded rect (SHARE-11).
    private let dropTargetBorder = CAShapeLayer()
    /// The ready drag in this window's coordinate space.
    private var dragHovering = false
    private let dropHintPill = GlassPillView(text: "", showsProgress: false)


    /// Over the last frame: "Sending report.pdf… 43 %", then the outcome. nil
    /// hides the pill (a finished transfer fades when the state times out).
    /// The source refusal's closed token for the chrome state (SHARE-18).
    public func setDropFailure(_ token: String?) {
        dropFailure = token
        writeChromeState()
    }

    /// The person's own drop is ready to send: the picture gets a 2 pt accent
    /// border and "Drop to send to <phone>." (SHARE-11, CONV-MAC-16).
    func setDragHover(_ hovering: Bool) {
        dragHovering = hovering
        refreshDropTarget()
    }

    /// Shown while a read-able drag hovers, the phone is online and no
    /// transfer's pill is up.
    var dragHintShown: Bool { dropHintVisible && dropHintPill.fadeTarget != 0 }
    /// The hint's words: the phone the drop would reach ("" while none).
    var dragHintText: String { dropHintPill.text }
    /// The border is drawn right now (the chrome state's evidence).
    var dragTargetBorderShown: Bool { dragHovering && !host.linkIsDown && !isLinkDown }
    /// The target border's drawn path bounds (empty when hidden/unlaid).
    var dropTargetBorderBounds: CGRect { dropTargetBorder.path?.boundingBoxOfPath ?? .zero }

    private var dropReduceMotion: Bool {
        Motion.reduce(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private var dropHintVisible: Bool {
        dragHovering && !host.linkIsDown && dropPillState == nil && !isLinkDown
            && dropHintLine() != nil
    }

    /// The hint's words, or nothing while there is no phone to name.
    private func dropHintLine() -> String? {
        let name = host.phoneName
        return name.isEmpty ? nil : "Drop to send to \(name)."
    }

    /// The border and the hint follow the hover, the link and the transfer's
    /// own pill: one place draws all three (WIN-22's inset and rhythm).
    private func refreshDropTarget() {
        if dragTargetBorderShown { layoutDropTarget() }
        dropTargetBorder.isHidden = !dragTargetBorderShown
        let reduce = dropReduceMotion
        if dropHintVisible, let line = dropHintLine() {
            dropHintPill.setText(line, showsProgress: false)
            layoutDropHintPill()
            dropHintPill.fade(to: 1, reduceMotion: reduce)
        } else {
            dropHintPill.fade(to: 0, reduceMotion: reduce)
        }
        writeChromeState()
    }

    private func layoutDropHintPill() {
        let size = dropHintPill.fittingSize
        dropHintPill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2,
                                    y: videoView.bounds.height - size.height - 24,
                                    width: size.width, height: size.height)
        dropHintPill.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
    }

    public func setDropPill(_ state: DropPillState?) {
        dropPillState = state
        let reduce = dropReduceMotion
        guard let state else {
            dropPill?.fade(to: 0, reduceMotion: reduce)
            refreshDropTarget()
            writeChromeState()
            return
        }
        let pill = dropPill ?? GlassPillView(text: state.text, showsProgress: state.showsProgress,
                                             button: state.button)
        if dropPill == nil {
            dropPill = pill
            videoView.addSubview(pill)
            pill.alphaValue = 0
        }
        pill.setText(state.text, showsProgress: state.showsProgress, button: state.button)
        layoutDropPill()
        pill.fade(to: 1, reduceMotion: reduce)
        // A transfer's pill is over the hint; the hint waits for it to go.
        dropHintPill.fade(to: 0, reduceMotion: reduce)
        writeChromeState()
    }

    private func layoutDropPill() {
        guard let dropPill else { return }
        let size = dropPill.fittingSize
        dropPill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2,
                                y: videoView.bounds.height - size.height - 24,
                                width: size.width, height: size.height)
        dropPill.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
    }

    /// The target's 2 pt accent border, inside the picture's own corners so it
    /// reads as the picture's edge (Framed's 12 pt, square elsewhere).
    private func layoutDropTarget() {
        let inset: CGFloat = 1
        dropTargetBorder.frame = videoView.bounds
        dropTargetBorder.lineWidth = 2
        dropTargetBorder.fillColor = nil
        dropTargetBorder.strokeColor = NSColor.controlAccentColor.cgColor
        // The border sits above the picture and below every pill.
        dropTargetBorder.zPosition = 5
        if videoView.bounds.width > inset * 2, videoView.bounds.height > inset * 2 {
            let rect = videoView.bounds.insetBy(dx: inset, dy: inset)
            let radius = min(max(0, borderRadius - inset), rect.width / 2, rect.height / 2)
            dropTargetBorder.path = CGPath(roundedRect: rect, cornerWidth: radius,
                                           cornerHeight: radius, transform: nil)
        } else {
            dropTargetBorder.path = nil
        }
        layoutDropHintPill()
    }

    /// The picture's own corner radius: Framed rounds it, the other styles do
    /// not (StreamChrome's contentRadius rule).
    private var borderRadius: CGFloat {
        style == .framed && !isFullScreen ? FramedChrome.contentRadius : 0
    }

    // MARK: The ⌘V image pill (SHARE-16)

    private var pastePill: GlassPillView?

    /// The chrome state's token: the three pill states, `hidden` between them.
    private var pastePillState: String {
        switch pasteFlow?.phase {
        case .sending?, .awaitingConfirmation?: return "pasting"
        case .pasted?: return "pasted"
        case .failed?: return "failed"
        case .idle?, nil: return "hidden"
        }
    }

    private var pasteButtonShown: Bool {
        switch pasteFlow?.phase {
        case .pasted?, .failed?: return true
        case .idle?, .sending?, .awaitingConfirmation?, nil: return false
        }
    }

    /// Over the last frame: the paste flow's three states. The outcome pills
    /// carry the one button that shares the image through the drop path.
    func setPastePill(_ state: PastePillState?) {
        guard let state else {
            pastePill?.fade(to: 0)
            writeChromeState()
            return
        }
        let button = state == .pasting ? nil : GlassPillButton(
            title: "Share Instead",
            help: "Share this image with the app instead of pasting it (⇧⌘V)",
            action: { [weak self] in self?.pasteFlow?.shareInstead() }
        )
        let pill = pastePill ?? GlassPillView(text: state.text, showsProgress: state.showsProgress,
                                              button: button)
        if pastePill == nil {
            pastePill = pill
            videoView.addSubview(pill)
            pill.alphaValue = 0
        }
        pill.setText(state.text, showsProgress: state.showsProgress, button: button)
        layoutPastePill()
        pill.fade(to: 1)
        writeChromeState()
    }

    private func layoutPastePill() {
        guard let pastePill else { return }
        let size = pastePill.fittingSize
        pastePill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2,
                                 y: videoView.bounds.height - size.height - 24,
                                 width: size.width, height: size.height)
        pastePill.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
    }

    /// Starts one ⌘V's image; the id is the wire transfer's, so the phone's
    /// answer and this flow meet.
    private func startPaste(data: Data, mime: String) {
        pasteFlow?.paste(image: data, mime: mime, id: ClipImageSend.nextId())
    }

    /// ⇧⌘V and the pill's button: the image becomes a temp file on the drop
    /// path, aimed at this window's app like any other drop (SHARE-17).
    private func sharePastedImage(_ data: Data, mime: String) {
        let ext = mime.lowercased() == "image/jpeg" ? "jpg" : "png"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("contigua-paste-\(UUID().uuidString).\(ext)")
        guard (try? data.write(to: url)) != nil else {
            Log.app.info("paste: could not write the share temp")
            return
        }
        host.filesDropped([url], targetPackage: dropTargetPackage)
    }

    // MARK: The phone's answer

    public func clipImageDone(id: UInt32, ok: Bool) {
        pasteFlow?.done(id: id, ok: ok)
    }

    public func pasteSessionEnded() {
        pasteFlow?.sessionEnded()
    }

    // MARK: Paste in a Dock shim (SHARE-2, SHARE-16)

    /// ⌘V or Edit ▸ Paste in a shim's window: the host reads its pasteboard.
    func requestRemotePaste(share: Bool) {
        guard host.handlesPasteRemotely else { return }
        host.notePersonInput(stream)
        host.requestPaste(stream: stream, share: share)
    }

    /// Edit ▸ Paste ⌘V reaches the window through the responder chain; only a
    /// shim's window answers it, so in process ⌘V keeps its key path.
    @objc public func paste(_ sender: Any?) {
        requestRemotePaste(share: false)
    }

    open override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(paste(_:)) { return host.handlesPasteRemotely }
        return super.responds(to: selector)
    }

    /// The host's word on ⌘V's image for this window (`window.clipImageDone`).
    public func remoteClipImage(id: UInt32, phase: WindowHostClipImagePhase, ok: Bool) {
        guard let flow = pasteFlow else { return }
        switch phase {
        case .started: flow.remoteStarted(id: id)
        case .sent: flow.sent(id)
        case .failed: flow.handle(.sendFailed(id))
        case .done: flow.done(id: id, ok: ok)
        }
    }

    /// Whether the window is in native full screen (`window.chromeState`).
    public var isInFullScreen: Bool { isFullScreen }

    // MARK: Density

    /// ⌘+/⌘-: one step on the focused window's app override, created from the
    /// value it shows now when the app had none (View ▸ Density does the same
    /// for an exact option).
    public func adjustDensity(_ delta: Double) {
        guard usesDensity, let pkg = densityPackage else { return }
        let next = DensityRules.stepped(from: density, by: delta)
        guard next != density else {
            // At the clamp the press cannot change anything, and a request
            // equal to the last one re-attached the phone's encoder for nothing
            // (the 10-27 burst). The press is a no-op: nothing is sent (WIN-37),
            // but the pill still says where the window is, so the key never
            // feels dead.
            Log.video.info("density press: the window is at the clamp, nothing to send")
            showDensityPill()
            return
        }
        // MCP-101: the person's own density change on this window hands a
        // phone-shape window back before the re-send below asks at WIN-5's size.
        agentShapeEvent(.densityChange)
        host.setDensity(next, forPackage: pkg)
        showDensityPill()
    }

    /// ⌘0: back to the Settings default (the app's override is cleared).
    public func resetDensity() {
        setDensityOverride(nil)
    }

    /// The View ▸ Density pick (nil is "Default") for this window's app.
    func setDensityOverride(_ value: Double?) {
        guard let pkg = densityPackage else { return }
        agentShapeEvent(.densityChange)  // MCP-101, as in adjustDensity
        host.setDensity(value, forPackage: pkg)
        showDensityPill()
    }

    // MARK: Density pill (WIN-10)

    private let densityPill = GlassPillView(text: "", showsProgress: false)
    private var densityPillTimer: Timer?
    /// The pill's words while it is up ("Density 125 %"), nil while hidden:
    /// the tests' evidence that a press was answered.
    private(set) var densityPillText: String?

    /// A density press or pick on this window: a short glass pill names the
    /// value the window shows now, for `DensityPill.duration`; another press
    /// restarts the clock. Nothing for a window whose dpi ignores density
    /// (the Phone Mirror, CONV-MAC-05) or that has no app yet.
    public func showDensityPill() {
        guard DensityPill.shows(usesDensity: usesDensity, package: densityPackage) else { return }
        let text = DensityPill.text(density)
        densityPillText = text
        if densityPill.superview == nil {
            densityPill.alphaValue = 0
            videoView.addSubview(densityPill)
        }
        densityPill.setText(text, showsProgress: false)
        let size = densityPill.fittingSize
        densityPill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2,
                                   y: (videoView.bounds.height - size.height) / 2,
                                   width: size.width, height: size.height)
        densityPill.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        densityPill.fade(to: 1, reduceMotion: dropReduceMotion)
        densityPillTimer?.invalidate()
        let timer = Timer(timeInterval: DensityPill.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideDensityPill() }
        }
        RunLoop.main.add(timer, forMode: .common)
        densityPillTimer = timer
    }

    /// The pill's time is up (or the test's clock says so): it fades, at once
    /// under Reduce Motion (CONV-MAC-22).
    func hideDensityPill() {
        densityPillTimer?.invalidate()
        densityPillTimer = nil
        guard densityPillText != nil else { return }
        densityPillText = nil
        densityPill.fade(to: 0, reduceMotion: dropReduceMotion)
    }

    /// The app's override or the Settings default changed: the phone gets the
    /// new dpi. The value itself is computed, so this only re-sends.
    public func applyStoredDensity() {
        // MCP-100: a phone-shape window reads no density setting, so a stored
        // change (another window's pick, Settings' clear, a link window
        // learning its app) re-sends nothing; only the person's pick on this
        // window hands it back (adjustDensity, setDensityOverride).
        guard window != nil, agentShape == nil else { return }
        sendResize()
    }

    /// Settings → General's default changed: apps without an override follow
    /// it at once.
    public func defaultDensityChanged() {
        // MCP-100: a phone-shape window reads neither density setting.
        guard usesDensity, densityOverride == nil, agentShape == nil else { return }
        applyStoredDensity()
    }

    /// A link or handoff window learned the app it shows: that app's override
    /// (if it has one) now applies.
    public func reapplyStoredDensity() {
        guard densityOverride != nil else { return }
        applyStoredDensity()
    }

    // MARK: Open Page on Mac (WIN-84, MENU-21)

    /// The package whose app-list entry says whether this window shows a
    /// browser: an app window's own, an adopted link or handoff window's once
    /// the phone named it; the Phone Mirror has none.
    open var pagePackage: String? { nil }

    /// The phone's live word on the display's top task (`window.title`'s
    /// `browser`, #443): true while a browser is on top — the app's own or a
    /// browser's Custom Tab another app opened on its task. nil until the
    /// phone says, and the app list decides then.
    private(set) var topActivityIsBrowser: Bool?

    /// A browser shows in this window: the phone's live `browser` when it sent
    /// one, else the app list's flag for the window's app (`browser: true`).
    public var isBrowserWindow: Bool {
        guard let pagePackage else { return false }
        return topActivityIsBrowser ?? host.isBrowser(pagePackage)
    }

    /// `window.title`'s `browser`: the capsule and Phone ▸ Open Page on Mac
    /// follow a Custom Tab opening and closing (WIN-84, MENU-21). A message
    /// without the flag leaves the last word standing.
    public func noteTopActivityBrowser(_ browser: Bool?) {
        guard let browser, browser != topActivityIsBrowser else { return }
        topActivityIsBrowser = browser
        refreshHeaderActions()
    }

    /// This window's request, as the pure machine.
    private(set) var pageFront = PageFrontMachine()
    /// The reply's deadline and the notice's hold run on this clock; a test
    /// drives it (the fresh note's pattern).
    final var pageFrontSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// The notice is three seconds of news; a test may shorten it.
    final var pageNoticeHold: Duration = .seconds(3)
    private(set) var pageNoticePill: GlassPillView?
    private var pageNoticeTask: Task<Void, Never>?
    private var pageTimerTask: Task<Void, Never>?
    private var pageFrontStartedAt: ContinuousClock.Instant?

    /// Whether the notice is up, so Esc can tell (and a test can read it).
    var isPageNoticeVisible: Bool { pageNoticePill?.fadeTarget == 1 }

    /// The page capsule, before Live Text: dimmed while its request is out.
    public func pageAction() -> HeaderAction {
        .openPage(busy: pageFront.isRequesting) { [weak self] in self?.openCurrentPageOnMac() }
    }

    /// Whether a pick can send: a browser window with a live picture and the
    /// phone online. A request already out is not a second one (the machine
    /// ignores it).
    var canOpenPageOnMac: Bool {
        isBrowserWindow && HeaderActionPolicy.isEnabled(.openPage, frozen: frozen,
                                                        offline: phoneControlsOffline)
    }

    /// The capsule's click and Phone ▸ Open Page on Mac ⌥⌘O: one `page.front`
    /// for this window's stream, nothing while the control is disabled.
    public func openCurrentPageOnMac() {
        guard canOpenPageOnMac, !pageFront.isRequesting else { return }
        stepPage(.trigger(seq: host.nextPageFrontSeq()))
    }

    /// A `page.front` reply. One for another request (or another window) is
    /// stale and the machine ignores it.
    public func pageFrontReplied(_ reply: PageFrontReply) {
        let ms = pageFrontStartedAt.map { Int(($0.duration(to: .now) / .milliseconds(1)).rounded()) } ?? -1
        let requestId = reply.seq
        let code = reply.closedCode
        let isCurrent = pageFront.state == .requesting(seq: reply.seq)
        if isCurrent {
            Log.app.notice("page.front stream=\(self.stream, privacy: .public) seq=\(requestId, privacy: .public) ok=\(reply.ok, privacy: .public) code=\(code, privacy: .public) ms=\(ms, privacy: .public)")
        }
        stepPage(.reply(seq: reply.seq, url: reply.ok ? reply.url : nil,
                        code: reply.ok ? nil : (reply.code ?? "failed")))
    }

    func stepPage(_ event: PageFrontMachine.Event) {
        let wasRequesting = pageFront.isRequesting
        let actions = pageFront.handle(event)
        for action in actions {
            switch action {
            case .send(let seq):
                pageFrontStartedAt = .now
                session.requestFrontPage(stream: stream, seq: seq)
            case .startTimer(let seq):
                pageTimerTask?.cancel()
                let sleep = pageFrontSleep
                pageTimerTask = Task { @MainActor [weak self] in
                    await sleep(PageFrontMachine.timeout)
                    guard !Task.isCancelled, let self else { return }
                    if self.pageFront.state == .requesting(seq: seq) {
                        let requestId = seq
                        Log.app.notice("page.front stream=\(self.stream, privacy: .public) seq=\(requestId, privacy: .public) ok=false code=timeout")
                    }
                    self.stepPage(.timeout(seq: seq))
                }
            case .openURL(let url):
                // The page goes to the Mac's browser and the phone's Recent
                // Pages (MENU-22); only the fact is logged.
                host.openPhonePage(url)
            case .showNotice(let notice):
                showPageNotice(notice.text)
            case .clearBusy:
                pageTimerTask?.cancel()
                pageTimerTask = nil
                pageFrontStartedAt = nil
            }
        }
        if wasRequesting != pageFront.isRequesting, !hasClosed { refreshHeaderActions() }
    }

    /// The notice over the picture for `pageNoticeHold`, or until Esc.
    func showPageNotice(_ text: String) {
        let pill = pageNoticePill ?? GlassPillView(text: text, showsProgress: false)
        if pageNoticePill == nil {
            pageNoticePill = pill
            videoView.addSubview(pill)
            pill.alphaValue = 0
        } else {
            pill.setText(text, showsProgress: false)
        }
        let size = pill.fittingSize
        pill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2, y: 24,
                            width: size.width, height: size.height)
        pill.autoresizingMask = [.minXMargin, .maxXMargin]
        pill.fade(to: 1, reduceMotion: dropReduceMotion)
        pageNoticeTask?.cancel()
        let hold = pageNoticeHold
        let sleep = pageFrontSleep
        pageNoticeTask = Task { @MainActor [weak self] in
            await sleep(hold)
            guard !Task.isCancelled else { return }
            self?.dismissPageNotice()
        }
    }

    /// Esc or the notice's own hold: it fades away.
    func dismissPageNotice() {
        pageNoticeTask?.cancel()
        pageNoticeTask = nil
        guard let pill = pageNoticePill else { return }
        pageNoticePill = nil
        pill.fade(to: 0, reduceMotion: dropReduceMotion) { [weak self, weak pill] in
            guard let pill, self?.pageNoticePill !== pill else { return }
            pill.removeFromSuperview()
        }
    }

    /// The window is going: the notice and the timers go with it, no fade.
    private func closePageNotice() {
        pageNoticeTask?.cancel()
        pageNoticeTask = nil
        pageTimerTask?.cancel()
        pageTimerTask = nil
        pageNoticePill?.removeFromSuperview()
        pageNoticePill = nil
    }

    // MARK: Navigation

    /// Menu action (target nil, responder chain). Enabled in every stream window.
    /// Live Text freezes it: the phone behind the frozen frame is paused.
    @objc public func navigateBack(_ sender: Any?) {
        guard HeaderActionPolicy.allowsPhoneShortcut(frozen: frozen,
                                                     offline: phoneControlsOffline) else { return }
        personSession().nav(stream: stream, action: "back")
    }

    /// `close_window` sets it before closing: the close is that connection's (MCP-52).
    public var closedBy: MCPClientID?

    /// MCP-84: the one way the person's input reaches the phone (clicks,
    /// keys, Back, Home, Recents, the paste key): an agent's call on this
    /// window hears it.
    public func personSession() -> any StreamSessionSink {
        host.notePersonInput(stream)
        return session
    }

    // MARK: Input routing

    /// A touch that passed through the Immersive hot zone restarts the rest, so
    /// the pill can never appear while the finger is still tapping there
    /// (DwellPill.clickReachedApp; the touch itself goes on as normal input,
    /// with no added delay). Doubles as the scripted check's path.
    func touchInHotZone(_ event: TouchEvent) {
        guard !chromeAlwaysVisible, style == .immersive, let window, window.isVisible,
              !isFullScreen, !chrome.openingCover.isShowing, event.action == .down else { return }
        let bounds = videoBounds()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = CGPoint(x: CGFloat(event.nx) * bounds.width, y: CGFloat(event.ny) * bounds.height)
        if dwell.zone.contains(point) {
            dwell.clickReachedApp(at: point, now: now())
            refreshDwell()
        }
    }

    private func handle(_ command: InputMapper.Command) {
        switch command {
        case .touch(let event):
            touchInHotZone(event)
            personSession().touch(event, stream: stream)
        case .scroll(let event):
            personSession().scroll(event, stream: stream)
        case .hover(let event):
            session.hover(event, stream: stream)
        case .key(let event):
            personSession().key(event, stream: stream)
        case .text(let text):
            personSession().text(stream: stream, text: text)
        case .nav(let action):
            personSession().nav(stream: stream, action: action)
        case .adjustDensity(let delta):
            adjustDensity(delta)
        case .resetDensity:
            resetDensity()
        }
    }
}

/// The density pill's rules (WIN-10): its words, how long it stays and which
/// windows show it. Pure, so the tests pin them without a window.
enum DensityPill {
    /// How long the pill stays after the last press or pick.
    static let duration: TimeInterval = 1.5

    /// "Density 125 %": the value the window shows now, in the menu's own
    /// spaced percent.
    static func text(_ density: Double) -> String {
        "Density \(Int((density * 100).rounded())) %"
    }

    /// Only a window whose dpi follows density and that knows its app: never
    /// the Phone Mirror (CONV-MAC-05), never a link window before its app.
    static func shows(usesDensity: Bool, package: String?) -> Bool {
        guard usesDensity, let package else { return false }
        return !package.isEmpty
    }
}
