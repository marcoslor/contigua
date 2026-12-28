// The router of the network the Mac's Wi-Fi is on: on the phone's hotspot, the
// phone itself (CTRL-33).

import CoreWLAN
import SystemConfiguration

enum WifiRouter {
    /// Nil until the network has given the Mac an address.
    @Sendable static func address() -> String? {
        guard let wifi = CWWiFiClient.shared().interface()?.interfaceName else { return nil }
        let services = "State:/Network/Service/[^/]+/IPv4" as CFString
        let found = SCDynamicStoreCopyMultiple(nil, nil, [services] as CFArray) as? [String: [String: Any]]
        return router(of: wifi, in: found.map { Array($0.values) } ?? [])
    }

    /// Not the Mac's main router: that can be a cable's or a VPN's.
    static func router(of interface: String, in services: [[String: Any]]) -> String? {
        services.first { $0["InterfaceName"] as? String == interface && $0["Router"] != nil }?["Router"] as? String
    }
}
