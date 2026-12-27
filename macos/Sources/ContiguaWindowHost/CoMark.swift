// The Contigua mark (docs/design/one-look.md, "Logo and icon"): one line that
// draws a C and an O. The C is the Mac, the O is the phone, and where the O sits
// says how the two are. The app icon and Android draw the same numbers:
// macos/Resources/AppIcon.icon and android/app/src/main/res/drawable/ic_mark.xml.

import CoreGraphics
import Foundation

/// Where the phone's O sits.
public enum CoMarkState: String, CaseIterable, Sendable {
    /// Connected: the O rests on the C's foot.
    case joined
    /// Looking, or something is needed: the O stands beside the C.
    case apart
    /// Offline: no O.
    case gone
}

/// The mark's geometry, in its own units with y pointing down.
public enum CoMark {
    public static let strokeWidth: CGFloat = 12
    /// The height every state is drawn in, so the C never moves when the O does.
    static let top: CGFloat = 22
    static let bottom: CGFloat = 80
    public static let apartOffset = CGSize(width: 29, height: -13)

    private static let bowlCentre = CGPoint(x: 37.642, y: 50.566)
    private static let bowlRadius: CGFloat = 20.5
    private static let bowlStart = CGPoint(x: 49, y: 33.5)
    private static let bowlEnd = CGPoint(x: 36, y: 71)
    private static let footEnd = CGPoint(x: 69, y: 71)
    private static let phoneCentre = CGPoint(x: 69, y: 57)
    private static let phoneRadius: CGFloat = 14

    /// How the O's line swells: `count` soft lobes, `depth` of its radius each way.
    public struct Lobes: Equatable, Sendable {
        public var count: Int
        public var depth: CGFloat

        public init(count: Int, depth: CGFloat) { (self.count, self.depth) = (count, depth) }

        public static let own = Lobes(count: 8, depth: 0.1)

        /// The same lobes, `amount` of the way out of the plain circle.
        public func swelled(_ amount: CGFloat) -> Lobes { Lobes(count: count, depth: depth * amount) }
    }

    /// The C's centre line: over the bowl's left side, then along the foot.
    static var macLine: CGPath {
        let path = CGMutablePath()
        let start = atan2(bowlStart.y - bowlCentre.y, bowlStart.x - bowlCentre.x)
        let end = atan2(bowlEnd.y - bowlCentre.y, bowlEnd.x - bowlCentre.x) - 2 * .pi
        path.addArc(center: bowlCentre, radius: bowlRadius, startAngle: start, endAngle: end, clockwise: true)
        path.addLine(to: footEnd)
        return path
    }

    /// The O's centre line: a circle with soft lobes, one curve between each
    /// peak and the valley beside it.
    static var phoneLine: CGPath { phoneLine(.own) }

    static func phoneLine(_ lobes: Lobes) -> CGPath {
        let path = CGMutablePath()
        let steps = lobes.count * 2
        let step = 2 * CGFloat.pi / CGFloat(steps)
        func radius(_ index: Int) -> CGFloat { phoneRadius * (1 + (index.isMultiple(of: 2) ? lobes.depth : -lobes.depth)) }
        func point(_ index: Int, along handle: CGFloat) -> CGPoint {
            let angle = CGFloat(index) * step
            let r = radius(index)
            let h = handle * r * step / 3
            return CGPoint(x: phoneCentre.x + r * cos(angle) - h * sin(angle),
                           y: phoneCentre.y + r * sin(angle) + h * cos(angle))
        }
        path.move(to: point(0, along: 0))
        for index in 0..<steps {
            path.addCurve(to: point(index + 1, along: 0),
                          control1: point(index, along: 1), control2: point(index + 1, along: -1))
        }
        path.closeSubpath()
        return path
    }

    /// The whole mark as one filled outline, so a translucent fill never shows
    /// where the two letters cross.
    public static func outline(_ state: CoMarkState, strokeWidth: CGFloat = strokeWidth) -> CGPath {
        let mac = inked(macLine, strokeWidth).normalized(using: .winding)
        guard let phone = phoneOutline(state, strokeWidth: strokeWidth) else { return mac }
        return mac.union(phone, using: .winding)
    }

    /// The O alone, on the C's foot.
    public static var phone: CGPath { phone(.own) }

    public static func phone(_ lobes: Lobes) -> CGPath { inked(phoneLine(lobes), strokeWidth) }

    /// The O's middle, the point it turns around.
    public static var phoneMiddle: CGPoint { phoneCentre }

    /// The O alone, where the state puts it; nil while it is gone.
    static func phoneOutline(_ state: CoMarkState, strokeWidth: CGFloat = strokeWidth) -> CGPath? {
        switch state {
        case .gone:
            return nil
        case .joined:
            return inked(phoneLine, strokeWidth)
        case .apart:
            var move = CGAffineTransform(translationX: apartOffset.width, y: apartOffset.height)
            return inked(phoneLine.copy(using: &move) ?? phoneLine, strokeWidth)
        }
    }

    private static func inked(_ line: CGPath, _ width: CGFloat) -> CGPath {
        line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    /// The box a state is drawn in: as wide as its ink, as high in every state.
    public static func box(_ state: CoMarkState, strokeWidth: CGFloat = strokeWidth) -> CGRect {
        let ink = outline(state, strokeWidth: strokeWidth).boundingBoxOfPath
        return CGRect(x: ink.minX, y: top, width: ink.width, height: bottom - top)
    }

    /// The mark scaled into a box of `height`, its origin at the top left.
    public static func path(_ state: CoMarkState, height: CGFloat,
                            strokeWidth: CGFloat = strokeWidth) -> (path: CGPath, size: CGSize) {
        let box = box(state, strokeWidth: strokeWidth)
        let scale = height / box.height
        var fit = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY)
        let outline = outline(state, strokeWidth: strokeWidth)
        return (outline.copy(using: &fit) ?? outline, CGSize(width: box.width * scale, height: height))
    }
}
