// The connected phone as `welcome.device` describes it (PROTOCOL.md): its id,
// name, screen and encoder limits. Pure data shared by the session (Contigua) and
// the stream windows (ContiguaWindowHost), so it lives in the core.

import CoreGraphics
import Foundation

public struct PhoneInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    public var model: String
    public var sdk: Int
    public var screenWidth: Int
    public var screenHeight: Int
    public var screenDpi: Int
    public var locked: Bool
    public var battery: Int?
    public var charging: Bool?
    /// The encoder's own limits (ISS-39); nil on a phone that sends no report.
    public var encoder: EncoderSpec?

    public var screenSize: CGSize { CGSize(width: screenWidth, height: screenHeight) }

    public init?(device: [String: Any]?) {
        guard let device else { return nil }
        let screen = device["screen"] as? [String: Any] ?? [:]
        id = device["id"] as? String ?? ""
        name = device["name"] as? String ?? "Android"
        model = device["model"] as? String ?? ""
        sdk = (device["sdk"] as? NSNumber)?.intValue ?? 0
        screenWidth = (screen["w"] as? NSNumber)?.intValue ?? 0
        screenHeight = (screen["h"] as? NSNumber)?.intValue ?? 0
        screenDpi = (screen["dpi"] as? NSNumber)?.intValue ?? 0
        locked = (device["locked"] as? NSNumber)?.boolValue ?? false
        battery = (device["battery"] as? NSNumber)?.intValue
        charging = (device["charging"] as? NSNumber)?.boolValue
        encoder = EncoderSpec(json: device["encoder"])
    }
}
