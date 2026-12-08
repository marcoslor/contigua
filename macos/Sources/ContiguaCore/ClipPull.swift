// Paste from Phone (docs/specs/share-clipboard.md SHARE-21, docs/PROTOCOL.md
// "Paste from Phone"): one read of the phone's clipboard on the person's own
// command, written to this Mac's pasteboard. It is not the background sync:
// it works while "Share clipboard with your phone" is off and never turns it on.
//
// The request, its timers and the session's end are one explicit machine, a
// pure `(state, event) -> (state, actions)`: the controller runs the actions
// (the wire, the image buffer, the pasteboard, the Deck line) and feeds back
// what happened. A timer is named by a token so a stale one is ignored.

import Foundation

/// The phone's answer kinds (`clip.pull.result.kind`).
public enum ClipPullKind: String, Equatable, Sendable, CaseIterable {
    case text
    case image
    case sensitive
    case none
    case tooLarge = "too_large"
    case unavailable
}

/// The one Deck line a pull ends with. The copy is SHARE-21's.
public enum ClipPullNotice: Equatable, Sendable, CaseIterable {
    case copied
    case nothing
    case sensitive
    case tooLarge
    case unavailable
    case timedOut
    case disconnected
    case offline

    /// The sentence the Deck shows and the shortcut answers with.
    public func line(phoneName: String) -> String {
        switch self {
        case .copied: return "Copied from \(phoneName)."
        case .nothing: return "Nothing on the phone's clipboard."
        case .sensitive: return "That's marked private, so it didn't leave your phone."
        case .tooLarge: return "That's too large to paste from your phone."
        case .unavailable: return "Couldn't read your phone's clipboard."
        case .timedOut: return "Your phone didn't answer in time."
        case .disconnected: return "Your phone disconnected before it answered."
        case .offline: return "Connect your phone to paste from it."
        }
    }

    /// The kind's own line for a refusal.
    init(refusal kind: ClipPullKind) {
        switch kind {
        case .sensitive: self = .sensitive
        case .none: self = .nothing
        case .tooLarge: self = .tooLarge
        case .text, .image, .unavailable: self = .unavailable
        }
    }
}

public struct ClipPullMachine: Equatable, Sendable {
    /// How long the Mac waits for `clip.pull.result`.
    public static let resultTimeout: Double = 5
    /// How long, after an image result, it waits for the image's end.
    public static let imageTimeout: Double = 10
    /// The protocol's caps (docs/PROTOCOL.md "Clipboard sync", "Clipboard images").
    public static let maxTextBytes = 1_048_576
    public static let maxImageBytes = 8 * 1024 * 1024

    public enum State: Equatable, Sendable {
        case idle
        /// `clip.pull` is out; waiting for its result.
        case awaiting(seq: Int)
        /// An image result arrived; its bytes are being assembled under `id`.
        case receiving(seq: Int, id: UInt32)
    }

    /// One `clip.pull.result`, parsed. Never logged with its text.
    public enum Reply: Equatable, Sendable {
        case text(String)
        case image(id: UInt32, mime: String, size: Int)
        case refused(ClipPullKind)

        /// The message's fields as one reply; anything malformed or over the
        /// caps is a refusal, never a write.
        public static func parse(kind: String?, text: String?, id: Int?, mime: String?, size: Int?) -> Reply {
            switch kind.flatMap(ClipPullKind.init(rawValue:)) {
            case .text?:
                guard let text else { return .refused(.unavailable) }
                let bytes = text.utf8.count
                if bytes == 0 { return .refused(.none) }
                if bytes > ClipPullMachine.maxTextBytes { return .refused(.tooLarge) }
                return .text(text)
            case .image?:
                guard let id, id > 0, id <= Int(UInt32.max), let mime, mime == "image/png" || mime == "image/jpeg",
                      let size, size > 0 else { return .refused(.unavailable) }
                if size > ClipPullMachine.maxImageBytes { return .refused(.tooLarge) }
                return .image(id: UInt32(id), mime: mime, size: size)
            case let other?:
                return .refused(other)
            case nil:
                return .refused(.unavailable)
            }
        }
    }

    public enum Event: Equatable, Sendable {
        /// Phone ▸ Paste from Phone, ⌥⌘V or the shortcut.
        case request(online: Bool)
        /// ⌘C in app window `stream` while clipboard sync is off (SHARE-27):
        /// the phone presses Ctrl+C there and answers only a clip that changed.
        /// Its end is quiet: the person is in the window, not the Deck.
        case copyRequest(stream: Int, online: Bool)
        case result(seq: Int, Reply)
        /// The pull's image finished: its verified bytes, or nil when the
        /// checksum failed, the buffer refused it or the phone aborted.
        case imageEnded(id: UInt32, image: Data?, mime: String)
        case timeout(token: Int)
        case sessionEnded
    }

