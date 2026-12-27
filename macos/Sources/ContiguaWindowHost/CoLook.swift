// The look's colours and shapes (docs/design/one-look.md): one flat colour and
// one ink per state, the same in light and in dark and the same on the phone.

import AppKit

/// A state's flat colour and its ink.
enum CoLook: String, CaseIterable {
    case connected
    case looking
    case needsYou
    case offline
    case paused

    var ground: NSColor {
        switch self {
        case .connected: Self.srgb(0x2A2BEB)
        case .looking: Self.srgb(0xBFE4FF)
        case .needsYou: Self.srgb(0xFFD83D)
        case .offline: Self.srgb(0x3A1238)
        case .paused: Self.srgb(0xFFB5E1)
        }
    }

    var ink: NSColor {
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
enum CoShape: CaseIterable {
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

    /// The shape inside a circle of `radius` around `centre`, turned by `turn`.
    func path(centre: CGPoint, radius: CGFloat, turn: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for index in 0..<Self.points {
            let angle = CGFloat(index) / CGFloat(Self.points) * 2 * .pi
            let r = radius * (1 - swell.depth + swell.depth * cos(swell.lobes * angle))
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
    static let side = 200
    static let strength: Double = 28
    private static let animationKey = "grain"
    private let specks = CALayer()

    private static let tile: CGImage? = {
        var state: UInt64 = 0x436F_6E74_6967_7561
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for pixel in 0..<(side * side) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let value = Double(state >> 40 & 0xFFFF) / 65535
            let alpha = UInt8(abs(value - 0.5) * 2 * strength)
            // Premultiplied: a light speck carries its alpha as its colour.
            let shade = value > 0.5 ? alpha : 0
            bytes[pixel * 4] = shade
            bytes[pixel * 4 + 1] = shade
            bytes[pixel * 4 + 2] = shade
            bytes[pixel * 4 + 3] = alpha
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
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
                cgImage: tile, size: NSSize(width: Self.side / 2, height: Self.side / 2))).cgColor
        }
        addSublayer(specks)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }  // unrecoverable: built in code only

    override func layoutSublayers() {
        super.layoutSublayers()
        specks.frame = bounds.insetBy(dx: -CGFloat(Self.side) / 2, dy: -CGFloat(Self.side) / 2)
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
