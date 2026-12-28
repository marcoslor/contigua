// The phone's browser in the Mac window (docs/specs/deck.md DECK-43): one round
// button in the last line that opens the page on the phone now and the ones
// seen before it. The list is Phone ▸ Recent Pages' own (MENU-22): in memory,
// gone with the session.

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// One line of the list.
struct PageRow: Identifiable, Equatable {
    let url: URL
    let title: String
    let host: String
    /// It is on the phone's screen now.
    let now: Bool

    var id: String { url.absoluteString }

    init(url: URL, title: String?, now: Bool) {
        let host = RecentPages.host(of: url)
        self.url = url
        self.host = host
        self.title = title ?? RecentPages.pathTitle(url) ?? host
        self.now = now
    }

    /// The front page first, then the others as they were seen, no page twice.
    static func rows(front: FrontPage?, recent: [RecentPage]) -> [PageRow] {
        let first = front.map { [PageRow(url: $0.url, title: $0.title, now: true)] } ?? []
        return first + recent.filter { $0.url != front?.url }.map { PageRow(url: $0.url, title: $0.title, now: false) }
    }

    /// A site keeps its shape; never the circle, which means nothing is on.
    var shape: CoShape {
        let shapes = CoShape.allCases.filter { $0 != .circle }
        return shapes[host.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 9973 } % shapes.count]
    }
}

extension ConnectionController {
    /// Whether the phone's browser has a place here: its switch is on, or there
    /// are pages to show anyway (a link it sent, a page of a window).
    var showsPages: Bool {
        link.isOnline && (pageReadingEnabled || !recentPageList.isEmpty)
    }

    var pageRows: [PageRow] { PageRow.rows(front: frontPage, recent: recentPageList) }

    func openPageRow(_ row: PageRow) {
        if row.now, frontPage?.url == row.url { openFrontPage() } else { openRecentPage(row.url) }
    }

    /// From the menu bar card: the list opens from its button on the first page.
    func openDeckPages() {
        deckPlace = .catchUp
        pagesShown = true
    }
}

struct PagesButton: View {
    let look: CoLook

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        @Bindable var controller = controller
        if controller.showsPages {
            Button { controller.pagesShown = true } label: {
                Image(systemName: "globe").font(.system(size: 20, weight: .bold))
            }
            .buttonStyle(LookButtonStyle(look: look, outlined: true, round: true))
            .help(PhonePanelItem.pages.label)
            .accessibilityLabel(PhonePanelItem.pages.label)
            .accessibilityIdentifier("deck.pages")
            .popover(isPresented: $controller.pagesShown, arrowEdge: .top) {
                PagesPopover(look: look).environment(controller)
            }
            .transition(Motion.reduce(system: systemReduceMotion) ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            .onDisappear { controller.pagesShown = false }
        }
    }
}

struct PagesPopover: View {
    let look: CoLook

