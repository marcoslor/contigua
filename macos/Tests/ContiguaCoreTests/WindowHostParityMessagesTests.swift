// WindowHostWire's PR 4A parity messages (docs/PROTOCOL.md §"Local: window
// host"): every one round trips through the envelope with its own `"t"`,
// refuses another message's token, and the host's stream rule covers the
// shim's stream-scoped ones (`window.pasteIntent`, `window.dropFiles`,
// `window.dropDrag`, `menu.pick` with a stream).

import XCTest
@testable import ContiguaCore

final class WindowHostParityMessagesTests: XCTestCase {
    private func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static let menuState = WindowHostMenuState(
        mirrorEnabled: true, continueEnabled: true, continueTitle: "Open Maps on Mac",
        continueHelp: "help", pasteEnabled: true, online: true, dndEnabled: true, dndOn: true,
        hotspotEnabled: true, hotspotMenu: HotspotMenuRow.rows(HotspotStatus(on: true, share: .wifi), busy: false), ringEnabled: true, ringing: false, ringTitle: "Ring Phone", installEnabled: true,
        installTitle: "Install APK…", newWindowTitle: "New Notes Window", newWindowEnabled: false,
        newWindowHelp: "Close a Notes window to open another.",
        recentPages: [WindowHostRecentPage(title: "Example", url: "https://example.com/")], isBrowser: true)

    static let messages: [(WindowHostControl, WindowHostControlType)] = [
        (.menuPick(WindowHostMenuPick(item: .findApps)), .menuPick),
        (.menuPick(WindowHostMenuPick(item: .recentPage, stream: 4, url: "https://example.com/")), .menuPick),
        (.menuPick(WindowHostMenuPick(item: .toggleShowTouches)), .menuPick),
        (.pasteIntent(WindowHostPasteIntent(stream: 4, share: true)), .windowPasteIntent),
        (.dropFiles(WindowHostDropFiles(stream: 4, urls: ["file:///tmp/a.pdf"], x: 10, y: 20)), .windowDropFiles),
        (
            .dropDrag(
                WindowHostDropDrag(
                    stream: 4, phase: .drop, x: 1, y: 2, remote: "https://example.com/a.png", image: "AAEC",
                    mime: "image/png")), .windowDropDrag
        ),
        (.menuState(menuState), .menuState),
        (
            .pageFrontReply(
                WindowHostPageFrontReply(stream: 4, ok: true, url: "https://example.com/", exact: true, title: "T")),
            .windowPageFrontReply
        ),
        (.continueOnPhoneRefused(WindowHostContinueOnPhoneRefused(stream: 4, reason: "cannot_return")),
         .windowContinueOnPhoneRefused),
        (.dropPill(WindowHostDropPill(stream: 4, phase: .sending, text: "Sending…", done: 1, total: 2)), .windowDropPill),
        (.dropFailure(WindowHostDropFailure(stream: 4, code: "not_image")), .windowDropFailure),
        (.dropFailure(WindowHostDropFailure(stream: 4, code: nil)), .windowDropFailure),
        (.clipImageDone(WindowHostClipImageDone(stream: 4, id: 9, phase: .done, ok: false)), .windowClipImageDone),
        (.iconUpdate(WindowHostIconUpdate(png: Data([1, 2, 3]).base64EncodedString())), .iconUpdate),
    ]

    func testEveryParityMessageRoundTripsWithItsOwnToken() throws {
        for (control, type) in Self.messages {
            let data = try control.encode()
            XCTAssertEqual(object(data)["t"] as? String, type.rawValue, "\(type)")
            XCTAssertEqual(WindowHostControl.token(in: data), type)
            let decoded = try WindowHostControl.decode(data)
            XCTAssertEqual(decoded, control, "\(type)")
            XCTAssertEqual(decoded.type, type)
        }
    }

