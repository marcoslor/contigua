// The app grid's pure pieces: tile geometry, the generated fallback icon and
// the battery glyph choice.

import XCTest
@testable import Contigua
@testable import ContiguaCore
@testable import ContiguaWindowHost

final class DeckGridTests: XCTestCase {

    /// The D grid's numbers (docs/design/mac-redesign.md §3.3): 64 pt icons in
    /// 96×108 pt cells on a fixed 16 pt pitch, 24 pt above and below, an 8 pt
    /// icon-label gap and a 16 pt hover/selection corner.
    func testTheGridUsesTheDesignedMetrics() {
        XCTAssertEqual(GridMetrics.cellWidth, 96)
        XCTAssertEqual(GridMetrics.cellHeight, 108)
        XCTAssertEqual(GridMetrics.iconSide, 64)
        XCTAssertEqual(GridMetrics.columnGap, 16)
        XCTAssertEqual(GridMetrics.rowSpacing, 16)
        XCTAssertEqual(GridMetrics.verticalInset, 24)
        XCTAssertEqual(GridMetrics.iconLabelGap, 8)
        XCTAssertEqual(GridMetrics.cornerRadius, 16)
        XCTAssertEqual(GridMetrics.maxContentWidth, 880)
    }

    /// DECK-4: one cell and icon size at every window width — a resize only
    /// changes the column count, and past the 880 pt cap the block is centred
    /// with margins instead of growing.
    func testTheGridKeepsOneSizeAtEveryWidth() {
        for zoom in DeckZoom.options {
            for width in [CGFloat(640), 760, 1000, 1200, 1500, 1960] {
                let metrics = DeckGridSize(zoom: zoom)
                let block = DeckWide.block(width: width, metrics: metrics)
                XCTAssertEqual(metrics.cellWidth, 96 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.cellHeight, 108 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.iconSide, 64 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.columnGap, 16 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.rowSpacing, 16 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.verticalInset, 24 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.iconLabelGap, 8 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.cornerRadius, 16 * zoom, accuracy: 0.001, "zoom \(zoom) at \(width)")
                XCTAssertEqual(metrics.maxContentWidth, 880 * zoom, accuracy: 0.001,
                               "the cap does not grow with the window")
                XCTAssertEqual(block.span, CGFloat(block.columns) * metrics.cellWidth
                               + CGFloat(block.columns - 1) * metrics.columnGap, accuracy: 0.001)
                XCTAssertLessThanOrEqual(block.span, metrics.maxContentWidth + 0.001,
                                         "zoom \(zoom) at \(width) stays inside the cap")
                XCTAssertEqual(block.originX, (width - block.span) / 2,
                               accuracy: 0.001, "the capped block is centred at \(width)")
            }
        }
        // The drawn frame, not only the value: the layout that used to apply
        // the width factor must draw one cell at every width.
        for width in [CGFloat(640), 760, 1000, 1200, 1500, 1960] {
            let frame = DeckGridLayout.frame(of: 0, in: width)
            XCTAssertEqual(frame.width, 96, accuracy: 0.001, "the drawn cell at \(width)")
            XCTAssertEqual(frame.height, 108, accuracy: 0.001, "the drawn cell at \(width)")
        }

        // The column counts the design keeps at 100 %: 5 at 640, 6 at 760,
        // 8 from 1000 pt on; 1500 only adds margins.
        let expected: [(CGFloat, Int)] = [(400, 3), (640, 5), (760, 6), (1000, 8),
                                          (1200, 8), (1500, 8), (2400, 8)]
        for (width, columns) in expected {
            let metrics = DeckGridSize(zoom: 1)
            XCTAssertEqual(DeckWide.block(width: width, metrics: metrics).columns, columns, "width \(width)")
        }
        let wideBlock = DeckWide.block(width: 1960, metrics: DeckGridSize(zoom: 1))
        XCTAssertEqual(wideBlock.columns, 8)
        XCTAssertEqual(wideBlock.span, 880)
        XCTAssertEqual(wideBlock.originX, (1960 - 880) / 2, accuracy: 0.001,
                       "the wide window's margins hold the capped block")
    }

