// Where a file dropped on an app can go inside it (docs/specs/share-clipboard.md
// SHARE-27/29): the app's own chats, off until the person switches them on, and
// its share screens; and the picker that shows them at the app's icon.

import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// One of an app's own screens that take a shared file.
struct ShareWay: Identifiable, Equatable, Sendable {
    /// `package/class`, given back to the phone as it came.
    let id: String
    let label: String
}

/// One of the chats an app offers for a share, as the phone's own share sheet
/// names it. The id means something to the phone alone.
struct ShareChat: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    /// The screen that takes it, a `ShareWay.id`.
    let way: String

    var shape: CoShape { CoShape.standing(for: id) }

    /// An id as the wire has it, 32 lowercase hex; nil for anything else.
    static func id(_ raw: String) -> String? {
        raw.count == 32 && raw.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) } ? raw : nil
    }
}

/// What the phone says an app can do with these files.
struct ShareOffer: Equatable, Sendable {
    var ways: [ShareWay] = []
    var chats: [ShareChat] = []

    /// The one place it can go, when there is nothing to ask.
    var only: SharePick? { chats.isEmpty && ways.count == 1 ? SharePick(way: ways[0].id) : nil }

    var isEmpty: Bool { ways.isEmpty && chats.isEmpty }

    func has(_ pick: SharePick) -> Bool {
        if let chat = pick.chat { return chats.contains { $0.id == chat && $0.way == pick.way } }
        return ways.contains { $0.id == pick.way }
    }

    /// `share.ways`, without the entries that miss a part.
    init(json: [String: Any]) {
        ways = (json["ways"] as? [[String: Any]] ?? []).compactMap { way in
            guard let id = way["id"] as? String, let label = way["label"] as? String, !id.isEmpty else { return nil }
            return ShareWay(id: id, label: label)
        }
        chats = (json["chats"] as? [[String: Any]] ?? []).compactMap { chat in
            guard let id = chat["id"] as? String, let label = chat["label"] as? String, let way = chat["way"] as? String,
                  !id.isEmpty, !label.isEmpty, !way.isEmpty else { return nil }
            return ShareChat(id: id, label: label, way: way)
        }
    }

    init(ways: [ShareWay] = [], chats: [ShareChat] = []) {
        self.ways = ways
        self.chats = chats
    }
}

/// Where the person sends it. No way: the phone did not answer, so it asks.
struct SharePick: Equatable, Sendable {
    var way: String?
    var chat: String?
}

/// The picker's rows and the one Return takes: the chats, then the app's screens.
struct SharePickList: Equatable {
    struct Row: Identifiable, Equatable {
        let id: String
        let label: String
        let pick: SharePick
        var chat: ShareChat?
    }

    let rows: [Row]
    private(set) var selected = 0
    private var typed = ""

    init(offer: ShareOffer, app: String) {
        let chats = offer.chats.map { Row(id: "chat:\($0.id)", label: $0.label, pick: SharePick(way: $0.way, chat: $0.id), chat: $0) }
        // Beside its chats, an app's one screen is its own list of them.
        let own = !chats.isEmpty && offer.ways.count == 1
        rows = chats + offer.ways.map {
            Row(id: "way:\($0.id)", label: own ? "Choose in \(app)" : $0.label, pick: SharePick(way: $0.id))
        }
    }

    var pick: SharePick? { rows.indices.contains(selected) ? rows[selected].pick : nil }

    mutating func select(_ index: Int) {
        if rows.indices.contains(index) { selected = index }
    }

    mutating func move(_ step: Int) { selected = min(max(selected + step, 0), max(rows.count - 1, 0)) }

    /// Typing goes to a name, as in a Mac menu; what matches nothing moves nothing.
    mutating func type(_ text: String) {
        typed += text
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let whole = rows.firstIndex { $0.label.range(of: typed, options: options.union(.anchored)) != nil }
        let word = rows.firstIndex { row in
            row.label.split(separator: " ").contains { $0.range(of: typed, options: options.union(.anchored)) != nil }
        }
        if let match = whole ?? word { selected = match }
    }

