// The look's colours and shapes (docs/design/one-look.md): one flat colour and
// one ink per state, the same in light and in dark and the same on the phone.

import AppKit

/// A state's flat colour and its ink.
public enum CoLook: String, CaseIterable, Sendable {
    case connected
    case looking
    case needsYou
    case offline
    case paused

    public var ground: NSColor {
        switch self {
        case .connected: Self.srgb(0x2A2BEB)
        case .looking: Self.srgb(0xBFE4FF)
        case .needsYou: Self.srgb(0xFFD83D)
        case .offline: Self.srgb(0x3A1238)
        case .paused: Self.srgb(0xFFB5E1)
        }
    }

    public var ink: NSColor {
        switch self {
        case .connected: Self.srgb(0xFFC4E9)
        case .looking: Self.srgb(0xA3190B)
        case .needsYou: Self.srgb(0x7B0F3A)
        case .offline: Self.srgb(0xFFB48F)
        case .paused: Self.srgb(0x2420C4)
        }
    }

    private static func srgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The expressive shapes: circles whose radius swells `lobes` times. Every one
/// has the same number of points, so one can turn into another.
public enum CoShape: CaseIterable, Sendable {
    case circle
    case cookie
    case clover
    case burst
    case flower
    case puff

    private static let points = 120

    private var swell: (lobes: CGFloat, depth: CGFloat) {
        switch self {
        case .circle: (0, 0)
        case .cookie: (9, 0.06)
        case .clover: (4, 0.17)
        case .burst: (10, 0.1)
        case .flower: (8, 0.12)
        case .puff: (6, 0.11)
        }
    }

    /// A pairing code's digit wears the same shape here and on the phone (`CoShape.of`).
    public static func of(_ digit: Character) -> CoShape {
        allCases[(digit.wholeNumberValue ?? 0) % allCases.count]
    }

    /// One name keeps one shape, never the circle: that one means at rest.
    public static func standing(for name: String) -> CoShape {
        let alive = allCases.filter { $0 != .circle }
        return alive[name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 } % alive.count]
    }

    /// The shape inside a circle of `radius` around `centre`, turned by `turn`.
    /// A `swell` under 1 is that far from the plain circle to the shape; `open`
    /// is how far it has opened into a rounded square, which cuts nothing off.
    public func path(centre: CGPoint, radius: CGFloat, turn: CGFloat = 0, swell amount: CGFloat = 1,
                     open: CGFloat = 0) -> CGPath {
        let depth = swell.depth * amount
        let path = CGMutablePath()
        for index in 0..<Self.points {
            let angle = CGFloat(index) / CGFloat(Self.points) * 2 * .pi
            var r = radius * (1 - depth + depth * cos(swell.lobes * angle))
            if open > 0 {
                let square = radius / pow(pow(abs(cos(angle + turn)), 6) + pow(abs(sin(angle + turn)), 6), 1 / 6)
                r += (square - r) * open
            }
            let point = CGPoint(x: centre.x + r * cos(angle + turn), y: centre.y + r * sin(angle + turn))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Fine light and dark specks over a flat colour. The tile is noise made from a
/// fixed seed, so every window and every capture draws the same one.
@MainActor
final class CoGrainLayer: CALayer {
    /// Wide and a prime: a small tile repeats often enough for the eye to find
    /// it. The phone's `grainPixels` draws the same one.
    static let side = 1009
    /// Farther than any jump below, in points.
    private static let margin: CGFloat = 48
    static let strength: Double = 28
    private static let animationKey = "grain"
    private let specks = CALayer()

    /// Premultiplied RGBA, from a fixed seed.
    static func pixels() -> [UInt8] {
        var state: UInt64 = 0x436F_6E74_6967_7561
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for pixel in 0..<(side * side) {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            let value = Double((mixed ^ (mixed >> 31)) & 0xFFFF) / 65535
            let alpha = UInt8(abs(value - 0.5) * 2 * strength)
            // Premultiplied: a light speck carries its alpha as its colour.
            let shade = value > 0.5 ? alpha : 0
            bytes[pixel * 4] = shade
            bytes[pixel * 4 + 1] = shade
            bytes[pixel * 4 + 2] = shade
            bytes[pixel * 4 + 3] = alpha
        }
        return bytes
    }

    private static let tile: CGImage? = {
        guard let provider = CGDataProvider(data: Data(pixels()) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    override init() {
        super.init()
        masksToBounds = true
        name = "co-grain"
        if let tile = Self.tile {
            specks.backgroundColor = NSColor(patternImage: NSImage(
                cgImage: tile, size: NSSize(width: CGFloat(Self.side) / 2, height: CGFloat(Self.side) / 2))).cgColor
        }
        addSublayer(specks)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only

    override func layoutSublayers() {
        super.layoutSublayers()
        specks.frame = bounds.insetBy(dx: -Self.margin, dy: -Self.margin)
    }

    /// About eight jumps a second; still otherwise.
    var moves = false {
        didSet {
            guard moves != oldValue else { return }
            specks.removeAnimation(forKey: Self.animationKey)
            guard moves else { return }
            let jump = CAKeyframeAnimation(keyPath: "transform.translation")
            jump.values = [(0, 0), (-31, 17), (22, -39), (-12, -24), (41, 29), (-44, -8), (15, 44), (-26, -47)]
                .map { NSValue(size: NSSize(width: $0.0, height: $0.1)) }
            jump.calculationMode = .discrete
            jump.duration = 1
            jump.repeatCount = .infinity
            jump.isRemovedOnCompletion = false
            specks.add(jump, forKey: Self.animationKey)
        }
    }
}

/// A state's flat colour under its grain, as a view: what a whole window or
/// page stands on.
@MainActor
public final class CoGroundView: NSView {
    private let grain = CoGrainLayer()

    public init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(grain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only

    override public func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grain.frame = bounds
        CATransaction.commit()
    }

    /// Decoration under the page's own controls.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    public func show(_ look: CoLook, moves: Bool) {
        layer?.backgroundColor = look.ground.cgColor
        grain.moves = moves
    }
}
