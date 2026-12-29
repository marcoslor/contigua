import UserNotifications
import XCTest
@testable import Contigua

/// macOS keeps one set of notification categories for the app, and setting it
/// replaces it. A second place that sets it takes the others' buttons away (#516).
/// [NOTIFY-29]
final class NotifyCategorySetTests: XCTestCase {
    func testTheOneSetHoldsThePhonesButtonsAndTheMacsOwn_NOTIFY29() {
        let reply = UNTextInputNotificationAction(identifier: "reply.0", title: "Reply")
        let phone = UNNotificationCategory(identifier: "phone.reply", actions: [reply], intentIdentifiers: [])
        let all = NotifyCategories.all(phone: [phone])
        XCTAssertEqual(Set(all.map(\.identifier)), [
            "phone.reply", SystemShareActions.category, SystemShareActions.linkCategory, LowBatteryNotice.category,
        ])
        XCTAssertEqual(all.first { $0.identifier == "phone.reply" }?.actions.map(\.identifier), ["reply.0"])
    }

    func testOnlyOnePlaceSetsTheCategories_NOTIFY29() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let setters = try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8)
                .components(separatedBy: "setNotificationCategories(").dropFirst().map { _ in file.lastPathComponent }
        }
        XCTAssertEqual(setters, ["NotifyCenter.swift"])
    }
}
