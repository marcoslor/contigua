// MCP-117: what `screenshot {ocr: true}` reads and what `screenshot {grid: true}`
// draws. Text recognition is Apple's on-device Vision (`VNRecognizeTextRequest`,
// accurate); the grid is CoreGraphics. Either runs on the decoded picture the
// screenshot already makes, so nothing new leaves the Mac and no wire field
// changes.
//
// Two spaces meet here: Vision normalizes its boxes with y = 0 at the bottom,
// while the answer's `box` and `at` are display pixels and 0..1 of the window
// with y = 0 at the top. `placement` is the one conversion.

import AppKit
import CoreGraphics
import CoreText
import Foundation
import Vision

enum MCPScreenshotOCR {
    /// One recognized line, in the answer's own spaces (MCP-117).
    struct Item: Sendable, Equatable {
        /// The line as Vision read it. It lives in the tool result only: never
        /// a log line (MCP-14).
        let text: String
        /// Display pixels `[left, top, right, bottom]`, the space of
        /// `ui_tree`'s `box` (MCP-62).
        let box: [Int]
        /// The box's centre in 0..1 of the window, the space `tap` takes,
        /// rounded to three decimals as `ui_tree`'s `at` is.
        let at: [Double]

        var object: [String: Any] { ["text": text, "box": box, "at": at] }
    }

    /// Every line `image` shows, in reading order. `domain` is the display-pixel
    /// rect the picture covers (`crop` when a ref cropped it, else `size`), so
    /// a cropped screenshot answers coordinates in the whole window's space.
    static func items(in image: CGImage, domain: [Int], size: (Int, Int)) -> [Item] {
        guard image.width > 1, image.height > 1 else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // Recognition is an extra, never the picture: say no lines rather
            // than fail a screenshot that was made (MCP-117).
            return []
        }
        let read: [Item] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let placed = placement(visionBox: observation.boundingBox, domain: domain, size: size)
            return Item(text: text, box: placed.box, at: placed.at)
        }
        return readingOrder(read)
    }

    /// Vision's normalized box (y = 0 at the bottom) as the answer's display
    /// pixels and 0..1 centre (y = 0 at the top), clamped to `size`.
    static func placement(visionBox: CGRect, domain: [Int],
                          size: (Int, Int)) -> (box: [Int], at: [Double]) {
        let width = Double(domain[2] - domain[0])
        let height = Double(domain[3] - domain[1])
        let left = Double(domain[0]) + Double(visionBox.minX) * width
        let right = Double(domain[0]) + Double(visionBox.maxX) * width
        // The box's own top is Vision's maxY, its bottom its minY.
        let top = Double(domain[1]) + (1 - Double(visionBox.maxY)) * height
        let bottom = Double(domain[1]) + (1 - Double(visionBox.minY)) * height
        let box = [clamp(left, size.0), clamp(top, size.1),
                   clamp(right, size.0), clamp(bottom, size.1)]
        let centreX = Double(box[0] + box[2]) / 2 / Double(max(1, size.0))
        let centreY = Double(box[1] + box[3]) / 2 / Double(max(1, size.1))
        return (box, [rounded3(centreX), rounded3(centreY)])
    }

    /// Top to bottom, then left to right. Lines on one visual row (tops within
    /// half a line's height) read left to right instead of by a pixel of jitter.
    static func readingOrder(_ items: [Item]) -> [Item] {
        var rows: [[Item]] = []
        for item in items.sorted(by: { $0.box[1] < $1.box[1] }) {
            let height = item.box[3] - item.box[1]
            if let rowTop = rows.last?.first?.box[1],
               abs(item.box[1] - rowTop) <= max(4, height / 2) {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.flatMap { $0.sorted { $0.box[0] < $1.box[0] } }
    }

    private static func clamp(_ value: Double, _ maximum: Int) -> Int {
        min(maximum, max(0, Int(value.rounded())))
    }

    static func rounded3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}

/// MCP-117's overlay: a subtle labelled grid at 0.1 steps of both axes, in the
/// same 0..1 space `tap` takes, for an icon an accessibility tree does not
/// name. It is drawn on the picture after OCR, so a line never reaches a
/// recognized word. A `ref` crop shows only the steps the crop covers, still
/// labelled with their whole-window value.
enum MCPScreenshotGrid {
    /// The labelled lines: 0.1 through 0.9 (0 and 1 are the picture's edges).
    static let steps = 1...9

    /// `image` with the grid drawn on it, or nil when no bitmap context can be
    /// made. `domain` is the display-pixel rect the picture covers (`crop`,
    /// else all of `size`).
    static func draw(on image: CGImage, domain: [Int]? = nil,
                     size: (Int, Int)) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 1, height > 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let covered = domain ?? [0, 0, size.0, size.1]
        // The picture first, in its own (bottom-left) space: flipping first
        // would mirror it. Then a top-left space, so 0.1 is where a reader
        // counts it.
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let line = max(1, CGFloat(min(width, height)) / 900)
        context.setStrokeColor(CGColor(red: 0.1, green: 0.55, blue: 1, alpha: 0.6))
        context.setLineWidth(line)
        let fontSize = max(10, CGFloat(min(width, height)) / 60)
        for step in steps {
            let fraction = Double(step) / 10
            let label = "0.\(step)"
            if let x = position(fraction, image: width, from: covered[0], to: covered[2],
                                size: size.0) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: CGFloat(height)))
                context.strokePath()
                text(label, at: CGPoint(x: x + line * 2, y: line * 2), within: rect,
                     context: context, fontSize: fontSize)
            }
            if let y = position(fraction, image: height, from: covered[1], to: covered[3],
                                size: size.1) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: CGFloat(width), y: y))
                context.strokePath()
                text(label, at: CGPoint(x: line * 2, y: y + line * 2), within: rect,
                     context: context, fontSize: fontSize)
            }
        }
        return context.makeImage()
    }

    /// Where a window fraction (0…1 of `size` display pixels) lands in a
    /// picture of `image` pixels that covers display pixels `from`…`to`, or nil
    /// when the fraction lies outside the picture (a `ref` crop).
    static func position(_ fraction: Double, image: Int, from: Int, to: Int,
                         size: Int) -> CGFloat? {
        guard image > 1, size > 0, to > from else { return nil }
        let point = fraction * Double(size) - Double(from)
        let value = point / Double(to - from) * Double(image)
        guard value >= 0, value <= Double(image) else { return nil }
        return CGFloat(value)
    }

    /// One crisp label: white on a dim pill, so it reads over a light or dark
    /// picture alike. `origin` is the pill's top-left in the flipped space.
    private static func text(_ text: String, at origin: CGPoint, within rect: CGRect,
                             context: CGContext, fontSize: CGFloat) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.white,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let padding = max(1, fontSize * 0.2)
        let textHeight = font.ascender - font.descender
        let pill = CGRect(x: min(max(rect.minX, origin.x), max(rect.minX, rect.maxX - bounds.width - padding * 2)),
                          y: min(max(rect.minY, origin.y), max(rect.minY, rect.maxY - textHeight - padding * 2)),
                          width: bounds.width + padding * 2,
                          height: textHeight + padding * 2)
        context.setFillColor(CGColor(gray: 0, alpha: 0.55))
        context.fill(pill)
        // The context's y runs down; the text matrix turns the glyphs upright.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: pill.minX + padding - bounds.minX,
                                       y: pill.maxY - padding + font.descender)
        CTLineDraw(line, context)
        context.textMatrix = .identity
    }
}
