// The addresses this Mac has now, to tell a path that lost its own (CTRL-32).

import Foundation

enum LocalAddresses {
    static func current() -> Set<String> {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var found: Set<String> = []
        for entry in sequence(first: head, next: { $0?.pointee.ifa_next }) {
            guard let address = entry?.pointee.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.insert(plain(String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))
        }
        return found
    }

    /// Without the zone a link-local address can carry ("%en0").
    static func plain(_ address: String) -> String {
        String(address.prefix { $0 != "%" })
    }
}
