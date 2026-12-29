# Features and known limits

The short version is in the [README](../README.md). Everything in the first group is part of the source-build recipe. Several
features are marked in [docs/ROADMAP.md](ROADMAP.md) as built but still
waiting for a hands-on check on a real Mac and phone.

## Works from a source build

![The Mac window and the phone app](images/home.jpg)

**The Mac window**

- **Waiting for you** — the messages, codes, missed calls and live activities on the
  phone, each with its one button: Reply, Copy, Call back. It shows them once
  notifications are shared (below).
- **Just taken** — the phone's four newest photos and screenshots. Click to open one,
  drag it to a Mac app or onto a phone app, right-click for Finder's verbs. Off per phone
  until **New photos** is on.
- **Your apps in one line** — the ones you pinned, then the last ones you opened; a dot marks
  an app with an open window. ⌘K or the search field lists every app.
- **Pick up** — opens the app that is on the phone's screen now.
- **Low battery** — one warning on the Mac per discharge, with **Ring**.

![The phone's screen and a phone app, each in a Mac window](images/windows.jpg)

**Windows and input**

- **One window per app** — pick any app in the Mac window (⌘K to search) and it opens
  in its own resizable Mac window; resize into any shape and the app re-lays
  out. Several app windows at once.
- **Phone window** — a mirror of the phone's own screen (status bar, lock
  screen, home, apps), turning with the phone, with Back/Home/Recents buttons.
- **Real input** — typed keys, clicks, drags and scroll; right-click is Android
  Back, middle-click is Home, and a mouse's side **Back** button sends Back. On
  a trackpad, two-finger scroll drags the page like a finger (with fling) and
  pinch/rotate are two fingers around the pointer.
- **Window styles** — Framed (the default: a Quick Look-like frame whose
  material bar holds the lights, the title and the controls), Compact (the
  app under a slim band: its own top edge mirrored and blurred behind the
  lights and the title) or Immersive (the window
  *is* the app; a dwell pill brings the lights back). Switch with View ▸
  Window Style or ⌥⌘F; the choice is remembered per app.