    func testEveryParityMessageRefusesAnotherToken() throws {
        let decoder = JSONDecoder()
        for (control, type) in Self.messages {
            var json = object(try control.encode())
            json["t"] = type == .menuPick ? "window.pasteIntent" : "menu.pick"
            let swapped = try JSONSerialization.data(withJSONObject: json)
            switch control {
            case .menuPick: XCTAssertThrowsError(try decoder.decode(WindowHostMenuPick.self, from: swapped))
            case .pasteIntent: XCTAssertThrowsError(try decoder.decode(WindowHostPasteIntent.self, from: swapped))
            case .dropFiles: XCTAssertThrowsError(try decoder.decode(WindowHostDropFiles.self, from: swapped))
            case .dropDrag: XCTAssertThrowsError(try decoder.decode(WindowHostDropDrag.self, from: swapped))
            case .menuState: XCTAssertThrowsError(try decoder.decode(WindowHostMenuState.self, from: swapped))
            case .pageFrontReply:
                XCTAssertThrowsError(try decoder.decode(WindowHostPageFrontReply.self, from: swapped))
            case .continueOnPhoneRefused:
                XCTAssertThrowsError(try decoder.decode(WindowHostContinueOnPhoneRefused.self, from: swapped))
            case .dropPill: XCTAssertThrowsError(try decoder.decode(WindowHostDropPill.self, from: swapped))
            case .dropFailure: XCTAssertThrowsError(try decoder.decode(WindowHostDropFailure.self, from: swapped))
            case .clipImageDone: XCTAssertThrowsError(try decoder.decode(WindowHostClipImageDone.self, from: swapped))
            case .iconUpdate: XCTAssertThrowsError(try decoder.decode(WindowHostIconUpdate.self, from: swapped))
            default: XCTFail("not a parity message: \(type)")
            }
            json.removeValue(forKey: "t")
            let bare = try JSONSerialization.data(withJSONObject: json)
            XCTAssertThrowsError(try WindowHostControl.decode(bare), "\(type) without \"t\"")
        }
    }

    /// `menu.pick`'s item is closed: an unknown token is not a message.
    func testAnUnknownMenuItemDoesNotDecode() {
        let data = Data(#"{"t":"menu.pick","item":"turnOffPhoneScreen"}"#.utf8)
        XCTAssertThrowsError(try WindowHostControl.decode(data))
    }

    /// The items that bring a host window forward are exactly the seven the
    /// design names; the rest never yield (DOCK-10).
    func testOnlyHostWindowItemsYieldActivation() {
        let yielding = Set(WindowHostMenuItem.allCases.filter(\.bringsHostForward))
        XCTAssertEqual(yielding, [.settings, .findApps, .phoneMirror, .addPhone, .installApk, .exportDiagnostics,
                                  .hotspotSettings])
        XCTAssertEqual(Set(WindowHostMenuItem.allCases.filter(\.needsURL)), [.recentPage, .openPage])
    }

    func testThePayloadHelpersReadOnlyWhatFits() {
        XCTAssertEqual(
            WindowHostDropFiles(stream: 1, urls: ["file:///tmp/a", "https://x/y", "nonsense"]).fileURLs.map(\.path),
            ["/tmp/a"])
        XCTAssertNil(WindowHostDropDrag(stream: 1, phase: .drop, image: "!!").imageData)
        let overImage = String(repeating: "A", count: ((WindowHostDropDrag.maxImageBytes + 2) / 3) * 4 + 1)
        XCTAssertNil(WindowHostDropDrag(stream: 1, phase: .drop, image: overImage).imageData)
        XCTAssertEqual(WindowHostDropDrag(stream: 1, phase: .drop, image: "AAEC").imageData, Data([0, 1, 2]))
        XCTAssertNil(WindowHostIconUpdate(pngData: Data()))
        XCTAssertNil(WindowHostIconUpdate(pngData: Data(count: WindowHostIconUpdate.maxPNGBytes + 1)))
        let overIcon = String(repeating: "A", count: ((WindowHostIconUpdate.maxPNGBytes + 2) / 3) * 4 + 1)
        XCTAssertNil(WindowHostIconUpdate(png: overIcon).pngData)
        XCTAssertEqual(WindowHostIconUpdate(pngData: Data([7]))?.pngData, Data([7]))
        let reply = WindowHostPageFrontReply(stream: 3, ok: false, code: "no_page").reply(seq: 12)
        XCTAssertEqual(reply, PageFrontReply(seq: 12, stream: 3, ok: false, code: "no_page"))
    }

    // MARK: The host's stream rule

    /// The shim's stream-scoped parity messages name the stream the host's
    /// stream rule checks; a pick without a stream names none.
    func testTheShimsStreamScopedMessagesNameTheirStream() throws {
        func scope(_ control: WindowHostControl) throws -> UInt32? {
            WindowHostSocketConnection.streamScope(of: try control.frame())
        }
        XCTAssertEqual(try scope(.pasteIntent(WindowHostPasteIntent(stream: 7))), 7)
        XCTAssertEqual(try scope(.dropFiles(WindowHostDropFiles(stream: 8, urls: []))), 8)
        XCTAssertEqual(try scope(.dropDrag(WindowHostDropDrag(stream: 9, phase: .enter))), 9)
        XCTAssertEqual(try scope(.menuPick(WindowHostMenuPick(item: .openPage, stream: 5, url: "https://a/"))), 5)
        XCTAssertNil(try scope(.menuPick(WindowHostMenuPick(item: .settings))))
    }
}