    /// DECK-4, the brief's five widths: the cell and icon are the same size at
    /// every one; only the column count changes, and 1200 / 1500 pt add
    /// margins instead of scaling the tiles.
    func testTheBriefsWidthsKeepOneSizeAndOnlyChangeColumns() {
        let widths: [(width: CGFloat, columns: Int)] = [
            (640, 5), (760, 6), (1000, 8), (1200, 8), (1500, 8),
        ]
        for row in widths {
            let frame = DeckGridLayout.frame(of: 0, in: row.width)
            XCTAssertEqual(frame.width, 96, "the drawn cell at \(row.width)")
            XCTAssertEqual(frame.height, 108, "the drawn cell at \(row.width)")
            let block = DeckWide.block(width: row.width, metrics: DeckGridSize(zoom: 1))
            XCTAssertEqual(block.columns, row.columns, "width \(row.width)")
        }
        // At 125 % the same cell is 120 × 135 pt with an 80 pt icon, at every
        // width: the icon-size setting alone decides the size.
        let zoomed = DeckGridSize(zoom: 1.25)
        XCTAssertEqual(zoomed.cellWidth, 120, accuracy: 0.001)
        XCTAssertEqual(zoomed.iconSide, 80, accuracy: 0.001)
        XCTAssertEqual(DeckWide.block(width: 1500, metrics: zoomed).columns, 8,
                       "125 % tiles still fill the cap with eight columns")
    }

    /// [DECK-4] The default is 125 % (DECK-6), so the same 640 / 760 / 1000 pt
    /// widths carry fewer columns than their 100 % counts: 4, 5 and 6, one
    /// cell size at every width. The 125 % numbers are the drawn ones the
    /// `deckstart` run reports; the 100 % counts above stay DECK-4's.
    func testTheDefaultIconSizesWidthsKeepOneSizeAndOnlyChangeColumns() {
        let metrics = DeckGridSize(zoom: DeckZoom.defaultValue)
        XCTAssertEqual(metrics.cellWidth, 120, accuracy: 0.001)
        XCTAssertEqual(metrics.iconSide, 80, accuracy: 0.001)
        let widths: [(width: CGFloat, columns: Int)] = [(640, 4), (760, 5), (1000, 6)]
        for row in widths {
            let block = DeckWide.block(width: row.width, metrics: metrics)
            XCTAssertEqual(block.columns, row.columns, "width \(row.width) at the default")
            XCTAssertEqual(DeckWide.cellFrame(0, in: block, metrics: metrics).width, 120,
                           "the drawn cell at \(row.width) at the default")
        }
    }

    /// [DECK-4] The block is centred, with a margin on both sides, and every
    /// cell stays inside it.
    func testTheGridIsCentredWithEqualMargins() {
        for zoom in DeckZoom.options {
            for width in [CGFloat(640), 800, 1000, 1440, 1960, 2400] {
                let metrics = DeckGridSize(zoom: zoom)
                let block = DeckWide.block(width: width, metrics: metrics)
                let what = "zoom \(zoom) at \(width)"
                XCTAssertGreaterThanOrEqual(block.originX, DeckWide.margin, what)
                XCTAssertEqual(block.originX, width - block.originX - block.span, accuracy: 0.001, what)
                for index in 0..<(block.columns * 2) {
                    let frame = DeckWide.cellFrame(index, in: block, metrics: metrics)
                    XCTAssertGreaterThanOrEqual(frame.minX, block.originX - 0.001, what)
                    XCTAssertLessThanOrEqual(frame.maxX, block.originX + block.span + 0.001, what)
                }
            }
        }
    }