    public enum Action: Equatable, Sendable {
        case send(seq: Int)
        /// `clip.pull` with `copy` for window `stream` (SHARE-27).
        case sendCopy(seq: Int, stream: Int)
        /// Fire `.timeout(token:)` after `seconds`.
        case armTimer(token: Int, seconds: Double)
        /// Start assembling the pulled image (the `clip.image.*` buffer).
        case beginImage(id: UInt32, mime: String, size: Int)
        case discardImage
        /// Write through the clipboard sync's echo record (SHARE-1/2).
        case writeText(String)
        case writeImage(Data, mime: String)
        case show(ClipPullNotice)
        /// A ⌘C pull's end (SHARE-27): the waiters hear it, the Deck shows nothing.
        case settle(ClipPullNotice)
    }

    public private(set) var state: State = .idle
    /// The newest `seq` sent; the next request takes the one after it.
    public private(set) var lastSeq = 0
    /// The live timer's token; an older one's timeout is ignored.
    public private(set) var timerToken = 0
    /// Whether the pull in flight is a ⌘C one, whose end is quiet (SHARE-27).
    public private(set) var quiet = false

    public init() {}

    public var isBusy: Bool { state != .idle }

    /// The state's name for the transition log: closed tokens only.
    public var logState: String {
        switch state {
        case .idle: return "idle"
        case .awaiting(let seq): return "awaiting(\(seq))"
        case .receiving(let seq, let id): return "receiving(\(seq),\(id))"
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.idle, .request(let online)):
            guard online else { return [.show(.offline)] }
            lastSeq += 1
            quiet = false
            state = .awaiting(seq: lastSeq)
            return [.send(seq: lastSeq), arm(Self.resultTimeout)]
        case (.awaiting, .request), (.receiving, .request):
            return []

        case (.idle, .copyRequest(let stream, let online)):
            guard online else { return [] }
            lastSeq += 1
            quiet = true
            state = .awaiting(seq: lastSeq)
            return [.sendCopy(seq: lastSeq, stream: stream), arm(Self.resultTimeout)]
        case (.awaiting, .copyRequest), (.receiving, .copyRequest):
            return []

        case (.awaiting(let seq), .result(let replySeq, let reply)) where replySeq == seq:
            switch reply {
            case .text(let text):
                state = .idle
                return [.writeText(text), end(.copied)]
            case .image(let id, let mime, let size):
                state = .receiving(seq: seq, id: id)
                return [.beginImage(id: id, mime: mime, size: size), arm(Self.imageTimeout)]
            case .refused(let kind):
                state = .idle
                return [end(ClipPullNotice(refusal: kind))]
            }
        case (.awaiting, .result), (.receiving, .result), (.idle, .result):
            return []

        case (.receiving(_, let pullId), .imageEnded(let id, let image, let mime)) where id == pullId:
            state = .idle
            guard let image, !image.isEmpty else { return [end(.unavailable)] }
            return [.writeImage(image, mime: mime), end(.copied)]
        case (.receiving, .imageEnded), (.awaiting, .imageEnded), (.idle, .imageEnded):
            return []

        case (.awaiting, .timeout(let token)) where token == timerToken:
            state = .idle
            return [end(.timedOut)]
        case (.receiving, .timeout(let token)) where token == timerToken:
            state = .idle
            return [.discardImage, end(.timedOut)]
        case (.awaiting, .timeout), (.receiving, .timeout), (.idle, .timeout):
            return []

        case (.awaiting, .sessionEnded):
            state = .idle
            return [end(.disconnected)]
        case (.receiving, .sessionEnded):
            state = .idle
            return [.discardImage, end(.disconnected)]
        case (.idle, .sessionEnded):
            return []
        }
    }

    /// The pull's last line: shown for Paste from Phone, quiet for ⌘C.
    private func end(_ notice: ClipPullNotice) -> Action {
        quiet ? .settle(notice) : .show(notice)
    }

    private mutating func arm(_ seconds: Double) -> Action {
        timerToken += 1
        return .armTimer(token: timerToken, seconds: seconds)
    }
}

/// The words Paste from Phone wears in the Phone menu and Shortcuts (SHARE-21,
/// MENU-13): one name everywhere, and a help tag that says what it leaves alone.
public enum PasteFromPhoneCopy {
    public static let title = "Paste from Phone"
    public static let help = "Copies what's on your phone's clipboard to this Mac, once. "
        + "Clipboard sharing stays as it is."
}
