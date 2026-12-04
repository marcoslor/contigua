// Phone ▸ Continue on Phone for one stream window (app-windows.md WIN-83,
// menus.md MENU-20). The machine is ContiguaCore's `ContinueOnPhoneMachine`;
// this file runs its actions: the `task.release` send, the answer's deadline
// and the window's one refusal line. A verified move needs no code here: the
// phone closes the stream with `window.closed reason: "moved_to_phone"` and the
// window ends on its existing remote-close path (WIN-49).

import AppKit
import ContiguaCore

extension StreamWindowController {
    /// What the rule sees of this window: the Phone Mirror shows display 0
    /// already, every other stream window is one task on its own display.
    var continueOnPhoneKind: ContinueOnPhoneRule.Kind {
        self is PhoneWindowController ? .phoneMirror : .appWindow
    }

    /// Whether Phone ▸ Continue on Phone may act on this window now (MENU-20).
    var canContinueOnPhone: Bool {
        ContinueOnPhoneRule.enabled(kind: continueOnPhoneKind,
                                    live: firstFrameNoted && !hasClosed,
                                    frozen: frozen, offline: phoneControlsOffline,
                                    pending: continueOnPhone.isPending)
    }

    /// The person's pick (the menu item or ⇧⌘↩) for this window.
    func requestContinueOnPhone() {
        runContinueOnPhone(.request(eligible: canContinueOnPhone))
    }

    /// The phone answered `cannot_return` for this stream: the window stays.
    func continueOnPhoneRefused() {
        runContinueOnPhone(.refused)
    }

    /// The window is closing: a release in flight ends with it.
    func continueOnPhoneWindowClosed() {
        runContinueOnPhone(.windowClosed)
        continueOnPhoneNoticeTask?.cancel()
        continueOnPhoneNoticeTask = nil
        // The window is going: the line goes with it, no fade to wait out.
        continueOnPhoneNotice?.removeFromSuperview()
        continueOnPhoneNotice = nil
    }

    /// One transition, logged with closed tokens and the stream id only, and
    /// its actions run.
    func runContinueOnPhone(_ event: ContinueOnPhoneMachine.Event) {
        let before = continueOnPhone.name
        let actions = continueOnPhone.handle(event)
        if before != continueOnPhone.name || !actions.isEmpty {
            Log.app.notice("stream \(self.stream, privacy: .public) release: \(before, privacy: .public) --\(ContinueOnPhoneMachine.name(of: event), privacy: .public)--> \(self.continueOnPhone.name, privacy: .public)")  // log-ok: a stream id and closed machine tokens
        }
        for action in actions {
            switch action {
            case .send:
                session.releaseTask(stream: stream)
            case .startTimeout:
                startContinueOnPhoneTimeout()
            case .cancelTimeout:
                continueOnPhoneTimeout?.cancel()
                continueOnPhoneTimeout = nil
            case .showRefusal:
                showContinueOnPhoneNotice()
            }
        }
        // The item is disabled while a release is in flight, and comes back
        // when the window stays.
        if !hasClosed { refreshMenuState() }
    }

    private func startContinueOnPhoneTimeout() {
        continueOnPhoneTimeout?.cancel()
        let sleep = continueOnPhoneSleep
        continueOnPhoneTimeout = Task { [weak self] in
            await sleep(ContinueOnPhoneMachine.timeout)
            guard !Task.isCancelled, let self else { return }
            self.continueOnPhoneTimeout = nil
            self.runContinueOnPhone(.timedOut)
        }
    }

    // MARK: The refusal line

    /// Whether the line is up, so Esc can tell (and a test can read it).
    var isContinueOnPhoneNoticeVisible: Bool { continueOnPhoneNotice?.fadeTarget == 1 }

    /// "Couldn't move <App> to your phone. It's still open here." for five
    /// seconds, or until Esc; the window and its stream stay as they were.
    func showContinueOnPhoneNotice() {
        let text = ContinueOnPhoneCopy.refusal(app: barTitle)
        let pill: GlassPillView
        if let existing = continueOnPhoneNotice {
            pill = existing
            pill.setText(text, showsProgress: false)
        } else {
            pill = GlassPillView(text: text, showsProgress: false)
            continueOnPhoneNotice = pill
            pill.alphaValue = 0
            videoView.addSubview(pill)
        }
        pill.setAccessibilityElement(true)
        pill.setAccessibilityRole(.staticText)
        pill.setAccessibilityLabel(text)
        layoutContinueOnPhoneNotice()
        pill.fade(to: 1, reduceMotion: continueOnPhoneReduceMotion)
        BannerAnnouncer.postToVoiceOver(text)
        scheduleContinueOnPhoneNoticeHide()
    }

    /// Esc, the line's own five seconds, or the window closing: the line goes.
    func dismissContinueOnPhoneNotice() {
        continueOnPhoneNoticeTask?.cancel()
        continueOnPhoneNoticeTask = nil
        guard let pill = continueOnPhoneNotice else { return }
        continueOnPhoneNotice = nil
        pill.fade(to: 0, reduceMotion: continueOnPhoneReduceMotion) { [weak self, weak pill] in
            guard let pill, self?.continueOnPhoneNotice !== pill else { return }
            pill.removeFromSuperview()
        }
    }

    private var continueOnPhoneReduceMotion: Bool {
        Motion.reduce(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func scheduleContinueOnPhoneNoticeHide() {
        continueOnPhoneNoticeTask?.cancel()
        let hold = continueOnPhoneNoticeHold
        let sleep = continueOnPhoneSleep
        continueOnPhoneNoticeTask = Task { [weak self] in
            await sleep(hold)
            guard !Task.isCancelled, let self else { return }
            self.dismissContinueOnPhoneNotice()
        }
    }

    private func layoutContinueOnPhoneNotice() {
        guard let pill = continueOnPhoneNotice else { return }
        let size = pill.fittingSize
        pill.frame = NSRect(x: (videoView.bounds.width - size.width) / 2, y: 24,
                            width: size.width, height: size.height)
        pill.autoresizingMask = [.minXMargin, .maxXMargin]
    }
}
