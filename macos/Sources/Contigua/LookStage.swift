// The one look in a SwiftUI window (docs/design/one-look.md): a state's flat
// colour and grain, the mark, a wide headline and a button. What the phone's
// first run shows, the Deck shows in the same colours (DECK-17).

import AppKit
import ContiguaWindowHost
import CoreImage.CIFilterBuiltins
import SwiftUI

extension CoLook {
    var groundColor: Color { Color(nsColor: ground) }
    var inkColor: Color { Color(nsColor: ink) }
    /// A panel over the window: 12 % of the ink in its colour, which the arrow
    /// of a popover takes too, so nothing needs a line around it.
    var panelColor: Color { Color(nsColor: ground.blended(withFraction: 0.12, of: ink) ?? ground) }
    /// Words over tinted glass, where a white window behind takes contrast from
    /// the ink: white on the dark colours, the ink on the light ones.
    var wordsOnGlass: Color { scheme == .dark ? .white : inkColor }

    /// Heavier the closer the two devices are, as on the phone.
    var headline: Font.Weight {
        switch self {
        case .connected: .heavy
        case .needsYou: .bold
        case .looking: .medium
        case .paused: .regular
        case .offline: .light
        }
    }
}

struct LookGround: NSViewRepresentable {
    let look: CoLook
    let moves: Bool

    func makeNSView(context: Context) -> CoGroundView { CoGroundView() }

    func updateNSView(_ view: CoGroundView, context: Context) { view.show(look, moves: moves) }
}

/// A state's colour, edge to edge, with `content` in the middle in its ink.
struct LookStage<Content: View>: View {
    let look: CoLook
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        VStack(spacing: 24) { content }
            .foregroundStyle(look.inkColor)
            .tint(look.inkColor)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                LookGround(look: look, moves: !Motion.reduce(system: systemReduceMotion)).ignoresSafeArea()
            }
            // The colour is the same in light and in dark, so what stands on it is too.
            .environment(\.colorScheme, look.scheme)
            // The toolbar's glass follows the window, not the environment.
            .preferredColorScheme(look.scheme)
    }
}

struct LookHeadline: View {
    let text: String
    let look: CoLook

    init(_ text: String, _ look: CoLook) {
        self.text = text
        self.look = look
    }

    var body: some View {
        Text(text)
            .font(.system(size: 32, weight: look.headline).width(.expanded))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The ink as a pill, its words in the ground's colour, or its outline alone.
/// Under a press it squares up a little, as the phone's buttons do.
struct LookButtonStyle: ButtonStyle {
    let look: CoLook
    var small = false
    var outlined = false
    /// A symbol alone, as wide as it is high.
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        LookButtonBody(look: look, small: small, outlined: outlined, round: round, pressed: configuration.isPressed,
                       label: configuration.label)
    }
}

private struct LookButtonBody<Label: View>: View {
    let look: CoLook
    let small: Bool
    let outlined: Bool
    let round: Bool
    let pressed: Bool
    let label: Label

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    private var height: CGFloat { small ? 30 : 44 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: pressed ? height * 0.28 : height / 2, style: .continuous)
        label
            .font(.system(size: small ? 13 : 15, weight: .bold))
            .foregroundStyle(outlined ? look.inkColor : look.groundColor)
            .padding(.horizontal, round ? 0 : small ? 16 : 28)
            .frame(minWidth: round ? height : nil, minHeight: height)
            .background(look.inkColor.opacity(outlined ? (hovering ? 0.16 : 0) : 1), in: shape)
            .overlay {
                if outlined {
                    shape.strokeBorder(look.inkColor, lineWidth: 1.6)
                } else if hovering, !pressed {
                    shape.fill(.white.opacity(0.22)).allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovering = $0 }
            .animation(Motion.animation(.smooth(duration: 0.16), system: systemReduceMotion), value: pressed)
            .animation(Motion.animation(.smooth(duration: 0.16), system: systemReduceMotion), value: hovering)
    }
}

/// How the O looks for the C: halfway there and back, over and over.
enum MarkDrift {
    static let oneWay = 0.9