    /// Zoom scales the cell, icon, gaps and the 880 pt cap together, so the
    /// design keeps its proportions at every step.
    func testZoomScalesTheWholeGridTogether() {
        for zoom in DeckZoom.options {
            let metrics = DeckGridSize(zoom: zoom)
            XCTAssertEqual(metrics.cellWidth, 96 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.cellHeight, 108 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.iconSide, 64 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.columnGap, 16 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.rowSpacing, 16 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.maxContentWidth, 880 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.iconLabelGap, 8 * zoom, accuracy: 0.001)
            XCTAssertEqual(metrics.cornerRadius, 16 * zoom, accuracy: 0.001)
            for width in [CGFloat(400), 640, 1000, 1400, 2400] {
                let drawn = DeckGridSize(zoom: zoom)
                let block = DeckWide.block(width: width, metrics: drawn)
                XCTAssertLessThanOrEqual(block.span, drawn.maxContentWidth + 0.001, "zoom \(zoom) at \(width)")
                XCTAssertGreaterThanOrEqual(block.originX, 0, "zoom \(zoom) at \(width)")
                XCTAssertEqual(block.originX, (width - block.span) / 2, accuracy: 0.001,
                               "zoom \(zoom) at \(width) is centred")
            }
        }
        XCTAssertEqual(DeckZoom.stepped(from: 1, by: DeckZoom.step), 1.25)
        XCTAssertEqual(DeckZoom.stepped(from: 1.5, by: DeckZoom.step), 1.5, "clamped")
        XCTAssertEqual(DeckZoom.stepped(from: 0.75, by: -DeckZoom.step), 0.75, "clamped")
    }

    func testFallbackInitialSkipsPunctuationAndFallsBackToThePackage() {
        XCTAssertEqual(FallbackIcon.initial(label: "spotify", pkg: "com.spotify.music"), "S")
        XCTAssertEqual(FallbackIcon.initial(label: "  ¡Hola", pkg: "x.y"), "H")
        XCTAssertEqual(FallbackIcon.initial(label: "★★", pkg: "org.telegram.messenger"), "M")
        XCTAssertEqual(FallbackIcon.initial(label: "", pkg: ""), "?")
    }

    func testFallbackHueIsStableAndSpreadsOut() {
        XCTAssertEqual(FallbackIcon.hue(for: "com.spotify.music"), FallbackIcon.hue(for: "com.spotify.music"))
        let hues = Set((0..<40).map { FallbackIcon.hue(for: "com.example.app\($0)") })
        XCTAssertGreaterThan(hues.count, 25)
        XCTAssertTrue(hues.allSatisfy { (0..<1).contains($0) })
    }

    func testBatteryGlyphMatchesTheLevel() {
        XCTAssertEqual(BatterySymbol.name(level: 5, charging: false), "battery.0percent")
        XCTAssertEqual(BatterySymbol.name(level: 24, charging: false), "battery.25percent")
        XCTAssertEqual(BatterySymbol.name(level: 50, charging: false), "battery.50percent")
        XCTAssertEqual(BatterySymbol.name(level: 75, charging: false), "battery.75percent")
        XCTAssertEqual(BatterySymbol.name(level: 100, charging: false), "battery.100percent")
        XCTAssertEqual(BatterySymbol.name(level: 24, charging: true), "battery.100percent.bolt")
        XCTAssertTrue(BatterySymbol.isLow(level: 5, charging: false))
        XCTAssertFalse(BatterySymbol.isLow(level: 5, charging: true))
        XCTAssertFalse(BatterySymbol.isLow(level: 24, charging: false))
    }

    // MARK: grid identity (the person's empty slot)

    /// A package with two launcher activities is two cells, each with its own
    /// id: equal ids made SwiftUI draw neither cell (the empty slot the person
    /// photographed).
    func testTwoLaunchActivitiesOfOnePackageAreTwoCells() throws {
        let main = try XCTUnwrap(AppInfo(json: ["pkg": "com.example.chat", "label": "Chat",
                                                "activity": "com.example.chat/.Main"]))
        let dual = try XCTUnwrap(AppInfo(json: ["pkg": "com.example.chat", "label": "Chat (dual)",
                                                "activity": "com.example.chat/.Dual"]))
        let entries = AppGrid.entries([main, dual])
        XCTAssertEqual(entries.count, 2, "both launcher entries are launchable and must be drawn")
        XCTAssertEqual(Set(entries.map(\.id)).count, 2, "the cells' ids are distinct")
        XCTAssertEqual(entries.map(\.label), ["Chat", "Chat (dual)"])
    }

    /// The same entry sent twice is one cell, not two with the same id.
    func testARepeatedEntryIsOneCell() throws {
        let app = try XCTUnwrap(AppInfo(json: ["pkg": "com.example.app", "label": "App",
                                               "activity": "com.example.app/.Main"]))
        XCTAssertEqual(AppGrid.entries([app, app]).count, 1)
    }

