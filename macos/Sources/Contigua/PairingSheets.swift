// The pairing sheet over the Deck: the 6-digit code to compare
// (docs/design/mac-redesign.md §3.4).

import AppKit
import ContiguaCore
import ContiguaWindowHost
import SwiftUI

/// One digit in the shape that is its own on both screens. The digits are the
/// check; the shapes make a wrong one stand out.
private struct PairingDigit: View {
    let digit: Character
    let index: Int
    let pose: PairingPose
    let arrived: Bool

    var body: some View {
        Text(String(digit))
            .font(.system(size: 26, weight: .bold).width(.expanded))
            .foregroundStyle(CoLook.connected.inkColor)
            .frame(width: 48, height: 48)
            .background(CoLook.connected.groundColor,
                        in: LookShape(shape: .of(digit), swell: arrived ? 1 : 0, turn: pose.turn * .pi / 180))
            .scaleEffect(arrived ? 1 : PairingMoves.arriveScale)
            .animation(PairingMoves.arrive.delay(PairingMoves.arriveStep * Double(index)), value: arrived)
            .scaleEffect(x: pose.scaleX, y: pose.scaleY)
            .offset(x: pose.x * 48, y: pose.y * 48)
    }
}

/// The code, three and three. Its digits arrive and then move in turn, the same
/// on every screen (PAIR-4); under Reduce Motion they only stand there.
private struct PairingCodeView: View {
    let code: String

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var start = Date()
    @State private var arrived = false

    var body: some View {
        let still = Motion.reduce(system: systemReduceMotion)
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { context in
            let time = max(0, context.date.timeIntervalSince(start))
            HStack(spacing: 5) {
                ForEach(Array(code.enumerated()), id: \.offset) { index, digit in
                    PairingDigit(digit: digit, index: index,
                                 pose: still ? PairingPose() : PairingMoves.pose(.of(digit), index: index, time: time),
                                 arrived: arrived || still)
                        .padding(.leading, index == code.count / 2 ? 10 : 0)
                }
            }
        }
        .onAppear {
            start = Date()
            arrived = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing code \(code.map(String.init).joined(separator: " "))")
        .frame(height: 60)
    }
}

/// Numeric comparison: the phone and this sheet show the same code and the
/// person taps Allow on the phone. Nothing is typed here.
struct CodeSheet: View {
    @Environment(ConnectionController.self) private var controller

    private var state: Pairing? {
        if case .pairing(_, let state) = controller.link { return state }
        return nil
    }

    private var displayName: String {
        // A dial to a bare address knows no name to show.
        guard let phone = controller.link.phone, !phone.id.isEmpty else { return "your phone" }
        return controller.displayName(for: phone, fallback: "your phone")
    }

    var body: some View {
        VStack(spacing: 24) {
            Text("Pair with \(displayName)")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            if controller.pairingSucceeded {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.green)
                    // [CONV-MAC-22] The bounce is decoration; Reduce Motion
                    // draws the checkmark still.
                    .modifier(MotionBounce(value: controller.pairingSucceeded))
                    .frame(height: 60)
            } else if case .comparing(let code) = state {
                PairingCodeView(code: code)
            }
            line
            actions
        }
        .padding(32)
        .frame(width: 400)
    }

    /// PAIR-6: after 20 s with the code up, the prompt may be invisible on the
    /// phone because its notifications are off: say so. Never while dialling.
    @ViewBuilder
    private var slowHint: some View {
        if let clock = controller.slowHintClock {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let hint = PairingSlowHintClock.hint(clock, state: state, at: context.date) {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var line: some View {
        switch state {
        case .contacting:
            // PAIR-6: no notifications hint here; nothing is on the phone yet.
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Contacting \(displayName)…").font(.callout).foregroundStyle(.secondary)
            }
        case .comparing:
            VStack(spacing: 6) {
                Text(PairingCopy.compare).font(.headline)
                slowHint
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Pairing…").font(.callout).foregroundStyle(.secondary)
            }
        case .denied(let until):
            VStack(spacing: 4) {
                Text(PairingCopy.denied).font(.callout).foregroundStyle(.red)
                countdown(until)
            }
        case .coolingDown(let until):
            // The phone's own 30 s window: trying again at once cannot work.
            VStack(spacing: 4) {
                Text(PairingCopy.coolingDown).font(.callout).foregroundStyle(.orange)
                countdown(until)
            }
        case .refused(let reason):
            Text(ConnectionFailure.message(for: reason, phoneName: displayName) ?? "Pairing is turned off on the phone.")
                .font(.callout).foregroundStyle(.red)
        case .timedOut:
            Text("Nobody tapped Allow in time. Try again.").font(.callout).foregroundStyle(.secondary)
        case .unreachable:
            Text("Couldn't reach \(displayName). Try again.").font(.callout).foregroundStyle(.secondary)
        case nil:
            if controller.pairingSucceeded { Text("Paired.").font(.callout).foregroundStyle(.secondary) }
        }
    }

    /// The machine's deadline, drawn as the one number (R2): no new sentence.
    @ViewBuilder
    private func countdown(_ until: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = Pairing.remaining(until: until, at: context.date)
            Text(PairingCopy.countdown(seconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch state {
        case .denied(let until), .coolingDown(let until):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 8) {
                    Button("Cancel") { controller.sheet = nil }.buttonStyle(.glass)
                    Button("Try again") { controller.retryPairing() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!Pairing.canTryAgain(until: until, at: context.date))
                }
            }
        case .timedOut, .unreachable, .refused:
            HStack(spacing: 8) {
                Button("Cancel") { controller.sheet = nil }.buttonStyle(.glass)
                // PAIR-14: a remembered phone's last address found nothing; a
                // reinstalled phone shows up under a new id in the add sheet.
                if PairingDial.offersAddPhone(controller.pairingDial, state: state) {
                    Button(PairingCopy.addPhone) { controller.addPhoneInsteadOfPairing() }
                        .buttonStyle(.glass)
                }
                Button("Try again") { controller.retryPairing() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        case .verifying:
            EmptyView()
        default:
            if !controller.pairingSucceeded {
                Button("Cancel") { controller.sheet = nil }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}