    mutating func stopTyping() { typed = "" }
}

/// Each phone's "Chats when sharing" switch, in the profile's defaults (SET-DEV-31).
struct ShareChatsStore {
    let defaults: UserDefaults

    static func switchKey(_ deviceId: String) -> String { "shareChats.\(deviceId)" }

    /// Off until the person turns it on.
    func isOn(deviceId: String) -> Bool { defaults.bool(forKey: Self.switchKey(deviceId)) }

    func setOn(_ on: Bool, deviceId: String) {
        guard !deviceId.isEmpty else { return }
        defaults.set(on, forKey: Self.switchKey(deviceId))
    }

    func forget(deviceId: String) { defaults.removeObject(forKey: Self.switchKey(deviceId)) }
}

extension ConnectionController {
    private var shareChatsStore: ShareChatsStore { ShareChatsStore(defaults: profile.defaults) }

    func shareChatsOn(deviceId: String) -> Bool { shareChatsStore.isOn(deviceId: deviceId) }

    /// Settings ▸ the phone ▸ Chats when sharing (SET-DEV-31).
    func setShareChats(_ on: Bool, for ref: PhoneRef) { shareChatsStore.setOn(on, deviceId: ref.id) }

    func shareChatsForgotten(_ ref: PhoneRef) { shareChatsStore.forget(deviceId: ref.id) }

    /// A picture that comes after the picker went is not kept.
    func chatPictureReplied(id: String, png: Data) {
        shareSheet?.pictureReplied(id: id, png: png)
        guard case .choosing(_, let offer) = appDrop.state, offer.chats.contains(where: { $0.id == id }),
              let picture = NSImage(data: png) else { return }
        chatPictures[id] = picture
    }

    func forgetChatPictures() {
        askedChatPictures = []
        if !chatPictures.isEmpty { chatPictures = [:] }
    }

    /// The phone in use may name its chats.
    var asksForChats: Bool { isPreview || activePhone.map { shareChatsOn(deviceId: $0.id) } ?? false }
}

/// The chats and share screens of one app, at its icon.
struct SharePicker: View {
    let app: AppInfo
    let look: CoLook
    let pick: (SharePick) -> Void

    @State private var list: SharePickList
    @State private var typing: Task<Void, Never>?
    /// The last key that moved the choice: the list follows keys, never the pointer.
    @State private var keyed: (count: Int, at: Date) = (0, .distantPast)
    @FocusState private var focused: Bool

    private static let gap: CGFloat = 2
    private static let pad: CGFloat = 12
    private static let titleHeight: CGFloat = 38
    private static let lastHeight: CGFloat = 56
    /// Six chats and a half: the half says there is more.
    private static let tallest: CGFloat = 6 * (46 + gap) + 23

    init(app: AppInfo, offer: ShareOffer, look: CoLook, pick: @escaping (SharePick) -> Void) {
        self.app = app
        self.look = look
        self.pick = pick
        _list = State(initialValue: SharePickList(offer: offer, app: app.displayLabel))
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                // Only the rows seen ask for their pictures.
                LazyVStack(spacing: Self.gap) {
                    ForEach(Array(list.rows.dropLast(pinned).enumerated()), id: \.element.id) { index, row in
                        if index > 0, row.chat == nil, list.rows[index - 1].chat != nil { divider }
                        button(row, at: index).softens().id(row.id)
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .contentMargins(.horizontal, Self.pad, for: .scrollContent)
            .contentMargins(.bottom, pinned == 1 ? 0 : Self.pad, for: .scrollContent)
            .softEdges()
            // The title and the app's own list stay in view.
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("Share with \(app.displayLabel)")
                    .font(.system(size: 12, weight: .semibold))
                    .opacity(0.85)
                    .padding(.horizontal, Self.pad * 2)
                    .frame(maxWidth: .infinity, minHeight: Self.titleHeight, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinned == 1, let row = list.rows.last {
                    button(row, at: list.rows.count - 1)
                        .padding(.horizontal, Self.pad)
                        .frame(minHeight: Self.lastHeight)
                }
            }
            .frame(height: Self.titleHeight + min(tall, Self.tallest) + (pinned == 1 ? Self.lastHeight : Self.pad))
            .onChange(of: keyed.count) { scroll.scrollTo(list.rows[list.selected].id) }
        }
        .frame(width: 280)
        .foregroundStyle(look.inkColor)
        .environment(\.coLook, look)
        .environment(\.colorScheme, look.scheme)
        .presentationBackground(look.panelColor)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
            if let chosen = list.pick { pick(chosen) }
            return .handled
        }
        .onKeyPress(characters: .alphanumerics.union(.whitespaces), phases: .down) { press in
            guard press.modifiers.isSubset(of: .shift) else { return .ignored }
            type(press.characters)
            return .handled
        }
    }

