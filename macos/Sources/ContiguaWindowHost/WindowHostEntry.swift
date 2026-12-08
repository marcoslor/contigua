// The library's C entries (docs/design/window-host.md §"The split"): a Dock
// shim `dlopen`s ContiguaWindowHost from the host's Contents/Frameworks and
// calls one function. The legacy shim (flag off) needs no window hosting, but
// it runs from here too — the 35 KB launcher holds no logic and links no AppKit.

import AppKit
import ContiguaCore

/// The window-host contract version this build of the library speaks.
@_cdecl("contigua_window_host_abi_version")
public func contiguaWindowHostABIVersion() -> Int32 { 1 }

/// The launcher's one call: run the legacy Dock shim, or the remote window host
/// when the flag, the bundle or a live socket asks for it.
@_cdecl("contigua_window_host_shim_main")
public func contiguaWindowHostShimMain(
    _ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    var arguments: [String] = []
    if let argv, argc > 0 {
        for index in 0..<Int(argc) {
            if let value = argv[index] { arguments.append(String(cString: value)) }
        }
    }
    if arguments.isEmpty { arguments = CommandLine.arguments }
    let profileName =
        Bundle.main.object(forInfoDictionaryKey: DockMessage.plistProfile) as? String
        ?? Profile.defaultName
    let socketPath = WindowHostShimDriver.socketPath(profileName: profileName)
    MainActor.assumeIsolated {
        if WindowHostShimDriver.wantsRemoteHost(arguments: arguments, socketPath: socketPath) {
            WindowHostShimDriver.run(arguments: arguments)
        } else {
            LegacyDockShim.run(arguments: arguments)
        }
    }
    return 0
}
