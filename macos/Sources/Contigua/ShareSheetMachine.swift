// What the share sheet shows and does next (SHARE-30…32). Pure: the extension
// runs its actions, `ShareSheetView` draws its state.

import Foundation

struct ShareSheetMachine: Equatable {
    enum State: Equatable {
        case asking
        case choosing([ShareSheetTarget])
        case sending(ShareSheetTarget)
        case opened(ShareSheetTarget)
        case failed(ShareSheetFailure)
    }

    enum Event: Equatable {
        case started
        case listed([ShareSheetTarget])
        case picked(id: String)
        /// The app's window is open and has the files.
        case taken
        case refused(ShareSheetFailure)
        case retried
    }

    enum Action: Equatable {
        case ask
        case send(ShareSheetTarget)
        case finish
    }

    private(set) var state = State.asking

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (.asking, .started):
            return [.ask]
        case (.asking, .listed(let targets)):
            state = .choosing(targets)
            return []
        case (.asking, .refused(let why)), (.sending, .refused(let why)):
            state = .failed(why)
            return []
        case (.choosing(let targets), .picked(let id)):
            guard let target = targets.first(where: { $0.id == id }) else { return [] }
            state = .sending(target)
            return [.send(target)]
        case (.sending(let target), .taken):
            state = .opened(target)
            return [.finish]
        // The list again, never the send again: a lost answer may have been a yes.
        case (.failed, .retried):
            state = .asking
            return [.ask]
        case (.asking, .picked), (.asking, .taken), (.asking, .retried),
             (.choosing, .started), (.choosing, .listed), (.choosing, .taken), (.choosing, .refused), (.choosing, .retried),
             (.sending, .started), (.sending, .listed), (.sending, .picked), (.sending, .retried),
             (.opened, _),
             (.failed, .started), (.failed, .listed), (.failed, .picked), (.failed, .taken), (.failed, .refused):
            return []
        }
    }
}

extension ShareSheetFailure {
    var text: String {
        switch self {
        case .offline: "Your phone is out of reach."
        case .silent: "Contigua didn't answer."
        case .busy: "The phone is still taking a file."
        case .tooBig: "That's more than the 200 MB the phone takes."
        case .empty: "That file is empty."
        case .unreadable: "That file couldn't be read."
        case .gone: "That isn't there any more. Nothing was shared."
        case .notOpened: "The app didn't open. Nothing was sent."
        }
    }
}

extension [ShareSheetTarget] {
    /// The ones a search finds, by their own name or their app's.
    func matching(_ query: String) -> [ShareSheetTarget] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return self }
        return filter { $0.label.localizedStandardContains(query) || $0.app.localizedStandardContains(query) }
    }
}
