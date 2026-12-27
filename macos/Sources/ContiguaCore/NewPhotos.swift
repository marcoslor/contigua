// "Just taken" (docs/specs/photos.md): the newest photos and screenshots of the
// phone in use, on the Mac window's catch-up page.
//
// The lifecycle is one explicit machine, a pure `(state, event) -> (state,
// actions)`. The phone is asked only while the switch is on, the phone is
// online and the page is in view (PHOTOS-3): every other pair of state and
// event asks nothing.

import Foundation

/// One picture on the phone. It never reaches a log.
public struct NewPhoto: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case photo
        case screenshot
    }

    /// Relative to the phone's shared storage.
    public let path: String
    /// The phone's version of the file: another version is another picture.
    public let etag: String
    public let size: Int
    public let takenAt: Date
    public let kind: Kind

    public init(path: String, etag: String, size: Int, takenAt: Date, kind: Kind) {
        self.path = path
        self.etag = etag
        self.size = size
        self.takenAt = takenAt
        self.kind = kind
    }

    public var id: String { "\(path)\n\(etag)" }

    /// The original's own name, which its copy on the Mac keeps.
    public var fileName: String { (path as NSString).lastPathComponent }
}

/// Which pictures count (PHOTOS-2).
public enum NewPhotosRule {
    public struct Folder: Equatable, Sendable {
        public let path: String
        public let kind: NewPhoto.Kind
    }

    /// The camera's folder and the screenshots', never another album. Phones
    /// keep screenshots in one of two places.
    public static let folders = [
        Folder(path: "DCIM/Camera", kind: .photo),
        Folder(path: "Pictures/Screenshots", kind: .screenshot),
        Folder(path: "DCIM/Screenshots", kind: .screenshot),
    ]

    public static let most = 12
    public static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    /// The newest first, at most `most` of them.
    public static func newest(_ photos: [NewPhoto]) -> [NewPhoto] {
        Array(photos.sorted { ($0.takenAt, $0.path) > ($1.takenAt, $1.path) }.prefix(most))
    }

    /// What the page shows at `now`.
    public static func shown(_ photos: [NewPhoto], now: Date) -> [NewPhoto] {
        newest(photos.filter { now.timeIntervalSince($0.takenAt) <= maxAge })
    }
}

public enum NewPhotosMachine {
    public enum Phase: Equatable, Sendable {
        /// The switch is off, or there is no phone.
        case off
        /// On, and the phone is away.
        case offline
        /// On and online: nothing is known yet.
        case loading
        /// The phone has no photo that is new enough.
        case empty
        case showing([NewPhoto])
        /// The phone refuses to show its photos.
        case denied
    }

    /// One look at the phone at a time; a change meanwhile is one more look.
    public enum Look: Equatable, Sendable {
        case idle
        case running
        case runningAgain
    }

    public struct State: Equatable, Sendable {
        public var phase = Phase.off
        public var look = Look.idle
        /// Whether a person can see the catch-up page now.
        public var seen = false
        /// The phone in use.
        public var phone: String?

        public init(phase: Phase = .off, look: Look = .idle, seen: Bool = false, phone: String? = nil) {
            self.phase = phase
            self.look = look
            self.seen = seen
            self.phone = phone
        }
    }

    /// The switch and the link of the phone in use, as one value.
    public enum Standing: CaseIterable, Equatable, Sendable {
        case off
        case offline
        case online
    }

    public enum Event: Equatable, Sendable {
        case stands(phone: String?, Standing)
        case seen(Bool)
        case windowClosed
        /// The phone says that one of the folders moved.
        case changed
        /// A look ended: the pictures, a refusal, or no answer.
        case found([NewPhoto])
        case refused
        case failed
    }

    public enum Action: Equatable, Sendable {
        /// Watch the folders and read what moved in them.
        case look
        /// Stop watching, and drop the look and the thumbnails being asked for.
        case stop
        /// Fetch the thumbnails these pictures lack and drop every other one.
        case showThumbs([NewPhoto])
        /// Forget the listing and every thumbnail.
        case dropThumbs
        /// Stop the originals on their way.
        case dropReads
    }

