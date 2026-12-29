import AppKit
import XCTest
@testable import Contigua
@testable import ContiguaCore

/// [NOTIFY-30] The picture of a notification in the window's row.
@MainActor
final class NotifyFaceTests: XCTestCase {
    private func picture() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 400, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testARowTakesItsPictureLateAndLosesItWithItsNotification() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("faces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let center = NotifyCenter()
        center.log = folder.appendingPathComponent("posts.log")
        center.attachmentRoot = folder
        center.hold = 0
        var rows: [WaitingItem] = []
        center.onWaitingChange = { rows = $0 }
        center.post(PhoneNotification(id: "n1", pkg: "app.chat", when: nil, title: "Ana", text: "Hi", kind: .message),
                    phoneId: "p", phoneName: "Pixel 9", phonesPaired: 1, labelFor: { _ in nil })
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows.first?.face)

        center.image(id: "n1", mime: "image/png", width: 400, height: 400, data: try picture(), phoneId: "p")
        let face = try XCTUnwrap(rows.first?.face, "a late picture is no banner's, but it is the row's")
        XCTAssertLessThanOrEqual(face.size.width, 132)

        center.remove(id: "n1", phoneId: "p")
        XCTAssertTrue(rows.isEmpty)
        center.image(id: "n1", mime: "image/png", width: 400, height: 400, data: try picture(), phoneId: "p")
        XCTAssertTrue(rows.isEmpty, "no notification, no picture kept")
    }
}
