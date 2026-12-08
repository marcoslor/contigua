// Window ▸ Keep on Top (KeepOnTop.swift, StreamWindow.swift, MenuMarks.swift):
// the choice remembered per package and for the Phone Mirror, the level each
// stream window kind takes, full screen clearing and restoring it, and the
// menu item following the key window [WIN-81] [MENU-19].

import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class KeepOnTopStoreTests: XCTestCase {
    /// [WIN-81] One key per package next to the style's, and the Phone
    /// Mirror's own; a window with no package remembers nothing.
    func testTheKeysAreThePackagesAndTheMirrorHasItsOwn() {
        XCTAssertEqual(KeepOnTopStore.key(forPackage: "com.example.chat"), "chrome.onTop.com.example.chat")
        XCTAssertEqual(KeepOnTopStore.phoneKey, "chrome.onTop.phone")
        XCTAssertNil(KeepOnTopStore.key(forPackage: nil))
        XCTAssertNil(KeepOnTopStore.key(forPackage: ""))
    }

    /// [WIN-81] The choice is per package and the mirror's is apart; off
    /// removes the key, and a reset clears every one.
    func testTheChoiceIsRememberedPerPackageAndForTheMirror() {
        let defaults = makeIsolatedDefaults("ontop")
        let store = KeepOnTopStore(defaults: defaults)
        let chat = KeepOnTopStore.key(forPackage: "com.example.chat")
        let maps = KeepOnTopStore.key(forPackage: "com.example.maps")
        XCTAssertFalse(store.isOn(forKey: chat), "nothing stored is off")
        store.set(true, forKey: chat)
        XCTAssertTrue(store.isOn(forKey: chat))
        XCTAssertFalse(store.isOn(forKey: maps), "another app keeps its own")
        XCTAssertFalse(store.isOn(forKey: KeepOnTopStore.phoneKey), "the mirror keeps its own")
        store.set(true, forKey: KeepOnTopStore.phoneKey)
        XCTAssertTrue(store.isOn(forKey: KeepOnTopStore.phoneKey))
        store.set(false, forKey: chat)
        XCTAssertNil(defaults.object(forKey: "chrome.onTop.com.example.chat"), "off is no key at all")
        store.set(true, forKey: nil)
        XCTAssertFalse(store.isOn(forKey: nil), "no key, nothing remembered")
        store.clearAll()
        XCTAssertFalse(store.isOn(forKey: KeepOnTopStore.phoneKey))
    }
}

final class KeepOnTopWindowTests: XCTestCase {
    @MainActor
    private func makeManager(stored: [String] = []) -> WindowManager {
        let defaults = makeIsolatedDefaults("ontop-window")
        for key in stored { defaults.set(true, forKey: key) }
        let session = Session(endpoint: .hostPort(host: "127.0.0.1", port: 1), knownDeviceId: nil,
                              clientId: "test-client")
        return WindowManager(session: session, defaults: defaults)
    }

    @MainActor
    private func app(_ pkg: String, stream: UInt32 = 1, _ manager: WindowManager) -> AppWindowController {
        AppWindowController(stream: stream, pkg: pkg, activity: nil, label: "Example", manager: manager)
    }

    /// [WIN-81] An app window opens with its package's stored choice; another
    /// app's window opens at the normal level.
    @MainActor
    func testAnAppWindowOpensWithItsPackagesChoice() throws {
        let manager = makeManager(stored: ["chrome.onTop.com.example.chat"])
        let chat = app("com.example.chat", manager)
        defer { chat.window?.close() }
        let maps = app("com.example.maps", stream: 2, manager)
        defer { maps.window?.close() }
        XCTAssertEqual(try XCTUnwrap(chat.window).level, .floating)
        XCTAssertTrue(chat.keepOnTop)
        XCTAssertTrue(chat.menuValues.keepOnTop, "the menu reads the window's own choice")
        XCTAssertEqual(try XCTUnwrap(maps.window).level, .normal)
        XCTAssertFalse(maps.keepOnTop)
    }

    /// [WIN-81] The Phone Mirror keeps its own choice, apart from every app's.
    @MainActor
    func testThePhoneMirrorKeepsItsOwnChoice() throws {
        let manager = makeManager(stored: [KeepOnTopStore.phoneKey])
        let phone = PhoneWindowController(stream: 1, phone: nil, manager: manager)
        defer { phone.window?.close() }
        let chat = app("com.example.chat", stream: 2, manager)
        defer { chat.window?.close() }
        XCTAssertEqual(try XCTUnwrap(phone.window).level, .floating)
        XCTAssertEqual(try XCTUnwrap(chat.window).level, .normal)

        phone.setKeepOnTop(false)
        XCTAssertEqual(phone.window?.level, .normal)
        XCTAssertFalse(manager.keepOnTopStore.isOn(forKey: KeepOnTopStore.phoneKey))
    }

    /// [WIN-81] The toggle writes the level and remembers the choice for the
    /// app's next window; an open window of the app keeps its own.
    @MainActor
    func testTheToggleFloatsTheWindowAndRemembersItForTheApp() throws {
        let manager = makeManager()
        let first = app("com.example.chat", manager)
        defer { first.window?.close() }
        let second = app("com.example.chat", stream: 2, manager)
        defer { second.window?.close() }
        first.toggleKeepOnTop()
        XCTAssertEqual(first.window?.level, .floating)
        XCTAssertTrue(manager.keepOnTopStore.isOn(forKey: "chrome.onTop.com.example.chat"))
        XCTAssertEqual(second.window?.level, .normal, "another open window keeps its own level")

        let next = app("com.example.chat", stream: 3, manager)
        defer { next.window?.close() }
        XCTAssertEqual(next.window?.level, .floating, "the next open takes the remembered choice")

        first.toggleKeepOnTop()
        XCTAssertEqual(first.window?.level, .normal)
        XCTAssertFalse(manager.keepOnTopStore.isOn(forKey: "chrome.onTop.com.example.chat"))
    }

