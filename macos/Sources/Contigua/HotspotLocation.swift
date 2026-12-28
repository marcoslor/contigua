// Location access for the hotspot join (docs/specs/controls.md CTRL-31).
//
// macOS takes the name out of a Wi-Fi scan's results for an app without it, and
// a join of a network with no name drops the Mac's Wi-Fi and then fails. Only
// the permission is asked for: no location is ever requested or read.

import ContiguaCore
import CoreLocation
import Foundation

enum HotspotLocationStatus: Equatable { case notAsked, allowed, denied }

@MainActor
protocol HotspotLocating: AnyObject {
    var status: HotspotLocationStatus { get }
    /// Shows macOS's own prompt when it was never answered; returns the answer.
    func request() async -> HotspotLocationStatus
}

enum HotspotLocations {
    /// A test profile never joins, so it never asks.
    @MainActor static func access(for profile: Profile) -> HotspotLocating {
        profile.isDefault ? SystemHotspotLocation() : NoHotspotLocationNeeded()
    }
}

final class NoHotspotLocationNeeded: HotspotLocating {
    var status: HotspotLocationStatus { .allowed }
    func request() async -> HotspotLocationStatus { .allowed }
}

final class SystemHotspotLocation: NSObject, HotspotLocating, CLLocationManagerDelegate {
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var waiting: [CheckedContinuation<HotspotLocationStatus, Never>] = []

    var status: HotspotLocationStatus {
        switch manager.authorizationStatus {
        case .notDetermined: return .notAsked
        case .authorizedAlways, .authorizedWhenInUse: return .allowed
        default: return .denied
        }
    }

    func request() async -> HotspotLocationStatus {
        guard status == .notAsked else { return status }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
            if waiting.count == 1 { manager.requestWhenInUseAuthorization() }
        }
    }

    // The manager was made on the main thread, so its delegate is called there.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let answer = status
            // The first call reports the state before the prompt.
            guard answer != .notAsked else { return }
            waiting.forEach { $0.resume(returning: answer) }
            waiting = []
        }
    }
}
