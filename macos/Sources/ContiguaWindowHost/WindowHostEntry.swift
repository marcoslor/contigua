// The library's one C entry (docs/design/window-host.md §"The split"): a Dock
// shim `dlopen`s ContiguaWindowHost from the host's Contents/Frameworks and
// checks this version before it calls anything else, so a shim never drives a
// library whose window-host contract it does not speak.

/// The window-host contract version this build of the library speaks.
@_cdecl("contigua_window_host_abi_version")
public func contiguaWindowHostABIVersion() -> Int32 { 1 }
