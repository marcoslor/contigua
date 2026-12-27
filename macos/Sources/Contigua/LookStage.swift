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

/// The ink as a pill, its words in the ground's colour. It gives a little under a press.
struct LookButtonStyle: ButtonStyle {
    let look: CoLook
    var small = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 13 : 15, weight: .bold))
            .foregroundStyle(look.groundColor)
            .padding(.horizontal, small ? 16 : 28)
            .frame(minHeight: small ? 30 : 44)
            .background(look.inkColor, in: .capsule)
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.animation(.snappy(duration: 0.2), system: systemReduceMotion),
                       value: configuration.isPressed)
    }
}

/// The mark, its O moving between its places, and towards the C and back while it `looks`.
struct LiveMark: View {
    let state: CoMarkState
    let height: CGFloat
    var looks = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var near = false

    private static let drift = Animation.easeInOut(duration: 0.9).repeatForever(autoreverses: true)
    private static let settle = Animation.spring(duration: 0.5)

    private var scale: CGFloat { height / CoMark.box(.apart).height }

    var body: some View {
        let away: CGFloat = state == .joined ? 0 : near ? 0.5 : 1
        let still = Motion.reduce(system: systemReduceMotion)
        ZStack {
            MarkPart(outline: CoMark.outline(.gone))
            MarkPart(outline: CoMark.phone)
                .offset(x: CoMark.apartOffset.width * scale * away, y: CoMark.apartOffset.height * scale * away)
                .opacity(state == .gone ? 0 : 1)
                .animation(Motion.animation(near ? Self.drift : Self.settle, system: systemReduceMotion), value: near)
                .animation(Motion.animation(Self.settle, system: systemReduceMotion), value: state)
        }
        .frame(width: CoMark.box(.apart).width * scale, height: height)
        .onAppear { near = looks && !still }
        .onChange(of: looks) { _, looks in near = looks && !still }
        // The words beside it say the same.
        .accessibilityHidden(true)
    }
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

/// One of the look's shapes, as large as fits.
struct LookShape: Shape {
    let shape: CoShape

    func path(in rect: CGRect) -> Path {
        Path(shape.path(centre: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2))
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