    /// A phone that sends no label still gets words under the tile: an empty
    /// label would leave the slot looking empty.
    func testAnEntryWithoutALabelFallsBackToThePackage() throws {
        let bare = try XCTUnwrap(AppInfo(json: ["pkg": "com.t3code.nightly"]))
        XCTAssertEqual(bare.displayLabel, "nightly")
        let blank = try XCTUnwrap(AppInfo(json: ["pkg": "com.example.notes", "label": "   ",
                                                 "activity": "com.example.notes/.Main"]))
        XCTAssertEqual(blank.displayLabel, "notes")
        XCTAssertNotEqual(FallbackIcon.initial(label: bare.displayLabel, pkg: bare.pkg), "?",
                          "the icon has a letter to draw")
    }

    /// A package without an icon and without an answer yet: the tile draws the
    /// placeholder (never nothing), and a phone that said "no icon" draws the
    /// generated one.
    func testAMissingIconStillDrawsATile() {
        XCTAssertEqual(GlassIcon.variant(rendered: nil, isMissing: false), .placeholder)
        XCTAssertEqual(GlassIcon.variant(rendered: nil, isMissing: true), .fallback)
    }

    // MARK: the zoom's layout rate (NFR deck_zoom_frame_p95_ms)

    // MARK: the drawn layout comes from the width it is given (the zoom bug)