    /// 0 where it rests, 0.5 at its nearest, `seconds` after it began.
    static func nearness(_ seconds: TimeInterval) -> CGFloat {
        guard seconds > 0 else { return 0 }
        return CGFloat(1 - cos(.pi * seconds / oneWay)) / 4
    }
}

/// The mark, its O moving between its places, and towards the C and back while it `looks`.
struct LiveMark: View {
    let state: CoMarkState
    let height: CGFloat
    var looks = false
    // `PlayMark` moves these; at rest the mark is the mark.
    var lobes = CoMark.Lobes.own
    var pull = CGSize.zero
    var turn = 0.0
    var squeeze: CGFloat = 1

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Since when the O looks; nil while it rests.
    @State private var looking: Date?

    private static let settle = Animation.spring(duration: 0.5)

    private static let middle: UnitPoint = {
        let box = CoMark.box(.apart)
        return UnitPoint(x: (CoMark.phoneMiddle.x - box.minX) / box.width, y: (CoMark.phoneMiddle.y - box.minY) / box.height)
    }()

    private var scale: CGFloat { height / CoMark.box(.apart).height }

    var body: some View {
        let still = Motion.reduce(system: systemReduceMotion)
        // The clock moves the O, not an animation without an end: one of those takes
        // along whatever moves as it starts, so on a page still finding its place
        // the O flew between the page's top and the C for as long as it looked.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: looking == nil)) { time in
            let away = state == .joined ? 0 : 1 - MarkDrift.nearness(looking.map { time.date.timeIntervalSince($0) } ?? 0)
            ZStack {
                // The C leans after the O.
                MarkPart(outline: CoMark.outline(.gone))
                    .offset(x: pull.width * 0.08, y: pull.height * 0.08)
                PhoneMark(lobes: lobes)
                    .scaleEffect(squeeze, anchor: Self.middle)
                    .rotationEffect(.degrees(turn), anchor: Self.middle)
                    .offset(pull)
                    .offset(x: CoMark.apartOffset.width * scale * away, y: CoMark.apartOffset.height * scale * away)
                    .opacity(state == .gone ? 0 : 1)
                    // It starts from where it rests; only coming back is a move.
                    .animation(looking == nil ? Motion.animation(Self.settle, system: systemReduceMotion) : nil, value: looking == nil)
                    .animation(Motion.animation(Self.settle, system: systemReduceMotion), value: state)
            }
        }
        .frame(width: CoMark.box(.apart).width * scale, height: height)
        // Joined, the O stands closer, and gone it leaves: what is beside the mark follows.
        .frame(width: CoMark.box(state).width * scale, alignment: .leading)
        .onAppear { looking = looks && !still ? .now : nil }
        .onChange(of: looks) { _, looks in looking = looks && !still ? .now : nil }
        // The words beside it say the same.
        .accessibilityHidden(true)
    }
}

/// The O, whose lobes can come and go.
private struct PhoneMark: Shape {
    var lobes: CoMark.Lobes

    var animatableData: CGFloat {
        get { lobes.depth }
        set { lobes.depth = newValue }
    }

    func path(in rect: CGRect) -> Path { MarkPart(outline: CoMark.phone(lobes)).path(in: rect) }
}

/// One letter of the mark, in the box of the widest state so both share an origin.
private struct MarkPart: Shape {
    let outline: CGPath

    func path(in rect: CGRect) -> Path {
        let box = CoMark.box(.apart)
        let scale = rect.height / box.height
        return Path(outline).applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY))
    }
}

/// One of the look's shapes, as large as fits. Its swell and its opening move,
/// so a press, an arrival or a pointer changes the shape and not its place.
struct LookShape: Shape {
    let shape: CoShape
    var swell: CGFloat = 1
    var open: CGFloat = 0
    var turn: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(swell, open) }
        set { (swell, open) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        Path(shape.path(centre: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                        turn: turn, swell: swell, open: open))
    }
}

/// Where the phone's app comes from. It only opens a page: pairing never goes
/// through a QR code (#384).
enum PhoneDownload {
    static let page = URL(string: "https://github.com/marcoslor/contigua/releases/latest")

    /// The page as a QR code, one point per module.
    @MainActor static let code: NSImage? = {
        guard let page else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(page.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }()
}
