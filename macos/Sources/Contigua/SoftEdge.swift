// What scrolls under a floating control blurs and fades by how far it has gone,
// so nothing is cut and no words cross the control's. The system's own scroll
// edge effect lays a flat band with a line over the window's colour.

import SwiftUI

enum SoftEdge {
    static let space = "softEdge"
    /// A row's own padding: it stays whole until its words reach the edge.
    static let slack: CGFloat = 8
    /// How far past that it is gone: later for a tall tile, sooner where the edge clips.
    static let span: CGFloat = 28
    static let tileSpan: CGFloat = 56
    static let clippedSpan: CGFloat = 20
    static let blur: CGFloat = 7

    /// How much of a row is gone, 0 to 1: `seen` is the scroll view's frame in
    /// the row's own coordinates.
    static func gone(height: CGFloat, seen: CGRect, edges: VerticalEdge.Set = .all, span: CGFloat = span) -> CGFloat {
        let above = edges.contains(.top) ? seen.minY : 0
        let below = edges.contains(.bottom) ? height - seen.maxY : 0
        return min(max(max(above, below) - slack, 0) / span, 1)
    }
}

extension View {
    /// On the scroll view, before any bar is set into its safe area.
    func softEdges() -> some View { coordinateSpace(.named(SoftEdge.space)) }

    /// On each row in it.
    func softens(at edges: VerticalEdge.Set = .all, within span: CGFloat = SoftEdge.span) -> some View {
        visualEffect { row, place in
            let gone = place.bounds(of: .named(SoftEdge.space))
                .map { SoftEdge.gone(height: place.size.height, seen: $0, edges: edges, span: span) } ?? 0
            return row.blur(radius: gone * SoftEdge.blur).opacity(1 - gone)
        }
    }
}
