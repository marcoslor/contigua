// MCP-117: a screenshot's `ocr` (Apple Vision) and `grid` (a normalized
// 0.1-step overlay). Vision normalizes boxes with y = 0 at the bottom, the
// answer uses display pixels and 0..1 of the window with y = 0 at the top, so
// these tests pin both the conversion and that a ref crop's offset comes back.

import AppKit
import CoreGraphics
import CoreText
import CoreVideo
import XCTest
@testable import Contigua

@MainActor
final class MCPScreenshotOCRTests: XCTestCase {

    // MARK: Fixtures

    /// A white card with one word near the top and one near the bottom, so a
    /// wrong y conversion puts the bottom word where the top one is.
    private func makeCard(width: Int = 800, height: Int = 1200) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = NSFont.systemFont(ofSize: 96, weight: .bold)
        func word(_ text: String, top: Int) {
            let attributed = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.black,
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2,
                                           y: CGFloat(height - top) - bounds.height)
            CTLineDraw(line, context)
        }
        word("TOP WORD", top: 80)
        word("BOTTOM WORD", top: 1000)
        return context.makeImage()
    }

    /// The same picture as a decoded frame, the way `Screenshot.render` gets it.
    private func makeBuffer(_ image: CGImage) -> CVPixelBuffer? {
        let width = image.width
        let height = image.height
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferCGImageCompatibilityKey: true] as CFDictionary,
                                         &created)
        XCTAssertEqual(status, kCVReturnSuccess)
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    /// One render of the card: the pipeline the tool runs (MCP-117).
    private func render(ocr: Bool, grid: Bool, crop: [Int]? = nil) throws -> ScreenshotRender {
        let card = try XCTUnwrap(makeCard())
        let buffer = try XCTUnwrap(makeBuffer(card))
        let job = ScreenshotJob(buffer: buffer, crop: crop,
                                frameCrop: crop, size: (card.width, card.height),
                                ocr: ocr, grid: grid)
        return Screenshot.render(job)
    }

    private func bitmap(_ png: Data) throws -> NSBitmapImageRep {
        try XCTUnwrap(NSBitmapImageRep(data: png))
    }

    private func pixels(_ bitmap: NSBitmapImageRep) -> Data {
        Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    // MARK: The space conversion (MCP-117)

    /// Vision's bottom-left normalized box becomes display pixels and a 0..1
    /// centre with y = 0 at the top: a box at Vision's top is at the window's
    /// top, and a low one at its bottom.
    func testVisionBoxesMapToTopLeftDisplayPixels_MCP117() {
        let high = MCPScreenshotOCR.placement(
            visionBox: CGRect(x: 0.1, y: 0.9, width: 0.2, height: 0.1),
            domain: [0, 0, 1000, 1000], size: (1000, 1000))
        XCTAssertEqual(high.box, [100, 0, 300, 100])
        XCTAssertEqual(high.at, [0.2, 0.05])

        let low = MCPScreenshotOCR.placement(
            visionBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1),
            domain: [0, 0, 1000, 1000], size: (1000, 1000))
        XCTAssertEqual(low.box, [100, 800, 300, 900])
        XCTAssertEqual(low.at, [0.2, 0.85])

        // A bigger display than the picture still answers display pixels.
        let scaled = MCPScreenshotOCR.placement(
            visionBox: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            domain: [0, 0, 1080, 2340], size: (1080, 2340))
        XCTAssertEqual(scaled.box, [540, 0, 1080, 1170])
        XCTAssertEqual(scaled.at, [0.75, 0.25])
    }

    /// A ref crop answers in the whole window's space: the crop's display
    /// offset is added back and the box clamped to `size`.
    func testACroppedRefOffsetsBoxesIntoTheWindowsSpace_MCP117() {
        let placed = MCPScreenshotOCR.placement(
            visionBox: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            domain: [100, 200, 300, 600], size: (1000, 1200))
        XCTAssertEqual(placed.box, [150, 300, 250, 400])
        XCTAssertEqual(placed.at, [0.2, 0.292])

        let clamped = MCPScreenshotOCR.placement(
            visionBox: CGRect(x: 0.9, y: 0.9, width: 0.5, height: 0.5),
            domain: [0, 0, 1000, 1000], size: (1000, 1000))
        XCTAssertEqual(clamped.box, [900, 0, 1000, 100])
    }

    /// Reading order is top to bottom, then left to right on one visual row.
    func testLinesReadTopToBottomThenLeftToRight_MCP117() {
        let items = [
            MCPScreenshotOCR.Item(text: "third", box: [100, 500, 300, 560], at: [0.2, 0.5]),
            MCPScreenshotOCR.Item(text: "second", box: [500, 100, 700, 160], at: [0.6, 0.12]),
            MCPScreenshotOCR.Item(text: "first", box: [100, 106, 300, 166], at: [0.2, 0.12]),
        ]
        XCTAssertEqual(MCPScreenshotOCR.readingOrder(items).map(\.text),
                       ["first", "second", "third"])
    }

    // MARK: The picture (MCP-117)

    /// The words at known top and bottom rows are read and answered with boxes
    /// and tap points in the window's spaces, in reading order.
    func testTextAtKnownRowsIsReadInTheWindowsSpace_MCP117() throws {
        let card = try XCTUnwrap(makeCard())
        let items = MCPScreenshotOCR.items(in: card, domain: [0, 0, card.width, card.height],
                                           size: (card.width, card.height))
        let top = try XCTUnwrap(items.first { $0.text.localizedCaseInsensitiveContains("TOP") },
                                "OCR read no top word: \(items.map(\.text))")
        let bottom = try XCTUnwrap(items.first { $0.text.localizedCaseInsensitiveContains("BOTTOM") },
                                   "OCR read no bottom word: \(items.map(\.text))")
        // The top word's box is in the top strip, the bottom word's in the
        // bottom one: a y flip this way or that would swap them.
        XCTAssertLessThan(top.box[3], card.height / 2)
        XCTAssertGreaterThan(bottom.box[1], card.height / 2)
        XCTAssertEqual(top.at[1], 0.1, accuracy: 0.08)
        XCTAssertEqual(bottom.at[1], 0.88, accuracy: 0.08)
        // Both were centred when drawn, so both tap points are near 0.5.
        XCTAssertEqual(top.at[0], 0.5, accuracy: 0.15)
        XCTAssertEqual(bottom.at[0], 0.5, accuracy: 0.15)
        let topIndex = try XCTUnwrap(items.firstIndex(of: top))
        let bottomIndex = try XCTUnwrap(items.firstIndex(of: bottom))
        XCTAssertLessThan(topIndex, bottomIndex, "reading order puts the top word first")
    }

    /// A `ref` crop's grid still marks whole-window fractions: a step outside
    /// the crop draws nothing, and one inside lands where that fraction is.
    func testAGridInARefCropKeepsTheWindowsFractions_MCP117() {
        // The crop [100, 200, 300, 600] of a 1000×1200 window, in a 500×400
        // picture: 0.2 of the window is halfway across the crop, 0.05 is
        // outside it.
        XCTAssertEqual(MCPScreenshotGrid.position(0.2, image: 500, from: 100, to: 300, size: 1000),
                       250)
        XCTAssertNil(MCPScreenshotGrid.position(0.05, image: 500, from: 100, to: 300, size: 1000))
        XCTAssertNil(MCPScreenshotGrid.position(0.9, image: 500, from: 100, to: 300, size: 1000))
        XCTAssertEqual(MCPScreenshotGrid.position(0.4, image: 400, from: 200, to: 600, size: 1200),
                       280)
        // The whole picture: a fraction is the fraction.
        XCTAssertEqual(MCPScreenshotGrid.position(0.1, image: 700, from: 0, to: 1000, size: 1000),
                       70)
    }

    /// `grid: true` changes the returned pixels while keeping the PNG's size,
    /// and it is drawn after OCR: the same words are read either way.
    func testTheGridAltersThePixelsAndKeepsThePngSize_MCP117() throws {
        let plain = try render(ocr: true, grid: false)
        let overlaid = try render(ocr: true, grid: true)
        let plainPNG = try XCTUnwrap(plain.png)
        let gridPNG = try XCTUnwrap(overlaid.png)
        let plainBitmap = try bitmap(plainPNG)
        let gridBitmap = try bitmap(gridPNG)
        XCTAssertEqual(gridBitmap.pixelsWide, plainBitmap.pixelsWide)
        XCTAssertEqual(gridBitmap.pixelsHigh, plainBitmap.pixelsHigh)
        XCTAssertEqual(gridBitmap.pixelsWide, 800)
        XCTAssertEqual(gridBitmap.pixelsHigh, 1200)
        XCTAssertNotEqual(pixels(gridBitmap), pixels(plainBitmap), "the grid drew nothing")
        XCTAssertEqual(overlaid.ocr, plain.ocr, "the grid reached the words OCR read")
        XCTAssertEqual(overlaid.ocr?.isEmpty, false)
    }

    /// The grid is in the image's own pixels, not an outside draw: a 600×300
    /// picture stays 600×300, and the lines land at the 0.1 steps.
    func testTheGridIsDrawnInsideThePicture_MCP117() throws {
        let card = try XCTUnwrap(makeCard(width: 600, height: 300))
        let grid = try XCTUnwrap(MCPScreenshotGrid.draw(on: card, size: (600, 300)))
        XCTAssertEqual(grid.width, 600)
        XCTAssertEqual(grid.height, 300)
        let png = try XCTUnwrap(FrameGrab.png(from: grid))
        let gridBitmap = try bitmap(png)
        XCTAssertEqual(gridBitmap.pixelsWide, 600)
        XCTAssertEqual(gridBitmap.pixelsHigh, 300)
        let plainBitmap = try bitmap(try XCTUnwrap(FrameGrab.png(from: card)))
        XCTAssertNotEqual(pixels(gridBitmap), pixels(plainBitmap), "the grid drew nothing")
    }
}
