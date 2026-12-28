// Joins the phone's hotspot (docs/specs/controls.md CTRL-23, CTRL-28).
//
// A CoreWLAN scan for one known name answers without Location access, but with the
// name taken out, and joining that drops the Mac's Wi-Fi and fails. So nothing is
// joined without the access (CTRL-31, HotspotLocation.swift). The password goes straight to CoreWLAN: never to a file, a log or a tool's arguments.

import ContiguaCore
import CoreWLAN
import Foundation

protocol HotspotJoining: Sendable {
    /// Whether the Mac is on that network now.
    func isOn(_ network: HotspotNetwork) -> Bool
    /// Returns nil once the Mac is on the network. Retries until it is cancelled.
    func join(_ network: HotspotNetwork) async -> HotspotFailure?
}

enum HotspotJoiners {
    /// A test profile never touches this Mac's Wi-Fi: it belongs to the person,
    /// as the phones DialPolicy keeps such a run away from do.
    static func joiner(for profile: Profile) -> HotspotJoining {
        profile.isDefault ? WiFiHotspotJoiner() : StayingPutJoiner()
    }
}

/// Says it joined, and leaves the Mac where it is.
struct StayingPutJoiner: HotspotJoining {
    func isOn(_ network: HotspotNetwork) -> Bool { false }
    func join(_ network: HotspotNetwork) async -> HotspotFailure? { nil }
}

/// One network with the wanted name.
struct WiFiCandidate: @unchecked Sendable {
    let channel: Int
    let rssi: Int
    /// It asks for no password.
    let isOpen: Bool
    /// macOS let the app see its name, so it can be joined.
    var isNamed = true
    var address: String?
    /// CoreWLAN's own object, read by one attempt at a time; nil in tests.
    var network: CWNetwork?

    /// What refusals are counted by.
    var id: String { address ?? "channel \(channel)" }
}

protocol WiFiRadio: Sendable {
    /// The name of the network the Mac is on; nil when it is on none.
    var current: Data? { get }
    /// Every network in range with that name; nil when Wi-Fi is off.
    func visible(_ ssid: Data) -> [WiFiCandidate]?
    func join(_ candidate: WiFiCandidate, passphrase: String?) -> Bool
}

struct CoreWLANRadio: WiFiRadio {
    var current: Data? { CWWiFiClient.shared().interface()?.ssidData() }

    func visible(_ ssid: Data) -> [WiFiCandidate]? {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return nil }
        return ((try? interface.scanForNetworks(withSSID: ssid)) ?? []).map { found in
            WiFiCandidate(channel: found.wlanChannel?.channelNumber ?? 0, rssi: found.rssiValue,
                          isOpen: [.none, .OWE, .oweTransition].contains(where: found.supportsSecurity),
                          isNamed: found.ssidData != nil, address: found.bssid, network: found)
        }
    }

    func join(_ candidate: WiFiCandidate, passphrase: String?) -> Bool {
        guard let network = candidate.network, let interface = CWWiFiClient.shared().interface() else { return false }
        do {
            try interface.associate(to: network, password: passphrase)
            return true
        } catch {
            Log.app.notice("hotspot: join refused code=\((error as NSError).code, privacy: .public)")
            return false
        }
    }
}

struct WiFiHotspotJoiner: HotspotJoining {
    var radio: WiFiRadio = CoreWLANRadio()
    var pause: Duration = .seconds(2)
    /// How long a refusal is not final: a phone's access point takes up to 20 s to
    /// show up, and until then a router with the same name can be all there is.
    var grace: Duration = .seconds(30)
    /// macOS allows an app one real scan in about 10 s. The phone sends its network
    /// just before it starts the hotspot, so a scan sent at once misses it and the
    /// next one is 14 s away (seen on 2026-12-26).
    var headStart: Duration = .seconds(3)
    private static let refusals = 3

    private enum Attempt { case joined, notVisible, refused(String), noLocation, wifiOff }

    func isOn(_ network: HotspotNetwork) -> Bool { radio.current == network.ssid }

    func join(_ network: HotspotNetwork) async -> HotspotFailure? {
        try? await Task.sleep(for: headStart)
        let clock = ContinuousClock()
        let patience = clock.now + grace
        var refused: [String: Int] = [:]
        while !Task.isCancelled {
            // CoreWLAN blocks for seconds, so it stays off the caller's actor.
            switch await Task.detached(priority: .userInitiated, operation: { [refused] in attempt(network, refused) }).value {
            case .joined: return nil
            case .wifiOff: return .wifiOff
            case .noLocation: return .noLocation
            case .refused(let id):
                refused[id, default: 0] += 1
                if refused.values.reduce(0, +) >= Self.refusals, clock.now >= patience { return .joinFailed }
            case .notVisible: break
            }
            try? await Task.sleep(for: pause)
        }
        return .notFound
    }

    private func attempt(_ network: HotspotNetwork, _ refused: [String: Int]) -> Attempt {
        guard let found = radio.visible(network.ssid) else { return .wifiOff }
        // Trying would take the Mac off its Wi-Fi for nothing.
        if found.contains(where: { !$0.isNamed }) { return .noLocation }
        // An open network with the name of a hotspot that has a password is not
        // it, and would take the Mac. Of the rest, the least refused goes first,
        // then the strongest.
        let fitting = found.filter { $0.isOpen == (network.passphrase == nil) }
        guard let best = fitting.min(by: {
            (refused[$0.id, default: 0], -$0.rssi) < (refused[$1.id, default: 0], -$1.rssi)
        }) else { return .notVisible }
        return radio.join(best, passphrase: network.passphrase) ? .joined : .refused(best.id)
    }
}