    @Environment(ConnectionController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var selected: PageRow.ID?
    @FocusState private var focused: Bool

    static let rowHeight: CGFloat = 52
    /// Six and a half: the half says there is more.
    static let mostHeight: CGFloat = rowHeight * 6.5
    private static let pad: CGFloat = 12
    private static let clearHeight: CGFloat = 54

    var body: some View {
        let rows = controller.pageRows
        let clears = rows.contains { !$0.now }
        Group {
            if rows.isEmpty {
                VStack(spacing: 3) {
                    Text("Start browsing").font(.system(size: 14.5, weight: .bold))
                    Text("Pages from your phone appear here").font(.system(size: 12.5, weight: .medium)).opacity(0.85)
                }
                .frame(maxWidth: .infinity, minHeight: 72)
                .padding(Self.pad)
                .accessibilityElement(children: .combine)
                    .transition(.opacity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                PageLine(row: row, look: look, selected: row.id == selected,
                                         point: { selected = row.id }, open: { open(row) })
                                    .softens()
                                    .transition(.opacity)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .scrollBounceBehavior(.basedOnSize)
                    .contentMargins(.horizontal, Self.pad, for: .scrollContent)
                    .contentMargins(.top, Self.pad, for: .scrollContent)
                    .contentMargins(.bottom, clears ? 0 : Self.pad, for: .scrollContent)
                    .softEdges()
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if clears {
                            Button(RecentPages.clearListTitle) { controller.clearRecentPages() }
                                .buttonStyle(LookButtonStyle(look: look, small: true, outlined: true))
                                .padding(.horizontal, Self.pad)
                                .frame(maxWidth: .infinity, minHeight: Self.clearHeight, alignment: .trailing)
                        }
                    }
                    .frame(height: min(CGFloat(rows.count) * Self.rowHeight, Self.mostHeight)
                        + Self.pad + (clears ? Self.clearHeight : Self.pad))
                    .onChange(of: selected) { _, id in scroll.scrollTo(id) }
                }
            }
        }
        .frame(width: 340)
        .foregroundStyle(look.inkColor)
        .animation(Motion.animation(DeckMotion.move, system: systemReduceMotion), value: rows)
        .environment(\.coLook, look)
        .environment(\.colorScheme, look.scheme)
        .presentationBackground(look.panelColor)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            controller.beginPanelFrontWatch()
        }
        .onDisappear { controller.endPanelFrontWatch() }
        .onKeyPress(.downArrow) { move(1, in: rows) }
        .onKeyPress(.upArrow) { move(-1, in: rows) }
        .onKeyPress(.return) {
            guard let row = rows.first(where: { $0.id == selected }) else { return .ignored }
            open(row)
            return .handled
        }
    }

    private func open(_ row: PageRow) {
        controller.openPageRow(row)
        controller.pagesShown = false
    }

    private func move(_ step: Int, in rows: [PageRow]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let at = rows.firstIndex { $0.id == selected }
        selected = rows[at.map { min(max($0 + step, 0), rows.count - 1) } ?? 0].id
        return .handled
    }
}

private struct PageLine: View {
    let row: PageRow
    let look: CoLook
    let selected: Bool
    let point: () -> Void
    let open: () -> Void

    @State private var pressed = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Text(row.host.first.map { String($0).uppercased() } ?? "")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(selected ? look.inkColor : look.groundColor)
                    .frame(width: 34, height: 34)
                    .background(selected ? look.groundColor : look.inkColor, in: LookShape(shape: row.shape))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(row.host).font(.system(size: 12, weight: .medium)).lineLimit(1).opacity(0.8)
                }
                Spacer(minLength: 0)
                if row.now {
                    Image(systemName: "iphone.gen3").font(.system(size: 14, weight: .bold)).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: PagesPopover.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(AppLineStyle(look: look, selected: selected, held: pressed))
        .overlay {
            DragSource(help: row.url.absoluteString, onClick: open, onPress: { pressed = $0 },
                       onHover: { if $0 { point() } },
                       drag: { DragOut(item: row.url as NSURL, image: Self.chip(row.host, look: look), operations: [.copy, .link]) })
                .accessibilityHidden(true)
        }
        .contextMenu {
            Button("Open", action: open)
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([row.url as NSURL, row.url.absoluteString as NSString])
            }
        }
        .accessibilityLabel(row.title)
        .accessibilityValue(row.now ? "\(row.host), on the phone now" : row.host)
        .accessibilityHint("Opens in this Mac's browser")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

    /// The site's name on a pill, under the pointer.
    @MainActor
    private static func chip(_ host: String, look: CoLook) -> NSImage {
        let renderer = ImageRenderer(content: Text(host).font(.system(size: 13, weight: .bold)).lineLimit(1)
            .foregroundStyle(look.groundColor).padding(.horizontal, 14).frame(height: 30)
            .background(look.inkColor, in: .capsule))
        renderer.scale = 2
        return renderer.nsImage ?? NSImage()
    }
}
