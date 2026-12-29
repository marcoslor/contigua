// Synthetic data for `--preview STATE` (screenshots of states that cannot be
// staged against a fake phone). Never used on a normal launch.

import AppKit
import ContiguaCore
import SwiftUI

enum PreviewData {
    private static let names = ["Camera", "Chrome", "Gallery", "Gmail", "Maps", "Messages", "Phone",
                                "Play Store", "Settings", "Spotify", "Telegram", "WhatsApp", "YouTube", "Clock",
                                "Authenticator", "Calculator", "Calendar", "Contacts", "Drive", "Files", "Fitbit",
                                "Keep Notes", "RootlessJamesDSP", "Netflix", "Slack", "Signal", "Uber", "Waze",
                                "Wallet", "Weather", "Zoom", "Duolingo", "Notion", "Podcasts", "Reddit", "Shizuku",
                                "Translate", "Tuner", "Bitwarden", "Authy", "Discord", "Dropbox", "Firefox", "Home",
                                "Instagram", "Lens", "Linear", "Mastodon", "Obsidian", "OneNote", "Pocket Casts",
                                "Proton Mail", "Revolut", "Snapseed", "Speedtest", "Strava", "Tasker", "Termux",
                                "Threema", "Todoist", "Wise", "Xodo PDF", "Z Launcher"]

    /// Every 7th app has no icon (the phone answered with an empty png).
    static let iconless: Set<String> = Set(apps.enumerated().filter { $0.offset % 7 == 4 }.map(\.element.pkg))

    static let apps: [AppInfo] = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap {
        AppInfo(json: ["pkg": "preview.\($0.lowercased().replacingOccurrences(of: " ", with: ""))", "label": $0])
    }

