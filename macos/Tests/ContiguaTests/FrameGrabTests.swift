// FrameGrab: the screenshot encoder (docs/design/mcp.md) — scaled to 1280 px,
// PNG, real pixels.

import CoreVideo
import XCTest
@testable import Contigua
import ContiguaCore

final class FrameGrabTests: XCTestCase {

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels))
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * rowBytes + x * 4
                let value = UInt8((x * 255) / max(1, width - 1))
                bytes[offset] = value        // B
                bytes[offset + 1] = value    // G
                bytes[offset + 2] = value    // R
                bytes[offset + 3] = 255      // A
            }
        }
        return pixels
    }

    func testPngIsAScaledImage() throws {
        let pixels = try makePixelBuffer(width: 1600, height: 900)
        let png = try XCTUnwrap(FrameGrab.png(from: pixels))
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 1280)
        XCTAssertEqual(image.pixelsHigh, 720)
    }

    func testSmallFramesKeepTheirSize() throws {
        let pixels = try makePixelBuffer(width: 640, height: 360)
        let png = try XCTUnwrap(FrameGrab.png(from: pixels))
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 640)
        XCTAssertEqual(image.pixelsHigh, 360)
    }

    // MARK: Per window (MCP-60, MCP-121)

    private func agentShape(_ kind: MCPWindowShape) -> AgentWindowShape? {
        AgentWindowShape.make(screenWidth: 1080, screenHeight: 2340, screenDpi: 450, kind: kind,
                              encoder: nil, visible: CGSize(width: 3000, height: 3000), chrome: .zero)
    }

    /// [MCP-121] A window still in the tall shape keeps its density in a
    /// screenshot: 2560 px on the long side, so a 590×2560 frame is not
    /// halved to 295×1280. Every other window keeps MCP-60's 1280.
    func testATallWindowsScreenshotSideIs2560_MCP121() throws {
        let tall = try XCTUnwrap(agentShape(.tall))
        XCTAssertEqual(FrameGrab.maxSide(for: tall), 2560)
        XCTAssertEqual(FrameGrab.maxSide(for: try XCTUnwrap(agentShape(.phone))), 1280, "[MCP-60] phone shape")
        XCTAssertEqual(FrameGrab.maxSide(for: nil), 1280, "[MCP-60] a person's or handed-back window")

        let kept = FrameGrab.scaledSize(sourceWidth: 590, sourceHeight: 2560, maxSide: FrameGrab.maxSide(for: tall))
        XCTAssertEqual(kept.0, 590)
        XCTAssertEqual(kept.1, 2560)
        let halved = FrameGrab.scaledSize(sourceWidth: 590, sourceHeight: 2560, maxSide: FrameGrab.maxSide(for: nil))
        XCTAssertEqual(halved.0, 295)
        XCTAssertEqual(halved.1, 1280)
    }

    /// [MCP-121] The PNG itself is made at the window's side.
    func testATallPngKeepsItsPixels_MCP121() throws {
        let pixels = try makePixelBuffer(width: 590, height: 2560)
        let png = try XCTUnwrap(FrameGrab.png(from: pixels, maxSide: FrameGrab.maxSide(for: agentShape(.tall))))
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 590)
        XCTAssertEqual(image.pixelsHigh, 2560)
    }
}
