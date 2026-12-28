// The panel's debug host and control driver for the host e2e. A quiet run
// cannot open a MenuBarExtra's status item (that is the window server's), so
// `panelopen` shows the menu bar's exact content in a plain window; the Deck
// popover opens through its own state (`deckpanel`). Both then drive the real
// SwiftUI controls: a click or drag goes through NSApplication's event queue,
// the path a person's pointer takes, and the phone counts the effect.
//
// SwiftUI keeps its controls inside one hosting view, so the controls are
// found by walking the panel's key-view loop: one KeyViewProxy per focusable
// row (macOS 26 hosts the volume as a bare NSSlider instead), the DND switch
// and the Now Playing popup as real AppKit views. The loop's order is the
// panel's own (PhonePanelItem.focusOrder); a control is only mapped while
// every item has one. A check that a click landed is the phone receiving
// `phone.dnd` / `media.command`, not the action being called.

import AppKit
import ContiguaCore
import SwiftUI

@MainActor
enum PanelProbe {
    enum Host: String {
        case panel
        case deck
        /// The real status item's panel window (what a person sees). It is not
        /// reachable in a quiet host run (no click on the status item), only in
        /// the VM's visible run.
        case real
    }

    private static var hostWindow: NSWindow?
    /// The SwiftUI content inside the wrapper; `fit` sizes the window from it.
    private static var hostView: NSView?
    private static weak var controller: ConnectionController?
    /// The gap between the wrapper's edge and the hosted content: MenuBarPanel's.
    private static let wrapInset = PanelCard.inset

    /// `panelattach`: give the probe this run's controller without opening the
    /// debug host window. A visible run opens the real status-item panel; its
    /// dump/point routes still need the controller.
    static func attach(controller: ConnectionController) {
        self.controller = controller
    }

