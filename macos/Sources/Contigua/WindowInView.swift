// Whether a person can see the window a view is in (DECK-37): not closed, not
// minimised and not wholly covered.

import AppKit
import SwiftUI

struct WindowInView: NSViewRepresentable {
    let onChange: (Bool) -> Void
    /// The window is closing, which covering or minimising it is not.
    var onClose: (() -> Void)?

    /// `occlusionState` can say hidden for the front window (StreamPause), so
    /// the key window always counts as seen.
    static func isSeen(visible: Bool, minimised: Bool, uncovered: Bool, key: Bool) -> Bool {
        visible && !minimised && (uncovered || key)
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
        probe.onClose = onClose
    }

    static func dismantleNSView(_ probe: Probe, coordinator: ()) {
        probe.onChange = nil
        probe.onClose = nil
    }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        var onClose: (() -> Void)?
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let centre = NotificationCenter.default
            centre.removeObserver(self)
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
                             NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                    centre.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
                }
                centre.addObserver(self, selector: #selector(windowCloses),
                                   name: NSWindow.willCloseNotification, object: window)
            }
            windowChanged()
        }

        /// Read on the next turn: a closing window is still visible while it
        /// says so, and SwiftUI may be in the middle of an update.
        @objc private func windowChanged() {
            Task { @MainActor [weak self] in self?.report() }
        }

        @objc private func windowCloses() { onClose?() }

        private func report() {
            let seen = window.map {
                WindowInView.isSeen(visible: $0.isVisible, minimised: $0.isMiniaturized,
                                    uncovered: $0.occlusionState.contains(.visible), key: $0.isKeyWindow)
            } ?? false
            guard seen != last else { return }
            last = seen
            onChange?(seen)
        }
    }
}
