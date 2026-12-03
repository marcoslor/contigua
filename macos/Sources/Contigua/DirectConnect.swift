// Reaching a dozing phone without mDNS.
//
// A long-idle locked phone can stop answering mDNS while its server is still
// listening, and after a disconnect discovery may take a while to come back.
// For each paired device we remember the resolved IPv4 address of the last
// successful session (UserDefaults — reachability data, not a secret; pairing
// keys stay in the pair-key file) and fall back to it after a short discovery grace.
//
// Discovery wins over the cache (`EndpointPlanner`), and the cached address is
// never trusted blindly: the handshake challenge names the phone, so a cached
// address that now answers with a different device id is dropped.

import ContiguaCore
import Foundation
import Network

struct CachedAddress: Equatable {
    var host: String
    var port: UInt16
}

/// One paired device with a remembered address.
struct CachedDevice: Equatable {
    var deviceId: String
    var address: CachedAddress
}

/// Last successful IPv4 address (and last known name) per paired device id.
final class CachedDeviceStore {
    static let addressesKey = "cachedAddresses"
    static let namesKey = "cachedDeviceNames"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    convenience init(profile: Profile) { self.init(defaults: profile.defaults) }

    var deviceIds: [String] {
        (defaults.dictionary(forKey: Self.addressesKey) as? [String: String])?.keys.sorted() ?? []
    }

    var devices: [CachedDevice] {
        deviceIds.compactMap { id in address(forDeviceId: id).map { CachedDevice(deviceId: id, address: $0) } }
    }

    func address(forDeviceId deviceId: String) -> CachedAddress? {
        rawAddresses()[deviceId].flatMap(Self.parse)
    }

    /// What Connect manually… starts with (PAIR-37): the phone in use's
    /// remembered address when there is one, else any remembered one. Nil
    /// while nothing has connected yet.
    func manualSeed(preferring deviceId: String?) -> CachedAddress? {
        if let deviceId, let address = address(forDeviceId: deviceId) { return address }
        return devices.first?.address
    }

    func store(_ address: CachedAddress, deviceId: String) {
        guard !deviceId.isEmpty, Self.isIPv4(address.host), address.port > 0 else { return }
        var map = rawAddresses()
        map[deviceId] = Self.encode(address)
        defaults.set(map, forKey: Self.addressesKey)
    }

    func name(forDeviceId deviceId: String) -> String? {
        let names = defaults.dictionary(forKey: Self.namesKey) as? [String: String]
        return names?[deviceId]
    }

    func store(name: String, deviceId: String) {
        guard !deviceId.isEmpty, !name.isEmpty else { return }
        var names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        names[deviceId] = name
        defaults.set(names, forKey: Self.namesKey)
    }

    /// Forget everything we remembered about one device (address + name).
    func forget(deviceId: String) {
        var map = rawAddresses()
        map.removeValue(forKey: deviceId)
        defaults.set(map, forKey: Self.addressesKey)
        var names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        names.removeValue(forKey: deviceId)
        defaults.set(names, forKey: Self.namesKey)
    }

    func removeAll() {
        defaults.removeObject(forKey: Self.addressesKey)
        defaults.removeObject(forKey: Self.namesKey)
    }

    // MARK: Encoding

    static func encode(_ address: CachedAddress) -> String { "\(address.host):\(address.port)" }

    static func parse(_ raw: String) -> CachedAddress? {
        guard let colon = raw.lastIndex(of: ":") else { return nil }
        let host = String(raw[..<colon])
        guard let port = UInt16(raw[raw.index(after: colon)...]), port > 0, isIPv4(host) else { return nil }
        return CachedAddress(host: host, port: port)
    }

    /// IPv4 literals only: a hostname could resolve somewhere else (or hang)
    /// on the next launch, which is exactly the mDNS failure we are bypassing.
    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, let value = UInt8(part) else { return false }
            return String(value) == part // rejects "01", "+1", "1e1"
        }
    }

    private func rawAddresses() -> [String: String] {
        defaults.dictionary(forKey: Self.addressesKey) as? [String: String] ?? [:]
    }
}

extension NWEndpoint {
    /// The resolved IPv4 `host:port` of a connected endpoint, when there is one.
    var resolvedIPv4Address: CachedAddress? {
        guard case let .hostPort(host, port) = self else { return nil }
        // A scoped address prints as "192.168.1.20%en0".
        let literal = "\(host)".split(separator: "%").first.map(String.init) ?? ""
        guard CachedDeviceStore.isIPv4(literal) else { return nil }
        return CachedAddress(host: literal, port: port.rawValue)
    }
}

@MainActor
extension ConnectionController {
    /// What Connect manually… starts with: the remembered address of the
    /// phone in use, else any remembered one (PAIR-37).
    var manualConnectSeed: CachedAddress? { cache.manualSeed(preferring: link.phone?.id) }
}
