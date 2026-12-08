// ContiguaShim: the thin launcher a phone app's Dock bundle runs
// (docs/design/window-host.md §"The split"). It holds no logic and no AppKit:
// it reads PDHostPath, loads the host's ContiguaWindowHost library, and calls
// its one entry. Every window, menu and socket then lives in the library, so
// this executable's bytes rarely change and a rebuilt shim costs no TCC grant.
//
// A failure logs one content-free code (R-PRIV-1: never a path or a name) and
// exits 1.

import Darwin
import Foundation

typealias WindowHostEntry =
    @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32

private func fail(_ code: String) -> Never {
    FileHandle.standardError.write(Data("ContiguaShim: \(code)\n".utf8))
    exit(1)
}

guard let hostPath = Bundle.main.object(forInfoDictionaryKey: "PDHostPath") as? String,
    !hostPath.isEmpty
else {
    fail("host-path-missing")
}
let libraryPath = hostPath + "/Contents/Frameworks/libContiguaWindowHost.dylib"
guard let handle = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL) else {
    fail("library-load-failed")
}
guard let symbol = dlsym(handle, "contigua_window_host_shim_main") else {
    fail("entry-missing")
}
let entry = unsafeBitCast(symbol, to: WindowHostEntry.self)
exit(entry(CommandLine.argc, CommandLine.unsafeArgv))