    static let icons: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for (index, app) in apps.enumerated() where !iconless.contains(app.pkg) {
            result[app.pkg] = icon(letter: app.label.first ?? "?", index: index)
        }
        return result
    }()

    /// The renderer's shape, near enough: the body is 80 % of the canvas.
    static func rounded(_ icon: NSImage) -> NSImage {
        NSImage(size: icon.size, flipped: false) { rect in
            let body = rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
            NSBezierPath(roundedRect: body, xRadius: body.width * 0.23, yRadius: body.width * 0.23).addClip()
            icon.draw(in: body)
            return true
        }
    }

    static let nearby: [DiscoveredPhone] = [
        DiscoveredPhone(serviceName: "Pixel 9", deviceId: "preview", name: "Pixel 9", model: "Pixel 9", version: "1",
                        endpoint: .service(name: "Pixel 9", type: "_contigua._tcp", domain: "local", interface: nil)),
        DiscoveredPhone(serviceName: "Galaxy S25+", deviceId: "preview-2", name: "Galaxy S25+", model: "SM-S936B",
                        version: "1",
                        endpoint: .service(name: "Galaxy S25+", type: "_contigua._tcp", domain: "local", interface: nil)),
    ]

    /// What a full day leaves on a phone, junk included.
    static func waiting(phoneId: String) -> [WaitingItem] {
        func item(_ id: String, _ app: String, _ title: String, _ text: String, action: WaitingAction? = nil,
                  code: String? = nil, live: NotifyLiveItem? = nil, kind: NotifyKind? = nil,
                  quiet: Bool = false, chat: String? = nil, face: NSImage? = nil, channel: String? = nil,
                  priority: Bool = false) -> WaitingItem {
            WaitingItem(id: id, pkg: "preview.\(app.lowercased())", phoneId: phoneId, label: app, title: title,
                        text: text, action: action, code: code, live: live, kind: kind, quiet: quiet, chat: chat, face: face,
                        channel: channel.map { NotifyChannel(id: $0, name: $0) }, priority: priority)
        }
        // Nobody's: a sun over a hill.
        let face = NSImage(size: NSSize(width: 88, height: 88), flipped: false) { rect in
            NSColor.systemOrange.setFill(); rect.fill()
            NSColor.systemYellow.setFill(); NSBezierPath(ovalIn: NSRect(x: 26, y: 34, width: 36, height: 36)).fill()
            NSColor.systemGreen.setFill(); NSBezierPath(ovalIn: NSRect(x: -20, y: -50, width: 128, height: 88)).fill()
            return true
        }
        let dinner = NotifyLiveItem(id: "live", pkg: "preview.uber", label: "Uber", chip: "19:40", progress: 0.62,
                                    chrono: nil, countDown: false, updated: Date())
        return [
            item("d1", "Downloads", "report.pdf", "Download complete"),
            item("d2", "Downloads", "photo.jpg", "Download complete"),
            item("shot", "Screenshots", "Screenshot saved", "Tap to see it"),
            item("ana2", "WhatsApp", "Ana", "Are we still on for 8? I can book the table if you want",
                 action: .reply(index: 0), kind: .message, chat: "ana", face: face),
            item("sys", "Home", "Weekly report", "Your energy use this week"),
            item("live", "Uber", "Dinner is on its way", "", live: dinner),
            item("ana1", "WhatsApp", "Ana", "Hey", action: .reply(index: 0), kind: .message),
            item("calls", "Phone", "3 missed calls", "Ana, Tom, Rui",
                 action: .phone(index: 0, title: "Call back"), kind: .call),
            item("code", "Wallet", "Your code is 482 913", "", action: .copyCode, code: "482 913"),
            item("tom", "Telegram", "Tom", "Photos from Sunday", action: .reply(index: 0), kind: .message),
            item("r1", "Reddit", "Trending today", "Something someone said", channel: "Trending"),
            item("r2", "Reddit", "A post you may like", "Something else", channel: "Recommendations"),
            item("mail", "Gmail", "Invoice for December", "Attached", action: .reply(index: 0), kind: .mail),
            item("up", "Play Store", "5 apps updated", "", quiet: true),
        ]
    }

    /// Those of them no launcher lists (DECK-47).
    static let withoutLauncher: Set<String> = ["preview.downloads", "preview.screenshots"]

    /// Made-up pages of the phone's browser, the newest last as they are recorded.
    static let pages: [(url: URL, title: String?)] = [
        ("https://example.org/maps/lisbon", nil), ("https://www.example.com/recipes/42", "Tomato soup in twenty minutes"),
        ("https://trains.example.net/", "Departures"), ("https://docs.example.org/guide", "Getting started"),
    ].compactMap { page in URL(string: page.0).map { ($0, page.1) } }
    static let frontPage = URL(string: "https://news.example.com/today").map {
        FrontPage(url: $0, host: "news.example.com", title: "What happened today")
    }

    static let photos: [(photo: NewPhoto, picture: NSImage)] = {
        func photo(_ name: String, _ kind: NewPhoto.Kind, size: NSSize,
                   _ draw: @escaping (NSRect) -> Void) -> (photo: NewPhoto, picture: NSImage) {
            (NewPhoto(path: "DCIM/Camera/\(name)", etag: "1", size: 1, takenAt: Date(), kind: kind),
             NSImage(size: size, flipped: false) { rect in
                 draw(rect)
                 return true
             })
        }
        func fill(_ hex: UInt32, _ rect: NSRect, round: Bool = false) {
            NSColor(Color(hex: hex)).setFill()
            (round ? NSBezierPath(ovalIn: rect) : NSBezierPath(rect: rect)).fill()
        }
        return [
            photo("sea.jpg", .photo, size: NSSize(width: 400, height: 300)) { rect in
                NSGradient(starting: .orange, ending: .systemPink)?.draw(in: rect, angle: 90)
                fill(0x1C4F78, NSRect(x: 0, y: 0, width: 400, height: 130))
                fill(0xFFF3B8, NSRect(x: 230, y: 170, width: 60, height: 60), round: true)
            },
            photo("screen.png", .screenshot, size: NSSize(width: 300, height: 640)) { rect in
                fill(0x2A2BEB, rect)
                for row in 0..<7 { fill(0xFFC4E9, NSRect(x: 30, y: 180 + row * 42, width: 90 + row * 21, height: 14)) }
            },
            photo("garden.jpg", .photo, size: NSSize(width: 400, height: 300)) { rect in
                fill(0xDCEAD7, rect)
                fill(0x3D8F4B, NSRect(x: 60, y: 40, width: 170, height: 170), round: true)
                fill(0x59B567, NSRect(x: 170, y: 90, width: 180, height: 180), round: true)
            },
            photo("face.jpg", .photo, size: NSSize(width: 300, height: 400)) { rect in
                fill(0xFFD3EC, rect)
                fill(0x5B5EFF, NSRect(x: 0, y: -120, width: 300, height: 260), round: true)
                fill(0xF1C9A5, NSRect(x: 95, y: 170, width: 110, height: 120), round: true)
            },
        ]
    }()

    private static func icon(letter: Character, index: Int) -> NSImage {
        let hues: [CGFloat] = [0.58, 0.08, 0.35, 0.0, 0.3, 0.6, 0.85, 0.75, 0.55, 0.38, 0.5, 0.12, 0.02, 0.68]
        let size = NSSize(width: 96, height: 96)
        return NSImage(size: size, flipped: false) { rect in
            NSColor(hue: hues[index % hues.count], saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            rect.fill()
            let text = String(letter) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 52, weight: .semibold), .foregroundColor: NSColor.white,
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2),
                      withAttributes: attributes)
            return true
        }
    }
}