    private static func height(_ row: SharePickList.Row) -> CGFloat { row.chat == nil ? 38 : 46 }

    /// One screen beside the chats is the last row, and does not scroll with them.
    private var pinned: Int { list.rows.last?.chat == nil && list.rows.dropLast().last?.chat != nil ? 1 : 0 }

    private var tall: CGFloat {
        let rows = list.rows.dropLast(pinned)
        let mixed = rows.contains { $0.chat == nil } && rows.contains { $0.chat != nil }
        return rows.reduce(0) { $0 + Self.height($1) + Self.gap } - Self.gap + (mixed ? 12 + Self.gap : 0)
    }

    private var divider: some View {
        Capsule().fill(look.inkColor.opacity(0.2)).frame(height: 2)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .accessibilityHidden(true)
    }

    private func button(_ row: SharePickList.Row, at index: Int) -> some View {
        let selected = index == list.selected
        return Button { pick(row.pick) } label: {
            HStack(spacing: 10) {
                if let chat = row.chat { ShareChatBadge(chat: chat, pkg: app.pkg, selected: selected) }
                Text(row.label).font(.system(size: 14.5, weight: .bold)).lineLimit(1)
                Spacer(minLength: 12)
                if selected {
                    Image(systemName: "return").font(.system(size: 12, weight: .bold)).accessibilityHidden(true)
                }
            }
            .padding(.leading, row.chat == nil ? 12 : 7)
            .padding(.trailing, 12)
            .frame(height: Self.height(row))
            .contentShape(.rect)
        }
        .buttonStyle(AppLineStyle(look: look, selected: selected))
        // A row that a key slid under a still pointer is not a choice.
        .onHover { if $0, Date.now.timeIntervalSince(keyed.at) > 0.3 { list.select(index) } }
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

    private func move(_ step: Int) -> KeyPress.Result {
        list.move(step)
        keyed = (keyed.count + 1, .now)
        return .handled
    }

    /// A pause starts a new name.
    private func type(_ text: String) {
        list.type(text)
        keyed = (keyed.count + 1, .now)
        typing?.cancel()
        typing = Task {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            list.stopTyping()
        }
    }
}

/// A chat's picture in its own shape; until it comes, or without one, its letter
/// there, the colours of the row turned round.
private struct ShareChatBadge: View {
    let chat: ShareChat
    let pkg: String
    let selected: Bool

    @Environment(ConnectionController.self) private var controller
    @Environment(\.coLook) private var look
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let picture = controller.chatPictures[chat.id]
        ZStack {
            Text(WaitingItem.initial(of: chat.label))
                .font(.system(size: 14, weight: .heavy))
                .foregroundStyle(selected ? look.inkColor : look.groundColor)
                .frame(width: 32, height: 32)
                .background(selected ? look.groundColor : look.inkColor)
            if let picture {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
                    .frame(width: 32, height: 32)
                    .transition(.opacity)
            }
        }
        .clipShape(LookShape(shape: chat.shape))
        .animation(Motion.animation(DeckMotion.touch, system: systemReduceMotion), value: picture == nil)
        .onAppear { controller.askChatPicture(chat, pkg: pkg) }
        .accessibilityHidden(true)
    }
}
