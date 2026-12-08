// Layer 3 of the window host's handshake (docs/PROTOCOL.md §"Local: window
// host" §Authentication): every refusal of `hello`, and the one that binds.

import XCTest
@testable import ContiguaCore

final class WindowHostHelloCheckTests: XCTestCase {
    private let token = DockToken.make()
    private let shim = "/Users/person/Applications/Contigua Apps/Notes.app/Contents/MacOS/ContiguaShim"

    private func hello(v: Int = WindowHostProtocol.version, pid: Int32 = 7, token: String? = nil) -> WindowHostHello {
        var value = WindowHostHello(
            deviceId: "dev", pkg: "com.example.notes", pid: pid, token: token ?? self.token,
            automatic: true, agent: false)
        value.v = v
        return value
    }

    private func reason(
        _ hello: WindowHostHello, peerPid: Int32 = 7, peerExecutable: String? = nil,
        bundle: WindowHostHelloCheck.Bundle?? = nil, alreadyConnected: Bool = false,
        shuttingDown: Bool = false
    ) -> WindowHostRejectReason? {
        WindowHostHelloCheck.reason(
            hello: hello, peerPid: peerPid, peerExecutable: peerExecutable ?? shim,
            bundle: bundle ?? WindowHostHelloCheck.Bundle(token: token, executablePath: shim),
            alreadyConnected: alreadyConnected, shuttingDown: shuttingDown)
    }

    func testTheShimsOwnHelloBinds() {
        XCTAssertNil(reason(hello()))
        XCTAssertEqual(
            WindowHostHelloCheck.Bundle(
                token: token,
                bundleURL: URL(fileURLWithPath: "/Users/person/Applications/Contigua Apps/Notes.app")
            ).executablePath,
            shim)
    }

    func testAnotherVersionIsRefused() {
        XCTAssertEqual(reason(hello(v: 2)), .badVersion)
    }

    func testAQuittingHostRefuses() {
        XCTAssertEqual(reason(hello(), shuttingDown: true), .shuttingDown)
    }

    func testABundleTheProfileDoesNotKnowIsRefused() {
        XCTAssertEqual(reason(hello(), bundle: .some(nil)), .unknownBundle)
    }

    /// The pid in the hello is the kernel's peer, or the token binds nothing.
    func testAPidThatIsNotThePeersIsRefused() {
        XCTAssertEqual(reason(hello(pid: 8)), .badToken)
    }

    /// A shim of another bundle (a sibling in the same folder) presenting this
    /// bundle's token is refused: the token is tied to its own launcher.
    func testAnotherBundlesExecutableIsRefused() {
        XCTAssertEqual(
            reason(
                hello(),
                peerExecutable: "/Users/person/Applications/Contigua Apps/Other.app/Contents/MacOS/ContiguaShim"),
            .unknownBundle)
        XCTAssertEqual(reason(hello(), peerExecutable: ""), .unknownBundle)
    }

    func testAWrongTokenIsRefused() {
        XCTAssertEqual(reason(hello(token: DockToken.make())), .badToken)
        XCTAssertEqual(reason(hello(token: "short")), .badToken)
    }

    /// One connection per shim: a second hello for a bound shim is refused.
    func testASecondConnectionForABoundShimIsRefused() {
        XCTAssertEqual(reason(hello(), alreadyConnected: true), .badToken)
    }
}
