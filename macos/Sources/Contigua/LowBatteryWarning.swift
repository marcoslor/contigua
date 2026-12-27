// The low-battery warning on the Mac (docs/specs/notifications.md NOTIFY-26,
// settings.md SET-DEV-28). The core's `LowBatteryMachine` decides; this file
// words the notification and connects the machine to the connected phone.

import ContiguaCore
import Foundation
import UserNotifications

/// The warning's words, identifiers and record lines.
enum LowBatteryNotice {
    static let kind = "contigua.battery.low"
    static let category = "contigua.battery.low"
    static let ringAction = "ring"

    enum Answer: Equatable {
        case open
        case ring
    }

    static func title(phoneName: String, level: Int) -> String { "\(phoneName) is at \(level) %" }

    /// One per phone, the same after a relaunch, so a later run can withdraw it.
    static func requestId(phoneId: String) -> String { "\(kind).\(phoneId)" }

    static func answer(to actionIdentifier: String) -> Answer? {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier: return .open
        case ringAction: return .ring
        default: return nil
        }
    }

    static func record(warned phoneId: String, level: Int) -> String { "battery warn phone=\(phoneId) level=\(level)" }

    static func record(withdrawn phoneId: String) -> String { "battery clear phone=\(phoneId)" }
}

extension ConnectionController {
    private var lowBattery: LowBatteryStore { LowBatteryStore(defaults: profile.defaults) }

    /// The connected phone's `state` arrived.
    func lowBatteryReported(_ phone: PhoneRef, level: Int, charging: Bool) {
        let event = LowBatteryMachine.Event.reported(level: level, charging: charging,
                                                     enabled: lowBattery.isOn(deviceId: phone.id))
        performLowBattery(lowBattery.apply(event, deviceId: phone.id), phone: phone)
    }

    func lowBatteryWarningOn(deviceId: String) -> Bool { lowBattery.isOn(deviceId: deviceId) }

    /// Settings ▸ the phone: turned on, a connected phone that is already low
    /// is judged from the report the Mac holds, not at the next change.
    func setLowBatteryWarning(_ on: Bool, for ref: PhoneRef) {
        lowBattery.setOn(on, deviceId: ref.id)
        guard on else {
            performLowBattery(lowBattery.apply(.switchedOff, deviceId: ref.id), phone: ref)
            return
        }
        if link.isOnline, link.phone?.id == ref.id, let status, let level = status.battery {
            lowBatteryReported(ref, level: level, charging: status.charging)
        }
    }

    func lowBatteryForgotten(_ ref: PhoneRef) {
        performLowBattery(lowBattery.forget(deviceId: ref.id), phone: ref)
    }

    /// A click opens the Mac window. Ring is the panel's own ring (PHONE-14);
    /// when that phone cannot be reached the Mac window opens too, because the
    /// line that says so is there.
    func lowBatteryAnswered(_ answer: LowBatteryNotice.Answer, phoneId: String) {
        switch answer {
        case .open:
            notifyCenter.openDeck()
        case .ring:
            if !link.isOnline || link.phone?.id != phoneId { notifyCenter.openDeck() }
            ringPhone(on: phoneId)
        }
    }

    private func performLowBattery(_ actions: [LowBatteryMachine.Action], phone: PhoneRef) {
        for action in actions {
            switch action {
            case .warn(let level):
                notifyCenter.postLowBattery(phoneId: phone.id, phoneName: displayName(for: phone), level: level)
            case .withdraw:
                notifyCenter.withdrawLowBattery(phoneId: phone.id)
            }
        }
    }
}