    /// [WIN-81] Native full screen clears the level and leaving it restores
    /// the window's choice; the choice itself is untouched.
    @MainActor
    func testFullScreenClearsTheLevelAndTheExitRestoresIt() throws {
        let manager = makeManager(stored: ["chrome.onTop.com.example.chat"])
        let controller = app("com.example.chat", manager)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.orderFront(nil)
        XCTAssertEqual(window.level, .floating)
        controller.simulateFullScreenForTesting(true)
        XCTAssertEqual(window.level, .normal, "no floating window in a full-screen Space")
        XCTAssertTrue(controller.keepOnTop)
        controller.simulateFullScreenForTesting(false)
        XCTAssertEqual(window.level, .floating, "back in its Space, on top again")
        XCTAssertEqual(controller.keepOnTopMachine.phase, .windowed)
    }

    /// [WIN-81] A link window knows no app at first and remembers nothing;
    /// once the phone names the package, that package's choice applies.
    @MainActor
    func testALinkWindowTakesItsPackagesChoiceOnceKnown() throws {
        let manager = makeManager(stored: ["chrome.onTop.com.example.browser"])
        let link = LinkWindowController(stream: 1, url: "https://example.com", manager: manager)
        defer { link.window?.close() }
        XCTAssertNil(link.keepOnTopKey)
        XCTAssertEqual(link.window?.level, .normal)
        link.adopt(pkg: "com.example.browser")
        XCTAssertEqual(link.window?.level, .floating)
        XCTAssertTrue(link.keepOnTop)
    }

    /// [WIN-81] `--float-windows` still floats every stream window, without
    /// writing a choice for it.
    @MainActor
    func testTheFloatHookFloatsEveryWindowWithoutStoringAChoice() throws {
        let manager = makeManager()
        manager.floatWindows = true
        let controller = app("com.example.chat", manager)
        defer { controller.window?.close() }
        XCTAssertEqual(controller.window?.level, .floating)
        XCTAssertFalse(controller.keepOnTop)
        XCTAssertFalse(manager.keepOnTopStore.isOn(forKey: "chrome.onTop.com.example.chat"))
    }
}

final class KeepOnTopMenuTests: XCTestCase {
    private let windowItems = [MenuMarks.Item(title: "Minimize"),
                               MenuMarks.Item(title: "Zoom"),
                               MenuMarks.Item(title: "Next Window"),
                               MenuMarks.Item(title: "Keep on Top"),
                               MenuMarks.Item(title: "Bring All to Front")]

    private func edits(_ state: StreamMenuState) -> [MenuMarks.Edit] {
        MenuMarks.edits(menu: "Window", items: windowItems, state: state)
    }

    /// [MENU-19] The check follows the key stream window, enabled; with the
    /// key on another stream window the other window's choice shows.
    func testKeepOnTopFollowsTheKeyStreamWindow() {
        let state = StreamMenuState()
        state.handle(.streamBecameKey(StreamMenuValues(stream: 1, keepOnTop: true)))
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], true), .enable(["Keep on Top"], true)])
        state.handle(.streamBecameKey(StreamMenuValues(stream: 2, phoneWindow: true)))
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], false), .enable(["Keep on Top"], true)],
                       "the Phone Mirror is a stream window: enabled, its own choice")
        state.handle(.streamValuesChanged(StreamMenuValues(stream: 1, keepOnTop: false)))
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], false), .enable(["Keep on Top"], true)],
                       "a window that is not key never reaches the item")
        state.handle(.streamValuesChanged(StreamMenuValues(stream: 2, phoneWindow: true, keepOnTop: true)))
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], true), .enable(["Keep on Top"], true)])
    }

    /// [MENU-19] With the Deck, Settings or a sheet key (or none) the item is
    /// off and disabled, whatever the window behind it chose.
    func testKeepOnTopIsOffAndDisabledWithoutAStreamWindow() {
        let state = StreamMenuState()
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], false), .enable(["Keep on Top"], false)])
        state.handle(.streamBecameKey(StreamMenuValues(stream: 1, keepOnTop: true)))
        state.handle(.otherWindowBecameKey)
        XCTAssertEqual(edits(state), [.mark(["Keep on Top"], false), .enable(["Keep on Top"], false)])
    }

    /// [MENU-19] The menu's own names and its honest help tag: what the item
    /// cannot do (a full-screen Space covers it) and the occlusion pause.
    func testTheItemsNameAndHelpTagAreHonest() {
        XCTAssertEqual(KeepOnTopCopy.title, "Keep on Top")
        XCTAssertTrue(KeepOnTopCopy.help.contains("full-screen Space still covers it"))
        XCTAssertTrue(KeepOnTopCopy.help.contains("keeps streaming"))
        XCTAssertTrue(KeepOnTopCopy.help.contains("minimised, it pauses"))
        XCTAssertTrue(MenuMarks.menus.contains("Window"), "the marks pass reaches the Window menu")
    }
}