- **Open <App> on Mac (handoff)** — move the task in the phone's foreground onto
  the Mac (the card's row, the Phone menu, or ⌘⇧C): same app, a new window.
- **Continue on Phone** — the way back: Phone ▸ Continue on Phone (⌘⇧↩) moves
  the key app window's app to the phone's own screen, where it left off, and
  closes the window; a locked phone keeps it behind the lock screen.
- **Live Text** — View ▸ Live Text (⌘⇧T) freezes a window on its current frame:
  select and copy text, use data detectors, lift an image subject, Visual Look
  Up, translate where macOS offers it. ⌘C without a selection copies the
  whole frame. Input stays paused while the mode is
  on; Esc brings live video back ([docs/design/livetext.md](design/livetext.md)).

**Audio**

- **Audio from the phone to the Mac** — with a window open, the phone's media
  and game audio plays on the Mac with a volume slider and mute in the menu
  bar; media stays silent on the phone's speaker. Capture follows the focused
  window's app where Android allows it and falls back to all-device audio.
  Added latency measured around 80–125 ms on the API 36 emulator
  ([docs/design/audio.md](design/audio.md)).

- **Keep on Top** — Window ▸ Keep on Top (⌥⌘T) floats one app window above the others.
- **Input methods** — accents, the emoji picker, dictation, and Japanese, Chinese and
  Korean compose on the Mac; the phone gets the finished text.

**Personal Hotspot**

Turn on the phone's own hotspot from the menu bar card or the Phone menu; the Mac joins it
and finds the phone again. Run on a real Mac and phone.

- **Share Wi-Fi** keeps the phone on its Wi-Fi. **Share Mobile Data** checks that the data works,
  then takes the phone off its Wi-Fi, which comes back when the hotspot stops. You can
  switch between them while it is on; the Mac is offline for some seconds each time.
- A hotspot you turn on from the phone shows and works the same.
- It turns itself off if the Mac doesn't come back.
- It is off per phone until you switch it on in Settings, because the phone sends the hotspot's
  password over the encrypted connection. macOS asks once for Location access, which it
  requires to join a network by name.
- The phone must be connected to the Mac when you turn it on, and must have an internet
  connection to share.

**Clipboard, links, share, drag and drop, APK install, files**

- **Clipboard text, both ways** — copy on the phone, paste on the Mac and the
  other way round; clipboard **images** travel both ways too.
- **Paste from Phone** — Phone ▸ Paste from Phone (⌥⌘V) reads the phone's clipboard once,
  with clipboard sharing left as it is.
- **Web pages phone → Mac** — **Open Page on Mac** (⌥⌘O) on a browser window, the menu bar card's
  page row or a Quick Settings tile open the page in the Mac's browser. Phone ▸ **Recent Pages** keeps the
  last eight in memory only.
- **Links Mac → phone** — Share → **Open on Phone**, Services, or drop a link
  on the Mac window; it opens in the Android app that handles it, in a new window.
- **Share phone → Mac** — Android Share → **Send to Mac**: links open in the
  Mac's browser, text lands on the Mac clipboard, and any file up to 50 MB is saved to
  `~/Downloads/Contigua/`, a picture also on the clipboard.
- **Drag and drop** — drop files from Finder on any phone window; the phone
  writes them to `Downloads/Contigua/`, scans them and offers the app's Send
  chooser. Up to 200 MiB per file, resumable.
- **Share to an app or a chat** — drop a file on an app or a person in the Mac
  window, on an app's Dock icon, or on Contigua's icon in the Dock or the menu
  bar, or use Finder ▸ Share ▸ **Contigua**. The app opens in a window with the
  file attached, the phone still locked. Chats are listed only once **Chats when
  sharing** is on.
- **Install APKs from the Mac** — drop an `.apk` / `.apks` / `.xapk` bundle on
  the Mac window, or use Open With, Services or the menu bar. The window shows
  progress and the result.
- **Focus sync** — a Mac Focus with the Contigua filter turns the phone's Do
  Not Disturb on (priority, alarms only or nothing) and back when it ends. A DND
  you set yourself is never turned off. The menu bar toggles the phone's DND by
  hand, and a Shortcut can too. The other way, Do Not Disturb turned on at the
  phone keeps its banners off the Mac; they wait in the Mac window, with a moon.
  One switch per phone, **Share Do Not Disturb**, covers both and is on by default.
- **Phone files in Finder** — the phone's shared storage appears as a
  **Contigua** location in Finder: browse, Quick Look, copy out, and copy in,
  edit, rename, move, make folders and delete. A delete is immediate (the phone
  has no Trash), and a copy onto an existing name is refused, never silently
  replaced. Cached files stay readable while the phone is away. Turn Contigua
  on once in System Settings › General › Login Items & Extensions. It needs a
  copy signed with an Apple Team ID: the ad-hoc download and a local re-sign
  show the switch dimmed with the reason (#349). Conflict
  handling, watching and verification: [docs/design/files.md](design/files.md).

**The Mac knows the phone**

- **Dock and Launchpad apps** — right-click an app in the Mac window → **Add to
  Dock**: a real Mac app bundle named "App (Phone)" with the app's icon, in
  Launchpad, Spotlight and ⌘-Tab. Launching it opens that app's window.
- **Spotlight** — every phone app searches as "App (Phone name)".
- Silently reconnects to the last phone; closes a window by closing the app's
  display, saves bandwidth when a window is hidden or covered, and asks the
  phone for nothing while you're not looking (battery rules in
  docs/ARCHITECTURE.md).

**Security**

- One LAN-only TCP session per phone, one Bonjour advertisement
  (`_contigua._tcp`), and direct connect by address. Pairing shows a
  six-digit code on both screens (numeric comparison), and a new Mac also needs the
  phone's fingerprint or PIN;
  sessions are authenticated with keys created at pairing (docs/PROTOCOL.md).

## Built but unproven on real hardware, or in progress

**Notifications and Now Playing** (opt-in on both sides). ROADMAP items 8 and 9
list the real-device proof as still open: the VM never showed a Contigua
banner.

- The phone's notifications appear in macOS Notification Center; clicking one
  opens that app's window.
- A notification's own buttons and a **Reply** field ride along on its banner;
  clearing the banner clears it on the phone, and a phone-side removal clears
  the banner. A chat's picture is on the banner too.
- Android 16 **Live Updates** (a ride's ETA, a delivery, a timer) stay in the
  menu bar's **Live on <phone>** section and update in place while they run.
- **Muted apps** per phone drop those apps' notifications before they appear, or only
  one kind of them, such as an app's "Trending". **Remind Me** puts one away for later,
  and a sign-in code gets a **Copy code** button that copies it concealed for
  90 seconds.
- Media on the phone shows up in **Now Playing** on the Mac with its
  **artwork**, play/pause/next/previous, a **position bar** you can drag to
  seek (plus 15-second skips), a **volume** slider for the phone's media
  stream, and, when several apps are playing, the choice of which one the Mac
  follows — even while the phone is locked and its screen is off.

**Control Center controls** (in progress, opt-in build: the controls do not yet
appear in Control Center) — Phone Do Not Disturb as a toggle, Ring Phone, a
ringer-mode control and Open Contigua, built as a small widget extension. In the
test VM an ad-hoc signed build never showed them in the gallery, and whether a
signed build would is not known
([docs/design/controls.md](design/controls.md)).

**Phone as a Mac camera** is on the `feature/camera` branch, not in `main`; it
needs a Developer ID (docs/ROADMAP.md item 7).

## Compatibility and known limits

Tested on:

- Android 16 (API 36) emulator, driven by `tools/emulator/`.
- A Samsung phone running One UI on Android 16.
- macOS 26 or later (the deployment target in `macos/Package.swift`).

Everything else is untested: other Android versions (the minimum is Android 14,
API 34, but only Android 16 has been run), other phone makers and macOS releases
before 26. Shizuku must be installed and running on the phone.

App windows need a phone that gives their virtual displays a display group of
their own, so they keep running while the phone's own screen sleeps. Contigua
gets that from an Android virtual device: the first app window creates one
companion device association for it (owned by the shell user, address
`02:c0:4e:00:00:01`). It is reused for every later window, and **Forget all
Macs** removes it. To remove it by hand:
`adb shell cmd companiondevice disassociate 0 com.android.shell 02:c0:4e:00:00:01`.
On a phone where a window display still lands in the phone screen's own group,
app windows do not open: the Mac says "This phone can't give app windows a
screen of their own." The Phone Mirror still works there.

Known limits from [docs/TRY-IT.md](TRY-IT.md):

- With an app window open, the phone's own screen keeps its normal timeout and
  power button. Whether one press locks or wakes it on the Samsung phone is not
  yet checked (#3, #24).
- Chrome stable is disabled for the user by the vendor on that phone; use
  Chrome Dev from the app list.
- After about 20 minutes with no stream, a dozing phone can stop answering mDNS;
  wake its screen once and the Mac finds it again.
- At most three Macs at a time, and four app windows between them.
- Windows larger than 2560 px of virtual display are scaled down, which lowers
  the density.
- The mouse's Forward button does nothing yet.