    /// `panelopen`: the menu bar's content in a window of its own, wrapped the
    /// way MenuBarPanel wraps it (the tinted glass, the corner, the inset),
    /// so a shot of it is the panel a person sees.
    static func open(controller: ConnectionController) {
        self.controller = controller
        if let hostWindow {
            hostWindow.makeKeyAndOrderFront(nil)
            (hostWindow as? MenuBarPanel)?.focusFirstPhoneControl(steps: PhonePanelItem.openingFocusSteps(
                for: PhoneControlsState(controller: controller)))
            controller.beginPanelFrontWatch()
            return
        }
        // The gear opens the app's one status-item menu (MenuBarPanel.swift),
        // anchored to the gear's own button as the real card's does.
        let view = NSHostingView(rootView: MenuBarContent(onSecondaryMenu: {
            guard let anchor = gearAnchor() else {
                MenuBarController.current?.openSecondaryMenu()
                return
            }
            MenuBarController.current?.openSecondaryMenu(anchor: anchor)
        }, onLookChange: { look in
            (hostWindow?.contentView as? PanelCard)?.show(look)
        }).environment(controller))
        hostView = view
        let card = PanelCard(host: view)
        card.show(PhoneControlsState(controller: controller).look)
        // A non-activating panel, as the status item's is; mouse moves reach
        // the controls so the hover states follow the pointer.
        let window = MenuBarPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("contigua-panel")
        window.isFloatingPanel = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = card
        fit(window)
        if let screen = NSScreen.main {
            window.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 60,
                                                y: screen.visibleFrame.maxY - 40))
        }
        // orderFrontRegardless moves the host onto the run's virtual display
        // (BackgroundMode/VirtualDisplay); makeKeyAndOrderFront would leave it
        // on the person's screen in a quiet run.
        window.orderFrontRegardless()
        window.makeKey()
        // The card opens on its first phone module, as MenuBarController's
        // showPanel does (PANEL-7/PANEL-20); while it is open the foreground
        // read runs (PANEL-26).
        window.focusFirstPhoneControl(steps: PhonePanelItem.openingFocusSteps(
            for: PhoneControlsState(controller: controller)))
        controller.beginPanelFrontWatch()
        hostWindow = window
    }

    /// `panelclose`.
    static func close() {
        hostWindow?.orderOut(nil)
        controller?.endPanelFrontWatch()
    }

    /// The hosted card's gear frame on screen, for the gear's menu anchor
    /// (`gearanchor`). The probe host wraps the card exactly as the real panel
    /// does, so the same `MenuBarMenuAnchor.gearRect` serves both.
    static func gearAnchor() -> NSRect? {
        guard let window = hostWindow, let card = window.contentView as? PanelCard else { return nil }
        return MenuBarMenuAnchor.gearRect(host: card.hostFrame, panel: window.frame)
    }

    /// `panelfocus HOST`: the item ID holding the card's keyboard focus, or
    /// "none". The focus rule is the panel's own (PANEL-7): a quiet run cannot
    /// press a key into a non-activating panel, so the check reads where the
    /// ring landed rather than what a key would do.
    static func focusedItem(host: String) -> String? {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host),
              let responder = window.firstResponder as? NSView else { return nil }
        let items = PhonePanelItem.focusOrder(for: state, showsGear: showsGear(host))
            .filter { $0.isEnabled(in: state) }
        let views = laidOutViews(in: window)
        guard let index = views.firstIndex(where: { $0 === responder }),
              index < items.count else { return "none" }
        return items[index].id
    }

    /// `deckpanel`: the status pill's popover (the pill itself is a toolbar
    /// item, not reachable without the real pointer in a quiet run; opening it
    /// is setup, the switch inside is the control under test).
    static func openDeckPopover(controller: ConnectionController) {
        self.controller = controller
        controller.openDeckPanel()
    }

    /// `paneldump HOST PATH`: the panel's model rows and the real controls the
    /// hosting view laid out, as JSON.
    static func dump(host: String, to path: String) -> Bool {
        guard let host = Host(rawValue: host) else { return false }
        guard let state = currentState(host) else { return false }
        guard let window = window(for: host) else { return false }
        let items = PhonePanelItem.focusOrder(for: state, showsGear: showsGear(host))
        let focusable = items.filter { $0.isEnabled(in: state) }
        settle(window, items: focusable)
        let controls = controlFrames(in: window)
        let rows: [[String: Any]] = items.enumerated().map { index, item in
            [
                "id": item.id,
                "kind": item.rawValue,
                "label": label(item, state: state),
                "enabled": enabled(item, state: state),
                "index": index,
            ]
        }
        let frames: [[String: Any]] = controls.enumerated().map { index, frame in
            ["index": index, "x": frame.minX, "y": frame.minY,
             "width": frame.width, "height": frame.height]
        }
        let root: [String: Any] = [
            "width": PhonePanelView.width,
            "phone": state.phoneName,
            "status": state.headline,
            "battery": state.shownBattery ?? -1,
            "reason": state.reason ?? "",
            "mapped": focusable.count == controls.count,
            "items": rows,
            "controls": frames,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else {
            return false
        }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// `panelhover HOST ID`: the control's hover highlight is forced on (the
    /// PanelHoverDebug item), so a shot shows the hover state. A quiet run cannot
    /// move the pointer, and synthetic moves do not reach SwiftUI's hover tracking;
    /// a real pointer's hover is the control's own onHover, proved in the VM.
    static func hover(host: String, id: String) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host) else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard control(for: id, state: state, host: host, in: window) != nil else { return false }
        PanelHoverDebug.shared.itemID = id
        pump(0.3)
        return true
    }

    /// `panelhoverout`: clears the forced hover.
    static func hoverOut() -> Bool {
        PanelHoverDebug.shared.itemID = nil
        pump(0.3)
        return true
    }

    /// `panelpoint HOST ID PATH`: the control's centre in Quartz screen
    /// coordinates, so a visible VM run can move the real pointer onto it.
    static func point(host: String, id: String, to path: String) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host) else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard let target = control(for: id, state: state, host: host, in: window) else {
            return false
        }
        // A visible run's click needs a key window; the debug host panel is
        // non-activating, so its first click would otherwise only raise it.
        window.makeKeyAndOrderFront(nil)
        pump(0.2)
        let local = window.convertPoint(toScreen: NSPoint(x: target.frame.midX,
                                                          y: target.frame.midY))
        let top = window.screen?.frame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0
        let point = "\(local.x) \(top - local.y)\n"
        return (try? point.write(toFile: path, atomically: true, encoding: .utf8)) != nil
    }

    /// `panelclick HOST ID`: a click at the control's own frame, through the
    /// app's event queue.
    static func click(host: String, id: String) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host) else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard let target = control(for: id, state: state, host: host, in: window) else { return false }
        let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        switch target.kind {
        case .switch:
            // The switch's own click: an NSSwitch's mouseDown runs a tracking
            // loop that would wait for the queue in a quiet run.
            (switchView(in: window) as? NSSwitch)?.performClick(nil)
            pump(0.3)
        case .slider:
            send(.leftMouseDown, at: point, in: window)
            send(.leftMouseUp, at: point, in: window)
            pump(0.3)
        case .button, .popup:
            send(.leftMouseDown, at: point, in: window)
            send(.leftMouseUp, at: point, in: window)
            pump(0.2)
        }
        return true
    }

    /// `paneldrag HOST ID FRACTION`: the volume slider, from its current knob
    /// to the fraction of the track.
    static func drag(host: String, id: String, fraction: Double) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host) else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard let target = control(for: id, state: state, host: host, in: window) else { return false }
        let clamped = min(max(fraction, 0), 1)
        let startFraction = min(max(state.volumeFraction ?? 0.2, 0), 1)
        // The track's interactive span, inset by the knob's radius.
        let inset: CGFloat = 8
        let startX = target.frame.minX + inset
            + (target.frame.width - inset * 2) * startFraction
        let endX = target.frame.minX + inset
            + (target.frame.width - inset * 2) * clamped
        let y = target.frame.midY
        send(.leftMouseDown, at: CGPoint(x: startX, y: y), in: window)
        for step in 1...10 {
            let t = Double(step) / 10
            send(.leftMouseDragged, at: CGPoint(x: startX + (endX - startX) * t, y: y), in: window)
            pump(0.02)
        }
        send(.leftMouseUp, at: CGPoint(x: endX, y: y), in: window)
        pump(0.4)
        return true
    }

    /// `panelvolumedrag HOST FRACTION PATH`: a several-step drag that records
    /// what the slider showed after each step, before any phone echo can be
    /// mistaken for the pointer. The trace is the display the person sees, not
    /// the phone's last report.
    static func volumeDrag(host: String, fraction: Double, to path: String) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host) else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard let target = control(for: PhonePanelItem.volume.id, state: state, host: host,
                                   in: window) else { return false }
        let clamped = min(max(fraction, 0), 1)
        let startFraction = min(max(PhoneVolumeDebug.display, 0), 1)
        let inset: CGFloat = 8
        let startX = target.frame.minX + inset
            + (target.frame.width - inset * 2) * startFraction
        let endX = target.frame.minX + inset
            + (target.frame.width - inset * 2) * clamped
        let y = target.frame.midY
        var steps: [[String: Any]] = [["step": 0, "target": startFraction,
                                      "display": PhoneVolumeDebug.display,
                                      "phone": state.volumeFraction ?? -1,
                                      "phase": PhoneVolumeDebug.phase]]
        send(.leftMouseDown, at: CGPoint(x: startX, y: y), in: window)
        for step in 1...10 {
            let t = Double(step) / 10
            send(.leftMouseDragged, at: CGPoint(x: startX + (endX - startX) * t, y: y),
                 in: window)
            pump(0.02)
            let current = currentState(host)
            steps.append(["step": step,
                          "target": startFraction + (clamped - startFraction) * t,
                          "display": PhoneVolumeDebug.display,
                          "phone": current?.volumeFraction ?? -1,
                          "phase": PhoneVolumeDebug.phase])
        }
        send(.leftMouseUp, at: CGPoint(x: endX, y: y), in: window)
        pump(0.4)
        steps.append(["step": 11, "target": clamped,
                      "display": PhoneVolumeDebug.display,
                      "phone": currentState(.panel)?.volumeFraction ?? -1,
                      "phase": PhoneVolumeDebug.phase])
        let data = try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted])
        guard let data else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// `panelringer HOST MODE`: choose one of the Ringer tile's menu rows. The
    /// tile must be laid out and enabled; the action is the menu item's own
    /// (the same closure the label's Menu builds), and the phone's next `state`
    /// moves the checkmark, never an optimistic local guess.
    static func ringer(host: String, mode: PhoneRingerMode) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host), let controller else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard PhonePanelItem.ringer.isEnabled(in: state),
              state.ringerMenu.contains(where: { $0.mode == mode }),
              control(for: PhonePanelItem.ringer.id, state: state, host: host, in: window) != nil else {
            return false
        }
        PhoneControlsActions(controller: controller, openDeck: {}).setRinger(mode)
        return true
    }

    /// `panelhotspot HOST PICK`: one of the hotspot module's menu rows, as
    /// `ringer` does: laid out, enabled, then the row's own action.
    static func hotspot(host: String, pick: HotspotPick) -> Bool {
        guard let host = Host(rawValue: host), let state = currentState(host),
              let window = window(for: host), let controller else { return false }
        settle(window, items: focusableItems(state, host: host))
        guard PhonePanelItem.hotspot.isEnabled(in: state),
              state.hotspotMenu.contains(where: { $0.pick == pick && $0.enabled }),
              control(for: PhonePanelItem.hotspot.id, state: state, host: host, in: window) != nil else {
            return false
        }
        PhoneControlsActions(controller: controller, openDeck: {}).pickHotspot(pick)
        return true
    }

    /// `panelwindows PATH`: what the app's windows are, for a failed lookup
    /// (the popover is its own window and may not be there yet).
    static func windowsReport(to path: String) -> Bool {
        let lines = NSApp.windows.map { window in
            "\(type(of: window)) title=\(window.title) id=\(window.identifier?.rawValue ?? "-")"
                + " visible=\(window.isVisible) frame=\(Int(window.frame.width))x\(Int(window.frame.height))"
                + " controls=\(controlViews(in: window).count)"
        }
        return (try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)) != nil
    }

    // MARK: - Lookup

    /// What a laid-out control is, by the view SwiftUI put there.
    private enum Kind {
        case slider, button, popup, `switch`
    }

    private struct Control {
        let frame: CGRect
        let kind: Kind
    }

    /// Resize a host window the panel's own content height: the panel gains
    /// and loses the one reason line and the agent row, and the window is made
    /// once, so it would otherwise keep the height of an earlier state.
    private static func fit(_ window: NSWindow) {
        guard let view = hostView, let content = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let height = view.fittingSize.height + wrapInset * 2
        let size = CGSize(width: PhonePanelView.width + wrapInset * 2, height: height)
        guard height > wrapInset * 2, abs(content.frame.height - size.height) > 0.5 else { return }
        window.setContentSize(size)
        content.layoutSubtreeIfNeeded()
    }

    /// The panel's view tree follows the controller's state: a row that was
    /// disabled when the window opened has no key-view proxy until the next
    /// render, and the panel's height follows the reason line. A dump or a click
    /// that reads the tree in the same turn the state changed would see the old
    /// one (fewer controls than rows, or rows in another order). Give SwiftUI
    /// its turns first — the same ones a person's pointer sees.
    private static func settle(_ window: NSWindow, items: [PhonePanelItem]) {
        for _ in 0..<20 {
            fit(window)
            if controlViews(in: window).count == items.count { return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    private static func currentState(_ host: Host) -> PhoneControlsState? {
        guard let controller else { return nil }
        var state = PhoneControlsState(controller: controller)
        state.inWindow = host == .deck
        return state
    }

    /// The menu bar panel has the gear; the Deck's popover has neither the gear
    /// nor a footer.
    private static func showsGear(_ host: Host) -> Bool {
        switch host {
        case .deck: return false
        case .panel, .real: return true
        }
    }

    /// The controls SwiftUI actually lays out and focuses: a disabled control
    /// has no key-view proxy, so the focusable order leaves it out. Dumps still
    /// report every item with its reason; mapping counts only enabled ones.
    private static func focusableItems(_ state: PhoneControlsState, host: Host) -> [PhonePanelItem] {
        PhonePanelItem.focusOrder(for: state, showsGear: showsGear(host))
            .filter { $0.isEnabled(in: state) }
    }

    private static func window(for host: Host) -> NSWindow? {
        switch host {
        case .panel:
            return hostWindow?.isVisible == true ? hostWindow : nil
        case .deck:
            // The popover is its own window above the Deck; take the visible
            // one that carries the panel's controls.
            let candidates = NSApp.windows.filter { $0.isVisible && $0 !== DeckWindow.window }
            return candidates.first { !controlViews(in: $0).isEmpty }
        case .real:
            // The status item's window: panel-sized, not our host, not the
            // Deck. (With the Deck popover also open, the frontmost wins.)
            return NSApp.windows.first {
                $0.isVisible && $0 !== hostWindow && $0 !== DeckWindow.window
                    && (280...400).contains($0.frame.width) && $0.frame.height >= 250
            }
        }
    }

    private static func control(for id: String, state: PhoneControlsState, host: Host,
                                in window: NSWindow) -> Control? {
        let controls = laidOut(in: window)
        // The volume's track is the only track-height control, so it is found
        // by shape even when a disabled row has no proxy.
        if id == PhonePanelItem.volume.id {
            return controls.first { $0.kind == .slider }
        }
        // The index mapping is only valid while every enabled item has a
        // control: a disabled control has no key-view proxy and is not there
        // to click anyway.
        let items = focusableItems(state, host: host)
        guard items.count == controls.count,
              let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return controls[index]
    }

    private static func label(_ item: PhonePanelItem, state: PhoneControlsState) -> String {
        switch item {
        case .ring: return state.ringTitle
        case .ringer: return state.ringerTitle
        case .sessions: return state.pickerTitle
        case .installApk: return state.installTitle
        default: return item.label
        }
    }

    private static func enabled(_ item: PhonePanelItem, state: PhoneControlsState) -> Bool {
        item.isEnabled(in: state)
    }

    /// The window's laid-out controls, top to bottom: SwiftUI's key-view
    /// proxies plus the real AppKit controls it hosts (the DND switch, the Now
    /// Playing popup).
    private static func laidOut(in window: NSWindow) -> [Control] {
        controlViews(in: window)
            .map { view in
                // Window coordinates: the same space an NSEvent's location is
                // in, and the same one a top-down sort needs.
                let frame = view.convert(view.bounds, to: nil)
                let name = String(describing: type(of: view))
                let kind: Kind
                if view is NSSwitch {
                    kind = .switch
                } else if name.contains("PopupButton") {
                    kind = .popup
                } else if frame.height < 20 && frame.width > 150 {
                    kind = .slider
                } else {
                    kind = .button
                }
                return Control(frame: frame, kind: kind)
            }
            .sorted { $0.frame.maxY > $1.frame.maxY }
    }

    private static func controlFrames(in window: NSWindow) -> [CGRect] {
        laidOut(in: window).map(\.frame)
    }

    /// The same controls in the same top-to-bottom order, as views: the focus
    /// check matches the first responder to one of them.
    private static func laidOutViews(in window: NSWindow) -> [NSView] {
        controlViews(in: window).sorted { a, b in
            let fa = a.convert(a.bounds, to: nil), fb = b.convert(b.bounds, to: nil)
            return fa.maxY > fb.maxY
        }
    }

    private static func controlViews(in window: NSWindow) -> [NSView] {
        guard let content = window.contentView else { return [] }
        return keyLoopControls(in: content)
    }

    private static func switchView(in window: NSWindow) -> NSView? {
        controlViews(in: window).first { $0 is NSSwitch }
    }

    /// The panel's controls in its real key-view loop, the order a person's Tab
    /// walks and PhonePanelItem.focusOrder describes. The view tree's order is
    /// not that order: macOS 26 hosts the volume slider as a bare NSSlider ahead
    /// of the gear's KeyViewProxy, while macOS 27 makes it a KeyViewProxy in
    /// place. A popup's own subviews are not controls of their own.
    static func keyLoopControls(in root: NSView) -> [NSView] {
        var controls: [NSView] = []
        var seen: Set<ObjectIdentifier> = []
        var next = root.nextKeyView
        while let view = next, view !== root, seen.insert(ObjectIdentifier(view)).inserted {
            if isControl(view), view.isDescendant(of: root),
               !controls.contains(where: { view.isDescendant(of: $0) }) {
                controls.append(view)
            }
            next = view.nextKeyView
        }
        return controls
    }

    static func isControl(_ view: NSView) -> Bool {
        let name = String(describing: type(of: view))
        return name.contains("KeyViewProxy") || view is NSSwitch || view is NSSlider
            || name.contains("PopupButton")
    }

    // MARK: - Events

    private static func event(_ type: NSEvent.EventType, at point: CGPoint,
                              in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private static func send(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event = event(type, at: point, in: window) else { return }
        window.sendEvent(event)
    }

    /// Hand the run loop back so the app dispatches what was posted and the
    /// phone's reply can land.
    private static func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }
}

/// The item whose hover the e2e forces on (`panelhover`). A real pointer's hover
/// is the control's own onHover; a quiet run cannot move the pointer, so the
/// route sets this and the control draws as hovered.
@MainActor
@Observable
final class PanelHoverDebug {
    static let shared = PanelHoverDebug()
    var itemID: String?
}
