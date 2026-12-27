// The chats of an app beside its share screens, and their switch (SHARE-29, SET-DEV-31).

import XCTest
@testable import Contigua

final class ShareChatsTests: XCTestCase {
    private let app = "com.example.chat"
    private let send = ShareWay(id: "com.example.chat/.Send", label: "Chat")
    private let ana = ShareChat(id: "1", label: "Ana Lima", way: "com.example.chat/.Send")
    private let julia = ShareChat(id: "2", label: "Júlia", way: "com.example.chat/.Send")

    /// [SHARE-29] Chats are always a question, also when the app has one screen.
    func testAnAppWithChatsAsks() {
        let offer = ShareOffer(ways: [send], chats: [ana, julia])
        var machine = AppDropMachine()
        _ = machine.handle(.dropped(pkg: app))
        XCTAssertEqual(machine.handle(.answered(offer)), [.stopWaiting], "[SHARE-29]")
        XCTAssertEqual(machine.state, .choosing(pkg: app, offer: offer))
        XCTAssertEqual(machine.handle(.picked(SharePick(way: send.id, chat: "9"))), [], "[SHARE-29] only what was offered")
        XCTAssertEqual(machine.handle(.picked(SharePick(way: "com.example.chat/.Other", chat: "2"))), [], "[SHARE-29] a chat and its own screen")
        let pick = SharePick(way: send.id, chat: julia.id)
        XCTAssertEqual(machine.handle(.picked(pick)), [.wait(seconds: 20), .open(pkg: app)])
        XCTAssertEqual(machine.handle(.windowReady(pkg: app)), [.stopWaiting, .share(pkg: app, pick: pick)], "[SHARE-29]")
    }

    /// [SHARE-29] An entry that misses a part is no chat; none at all is SHARE-27.
    func testTheAnswerIsRead() {
        let offer = ShareOffer(json: [
            "ways": [["id": send.id, "label": send.label], ["id": ""]],
            "chats": [["id": "1", "label": "Ana Lima", "way": send.id], ["id": "3", "label": "", "way": send.id],
                      ["id": "4", "label": "No screen"]],
        ])
        XCTAssertEqual(offer, ShareOffer(ways: [send], chats: [ana]), "[SHARE-29]")
        XCTAssertEqual(ShareOffer(json: ["ways": [["id": send.id, "label": send.label]]]).only, SharePick(way: send.id), "[SHARE-27]")
        XCTAssertTrue(ShareOffer(json: [:]).isEmpty, "[SHARE-27]")
    }

    /// [SHARE-29] The chats in the phone's order, then the app's own list.
    func testTheListAndItsKeys() {
        var list = SharePickList(offer: ShareOffer(ways: [send], chats: [ana, julia]), app: "Chat")
        XCTAssertEqual(list.rows.map(\.label), ["Ana Lima", "Júlia", "Choose in Chat"], "[SHARE-29]")
        XCTAssertEqual(list.pick, SharePick(way: send.id, chat: "1"))
        list.move(-1)
        XCTAssertEqual(list.selected, 0, "[SHARE-29] it stops at the ends")
        list.move(9)
        XCTAssertEqual(list.pick, SharePick(way: send.id), "[SHARE-29]")
        list.type("j")
        list.type("u")
        XCTAssertEqual(list.pick?.chat, "2", "[SHARE-29] a name, with or without its accents")
        list.type("x")
        XCTAssertEqual(list.pick?.chat, "2", "[SHARE-29] no such name")
        list.stopTyping()
        list.type("li")
        XCTAssertEqual(list.pick?.chat, "1", "[SHARE-29] any word of it")

        let several = SharePickList(offer: ShareOffer(ways: [send, ShareWay(id: "s", label: "Story")]), app: "Chat")
        XCTAssertEqual(several.rows.map(\.label), ["Chat", "Story"], "[SHARE-27] its screens keep their names")
    }

    /// [SHARE-29] [SET-DEV-31] The phone is asked for names only while the switch is on.
    @MainActor
    func testTheSwitchIsOffByDefaultAndPerPhone() {
        let defaults = makeIsolatedDefaults("share-chats")
        let store = ShareChatsStore(defaults: defaults)
        XCTAssertFalse(store.isOn(deviceId: "a"), "[SET-DEV-31] off by default")
        store.setOn(true, deviceId: "a")
        XCTAssertTrue(ShareChatsStore(defaults: defaults).isOn(deviceId: "a"), "[SET-DEV-31] kept")
        XCTAssertFalse(store.isOn(deviceId: "b"), "[SET-DEV-31] per phone")
        store.forget(deviceId: "a")
        XCTAssertNil(defaults.object(forKey: ShareChatsStore.switchKey("a")), "[SET-DEV-31] forgotten")
    }

    /// [SHARE-29] Pictures are for the picker that is up, and go with it.
    @MainActor
    func testPicturesGoWithThePicker() throws {
        _ = NSApplication.shared
        let controller = ConnectionController(options: LaunchOptions.parse(["Contigua"]),
                                              profile: try makeIsolatedProfile(prefix: "unit-chats"))
        let png = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
        controller.chatPictureReplied(id: "1", png: png)
        XCTAssertTrue(controller.chatPictures.isEmpty, "[SHARE-29] no picker is up")
        _ = controller.appDrop.handle(.dropped(pkg: app))
        _ = controller.appDrop.handle(.answered(ShareOffer(ways: [send], chats: [ana])))
        controller.chatPictureReplied(id: "2", png: png)
        controller.chatPictureReplied(id: "1", png: Data())
        XCTAssertTrue(controller.chatPictures.isEmpty, "[SHARE-29] another chat's, and a chat without one")
        controller.chatPictureReplied(id: "1", png: png)
        XCTAssertEqual(Array(controller.chatPictures.keys), ["1"], "[SHARE-29]")
        controller.appDropped(.dismissed)
        XCTAssertTrue(controller.chatPictures.isEmpty, "[SHARE-29] gone with the picker")
    }
}
