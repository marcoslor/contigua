// Generates the @2x Finder background image for Contigua's drag-and-drop DMG
// using CoreGraphics only (zero dependencies).
//
//   swift macos/scripts/dmg-bg.swift OUTPUT.png [--with-instructions]
//
// Finder draws icon labels in black whenever a custom background picture is
// set (in both Light and Dark macOS appearances), so the canvas is a clean
// light Apple-style surface that keeps labels legible at high contrast.
// Content geometry: 560x400 pt with INSTRUCTIONS.txt (Finder window height
// 428 pt including the 28 pt title bar), 560x272 pt without (window 300 pt).

import AppKit
import CoreGraphics
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
guard let outPath = args.first else {
    fputs("usage: dmg-bg.swift OUTPUT.png [--with-instructions]\n", stderr)
    exit(2)
}
let withInstructions = args.contains("--with-instructions")

let widthPt: CGFloat = 560
let heightPt: CGFloat = withInstructions ? 400 : 272
let scale: CGFloat = 2
let pixelW = Int(widthPt * scale)
let pixelH = Int(heightPt * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pixelW,
    pixelsHigh: pixelH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("dmg-bg: failed to allocate bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: widthPt, height: heightPt)

guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("dmg-bg: failed to create graphics context\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.setShouldSmoothFonts(true)

// Convert top-down coordinates to AppKit's bottom-left origin.
func y(_ topDown: CGFloat) -> CGFloat { heightPt - topDown }

let space = CGColorSpaceCreateDeviceRGB()

// Clean light neutral surface (#F8F9FB -> #EEF0F5) so Finder's black icon
// labels stay crisp and legible in both Light and Dark macOS appearance.
let topColor = CGColor(colorSpace: space, components: [0.973, 0.976, 0.984, 1.0])!
let bottomColor = CGColor(colorSpace: space, components: [0.933, 0.941, 0.961, 1.0])!
if let grad = CGGradient(colorsSpace: space, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: widthPt / 2, y: heightPt),
        end: CGPoint(x: widthPt / 2, y: 0),
        options: []
    )
}

// Very soft indigo radial wash behind the drag zone (brand accent tint).
let glowCenter = CGColor(colorSpace: space, components: [0.416, 0.482, 1.0, 0.08])!
let glowEdge = CGColor(colorSpace: space, components: [0.416, 0.482, 1.0, 0.0])!
if let radial = CGGradient(colorsSpace: space, colors: [glowCenter, glowEdge] as CFArray, locations: [0, 1]) {
    let center = CGPoint(x: widthPt / 2, y: y(withInstructions ? 132 : 142))
    ctx.drawRadialGradient(
        radial,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: 230,
        options: [.drawsBeforeStartLocation]
    )
}

// Header caption
let headerAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
    .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.88),
]
let header = NSAttributedString(string: "Drag Contigua into Applications", attributes: headerAttrs)
let headerSize = header.size()
header.draw(at: NSPoint(x: (widthPt - headerSize.width) / 2, y: y(38) - headerSize.height / 2))

// Crisp right-pointing arrow between Contigua.app (x=155) and Applications (x=405)
let arrowY = y(withInstructions ? 130 : 142)
let arrowStartX: CGFloat = 248
let arrowEndX: CGFloat = 312
let headSize: CGFloat = 11

ctx.saveGState()
ctx.setStrokeColor(CGColor(colorSpace: space, components: [0.11, 0.12, 0.15, 0.36])!)
ctx.setLineWidth(2.6)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

ctx.beginPath()
ctx.move(to: CGPoint(x: arrowStartX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
ctx.move(to: CGPoint(x: arrowEndX - headSize, y: arrowY + headSize))
ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX - headSize, y: arrowY - headSize))
ctx.strokePath()
ctx.restoreGState()

if withInstructions {
    // Subtle hairline divider between install drag zone and INSTRUCTIONS.txt
    let divY = y(218)
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: space, components: [0.0, 0.0, 0.0, 0.09])!)
    ctx.setLineWidth(1.0)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 44, y: divY))
    ctx.addLine(to: CGPoint(x: widthPt - 44, y: divY))
    ctx.strokePath()
    ctx.restoreGState()

    // Calm helper line above INSTRUCTIONS.txt
    let noteAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.62),
    ]
    let note = NSAttributedString(
        string: "First launch? Open INSTRUCTIONS.txt for the one-time macOS allow step.",
        attributes: noteAttrs
    )
    let noteSize = note.size()
    note.draw(at: NSPoint(x: (widthPt - noteSize.width) / 2, y: y(242) - noteSize.height / 2))
}

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("dmg-bg: failed to encode PNG\n", stderr)
    exit(1)
}
do {
    let url = URL(fileURLWithPath: outPath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: url)
} catch {
    fputs("dmg-bg: failed to write \(outPath): \(error)\n", stderr)
    exit(1)
}
