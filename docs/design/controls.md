# Control Center controls (ROADMAP v0.2 #4)

> **Status: archived (historical design)** — the Control Center extension is unshipped (ROADMAP v0.2 #4); the phone-control behaviour it maps is specified in [docs/specs/controls.md](../specs/controls.md), [docs/PROTOCOL.md](../PROTOCOL.md), and the code (see [docs/MAP.md](../MAP.md)).

macOS 26 Control Center and the menu bar can carry four Contigua controls:
**Phone Do Not Disturb** (toggle), **Ring Phone**, **Phone Ringer**
(normal / vibrate / silent), and **Open Contigua**. A hotspot control is
not among them; Personal Hotspot is in the panel and the Phone menu (below).

## Shape

```
app (owns the session)
  ├─ controls.json      snapshot, atomic write, 0600
  ├─ controls.sock      UNIX socket, peer uid checked (MCPSocketServer)
  └─ ControlCenter.shared.reloadControls(ofKind:)
Controls.appex (widget extension, sandboxed, App Group group.app.contigua.mac.controls)
  ├─ ControlValueProvider reads controls.json
  └─ AppIntent.perform() sends one JSON line to controls.sock
```

The extension never owns a session and never dials the phone. It is opt-in in
`bundle.sh` (`--with-controls`), exactly like the File Provider experiment:
host e2e bundles carry no extension, and no bundle that carries one is launched,
opened, registered or copied on this Mac. It is verified only in the `pd-e2e` VM.

### Snapshot (`controls.json`)

```json
{"version":1,"connected":true,"phone":"Pixel","dnd":"priority",
 "ringer":"normal","ringing":false,"updated":1760000000}
```

- `dnd`: the `state.dnd` wire name, absent when the phone does not report it.
- `ringer`: the `state.ringer` wire name, absent when the phone cannot set it.
- Written when a value changes (a one-second comparison in the app that
  ignores `updated`, CTRL-17), by atomic rename over the old file, in a 0700
  folder, file 0600. `updated` is the time of the last real change.
- `ControlCenter.shared.reloadControls(ofKind:)` is called after a change, off
  the main actor: the XPC round trip can block for seconds and must not delay a
  control's reply.

The DND toggle is off and labelled "No phone" when the snapshot says
disconnected or has no `dnd`; the Ringer control is labelled unavailable when
there is no `ringer`.

### Requests (`controls.sock`, newline-delimited JSON)

| request | meaning |
|---|---|
| `{"t":"dnd","on":true\|false}` | the toggle; on sends `priority`, off sends `off` |
| `{"t":"ring"}` | `phone.ring`, 30 s |
| `{"t":"ring.stop"}` | `phone.ring.stop` |
| `{"t":"ringer","mode":"normal"\|"vibrate"\|"silent"}` | `phone.ringer` |
| `{"t":"open"}` | bring Contigua forward |

Answer: `{"ok":true}` or `{"ok":false,"error":"<code>","message":"<sentence>"}`.
Stable codes: `not_connected`, `no_dnd`, `no_ringer`, `dnd_on`, `bad_request`.
Malformed lines, unknown kinds, wrong types and lines over 4 KiB are
`bad_request`; nothing is sent to the phone.

Every request runs the same `IntentsBridge` / controller code as the menu bar,
the App Intents and the debug hooks. A DND a control turns on therefore counts
as set by the Mac for the phone's restore rule (docs/design/focus.md), and a
control's `off` never turns off a DND the person set.

### Panel volume slider (P3)

The shared phone panel's volume `Slider` is a small state machine, not a binding
onto the phone's last echo. `PhoneVolumeControl` has three states:

- **Idle:** the thumb and `%` show the phone's `state.volume`; a hardware-key
  change on the phone moves them.
- **Dragging:** the thumb and `%` follow the pointer every frame; phone values
  are ignored, including an echo that arrives mid-drag. `phone.volume` is sent
  at most ten times a second, and the release value is always sent.
- **Settling:** the sent value stays visible until the phone echoes it, or one
  second passes. A matching echo returns to Idle; after the timeout a different
  phone value wins and is shown.

K2 pins every transition (including a mid-drag echo) and the e2e `controls`
check drags the real slider in ten steps, reading the local display after each
and counting the sends.

## The perform route (not proven)

**Unverified.** The extension's intents are hosted by the widget extension and
talk to the app over the App Group socket above. The spike never got a control
into the gallery, so which process runs `perform()` is unknown. The alternatives
the design allows, in order:

1. the intent type compiled into both the app and the extension, so the system
   runs `perform()` in the app process;
2. the extension runs `perform()` and talks to the app over the group socket
   (what this implementation assumes);
3. the intent opens the app (`openAppWhenRun`; last resort, it steals focus).

The extension logs the pid and executable in `perform()` (`controls-ext.log` in
the group container) and sends every action over the socket. A run that proves
the route decides whether this stays; if the system never runs extension-hosted
actions, the intents move into the app (`openAppWhenRun` is already set on Open
Contigua) and the other three controls fall back to opening the app.

## Phone side: ringer (spike 0b)

Findings from the Android 16 / API 36 emulator at shell UID:

- **Write:** `cmd audio set-ringer-mode NORMAL|VIBRATE|SILENT` works and changes
  the AudioService mode; a bad value exits non-zero with
  `Error: invalid value of ringerMode`.
- **Read:** `Settings.Global.mode_ringer` tracks the write exactly
  (`silent` 0, `vibrate` 1, `normal` 2). `cmd audio get-ringer-mode` exists
  (`exit 0`) but prints nothing on this build, so it is not the read path.
  `settings put global mode_ringer` changes the setting but not the
  AudioService mode, so it is not the write path either.
- **DND interaction:** with `zen_mode` `priority`, a ringer write left DND on
  (the effective ringer stayed `SILENT`); with `alarms`, a ringer write ended
  that DND (`zen_mode` 3 → 0). Because a ringer change can therefore clear a
  DND, `phone.ringer` is refused while the phone's DND is on: the Mac answers
  `dnd_on` before sending, and the phone's `RingerControl` refuses the write as
  a second gate. This keeps the "only the ringer changes" rule true.
- Nothing else is touched: no stream volume, no lock setting, no other setting.

`state.ringer` rides the existing tracker (sent on change, like `dnd`). An old
phone sends no `ringer`, and `phone.ringer` is an unknown message to it.

## Hotspot

The `cmd` routes are closed. On the API 36 emulator at shell UID 2000:

- `cmd wifi start-softap` → `SecurityException: Uid 2000 does not have access to
  start-softap wifi command`.
- `cmd tethering` → `No shell command implementation`.
- `cmd connectivity` only has `airplane-mode`, network preference and similar;
  no tethering toggle.
- `cmd wifi help` lists `get-softap-supported-features` (read-only) and the
  normal scan/connect commands; there is no start/stop of the person's existing
  hotspot without an SSID/passphrase, which would replace its configuration.

`TetheringManager` is open (2026-12-25, same emulator). `com.android.shell` holds
`TETHER_PRIVILEGED`, `NETWORK_SETTINGS` and `OVERRIDE_WIFI_CONFIG`, so it can:

- start the person's saved hotspot: a `TETHERING_WIFI` request with no
  configuration came up in 3.4 s, and the configuration was equal before and after;
- stop it, and hear every change through `TetheringEventCallback`;
- read the saved name and password (`WifiManager.getSoftApConfiguration`).

The manager must be built with a context that names itself `com.android.shell`. The
one from `getSystemService` says `android`, and the start fails with error 14.

The emulator's own Wi-Fi went off while its hotspot was on. A phone that does the
same drops the Mac's session, which is why the network is sent before the start and
the phone turns off a hotspot no Mac comes back to. On the Mac, a CoreWLAN scan for
one known name finds it without Location access, but macOS takes the name out of the
result, and the join then fails with -3900 after the Mac has already left its own Wi-Fi
(2026-12-26, macOS 27.3, a real phone). The app
therefore asks for Location access (CTRL-31). Just after launch the status still reads "not
asked" for an app that has it, so the app waits for the answer.

Android shares the connection the phone is on, so sharing mobile data means its
Wi-Fi goes off (`cmd wifi set-wifi-enabled`), and sharing Wi-Fi takes a radio that can
be a client and an access point at once (`isStaApConcurrencySupported`; the emulator's
cannot). The shipped `HotspotControl` and `AndroidHotspot`, run at shell UID on the
emulator, did this for mobile data:

- on in 4.7 s with the Wi-Fi off, and off in 1.9 s with it back on;
- off and on again at once: the second start waited for the radio, and came up. Sent
  straight away, the platform fails it with error 5;
- a second service, started as if the first had crashed, stopped the hotspot and put the
  Wi-Fi back from the mark in `/data/local/tmp/contigua-hotspot`.

After a reboot that mark is only read once Shizuku and the service run again, so a phone
that restarts while sharing mobile data keeps its Wi-Fi off until then. The SIM is read
from `gsm.sim.state`: `TelephonyManager` throws in a bare shell process.

Specified in docs/specs/controls.md CTRL-18 to CTRL-34. Run on a real phone (Galaxy S26 Ultra, Android 16, 2026-12-26) at shell UID over USB:

- sharing Wi-Fi came up in 0.4 s with the phone still on its Wi-Fi; changing to mobile
  data and stopping both worked, and the saved configuration was unchanged;
- sharing mobile data came up in 0.6 s and the Wi-Fi came back after it stopped;
- the internet check took 3 ms with mobile data up, 0.6 s just after it was switched on,
  8.6 s just after airplane mode, and 10 s to say no;
- with no signal, the phone's overall data state still said "in service", because Wi-Fi
  calling registers too. The phone therefore reads the cell radio's own registration.

A Mac on macOS 27.3 with Location access joined it with the shipped `WiFiHotspotJoiner`:
on the network 3.9 s after it was told to, with internet 1.3 s later, and back on its own
Wi-Fi by itself about 6 s after the hotspot stopped. macOS remembers the network.

The two whole apps ran it together on 2026-12-28 (the same phone and Mac): from the pick to
the phone being back, 11 s sharing Wi-Fi and 9 s sharing mobile data; after Turn Off, the Mac
had its internet back in 14 s. After mobile data the phone's Wi-Fi was on again at once, but with
its screen off the phone took 69 s to look for its network, so it now asks for a scan every 2 s
until it is on one.

## Experiment results (2026-10-20)

Five VM sessions were used for spike 0a (the brief allowed one; the overrun is
recorded here rather than hidden). The bundle was the `e2e` variant built with
`--with-controls`, ad-hoc signed, sandboxed extension with the App Group.

**What worked.**

- The App Group container exists and the app writes `controls.json` into it:
  `{"connected":true,"phone":"FakePhone","dnd":"off","ringer":"normal",…}` while
  fakephone was connected.
- The appex registers. `pluginkit -m -i app.contigua.mac.controls-e2e` lists it
  after `lsregister -f Contigua.app` and
  `pluginkit -a …/Contents/PlugIns/Controls.appex`, both from `~/pd-e2e` and from
  `/Applications`. In the `pluginkit -m -p com.apple.widgetkit-extension` list it
  appeared only after the app was copied to `/Applications` and opened once.
- System Settings › Control Center › Menu Bar has an **Add Controls…** button
  that opens the control gallery (`gallery.png` in
  `macos/build/vm-e2e/controls-spike5/work/`). The gallery lists system
  categories (Clock, Connectivity, Focus, …) and the app's own menu bar item is
  listed separately on the Menu Bar pane.

**What did not work.**

- Contigua had no category or item in the gallery, and ControlCenter never
  launched `Controls.appex` (only the system control extensions were running).
  No `controls-ext.log` appeared, so no `perform()` ran and the route is
  unproven.
- No per-app enable switch was seen in the gallery. Whether Login Items &
  Extensions › Extensions has a Widgets/Controls row (the File Provider
  experiment needed a switch there) was **not checked**: the session budget ran
  out first.
- The gallery run used an extension **without** App Intents metadata. After the
  spike, `bundle.sh --with-controls` was changed to run
  `appintentsmetadataprocessor` for the extension too; the built bundle now has
  `Controls.appex/Contents/Resources/Metadata.appintents` listing the four
  actions. The gallery was not re-checked with it.

**Step 5 session (the last one allowed).** With the metadata-bearing extension
in `/Applications`, the app opened through LaunchServices, `pluginkit -p
com.apple.widgetkit-extension` listing the appex, `pluginkit -e use`, and both
ControlCenter and pkd restarted:

- The gallery's search for "Pocket" is empty, and Control Center shows none of
  the four controls.
- System Settings › General › Login Items & Extensions › **Extensions** lists
  only Books; there is no Contigua row at all, so there is no switch to turn
  on (not even the app's Share extension appears for this e2e copy).
- No `controls-ext.log` was created; the extension was never launched.

**Consequence.** The extension and the socket route stay **unverified in the
VM**, and the control catalogue does not accept this ad-hoc, e2e-variant
extension in the guest. What is left for a person to check on a machine where
the app is installed normally: build with `--with-controls`, open Control
Center › Edit Controls; if Contigua is absent there and in Login Items &
Extensions, the remaining cause is the extension's signing/registration (ad-hoc
signing is enough for the File Provider extension, but not proven for a
ControlCenter control).

## The edge rule: what re-sends, and what does not

A Mac intent is applied on its edge, not re-asserted (docs/specs/controls.md,
CTRL-1/3/8). Every value the Mac sets on the phone, audited on 2026-10-28:

| Control | Sent when | Re-sent on connect / timer / every `state`? | Code |
|---|---|---|---|
| DND (`phone.dnd`) | a Focus start or end, a menu pick, a Shortcut, an MCP call | Connect: only when the wanted value differs from what this phone received last (per phone, persisted). Never on a timer, never per `state`. | `ConnectionController.setFocusFilter`, `setPhoneDnd`, `reconcileFocus`, `ControlIntent.swift` |
| Ringer (`phone.ringer`) | the menu / panel control / MCP call | No. A person's ringer change on the phone is never undone. | `ConnectionController.setPhoneRinger` |
| Volume (`phone.volume`) | the panel slider's drag (throttled) and its release value | No. The phone's own hardware-key change stands. | `ConnectionController.setPhoneVolume`, `PhoneVolumeControl` |
| Phone screen (`phone.wake`) | a phone window opening, reopening or reconnecting, and the Wake Screen button | Yes, on every open/reconnect by design (it only ever wakes). It never holds the screen on; the phone's own timeout applies. | `PhoneWindow.sendOpen` (docs/PROTOCOL.md "Phone screen" 3) |
| Panel hold (`phone.panel off`) | "Turn Off Phone Screen" clicked, and a window opening with the setting remembered | Connect: only when this phone has not received that value since the person ended the hold. Never on a timer, never per `state`. | `PhoneWindow.setPanelOff`, `sendOpen`, `ControlIntent.swift` |
| Panel restore (`phone.panel off:false`) | the same click off, the phone's power press, the window closing, the session ending | The restore is a Mac-side or phone-side edge; nothing re-sends it. | `PhoneWindow`, `PanelHold.kt` |
| Keep-awake (display wake locks, keep-alive pokes) | while at least one app window is live | n/a: not a value, a hold that ends with the last live window. It pokes only the window displays' own group, which is never the panel's (WIN-74), so the phone's own screen keeps its timeout (CTRL-14). | `AndroidPower.kt`, `StreamEpisode.kt` |
| Clipboard gate (`clip.enable`) | the Settings toggle, and every ready session | Yes, on every connect: the phone's gate starts off and holds no memory. The person's choice is the Mac's; there is no phone-side override to lose. | `ConnectionController.clipboardSettingChanged`, `sessionReady` |
| Notification gate (`notify.enable`) | the per-phone Settings toggle, and every ready session | Yes, on every connect, for the same reason as the clipboard gate. | `ConnectionController.notifySettingChanged`, `sessionReady` |
| Audio routing (`audio.start`/`stop`) | the first unpaused stream, an unpause, and the last stream stopping | No: it follows the window lifecycle, not a connect. | `Session.startAudio`, `updatePower` |

So the only controls that used to re-assert on a connect were DND and the panel
hold; both now go through the one shared machine. The other two re-sent values
(clipboard and notification gates) are Mac-owned opt-ins whose phone state is
not persisted by design.

## Checks

- Unit: `macos` `ControlsCoreTests` (snapshot round trip, 0600 atomic write,
  request validation, reply codes, ringer cycle), `ControlsHostTests` (written
  only on a change, CTRL-17), Android
  `RingerControlTest` / `RingerSessionTest` (wire modes, DND refusal, old phone)
  and `StreamEpisodeTest` / `KeepAliveTest` (the app-window episode and the
  displays a keep-alive step pokes, CTRL-14).
- e2e host `controls` (`macos/scripts/check-e2e.sh controls`, no extension):
  a Python driver stands in for the extension, reads the snapshot and sends
  requests over `--controls-dir`'s socket. Covers DND on/off, Ring, Ringer, the
  restore rule, an old phone and the phone going away.
- VM: a `--with-controls` bundle plus fakephone; registration, the control
  gallery, adding and pressing the controls, and the toggle's state.
