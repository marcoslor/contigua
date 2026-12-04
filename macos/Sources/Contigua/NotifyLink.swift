// A forwarded notification's Open link button (NOTIFY-24, docs/design/notify.md).
//
// Both halves are pure: the scan reads the notification's title and text the
// way Send to Mac reads a shared text (ShareInPolicy), and the plan decides
// which of the Mac's own buttons fit next to the phone's. The open itself runs
// only when the person clicks, in the Mac's default browser, and never
// reaches the phone, the pasteboard or a log.

import Foundation

enum NotifyLink {
    /// The one web link in a notification, or nil: the title and the text
    /// together hold exactly one distinct `http`/`https` word, and that word
    /// passes `ShareInPolicy.webURL` (LinkPolicy plus a host). Two different
    /// links, a link `LinkPolicy` refuses, or none at all give nil; any other
    /// scheme (`file:`, `javascript:`, `contigua:`, `intent:`, custom) is never
    /// a candidate, so it is never opened.
    static func find(title: String?, text: String?) -> URL? {
        var distinct: [String] = []
        for field in [title, text] {
            guard let field, !field.isEmpty else { continue }
            for candidate in ShareInPolicy.webLinkCandidates(field) where !distinct.contains(candidate) {
                distinct.append(candidate)
                if distinct.count > 1 { return nil }
            }
        }
        guard distinct.count == 1 else { return nil }
        return ShareInPolicy.webURL(distinct[0])
    }
}

/// The Mac's own buttons on a forwarded banner, after the phone's (NOTIFY-24).
struct NotifyBannerExtras: Equatable {
    var copyCode: Bool
    var openLink: Bool

    /// The phone advertises at most three actions (NOTIFY-3); Open link only
    /// joins while the banner's buttons stay within that.
    static let maxActions = 3

    /// Copy code keeps today's rule — present whenever a code was found
    /// (NOTIFY-10) — and comes first, so a code is never crowded out. Open link
    /// is added only when a link was found and the phone's actions plus Copy
    /// code leave room under `maxActions`.
    static func plan(phoneActions: Int, hasCode: Bool, hasLink: Bool) -> NotifyBannerExtras {
        let used = max(0, phoneActions) + (hasCode ? 1 : 0)
        return NotifyBannerExtras(copyCode: hasCode, openLink: hasLink && used < maxActions)
    }
}
