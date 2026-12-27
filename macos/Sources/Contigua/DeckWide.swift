// The Deck on a wide window (DECK-4): the grid keeps one cell and icon size at
// every window width and the block is capped at 880 pt, so a wider window only
// adds columns up to eight and then margins in
// equal parts. The numbers are pure and computed from the width the layout
// pass is drawing; a stored width lags a live resize by a frame and clips the
// edge columns (the 10-21 Deck zoom regression), so nothing here is state.

import AppKit

enum DeckWide {
    /// The least margin on each side of the block.
    static let margin: CGFloat = 22

    /// The block's cap at 100 %. A wider window keeps the eight-column block
    /// and grows its margins; it never scales a cell.
    static let cap: CGFloat = 880

    /// Where the grid sits in a container `width` wide.
    struct Block: Equatable {
        var columns: Int
        /// The drawn width of one full row.
        var span: CGFloat
        /// The grid's left edge.
        var originX: CGFloat
    }

    /// The block: columns are what fits between the margins, never fewer than
    /// one, and the grid is centred so both margins match.
    static func block(width: CGFloat, metrics: DeckGridSize) -> Block {
        let available = max(min(width - 2 * margin, metrics.maxContentWidth), 0)
        let pitch = metrics.cellWidth + metrics.columnGap
        let columns = max(Int((available + metrics.columnGap) / pitch), 1)
        let span = CGFloat(columns) * metrics.cellWidth
            + CGFloat(max(columns - 1, 0)) * metrics.columnGap
        return Block(columns: columns, span: span, originX: max((width - span) / 2, 0))
    }

    /// Where cell `index` is drawn in a block.
    static func cellFrame(_ index: Int, in block: Block, metrics: DeckGridSize,
                          origin: CGPoint = .zero) -> CGRect {
        let column = index % block.columns
        let row = index / block.columns
        return CGRect(x: origin.x + block.originX + CGFloat(column) * (metrics.cellWidth + metrics.columnGap),
                      y: origin.y + metrics.verticalInset + CGFloat(row) * (metrics.cellHeight + metrics.rowSpacing),
                      width: metrics.cellWidth, height: metrics.cellHeight)
    }

    /// The block's height for `count` cells: the inset above and below and the
    /// rows in between.
    static func height(count: Int, block: Block, metrics: DeckGridSize) -> CGFloat {
        let rows = (count + block.columns - 1) / block.columns
        return 2 * metrics.verticalInset + CGFloat(rows) * metrics.cellHeight
            + CGFloat(max(rows - 1, 0)) * metrics.rowSpacing
    }
}
