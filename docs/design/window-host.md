# Per-app window hosting in the Dock shim (#463)

> **Status: active design** — the plan for [#463](https://github.com/marcoslor/contigua/issues/463): each streamed app's windows move out of `Contigua.app` into that app's own `ContiguaShim` process. Not shipped: until each rollout PR rewrites its rows, the living contract stays [specs/dock.md](../specs/dock.md), [specs/app-windows.md](../specs/app-windows.md), [specs/menus.md](../specs/menus.md) and [PROTOCOL.md](../PROTOCOL.md). This page supersedes [dock.md](dock.md)'s "Rejected: rendering the stream inside the shim".

Today every streamed app window is a `StreamWindow` inside `Contigua.app`'s single
process, and `ContiguaShim` is a windowless stand-in that only lends the window a
Dock tile and a ⌘-Tab entry ([dock.md](dock.md) §"Dock and ⌘-Tab while the window
is open"). This design moves the window itself — its video layer, chrome, input and
menu bar — into the shim, so that macOS sees each streamed app as the Mac app it
pretends to be. `Contigua.app` keeps the phone: the session, TLS, the Deck, Settings,
the menu-bar panel, the Phone Mirror, Handoff, MCP and every gated system access.

## Contents

- [Why: one process, one window group](#why-one-process-one-window-group)
- [The split](#the-split)
- [Spike results](#spike-results)
- [Locked UX decisions](#locked-ux-decisions)
- [WindowHostWire v1](#windowhostwire-v1)
- [Host GOP buffer and bounded writer](#host-gop-buffer-and-bounded-writer)
- [State machines](#state-machines)
- [The shim's menu bar](#the-shims-menu-bar)
- [Crash, hang and teardown](#crash-hang-and-teardown)
- [Privacy and security](#privacy-and-security)
- [Planned spec amendments](#planned-spec-amendments)
- [Rollout](#rollout)
- [Not measured yet](#not-measured-yet)

## Why: one process, one window group

The window server groups windows by process. Every rule below is the platform's,
and no in-process trick reaches it:

- **Contigua's own Dock icon.** The Dock activates the whole `Contigua.app` process
  with all-windows ordering *before* `applicationShouldHandleReopen` runs. #456
  made the reopen raise the Deck (DECK-10, DECK-18) and #465 made every
  programmatic raise single-window (`NSApp.activate()` after ordering one window
  front), but a Dock click still lifts every open streamed app window to the front
  behind the Deck. There is no opt-out for one process.
- **⌘-Tab to Contigua.** ⌘-Tab never calls `applicationShouldHandleReopen`: it
  activates the process and shows whichever of its windows was last in front, so it
  brings the topmost streamed app instead of the Deck.
- **Stage Manager, Mission Control and App Exposé** group by process: every
  streamed app sits in one "Contigua" group, and App Exposé on a shim's Dock tile
  shows nothing (the shim has no windows).
- **The menu bar** belongs to the active process, so every streamed app shows
  "Contigua" and one shared bar; WIN-29's Next Window and the Window menu's list
  re-implement per-app behaviour the platform would give for free.
- **⌘W on an app's last window** (WIN-88, #457/#464) needs `CloseFocusHold` to stop
  AppKit promoting *another streamed app's* window, because to AppKit they are all
  one app's windows.
- **A hung decoder or a crash** in one window freezes or ends the Deck, the session
  and every other window with it.

With one process per streamed app all of these become stock macOS behaviour:
Contigua's Dock icon and ⌘-Tab entry own only the Deck, Settings, the Phone Mirror
and Handoff; a phone app's Dock tile, ⌘-Tab entry, Stage Manager group, App Exposé,
⌘`, ⌘W and menu bar are its own.

## The split

```
 Contigua.app (one per profile)                    <App> (Phone).app  — one per (profile, deviceId, pkg)
┌─────────────────────────────────────┐           ┌───────────────────────────────────────────┐
│ ConnectionController, Session, TLS  │           │ ContiguaShim (35 KB launcher)             │
│ Deck, Settings, menu-bar panel      │           │   dlopen(PDHostPath/Contents/Frameworks/  │
│ Phone Mirror, Handoff, link fallback│           │          libContiguaWindowHost.dylib)     │
│ MCP server, SnapshotSlot, VideoDump │  window-  │ ContiguaWindowHost (shared with the host) │
│ ClipboardSync, FileDrop, pasteboard │  host.sock│   AppWindow / StreamWindow 1..N           │
│ DockApps (build, sign, register)    │◄─────────►│   StreamChrome, VideoLayerView            │
│ WindowHostServer:                   │ AF_UNIX   │   AVSampleBufferDisplayLayer (HW decode)  │
│   per-shim machine, GOP buffer,     │ 0600      │   InputMapper, text input, Live Text      │
│   bounded writer, input re-stamping │           │   FrameWatchdog, ChainGuard               │
│ embeds ContiguaWindowHost statically│           │   pure-AppKit menu bar "<App> (Phone)"    │
└─────────────────────────────────────┘           └───────────────────────────────────────────┘
```

- **One shim per `(profile, deviceId, pkg)`**, hosting 1..N windows of that app
  (WIN-25 multi-window). The bundle is today's Dock shim (DOCK-1): same folder,
  same bundle id, same name, same origin set.
- **Decode stays in the shim** (Option A below): the host forwards the reassembled
  compressed access units; the shim feeds its own `AVSampleBufferDisplayLayer`, so
  `PacedPresenter`, `ChainGuard`, Live Text's `copyDisplayedFrame()` and the
  per-window picture budget (WIN-33) stay next to the layer that owns them.
- **The host still sees every packet**: `VideoDump`, `FrameLog`, `StreamStats`
  (counts), MCP `screenshot`'s `SnapshotSlot` decoder (MCP-60) and `input_probe`'s
  private decoder are already fed from compressed samples, not from the layer.
- **Shared code** is one SwiftPM `.dynamic` product, `ContiguaWindowHost`
  (StreamWindow, AppWindow, StreamChrome, WindowStyle, VideoLayerView, InputMapper,
  Live Text, the menu-model builder, the shim machines). `bundle.sh` embeds and
  signs it at `Contigua.app/Contents/Frameworks/libContiguaWindowHost.dylib` with
  install name `@rpath/libContiguaWindowHost.dylib` (and no build-folder rpath).
  SwiftPM links a same-package `.dynamic` product's target statically into
  `Contigua.app`'s binary (so the host carries the same code without dynamically
  loading the `.dylib` on its own), while every shim `dlopen`s the absolute path
  `PDHostPath/Contents/Frameworks/libContiguaWindowHost.dylib` (not the install
  name) and calls one `@_cdecl` entry. PR 3 can pre-warm dyld validation with a
  background `dlopen` at host startup if needed for `first_frame_ms`.
- **The `StreamWindowHosting` seam** is the main refactor: a window talks to an
  adapter, never to `WindowManager` or `Session` directly. The in-process adapter is
  today's behaviour; the remote adapter speaks the wire below.
- **What stays in `Contigua.app`**: the Phone Mirror (Contigua's own identity, it
  never had a shim), Handoff windows (they stand for whatever was in front on the
  phone, so they are never dockable), link windows whose app is not known in time
  (A3), hidden agent windows (MCP-127: never on screen, so they need no Dock
  identity, and Show raises them where they are), and every app window when its
  shim cannot be launched (the fallback below). A host that runs App-Translocated
  (`/AppTranslocation/` in its path) hosts every window in process.

## Spike results

Measured 2026-12-08 on a MacBook Air M1 (MacBookAir10,1), 8 GB, macOS 27.3
(26C5047e), Swift 6.4, with throwaway programs outside the repository (all of them
unregistered and deleted afterwards). The spike host was a 77-line dylib opening an
`NSWindow` with an `AVSampleBufferDisplayLayer`, fed a real 1080×2340 H.264 stream
(20 KB deltas, a 250 KB IDR every 60 frames, 60 fps) over a `0600` socket in a
`0700` folder; the spike shim was a 13-line `dlopen` launcher, ad-hoc signed,
registered with `lsregister -f` and launched with `open -g -n`. Every run ended with
the renderer rendering, no error, and a 1080×2340 displayed buffer.

### Size, build and launch

| Measure | Result | Note |
|---|---|---|
| Thin `dlopen` launcher | **35,152 B** (34,784 stripped) | today's `ContiguaShim` is 231,872 B; the launcher holds no logic, so its hash stays fixed across host updates and DOCK-18 rebuilds become rare |
| Shim bundle on disk today | ~648 KB (230 KB executable + ~421 KB `.icns`) | Save all at 230 apps ≈ 146 MB; the thin launcher saves ~45 MB, the icons still dominate |
| Bundle build: write files | 1.1 ms median (0.9–1.7) | 12 builds |
| Bundle build: `codesign --force --sign -` | 19.4 ms median (16.5–30) | process start dominates: 16 ms for 35 KB, 16–20 ms for 231 KB |
| Bundle build: `lsregister -f` | 25.0 ms median (22.5–73) | the in-process `LSRegisterURL` is at most this |
| **Bundle build total** | **47.5 ms median** (40–95) | |
| Warm launch → socket connected | **80–160 ms** | existing bundle, n = 7 |
| Warm launch → window ready | **275–315 ms** (one 598) | `open -g -n`; `NSWorkspace.openApplication` from the host is a little faster |
| Fresh bundle (just built, signed, registered) → window ready | **483–510 ms** | n = 4 |
| First launch after the dylib changed (new cdhash) | 1,067–1,520 ms | the first validation of a new dylib; PR 3 can pre-warm it with a background `dlopen` at host startup so the first shim avoids the penalty |
| Socket latency, one stream (300 frames, 60 fps) | **p50 0.13–0.16 ms**, p99 1.3–3.2 ms, max 6.6 ms | against 5–10 ms of hardware decode |
| Socket latency, four streams | p50 0.125–0.13 ms, p99 6.3–8.3 ms, one 41 ms | tail most likely the spike's interpreted sender plus four in-process encoders; re-measure with the Swift writer |

Against `first_frame_ms` = 1500 ms (133 ms measured today): a warm or fresh shim
fits at 0.3–0.55 s, because the shim launches in parallel with `window.open` and
the host buffers the stream's first GOP (below). The spike's "first frame enqueued"
column (~430 ms warm, 630–660 ms fresh) included its own encoder's 100–150 ms
setup, which the real shim does not have.

### Memory (`phys_footprint`)

Resident size read 55–70 MB but is mostly shared framework pages; `phys_footprint`
is the honest number.

| Process | Footprint |
|---|---|
| Bare windowless AppKit shim (today's shim) | **10.4–10.6 MB** |
| + `NSWindow` + `AVSampleBufferDisplayLayer` + hardware decode of 1080×2340, settled | **17.7–18.3 MB** (+~7.5 MB, moved out of `Contigua.app`) |
| + SwiftUI `NSHostingView` with `.glassEffect()` chrome | 19.9–20.4 MB (+~2 MB) |
| **Four shims streaming at once** | 18.6–19.6 MB each, **~76 MB** total |

With "Show phone apps in the Dock" on, each open window already costs a ~10.5 MB
shim today; the move adds the shim's own dirty data from the real dylib, which the
spike could not measure. Estimate: 25–35 MB per real shim, **~100–140 MB for four
windows** on an 8 GB Mac. WIN-33's per-window picture budget (16 MiB at the 2560 px
cap) is unchanged and moves to the shim.

### dyld signing matrix (macOS 27.3)

| Case | Result |
|---|---|
| a) ad-hoc shim without hardened runtime + linker-signed ad-hoc dylib | loads |
| b) ad-hoc shim **with** hardened runtime + ad-hoc dylib | refused: "mapping process and mapped file (non-platform) have different Team IDs" |
| c) hardened runtime + `com.apple.security.cs.disable-library-validation` | loads |
| d) dylib with its signature removed | refused: "missing code signature" (arm64 needs one even without hardened runtime) |
| e) dylib re-signed ad-hoc | loads |

`spctl --assess` rejects a shim, which does not matter: a locally built bundle has
no quarantine attribute, so Gatekeeper never assesses it (today's shims rely on the
same fact). Consequences:

- Shims stay **without hardened runtime**, as they are today (case a), so they load
  the host's framework whatever its signature: today's "Contigua Local Signing", or
  a future Developer ID, hardened and notarized `ContiguaWindowHost.framework`.
- Shims stay **locally ad-hoc signed**: each bundle's own `Info.plist` is bound
  into its signature, so one signed launcher cannot be reused.
- An ad-hoc shim's cdhash changes on every rebuild, so **a shim never needs a TCC
  grant**: the pasteboard, Local Network and every other gated access stay in the
  host. `AF_UNIX` is not subject to Local Network privacy.

### Option B (decode in the host, share IOSurfaces): feasible, rejected

A 32-line test showed it works without a LaunchAgent or a Team ID:
`bootstrap_check_in` of an undeclared name returned success, an LS-launched ad-hoc
app looked it up and received an `IOSurfaceCreateMachPort` descriptor, and
`IOSurfaceLookupFromMachPort` returned the 1080×2340 surface. It is still rejected:

1. Checking in an undeclared bootstrap name is not a documented contract, and the
   name is visible to every process in the session, so audit-token checks would be
   needed anyway.
2. The host would run its own `VTDecompressionSession` per window, an IOSurface pool
   (≥ 3 surfaces of up to 16 MiB each at 2560 px BGRA) and cross-process reuse
   fences — all things `AVSampleBufferDisplayLayer` does today.
3. Input, resize, menus and lifecycle need a channel anyway, so the socket exists
   regardless: B is a second transport.
4. It gains nothing measurable: socket p50 0.15 ms against 5–10 ms of decode in
   either design, and the surfaces cost the same RAM in one process or the other.
5. Live Text needs the displayed buffer on the window's side.

Remote layer hosting (`CAContext`/`CALayerHost`) is private API; a global IOSurface
(`kIOSurfaceIsGlobal`) is deprecated and lets any process read frames. Both are out.
XPC needs a launchd-declared service, which a per-app ad-hoc bundle cannot have.

### SwiftUI audit

The window path is AppKit already. `StreamWindow.swift` and `StreamChrome.swift`
`import SwiftUI` without using it (vestigial imports). The one file in the path that
hosts SwiftUI is `GlassHosting.swift` (108 lines): five glass pills in an
`NSHostingView`. PR 1 replaces them with `GlassPillView`, a pure-AppKit
`NSGlassEffectView`, and drops the imports, so `ContiguaWindowHost` links no
SwiftUI and a shim pays none of its ~2 MB.

## Locked UX decisions

The owner confirmed these four on 2026-12-08; none is open.

| # | Decision | Consequence |
|---|---|---|
| **A1** | **Keep the in-process path during the rollout (PR 1–4); retire Settings → General → "Show phone apps in the Dock" in PR 5**, once shim hosting is the default. | During PR 1–4 the setting off (and the feature flag off) keeps today's in-process `StreamWindow`; from PR 5 every app window is its own Mac app, and a Dock tile is part of that. The in-process path stays only for the host-owned windows (The split) and as the launch-failure fallback. DOCK-11's setting clause is struck. |
| **A2** | **⌘W on a streamed app's last window keeps its shim running, windowless, until `applicationDidResignActive`** (or Dock ▸ Quit, or the host exiting), **then it quits.** | This is what any Mac app does after ⌘W on its last window, and it keeps WIN-88's calm desktop: quitting at once would make macOS activate some other app, possibly another shim. "No Dock icon outlives its window" becomes "outlives it only until the person moves on". A shim whose last window closes while it is *not* active (the phone closed it, an agent's window) quits at once. |
| **A3** | **A link window waits briefly (~400 ms, tuned on the emulator in PR 5) for `window.title`;** if its package resolves in time it opens straight in that app's shim, otherwise it opens in `Contigua.app` and stays there for its life. **The Phone Mirror and Handoff stay in `Contigua.app`.** | No live hand-over between processes (it would lose full screen, Space and key state). The deadline is measured, not guessed: when `window.title` arrives relative to the first frame is still unmeasured. |
| **A4** | **The first launch of an app with no cached 1296 px Dock icon builds and launches at once with the best cached icon** (Dock class → Deck class → plate), live-upgrades with `NSApp.applicationIconImage` when the 1296 px icon arrives (`icon.update`), and rebuilds the `.icns` once the shim is idle. | The window never waits for an icon; DOCK-11's "waiting for the app's real icon" is replaced. A running bundle is never re-signed. |

## WindowHostWire v1

A local Mac-to-Mac wire between `Contigua.app` and its shims. It never leaves the
machine and never reaches the phone; the phone's wire ([PROTOCOL.md](../PROTOCOL.md))
is unchanged. PR 3 moves this section into PROTOCOL.md as a "Local: window host"
chapter when it ships.

### Socket

- Path: `<profileSupportDir>/windowhost.sock` — `~/Library/Application
  Support/Contigua/windowhost.sock` for the default profile,
  `…/Contigua-<profile>/windowhost.sock` otherwise, beside `mcp.sock`.
- The folder is `0700`, the socket `0600`, `AF_UNIX` `SOCK_STREAM`. The path's
  UTF-8 bytes must fit `sun_path` (104 bytes with its NUL) or the server refuses to
  start and hosts in process — the same guard as `MCPServer.swift` and
  `FilesBridge.swift`.
- One listening socket per profile, one connection per shim; streams are
  multiplexed by stream id on that connection.

### Authentication (three layers)

1. **uid.** `getpeereid` must return the host's own `geteuid()` (as MCP-2), or the
   connection is closed before a byte is read.
2. **Executable.** `LOCAL_PEERPID` names the peer; its executable must be inside the
   canonicalized `DockApps.folder` and end in `/Contents/MacOS/ContiguaShim`.
3. **`hello`.** The first frame must be a `hello` control message carrying `v: 1`,
   `deviceId`, `pkg`, `pid` (equal to `LOCAL_PEERPID`), `token`, `automatic: Bool`
   and `agent: Bool`. The token is checked against the one stored for that bundle
   with `DockToken.matches` (sec L-8). The host answers **`welcome`** — `v: 1`,
   `hostPid`, `phoneName`, `online`, `linkPhase`, `maxWindows`, `displayId?` (the
   e2e background mode's virtual display) — or **`reject`** with `reason` one of
   `"bad_version" | "bad_token" | "unknown_bundle" | "shutting_down"`, and closes.

The token sits in a world-readable `Info.plist`, so the real boundary is the uid and
the socket's mode; the token binds a pid to one bundle. The host sends a stream's
video **only** to the shim bound to that stream's `(deviceId, pkg)`, and checks the
stream id of every frame the shim sends back against the streams it attached to
that connection — a frame naming any other stream closes the connection.

### Framing

Big-endian, on the stream socket:

```
[4 B payloadLength: UInt32][1 B kind: UInt8][payloadLength bytes]
```

`maxPayloadBytes = 16 * 1024 * 1024` (16 MiB, the WIN-33 picture cap). An unknown
`kind` or a larger `payloadLength` is a protocol error: the reader stops and the
connection closes.

| kind | Name | Direction | Payload |
|---|---|---|---|
| `0x01` | `.control(Data)` | both | one UTF-8 JSON object with a string discriminator `"t"` |
| `0x02` | `.videoConfig(stream: UInt32, picture: PictureRect, config: VideoConfig)` | host → shim | `[4 B stream][4 B x: Int32][4 B y: Int32][4 B w: Int32][4 B h: Int32][VideoConfig.payload]` |
| `0x03` | `.videoData(stream: UInt32, seq: UInt64, receivedAtUs: UInt64, frame: VideoFrameData)` | host → shim | `[4 B stream][8 B seq][8 B receivedAtUs][VideoFrameData.payload]` |
| `0x04` | `.videoChunkIncomplete(stream: UInt32)` | host → shim | `[4 B stream]` |
| `0x05` | `.inputEvent(stream: UInt32, event: WindowHostInputEvent)` | shim → host | `[4 B stream][1 B subkind][payload]` |

- `VideoConfig.payload` and `VideoFrameData.payload` are the phone wire's own
  `VIDEO_CONFIG` and `VIDEO_DATA` encodings (`Protocol.swift`), after the host's
  chunk assembler: one whole access unit per `0x03`. `PictureRect` is the crop
  (`PictureCrop.swift`).
- `seq` is the window's count of frames the Mac received (MCP's `frame.seq`);
  `receivedAtUs` is the host's continuous-clock microseconds when the access unit was
  assembled — one clock for both processes, so the shim's stale-picture and latency
  numbers mean what they mean today.
- `0x04` tells the shim a chunk was lost: its ChainGuard drops deltas until the next
  keyframe, as in process.
- `0x05` subkinds, each payload the phone wire's own encoding: `1` touch
  (`TouchEvent.payload`), `2` key (`KeyEvent.payload`), `3` scroll
  (`ScrollEvent.payload`), `4` hover (`HoverEvent.payload`), `5` nav (`UInt8`: Back,
  Home, Recents), `6` text (UTF-8 bytes). The host re-stamps the stream and sends it
  on the session exactly as the in-process `InputMapper` does, so WIN-15's chord
  rules and the frozen-mode "zero input" rule (docs/NFR.md) are evaluated in the shim
  before a frame is ever written.

### Control messages (`kind = 0x01`)

Every message has `"t"`; `stream` is the phone's stream id. Fields beyond those
listed are ignored, so a later version may add them.

**Shim → host**

| `t` | Fields | Meaning |
|---|---|---|
| `hello` | `v`, `deviceId`, `pkg`, `pid`, `token`, `automatic`, `agent` | first frame (layer 3 above); `automatic` = launched by the host for a window it is opening, `agent` = launched for an MCP window (launch without activating, MCP-125) |
| `window.openedAck` | `stream` | the window for an `attach` exists and is ready for video |
| `window.closed` | `stream`, `cause` (`"person"` \| `"quit"`) | the person closed it (⌘W, the light, the cover's Close); the host sends the phone `window.close` (WIN-12) |
| `window.focused` / `window.resigned` | `stream` | the window became / stopped being key, so the host's "key stream window" (MCP, ClipboardSync, Phone menu state) follows |
| `window.occluded` | `stream`, `occluded` | AppKit occlusion changed; the host pauses or resumes the stream |
| `window.resize` | `stream`, `w`, `h`, `density` | the shim's `ResizeCoalescer` asks once; the host sends the phone's `window.resize` |
| `window.keyframe` | `stream` | ChainGuard or a fresh layer needs an IDR |
| `window.pause` / `window.resume` | `stream` | minimised, hidden or back |
| `window.openAdditional` | `stream` | New <App> Window (⌘N, the "+"); the host checks WIN-25/WIN-27 and the cap, then `window.open` with `newInstance` |
| `window.continueOnPhone` | `stream` | ⇧⌘↩ (WIN-83); the host sends `task.release` |
| `window.pageFront` | `stream` | Open Page on Mac (WIN-84, ⌥⌘O or the capsule) |
| `window.pasteIntent` | `stream` | ⌘V: the host reads its pasteboard and sends text, or consumes a file copy (SHARE-2) |
| `window.dropFiles` | `stream`, `urls`, `x`, `y` | files dropped on the window; the host's `FileDrop` sends them |
| `window.dropDrag` | `stream`, `phase` (`enter`/`update`/`exit`), `x`, `y` | a drag over the window, for the drop target |
| `window.frameDiscarded` | `stream`, `count` | ChainGuard/discard counters, numbers only |
| `window.chromeState` | `stream`, `style`, `density`, `onTop`, `liveText`, `fullScreen`, `hideDelay` | the window's own choices; the host stores them in the profile's defaults (`chrome.style.<pkg>`, `chrome.onTop.<pkg>`, …), because the shim's own defaults domain is not the profile's |
| `menu.pick` | `item`, `stream?` | a forwarded menu item (The shim's menu bar) |
| `app.reopen` | — | a Dock click or manual launch with no window: open or raise the app (WIN-2's one function) |
| `app.quit` | — | Dock ▸ Quit or ⌘Q: the host closes every stream of this shim |
| `pong` | `n` | answer to `ping` |

**Host → shim**

| `t` | Fields | Meaning |
|---|---|---|
| `welcome` / `reject` | as in Authentication | |
| `window.attach` | `stream`, `kind` (`app`/`link`), `title`, `label`, `style`, `density`, `onTop`, `frame?`, `key`, `agent`, `displayId?` | make a window; followed by `0x02` and the buffered GOP. `key: false` for MCP-125's raise-without-key; `agent: true` for WIN-90 |
| `window.detach` | `stream`, `reason` | the stream ended phone-side (closed, app exited, phone gone); the shim closes that window without asking the phone again |
| `window.raise` | `stream`, `key` | WIN-2's raise: order front, then activate (or, with `key: false`, `orderFrontRegardless()` only) |
| `window.close` | `stream` | close it as the person would (MCP `close_window`, Close All from the host) |
| `window.retitle` | `stream`, `title`, `label` | WIN-3/WIN-28 titles from `window.title` |
| `window.still` | `stream`, `still` | the phone says the window is still, so silence is not a stall |
| `window.resizeAck` | `stream`, `w`, `h` | the size the phone applied |
| `window.pageFrontReply` | `stream`, `ok`, `reason?` | answer to `window.pageFront` |
| `window.continueOnPhoneRefused` | `stream`, `reason` | WIN-83's refusal sentence |
| `window.agentHold` | `stream`, `held`, `kept` | WIN-90's marker; MCP-126 hand-over |
| `window.dropPill` | `stream`, `phase`, `done`, `total` | the drop pill's progress, counts only |
| `window.dropFailure` | `stream`, `code` | |
| `window.clipImageDone` | `stream` | a clipboard image finished sending |
| `window.setContentSize` | `stream`, `w`, `h` | the host resizes the window (MCP shapes, MCP-100/MCP-121) |
| `session.state` | `linkPhase`, `phoneName`, `maxWindows`, `online`, `capabilities`, `frontApp`, `recentPages` | everything the shim's menus and covers read from the session |
| `settings.sync` | `defaultDensity`, `pkgDensity`, `showTouches`, `revealDelay`, `hover`, `secondaryClick`, `streamStrategy` | the profile's settings the window reads |
| `menu.state` | the menu snapshot's host-owned values | enablement and titles of forwarded items |
| `icon.update` | `png` (base64, 1024 px) | A4's live icon |
| `debug.verb` | `verb`, `args` | e2e `--debug-control` builds only; refused otherwise |
| `ping` | `n` | every `pingInterval` |
| `host.shutdown` | — | the host is quitting: close every window and exit |

## Host GOP buffer and bounded writer

**`WindowHostGopBuffer`** (one per stream while its window is opening; `maxBytes =
4 * 1024 * 1024`). It holds the latest `(VideoConfig, PictureRect)` and the frames
from the latest `isKeyframe` on. A new IDR replaces the previous GOP. A delta before
the first IDR, or after a `chunkIncomplete` or a truncation, is ignored. Past
`maxBytes` it clears its frames (keeping the latest config) and sets
`needsKeyframe = true`, so the host asks the phone for an IDR when the shim
attaches. This is what lets `window.open` and the shim launch run in parallel: the
phone's first frames wait in the host, and the shim starts from a decodable point.

**`WindowHostWriteQueue`** (one per shim; `maxVideoBytes = 8 * 1024 * 1024`,
`maxControlFrames = 1024`). The session's reader never blocks on a shim:

- **Control lane** never drops a message. More than 1024 queued control frames
  returns `.fatalOverflow`: the shim is not reading, and the host closes the
  connection (the shim's EOF rule then quits it).
- **Video lane.** On overflow it drops the queued video frames of that stream (the
  latest `videoConfig` stays), sets `awaitingKeyframe[stream] = true`, emits
  `.requestKeyframe(stream)`, and drops that stream's deltas until the next
  `isKeyframe`. This is ChainGuard's invariant across the process boundary: a delta
  is never dropped while the chain it belongs to is kept.

Both are pure value types in `ContiguaCore` (PR 2), tested without a socket.

## State machines

Both are pure `(state, event) -> (state, actions)` in `ContiguaCore` with every
transition tested (PR 2). Time arrives as events (`now` on ticks), never read inside.

### Host: `WindowHostServerMachine` (one per `(deviceId, pkg)` shim)

Constants: `launchTimeout = 15` s, `pingInterval = 1` s, `hangPauseAfter = 5` s.

States: `.idle`, `.launching(since:, pendingStreams:)`,
`.awaitingHello(pid:, since:, pendingStreams:)`,
`.connected(pid:, streams:, lastPongAt:, pausedForHang:)`, `.draining(pid:, since:)`,
`.gone`.

| State | Event | Next state | Actions |
|---|---|---|---|
| `.idle` | `.openStream(s)` | `.launching(now, [s])` | `bufferStream(s)`, `ensureShim` (launch, or build with the best icon then launch) |
| `.launching` | `.openStream(s)` | pending + `s` | `bufferStream(s)` |
| `.launching` | `.launched(pid)` | `.awaitingHello(pid, now, pending)` | — |
| `.launching` / `.awaitingHello` | `.pingTick(now)`, `now − since ≥ launchTimeout` | `.idle` | `hostInProcess(pending)` (the window opens in `Contigua.app`; it never fails because its shim did) |
| `.awaitingHello` | `.hello` valid (pid, token, `v`) | `.connected(pid, pending, now, false)` | `sendWelcome`, `attach(s)` + buffered GOP for each pending `s`, `requestKeyframe(s)` where a buffer has `needsKeyframe` |
| `.awaitingHello` | `.hello` invalid | unchanged | `reject(reason)`, `closeConnection` |
| `.idle` | `.hello` valid (a shim the person launched, or a late one) | `.connected(pid, [], now, false)` | `sendWelcome` |
| `.connected` | `.openStream(s)` | streams + `s` | `attach(s)` |
| `.connected` | `.detachStream(s)` | streams − `s` | `sendDetach(s)` |
| `.connected` | `.shimWindowClosed(s)` | streams − `s` | `closeStream(s)` (the phone's `window.close`) |
| `.connected` | `.pingTick(now)` | if `now − lastPongAt ≥ hangPauseAfter` and not paused: `pausedForHang = true` | `sendPing`; on the flip, `pauseStreams(streams)` and one log line (pid, state) |
| `.connected` | `.pong(now)` | `lastPongAt = now`, `pausedForHang = false` | `resumeStreams(streams)` if it was paused |
| `.launching` / `.awaitingHello` / `.connected` | `.shimExited` | `.gone` | `closeStreams(streams ∪ pending)` (quit ↔ close) |
| `.connected` | `.hostShutdown` | `.draining(pid, now)` | `sendHostShutdown` |
| `.idle` / `.launching` / `.awaitingHello` | `.hostShutdown` | `.gone` | `stopLaunch` where one is in flight |
| `.draining` | `.shimExited`, or `.pingTick` past `launchTimeout` | `.gone` | — |
| `.gone` | any | `.gone` | — (the host drops the machine; a later open starts a new one at `.idle`) |

Every pair not listed leaves the state unchanged with no action; the test table lists
them all.

### Shim: `WindowHostShimMachine`

Constants: `launchHostAfter = 2` s, `noAnswerQuitAfter = 30` s (today's DOCK-17
timings).

States: `.starting`, `.connecting(automatic:, since:, hostSeen:)`,
`.awaitingWelcome(since:, hostSeen:)`, `.active(streams:, isAppActive:)`,
`.draining(isAppActive:)`, `.exiting`.

| State | Event | Next state | Actions |
|---|---|---|---|
| `.starting` | `.launched(automatic, hostRunning)` | `.connecting(automatic, now, hostRunning)` | `connect` |
| `.connecting` | `.socketConnected` | `.awaitingWelcome(since, true)` | `sendHello` |
| `.connecting` | `.tick(now)`, not `hostSeen`, `now − since ≥ launchHostAfter` | unchanged | `launchHost` (once, from `PDHostPath`, `--profile`) |
| `.connecting` / `.awaitingWelcome` | `.tick(now)`, `now − since ≥ noAnswerQuitAfter` | `.exiting` | `exit(0)` |
| `.connecting` | `.tick(now)` otherwise | unchanged | `retryConnect` |
| `.awaitingWelcome` | `.welcome` | `.active([], isAppActive)` | `sendReopen` unless `automatic` |
| `.awaitingWelcome` | `.reject` | `.exiting` | `exit(0)` (a `bad_version` bundle is rebuilt by the next refresh, DOCK-18) |
| `.active` | `.attach(s)` | streams + `s` | `openWindow(s)`, `sendOpenedAck(s)` |
| `.active` | `.windowClosed(s)` (person) or `.detach(s)` (host) | streams − `s`; if empty: `isAppActive` ? `.draining(true)` : `.exiting` | `sendClosed(s)` for the person's close; `exit(0)` when it went to `.exiting` |
| `.active` | `.appBecameActive` / `.appResignedActive` | `isAppActive` follows | — |
| `.active` | `.quitRequested` | `.exiting` | `sendQuit`, `closeAllWindows`, `exit(0)` |
| `.draining` | `.appResignedActive` | `.exiting` | `exit(0)` |
| `.draining` | `.quitRequested` | `.exiting` | `sendQuit`, `exit(0)` |
| `.draining` | `.reopen` (Dock click, no window) | unchanged | `sendReopen` |
| `.draining` | `.attach(s)` | `.active([s], true)` | `openWindow(s)`, `sendOpenedAck(s)` |
| `.connecting` (`hostSeen`), `.awaitingWelcome`, `.active`, `.draining` | `.socketEOF` or `.hostExited` | `.exiting` | `closeAllWindows`, `exit(0)` (DOCK-19) |
| `.connecting` (not `hostSeen`) | `.socketEOF` or `.hostExited` | unchanged | — (keeps the 30 s self-quit) |
| `.exiting` | any | `.exiting` | — |

**The calm-desktop rule (WIN-88, A2).** When the last stream closes while
`isAppActive == true` the shim goes to `.draining(isAppActive: true)` and does not
exit; it exits on `.appResignedActive`, `.quitRequested`, `.socketEOF` or
`.hostExited`. When the last stream closes while `isAppActive == false` it goes
straight to `.exiting` with `[.exit(0)]`. A re-attach, or a Dock click's `.reopen`
answered by an attach, takes `.draining` back to `.active`.

**DOCK-19.** `.socketEOF` or `.hostExited` while the host has been seen (or while
connected, active or draining) goes to `.exiting` with `[.closeAllWindows, .exit(0)]`.
Socket EOF is the fast signal; today's `didTerminateApplication` match on
`PDHostPath` and the process source on the host pid stay as backups.

## The shim's menu bar

Built in pure AppKit (`NSApp.mainMenu`) inside the shim from the same pure,
Equatable menu-model builder the host uses (MENU-17), compiled into
`ContiguaWindowHost`. The shim supplies the window-local facts (style, density, Keep
on Top, Live Text, Show Touches, Hide Controls, full screen, its window count); the
host supplies the session's (`session.state`, `menu.state`). The same cadence holds:
rebuilt at most every 250 ms, never while a menu is tracking, the latest value
applied when tracking ends.

- **App menu "<App> (Phone)"**: About, Settings… (forwarded), Services, Hide <App>
  (Phone), Hide Others, Show All, Quit <App> (Phone) ⌘Q — which closes every window
  of this app (today's quit ↔ close).
- **Local items** (the window lives here): Close ⌘W and Close All ⌥⌘W (this app's
  windows), Minimise ⌘M, Zoom, the system's window group and full screen, ⌘` (native
  per-app cycling, replacing WIN-29's own Next Window for app windows), the window
  list (this app's windows only), Keep on Top ⌥⌘T, the style group ⌥⌘F, Hide
  Controls, Show Touches, Live Text ⇧⌘T, Density ⌘+/⌘−/⌘0 (one `window.resize`
  through the host), Navigate's Back ⌘[ / Home / Recents (input frames), and Edit's
  standard items. `VideoLayerView+TextInput` (`NSTextInputClient`) runs in the shim,
  so IME and dictation are native; ⌘V sends `window.pasteIntent`.
- **Forwarded items** post `menu.pick`; the host runs the same action function its
  own bar runs. Items that bring a host window forward call
  `NSApp.yieldActivation(to:)` the host first, as DOCK-10 does today: Find Apps ⌘K,
  Phone Mirror ⌘P, Add Phone… ⇧⌘N, Settings… ⌘,, Install APK…, Help ▸ Export
  Diagnostics…. Items that show nothing on the Mac post without yielding: New <App>
  Window ⌘N (`window.openAdditional`; the new window attaches to this same shim),
  Open <App> on Mac ⇧⌘C, Continue on Phone ⇧⌘↩, Open Page on Mac ⌥⌘O, Recent
  Pages, Paste from Phone ⌥⌘V, Do Not Disturb, Ring Phone.
- **Not in a shim's bar**: Icon Size (the Deck's) and Turn Off Phone Screen (the
  Phone Mirror's only; it is never enabled in an app window).
- **TCC and the pasteboard stay in `Contigua.app`**: Paste, Paste from Phone,
  ClipboardSync, Live Text's copy (the shim writes its own pasteboard only for a
  person's explicit Copy, which needs no grant), Local Network and Files.

The Dock tile's secondary-click menu (WIN-26) is the shim's own
`applicationDockMenu`, built from the same `AppWindowMenu` rows; the
`app.contigua.dock.menu`/`pick` distributed notifications retire for hosted shims.

## Crash, hang and teardown

| Event | What happens |
|---|---|
| Host quits or crashes | Every shim sees socket EOF and quits at once with its windows (DOCK-19); backups as today. A host relaunch starts its own shims again. |
| Shim quits or crashes | The host sees EOF (and `didTerminateApplication` for the pid): `.shimExited` → the phone's `window.close` for each of its streams. The Deck, the session and every other app's windows are untouched. |
| Shim hangs | `ping` every 1 s; after 5 s with no `pong` the host pauses that shim's streams (phone power) and logs only the pid and the state. macOS shows "not responding" for that one app; killing it stays the person's choice. A `pong` resumes. |
| Shim not reading | The control lane's 1024-frame bound closes the connection; the video lane drops to the next IDR. The session's reader never blocks. |
| Launch fails or no `hello` within 15 s | The window opens in `Contigua.app` (`hostInProcess`); one log line with the pid and the state. |
| Occlusion, stale picture | `FrameWatchdog` (`stale_picture_ms`) moves into the shim, because occlusion and AppKit's throttling are per process; the shim reports `window.occluded`, the host pauses and resumes, and MEDIA-8's "unpaused window" reads that state. |
| ⌘W on an app's last window | A2: the shim stays active and windowless, then quits when it resigns active. Closing one of several windows is native: AppKit promotes that app's next window. |
| `CloseFocusHold` | Narrowed to the host-owned windows (Deck, Settings, panel, Phone Mirror, Handoff, link windows that stayed in the host); a shim never needs it. `DockWindowFollow` ("the identity follows the window that is left") retires: the shim owns its windows. |

## Privacy and security

- Frames are screen content: they travel only over the `0600` socket and are never
  logged. Log lines carry pids, stream ids, byte and frame counts, states, durations
  and error codes — never titles, labels, packages, paths, URLs or pixels (R-PRIV-1).
  `hello`'s `pkg`, `welcome`'s `phoneName` and `window.dropFiles`' URLs stay on the
  socket.
- The phone stays locked: nothing here sends the phone anything the in-process
  window did not.
- No new network surface: `AF_UNIX` only, no TCP, nothing leaves the Mac.
- A shim needs no entitlement and no TCC grant; a rebuilt shim loses nothing.
- `debug.verb` is honoured only by `--debug-control` builds.

## Planned spec amendments

Live rows change in the PR that ships the behaviour and its test
([specs/README.md](../specs/README.md)); this table is the plan, not the change.

| Row | Today | Planned | PR |
|---|---|---|---|
| DOCK-1 | the shim bundle carries a copy of `ContiguaShim` | the 35 KB launcher that `dlopen`s `PDHostPath/Contents/Frameworks/libContiguaWindowHost.dylib`; never hardened runtime | 3 |
| DOCK-10 | open/raise through `app.contigua.dock.open` and a yield to the host | a Dock click or ⌘-Tab on a hosted shim is a native activation of its own windows; `app.reopen` only with no window; the yield stays only for forwarded host actions | 3–4 |
| DOCK-11 | wait for the real icon; the setting gates the identity | A4: build at once with the best cached icon, `icon.update` live, `.icns` rebuilt when idle; the setting clause struck (A1) | 4–5 |
| DOCK-17 | `ready`/`opened` distributed notifications | `hello`/`welcome` on the socket; the 2 s host launch and 30 s self-quit stay | 3 |
| DOCK-18 | executable hash | the launcher's hash (rarely changes); a framework mismatch is `reject bad_version` → rebuild | 3 |
| DOCK-19 | process source + workspace notice | socket EOF first; the same backups | 3 |
| WIN-2 | one function raises an in-process window | the same function sends `window.raise` to the window's shim; MCP-125's `key: false` | 3 |
| WIN-26 | Dock menu rows over distributed notifications | the shim's own `applicationDockMenu` | 4 |
| WIN-29 | our Window list and Next Window ⌘` | native per-process list and ⌘` for app windows; ours for host-owned windows | 4 |
| WIN-33 | pictures held in `Contigua.app` | held in the shim; `WindowMemoryTests` gains a shim-side variant | 4 |
| WIN-88 | `CloseFocusHold` for every window | native in a shim plus A2's windowless-until-resign-active; the hold only for host-owned windows | 4–5 |
| WIN-90 | marker in the in-process bar | carried by `window.attach{agent}` and `window.agentHold` | 4 |
| MENU-1, MENU-7, MENU-12, MENU-13 | one bar named Contigua | a section for a shim's bar: app menu "<App> (Phone)", local vs forwarded items, no Icon Size | 4 |
| MENU-17 | one model, 250 ms | the same model built in the shim from `session.state` + local facts | 4 |
| MCP-124, MCP-125 | agent windows in process | a visible agent window in its app's shim (`agent: true`, launched without activating); closed on the connection's end the same way | 4 |
| MCP-127 | hidden agent windows | stay in `Contigua.app` (no Dock identity while hidden) | 4 |
| DECK-10, DECK-18 | the Deck raised, but the Dock still lifts every stream window | Contigua's Dock icon and ⌘-Tab own only host windows: no streamed app window moves | 5 |
| MEDIA-8 | "unpaused" from in-process state | includes the shim's `window.pause`/`occluded` and the hang pause | 3 |
| NFR (new) | — | `shim_window_ready_ms` and `shim_footprint_mb`, each about 3× the measured p95 of the PR 3 run | 3 |

## Rollout

Each PR goes through a branch and a review; the risky ones carry emulator proof.

| PR | Scope | Gate |
|---|---|---|
| **0** | This design page; [dock.md](dock.md)'s banner points here; [MAP.md](../MAP.md) and [ARCHITECTURE.md](../ARCHITECTURE.md) link it. | `check-docs`, `check-rules`, `check-ratchets`; review |
| **1A** | Pure-AppKit `GlassPillView` (`NSGlassEffectView`) in place of `GlassHosting.swift`'s SwiftUI; drop SwiftUI from the stream-window path; introduce the `StreamWindowHosting` / `StreamSessionSink` seam with `InProcessWindowHost` only. **No behaviour change.** | K2 (`StreamWindowHostingTests` + full suite), `App bundle`, `strict-concurrency`, Tier-0 checks |
| **1B** | Extract `ContiguaWindowHost` as a `.dynamic` product (moving `PhoneInfo` to `ContiguaCore`, decoupling `LaunchOptions` and `StreamMenuState`/`MenuMarks`, marking `StreamWindowController` subclass points `open`), embedded and signed by `bundle.sh` as `libContiguaWindowHost.dylib` (statically linked into the host target by SwiftPM, ready for shims to `dlopen`). **No behaviour change.** | every K1/K2 tier, `nfr.sh`, bundle signature and `otool -L` checks |
| **2** | Pure `ContiguaCore`: the wire codec (frames `0x01`–`0x05`, control messages), `WindowHostGopBuffer`, `WindowHostWriteQueue`, `WindowHostServerMachine`, `WindowHostShimMachine`. | K2: every transition, the codec's round trips and refusals (unknown kind, oversize), the buffer and queue rules |
| **3** | The remote adapter behind a flag, off by default, app windows only: socket and auth, video, input, resize, close, `hello`/`attach`, the GOP buffer, the writer, DOCK-19, the thin launcher. | e2e `nfr` (`first_frame_ms`, stale picture, input latency) and `dock` `[DOCK-19]` in both modes; emulator proof |
| **4** | Parity: the shim's menu bar, Live Text, FileDrop and paste intent, styles, density, Keep on Top, full screen, multi-window and ⌘`, WIN-88 per process, agent windows, MCP over the host's tap, the background-mode display, A4's live icon. | e2e `multiwin`, `menus`, `dock`, `zoom`, `density`, `mcp` in both modes; shim-side `WindowMemoryTests` |
| **5** | Default on; A3's link deadline measured and set; A1's setting retired; the dead in-process app-window path removed (host-owned windows and the fallback stay); `CloseFocusHold` narrowed, `DockWindowFollow` removed; docs rewritten. | the full gate, the emulator and the real phone |

## Not measured yet

Re-measured in PR 3 with the real code, before any budget is written down:

- a truly cold boot (purging the page cache needs root);
- the real dylib's size and dirty memory per shim;
- the Swift writer's tail latency with four streams;
- when `window.title` arrives relative to the first frame (A3's deadline);
- the host signed with Developer ID and hardened runtime, loading into an ad-hoc shim.
