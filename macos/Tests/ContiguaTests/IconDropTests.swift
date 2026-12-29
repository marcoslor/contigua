// Files dropped on an icon outside our windows (SHARE-34, SHARE-35): what is
// refused before the phone is asked, where the panel stands, who may ask over the
// socket, and what the icons declare.

import ContiguaCore
import XCTest
@testable import Contigua

final class IconDropTests: XCTestCase {
    private let ana = ShareSheetTarget(id: "chat:1", label: "Ana Lima", app: "Chat", person: true)
    private let chat = ShareSheetTarget(id: "way:1", label: "Chat", app: "Chat", person: false)
    private let app = IconDrop.App(deviceId: "d1", pkg: "a.chat", label: "Chat")

    /// [SHARE-35] One place in the app: the files go there, and nothing is asked.
    func testOneAppWithOnePlaceAsksNothing() {
        var one = ShareSheetMachine(forOneApp: true)
        XCTAssertEqual(one.handle(.started), [.ask])
        XCTAssertFalse(one.isSending)
        XCTAssertEqual(one.handle(.listed([chat])), [.send(chat)], "[SHARE-35]")
        XCTAssertTrue(one.isSending)
        var several = ShareSheetMachine(forOneApp: true)
        XCTAssertEqual(several.handle(.listed([ana, chat])), [], "[SHARE-35] the person picks")
        XCTAssertEqual(several.state, .choosing([ana, chat]))
        // [SHARE-34] From anywhere else a lone app is still a choice.
        var any = ShareSheetMachine()
        XCTAssertEqual(any.handle(.listed([chat])), [])
        XCTAssertEqual(any.state, .choosing([chat]), "[SHARE-34]")
    }

    /// [SHARE-34] [SHARE-35] What can't go is said before the phone is asked.
    func testRefusedBeforeThePhoneIsAsked() throws {
        let six = (1...6).map { URL(fileURLWithPath: "/tmp/\($0).txt") }
        XCTAssertEqual(IconDrop(files: six).refusal, .tooMany, "[SHARE-34]")
        XCTAssertNil(IconDrop(files: Array(six.prefix(5))).refusal)
        XCTAssertFalse(ShareSheetFailure.tooMany.canRetry, "the same files can never pass")
        XCTAssertTrue(ShareSheetFailure.offline.canRetry)
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null"))
        XCTAssertNil(IconDrop(names: ["a.txt"], files: [file], app: app).refusal)
        XCTAssertEqual(IconDrop(names: ["a.txt"], files: [], app: app).refusal, .unreadable, "[SHARE-35]")
        XCTAssertEqual(IconDrop(names: [], files: [], app: app).refusal, .unreadable)
        XCTAssertEqual(IconDrop(names: six.map(\.lastPathComponent), files: [], app: app).refusal, .tooMany, "[SHARE-35]")
    }

    /// [SHARE-37] A photo of the phone hands no file over, and one too big for a share is refused at once.
    func testAPhotoOfThePhoneHandsNoFileOver() throws {
        func photo(_ size: Int) -> NewPhoto { NewPhoto(path: "DCIM/Camera/a.jpg", etag: "1", size: size, takenAt: .now, kind: .photo) }
        let drop = IconDrop(photo: photo(4), picture: nil)
        XCTAssertEqual(drop.names, ["a.jpg"], "[SHARE-37]")
        XCTAssertTrue(try drop.open().isEmpty, "[SHARE-37]")
        XCTAssertNil(drop.refusal)
        XCTAssertEqual(IconDrop(photo: photo(DropLimits.maxBytes + 1), picture: nil).refusal, .tooBig, "[SHARE-37]")
    }

    /// [SHARE-34] The panel stands by the icon, whole on the screen, and comes from its side.
    func testThePanelStandsByTheIcon() {
        let size = CGSize(width: 400, height: 500)
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        func place(_ x: CGFloat, _ y: CGFloat) -> IconDropPlace { IconDropPlace(size: size, point: CGPoint(x: x, y: y), visible: visible) }
        let dock = place(700, 30)
        XCTAssertEqual(dock.origin, CGPoint(x: 500, y: 78), "[SHARE-34] over the Dock")
        XCTAssertEqual(dock.from, CGPoint(x: 500, y: 68), "[SHARE-34] out of it")
        let menuBar = place(1430, 885)
        XCTAssertEqual(menuBar.origin, CGPoint(x: 1032, y: 362), "[SHARE-34] under the menu bar, inside the screen")
        XCTAssertGreaterThan(menuBar.from.y, menuBar.origin.y)
        let side = IconDropPlace(size: size, point: CGPoint(x: 20, y: 450), visible: CGRect(x: 80, y: 0, width: 1360, height: 870))
        XCTAssertEqual(side.origin, CGPoint(x: 88, y: 200), "[SHARE-34] beside a Dock at the side")
        XCTAssertEqual(side.from, CGPoint(x: 78, y: 200))
    }

    /// [SHARE-31] [SHARE-35] A Dock app may only say what was dropped on it; the sheet never does.
    func testEachAskerHasItsOwnQuestions() {
        let dock = ShareSheetAsker.dockApp(URL(fileURLWithPath: "/tmp/Chat.app"))
        for op in [ShareSheetRequest.Op.list, .picture, .send] {
            XCTAssertTrue(ShareSheetAsker.sheet.may(op), "[SHARE-31]")
            XCTAssertFalse(dock.may(op), "[SHARE-35]")
        }
        XCTAssertFalse(ShareSheetAsker.sheet.may(.drop), "[SHARE-31]")
        XCTAssertTrue(dock.may(.drop), "[SHARE-35]")
    }

    /// [SHARE-35] Only a bundle right inside the folder this app builds them in is a Dock app.
    func testOnlyABundleInOurFolderIsADockApp() {
        let folder = URL(fileURLWithPath: "/tmp/Contigua Apps", isDirectory: true)
        func isOurs(_ path: String) -> Bool { ShareSheetPeer.isDockApp(URL(fileURLWithPath: path), in: folder) }
        XCTAssertTrue(isOurs("/tmp/Contigua Apps/Chat (Pixel).app"))
        for path in ["/tmp/Chat (Pixel).app", "/tmp/Contigua Apps/tool", "/tmp/Contigua Apps/More/Chat.app", "/tmp/Contigua Apps/../Chat.app"] {
            XCTAssertFalse(isOurs(path), "[SHARE-35] \(path)")
        }
    }
}
