import AppKit
import SwiftUI
import XCTest
@testable import Contigua

/// [SET-WIN-14] The sidebar's small words against its ground, light and dark.
@MainActor
final class SidebarContrastTests: XCTestCase {
    func testTheQuietLinesRead() throws {
        // The darkest and lightest grounds the sidebar's material was measured at.
        let grounds: [(ColorScheme, NSColor)] = [
            (.dark, NSColor(srgbRed: 0x29 / 255, green: 0x27 / 255, blue: 0x27 / 255, alpha: 1)),
            (.light, NSColor(srgbRed: 0xEC / 255, green: 0xEC / 255, blue: 0xEC / 255, alpha: 1)),
        ]
        for (scheme, ground) in grounds {
            let view = ZStack {
                Color(nsColor: ground)
                SettingsSidebarModel.quiet.frame(width: 4, height: 4)
            }
            .frame(width: 8, height: 8).environment(\.colorScheme, scheme)
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            let drawn = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThanOrEqual(NFRContrast.contrast(fg: drawn, bg: ground), 4.5, "\(scheme)")
        }
    }
}