    public static func handle(_ state: State, _ event: Event) -> (state: State, actions: [Action]) {
        switch event {
        case .stands(let phone, let standing): return stands(state, phone, standing)
        case .seen(let seen): return see(state, seen)
        case .windowClosed: return close(state)
        case .changed: return change(state)
        case .found(let photos):
            return end(state, photos.isEmpty ? .empty : .showing(photos), [.showThumbs(photos)])
        case .refused: return end(state, .denied, [.dropThumbs])
        case .failed: return end(state, state.phase, [])
        }
    }

    private static func stands(_ state: State, _ phone: String?, _ standing: Standing) -> (State, [Action]) {
        guard phone == state.phone else {
            let fresh = State(phase: .off, seen: state.seen, phone: phone)
            let (next, actions) = stands(fresh, phone, standing)
            return (next, (state.phase == .off ? [] : [.stop, .dropThumbs, .dropReads]) + actions)
        }
        var next = state
        next.look = .idle
        switch (state.phase, standing) {
        case (.off, .off), (.offline, .offline),
             (.loading, .online), (.empty, .online), (.showing, .online), (.denied, .online):
            return (state, [])
        case (.off, .offline):
            next.phase = .offline
            return (next, [])
        case (.off, .online), (.offline, .online):
            next.phase = .loading
            return begin(next)
        case (.loading, .offline), (.empty, .offline), (.showing, .offline), (.denied, .offline):
            // The thumbnails stay in memory: a phone that comes back shows them at once.
            next.phase = .offline
            return (next, [.stop])
        case (.offline, .off), (.loading, .off), (.empty, .off), (.showing, .off), (.denied, .off):
            next.phase = .off
            return (next, [.stop, .dropThumbs, .dropReads])
        }
    }

    private static func see(_ state: State, _ seen: Bool) -> (State, [Action]) {
        guard seen != state.seen else { return (state, []) }
        var next = state
        next.seen = seen
        switch state.phase {
        case .off, .offline:
            return (next, [])
        case .loading, .empty, .showing, .denied:
            guard !seen else { return begin(next) }
            next.look = .idle
            return (next, [.stop])
        }
    }

    /// A drag or a click may outlive the window, so an original goes on.
    private static func close(_ state: State) -> (State, [Action]) {
        var next = state
        next.seen = false
        next.look = .idle
        switch state.phase {
        case .off:
            return (next, [])
        case .offline:
            return (next, [.dropThumbs])
        case .loading, .empty, .showing, .denied:
            next.phase = .loading
            return (next, [.stop, .dropThumbs])
        }
    }

    private static func change(_ state: State) -> (State, [Action]) {
        switch state.phase {
        case .off, .offline:
            return (state, [])
        case .loading, .empty, .showing, .denied:
            var next = state
            switch state.look {
            case .idle:
                return begin(next)
            case .running, .runningAgain:
                next.look = .runningAgain
                return (next, [])
            }
        }
    }

    /// A look starts only for a page in view.
    private static func begin(_ state: State) -> (State, [Action]) {
        guard state.seen else { return (state, []) }
        var next = state
        next.look = .running
        return (next, [.look])
    }

    /// The end of a look nobody waits for any more changes nothing.
    private static func end(_ state: State, _ phase: Phase, _ actions: [Action]) -> (State, [Action]) {
        var next = state
        switch state.look {
        case .idle:
            return (state, [])
        case .running:
            next.look = .idle
            next.phase = phase
            return (next, actions)
        case .runningAgain:
            next.look = .running
            next.phase = phase
            return (next, actions + [.look])
        }
    }
}

/// Each phone's "New photos" switch, in the profile's defaults (SET-DEV-30).
public struct NewPhotosStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public static func switchKey(_ deviceId: String) -> String { "newPhotos.\(deviceId)" }

    /// Off until the person turns it on.
    public func isOn(deviceId: String) -> Bool { defaults.bool(forKey: Self.switchKey(deviceId)) }

    public func setOn(_ on: Bool, deviceId: String) {
        guard !deviceId.isEmpty else { return }
        defaults.set(on, forKey: Self.switchKey(deviceId))
    }

    public func forget(deviceId: String) { defaults.removeObject(forKey: Self.switchKey(deviceId)) }
}
