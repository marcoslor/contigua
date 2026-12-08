// The Deck's banner, spoken (CONV-MAC-23): a banner appears without the
// person's action, so VoiceOver hears its words once instead of only finding
// them by navigating. DECK-15's banner is one line plus at most a detail; the
// announcement carries both, and the same words never talk twice inside the
// throttle's window (a repeated cause updates in place, DECK-15).
//
// The posting is a seam (`post`, `now`) so the tests prove the throttle and
// the text without a live VoiceOver.

import AppKit
import ContiguaCore

@MainActor
public final class BannerAnnouncer {
    /// The throttle's window: identical words are not said again inside it.
    static let minimumInterval: TimeInterval = 2

    private var lastText: String?
    private var lastAt: Date?
    private let post: (String) -> Void
    private let now: () -> Date

    public init(post: ((String) -> Void)? = nil, now: (() -> Date)? = nil) {
        self.post = post ?? Self.postToVoiceOver
        self.now = now ?? Date.init
    }

    /// What VoiceOver hears: the banner's line and the step under it, in the
    /// same order the view draws them (DECK-15).
    static func announcement(for banner: Banner) -> String {
        [banner.text, banner.detail].compactMap { $0 }.joined(separator: " ")
    }

    /// One banner change: posts the announcement and returns its text, or
    /// returns nil for a banner that went away, an empty line, or the same
    /// words inside `minimumInterval`. A banner that leaves re-arms its text,
    /// so the same problem seen again is announced again.
    @discardableResult
    public func update(_ banner: Banner?) -> String? {
        guard let banner else {
            lastText = nil
            lastAt = nil
            return nil
        }
        let text = Self.announcement(for: banner)
        guard !text.isEmpty else { return nil }
        let at = now()
        if text == lastText, let lastAt, at.timeIntervalSince(lastAt) < Self.minimumInterval {
            return nil
        }
        lastText = text
        lastAt = at
        post(text)
        return text
    }

    /// The real announcement, at medium priority: it queues behind what
    /// VoiceOver is reading rather than cutting it off. A process with no
    /// application (the unit tests) says nothing.
    static func postToVoiceOver(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                NSAccessibility.NotificationUserInfoKey.announcement: text,
                NSAccessibility.NotificationUserInfoKey.priority:
                    NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }
}
