// X0: the receiver's TCP numbers the stats line reports. The reader that
// samples them off the NIO channel is TCPInfo.swift.

import Darwin

/// The receiver's TCP state that matters for a hole: smoothed RTT, its
/// variance and the cumulative bytes that arrived after a missing segment.
public struct TCPConnectionInfo: Equatable, Sendable {
    public var srttMs: Int
    public var rttvar: Int
    public var rxOutOfOrderBytes: UInt64

    public init(srttMs: Int, rttvar: Int, rxOutOfOrderBytes: UInt64) {
        self.srttMs = srttMs
        self.rttvar = rttvar
        self.rxOutOfOrderBytes = rxOutOfOrderBytes
    }

    public init(raw: tcp_connection_info) {
        self.init(srttMs: Int(raw.tcpi_srtt), rttvar: Int(raw.tcpi_rttvar),
                  rxOutOfOrderBytes: raw.tcpi_rxoutoforderbytes)
    }
}