    /// The layout places the columns the width asks for in the same pass: the
    /// block is centred, the first tile starts at the
    /// block's edge, and no frame is outside the width it was given.
    func testTheDrawnLayoutFollowsTheWidthItIsGiven() {
        for width in stride(from: CGFloat(640), through: 1600, by: 37) {
            let metrics = DeckGridSize(zoom: 1)
            let block = DeckWide.block(width: width, metrics: metrics)
            for index in 0..<(block.columns * 3) {
                let frame = DeckGridLayout.frame(of: index, in: width)
                XCTAssertEqual(frame.width, metrics.cellWidth, accuracy: 0.001)
                XCTAssertEqual(frame.height, metrics.cellHeight, accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(frame.minX, block.originX - 0.001,
                                            "width \(width)")
                XCTAssertLessThanOrEqual(frame.maxX, width - DeckWide.margin + 0.001,
                                         "width \(width)")
            }
            XCTAssertEqual(DeckGridLayout.frame(of: 0, in: width).minX,
                           block.originX, accuracy: 0.001,
                           "the first column starts at the block's edge at \(width)")
            XCTAssertEqual(DeckGridLayout.frame(of: block.columns - 1, in: width).minY,
                           DeckGridLayout.frame(of: 0, in: width).minY,
                           "the first row's cells share one row")
        }
    }

    /// A narrower window re-flows in the same pass: fewer columns, never the
    /// old width's placement.
    func testNarrowerWidthReflowsInTheSamePass() {
        let wide = (0..<12).map { DeckGridLayout.frame(of: $0, in: 1200) }
        let narrow = (0..<12).map { DeckGridLayout.frame(of: $0, in: 760) }
        XCTAssertNotEqual(wide, narrow)
        let columns = DeckWide.block(width: 760, metrics: DeckGridSize(zoom: 1)).columns
        XCTAssertEqual(Set(narrow.map { $0.minX }).count, columns)
    }

    /// The grid is tall enough for every row and its vertical inset.
    func testTheHeightCoversEveryRow() {
        let width: CGFloat = 760
        let metrics = DeckGridSize(zoom: 1)
        let columns = DeckWide.block(width: width, metrics: metrics).columns
        let rows = 6
        let height = DeckGridLayout.height(for: 6 * columns, width: width)
        let expected = 2 * metrics.verticalInset + CGFloat(rows) * metrics.cellHeight
            + CGFloat(rows - 1) * metrics.rowSpacing
        XCTAssertEqual(height, expected, accuracy: 0.001)
        XCTAssertEqual(DeckGridLayout.height(for: 0, width: width), 2 * metrics.verticalInset)
    }

    // MARK: the drawn frame fits its width (e2e `deck`, the person's clipped edges)

    /// The cell origins a layout at `width` draws, with the design's inset, the
    /// icon-size step's tiles and the gap.
    private func cells(atWidth width: CGFloat, count: Int) -> [CGRect] {
        let metrics = DeckGridSize(zoom: 1)
        let block = DeckWide.block(width: width, metrics: metrics)
        return (0..<count).map { DeckWide.cellFrame($0, in: block, metrics: metrics) }
    }

    /// A frame laid out for the width it is drawn at fits: the block is centred,
    /// no cell outside, the right number of columns.
    func testAFrameDrawnAtItsWidthFits() {
        let width: CGFloat = 760
        let fit = DeckFrameFit.measure(width: width,
                                       visible: CGRect(x: 0, y: 0, width: width, height: 600),
                                       cells: cells(atWidth: width, count: 41), zoom: 1)
        XCTAssertTrue(fit.ok, fit.summary)
        let block = DeckWide.block(width: width, metrics: DeckGridSize(zoom: 1))
        XCTAssertEqual(fit.columns, block.columns)
        XCTAssertEqual(fit.leftInset, block.originX, accuracy: 0.5)
        XCTAssertEqual(fit.rightInset, block.originX, accuracy: 0.5)
        XCTAssertEqual(fit.clipped, 0)
    }

    /// The reported bug: the window shrank but the grid kept the wider width's
    /// columns, so the edge tiles hang outside the visible bounds.
    func testAStaleWiderLayoutIsClippedInAShownNarrowerFrame() {
        let fit = DeckFrameFit.measure(width: 600,
                                       visible: CGRect(x: 0, y: 0, width: 600, height: 600),
                                       cells: cells(atWidth: 760, count: 41), zoom: 1)
        XCTAssertFalse(fit.ok)
        XCTAssertGreaterThan(fit.clipped, 0, "the cells past the edge are cut in half")
        XCTAssertNotEqual(fit.columns, fit.expectedColumns)
        XCTAssertGreaterThan(abs(fit.leftInset - fit.rightInset), 1)
    }

    /// The other direction: too few columns for the wider window leaves the
    /// row short of the right edge (the grid "slides" as the count catches up).
    func testAStaleNarrowerLayoutLeavesTheRightInsetTooWide() {
        let fit = DeckFrameFit.measure(width: 900,
                                       visible: CGRect(x: 0, y: 0, width: 900, height: 600),
                                       cells: cells(atWidth: 760, count: 41), zoom: 1)
        XCTAssertFalse(fit.ok)
        XCTAssertEqual(fit.clipped, 0)
        XCTAssertGreaterThan(fit.rightInset - fit.leftInset, 1)
    }

    // MARK: the tile (docs/DESIGN.md "The app grid")

    func testGlassTileGeometry() {
        XCTAssertEqual(GlassIcon.tileSide, 56, "56 pt tile as today")
        XCTAssertEqual(GlassIcon.cornerRadius, 12.6, accuracy: 0.01, "22.5 % of the side")
    }

    func testCropRectIsTheCentralTwoThirdsOfTheCanvas() {
        XCTAssertEqual(GlassIcon.cropRect(canvas: 216),
                       CGRect(x: 36, y: 36, width: 144, height: 144),
                       "the 72 dp visible area of the 216 px (108 dp) canvas")
        XCTAssertEqual(GlassIcon.cropRect(canvas: 108),
                       CGRect(x: 18, y: 18, width: 72, height: 72))
    }

    @MainActor
    func testWhichVariantAnEntryPicks() {
        let rendered = NSImage(size: NSSize(width: 224, height: 224))

        XCTAssertEqual(GlassIcon.variant(rendered: rendered, isMissing: false),
                       .rendered(rendered), "the shared renderer's image")
        XCTAssertEqual(GlassIcon.variant(rendered: rendered, isMissing: true),
                       .rendered(rendered), "a missing icon that answered is still an image")
        XCTAssertNil(AppIconLayers(fg: nil, bg: NSImage(size: NSSize(width: 216, height: 216)), mono: nil),
                     "half an answer is no layers")
        XCTAssertEqual(GlassIcon.variant(rendered: nil, isMissing: false),
                       .placeholder, "no render yet: the placeholder, never the bare flat image")
        XCTAssertEqual(GlassIcon.variant(rendered: nil, isMissing: true),
                       .fallback, "the phone said there is no icon")
    }
}
