# Changelog

All notable changes are listed here, in the style of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The version follows [SemVer](https://semver.org/), 0.x, and lives in `VERSION`.

## 0.4.0 (2026-12-29)

Quieter notifications, and up to three Macs on one phone. Update the phone and every Mac together.

### Waiting for you, without the noise

- Notifications from the phone's own tools, such as Downloads, show the app's name and icon.
- Silent notifications and the phone's own tools share one last row, **Other**.
- Secondary-click a row to mute its app on this Mac, or only one kind of its notifications, such as an app's "Trending". **Undo** is right there, and your phone keeps everything.
- **Remind Me** puts a notification away for 15 minutes, an hour or until the morning. It leaves both devices and comes back on both, even if your Mac is asleep.
- People you marked as priority on the phone come first.
- A screenshot already in **Just taken** is no longer listed again as a notification.

### Several Macs

- Up to three paired Macs stay connected to one phone at once.
- An app comes to the Mac you open it on. The other Mac's window says where it went and offers **Bring It Here**.
- A copy on one Mac reaches the others, where clipboard sharing is on. When you send something from the phone, it asks which Mac.
- The phone still runs four app windows at a time, counted over all its Macs. A fifth says which to close.

### AI agents

- Agents can read the phone's notifications and its clipboard text, each behind its own switch in Settings. Both are off until you turn them on.
- Agents do several steps in one call, get back only what changed on screen, and keep their connection when Contigua restarts.

## 0.3.1 (2026-12-29)

A new first run on the phone, haptics throughout, and a Waiting for you list you can open and clear. Update the phone and the Mac together.

### A new first run

- The phone app opens with a short animation of the logo coming together, and stickers for what Contigua does. Throw them around, or pull the O out of the logo and let it snap back.
- The next page shows what to do on the Mac: open Contigua from the Dock and let it find your phone.
- Everything you press or drag in the phone app can be felt: buttons click in and out, switches tell on from off, and the opening has its own. The strength follows your phone's touch vibration setting.

### Waiting for you

- Click a row that stands for several notifications and it opens in place.
- Clear a row with two fingers sideways, or the ✕ that shows under the pointer. **Clear all** is there once the whole list is open. Clearing also clears it on the phone.
- Messages show the sender's picture when their app has one.

### New

- **Send from Phone…** on a photo in Just taken sends it to an app or a chat straight from the phone. The app opens in a window with the photo attached.
- When an app opens another app's screen on top of itself, like a file picker, its window's title says which one.
- A guide to [starting Shizuku](docs/SHIZUKU.md), with what to try when it won't start.
- Click the logo on the menu bar card to open Contigua.
- The panel for sharing to your phone shows almost twice as many apps at once.

### Fixed

- Some Samsung phones kept reconnecting because of an app with a live icon, like Calendar.
- A copy made in an app window reaches the Mac while the phone is locked.
- An old copy put back on the phone after a paste no longer goes to the Mac as a new one.
- Contigua's service on the phone ends when nothing uses it any more, instead of staying after Shizuku restarts.
- When you pause connections just as a Mac connects, the phone sends nothing after it refuses.
- Forwarded notifications keep their buttons after a file arrives from the phone.
- App windows no longer show a "Sending" message left from an earlier drop.
- **Allow** on the phone always leads somewhere: when Android or Shizuku no longer asks, it opens the right settings.
- Notification access you turn off on the phone stays off until you allow it again.
- In the Mac window, Tab goes through Waiting for you and then the photos. Space on a photo is Quick Look, and Return opens it.
- The logo no longer flies across the window while the Mac looks for a phone.
- The small text in the Settings sidebar is easier to read.

## 0.3.0 (2026-12-28)

Both apps have a new look, and the Mac window now opens on what your phone needs from you. Update the phone and the Mac together.

![The Mac window and the phone app](https://raw.githubusercontent.com/marcoslor/contigua/v0.3.0/docs/images/home.jpg)

### One look on the phone and the Mac

- A new logo, one flat colour for each state, and shapes that move when you press them, the same on both apps.
- The phone app is rebuilt around one home screen. Setup starts by pairing your Mac, then shows only the step that is left.
- The Mac's first run, menu bar card, Settings and window covers follow it, with far less text to read.

### The Mac window

- It opens on **Waiting for you**: messages, codes, missed calls and live activities, each with its one button. It fills in once notifications are shared.
- **Just taken** shows your newest photos and screenshots. Click to open one, drag it to a Mac app, or drop it on a phone app. Off until you turn on **New photos** for that phone.
- Your pinned and last used apps sit in one line. Click the search field or press ⌘K for every app.
- **Pick up** opens the app that is on your phone's screen now, and the globe lists the pages from your phone's browser.

### Share files to an app or a chat

- Drop a file on an app or a person in the Mac window, on an app's Dock icon, or on Contigua's icon in the Dock or the menu bar. In Finder, use **Share › Contigua** or **Services › Send to Phone**.
- The app opens in a window with the file attached, and the phone stays locked.
- Choosing a chat directly needs **Chats when sharing**, off by default.
- The phone can send any type of file to the Mac.

![Dropping a file on an app offers its chats](https://raw.githubusercontent.com/marcoslor/contigua/v0.3.0/docs/images/share.jpg)

### Personal Hotspot

- Turn on your phone's hotspot from the Mac. The Mac joins it and finds the phone again by itself.
- Share the phone's Wi-Fi or its mobile data, and switch between them while it is on. A hotspot you turn on from the phone shows the same.
- The phone must be connected to the Mac when you turn it on. It is off per phone until you allow it in Settings, and macOS asks once for Location access.

### Between the phone and the Mac

- **Open Page on Mac** and **Recent Pages** carry on a web page from the phone.
- **Continue on Phone** sends an app window back to the phone's own screen.
- **Paste from Phone** reads the phone's clipboard once, without turning on clipboard sharing.
- One warning on the Mac when the phone's battery is low, with a button to ring it.
- On the phone: a Quick Settings tile, a pause for an hour or until tomorrow, and Undo after a disconnect.

### App windows

![The phone's screen and a phone app, each in a Mac window](https://raw.githubusercontent.com/marcoslor/contigua/v0.3.0/docs/images/windows.jpg)

- **Keep on Top** for any window, and a second window of an app that supports it.
- Input methods work, so accents and languages such as Japanese and Chinese type correctly.
- The first click on a window in the background only brings it forward.
- Closing an app window never pulls another one to the front.
- A link that opens another app gets its own window.

### Pairing and security

- One way to pair: the phone appears on the Mac and both show the same six-digit code. Pairing by QR code or by a typed address is gone.
- A new Mac needs the phone's fingerprint or PIN.

### Agents (MCP)

- Agent windows are marked, listed in the Mac window, never take the keyboard, and close when the agent leaves.
- An agent can hand a window to you and wait until you press Done.
- New: reading text in screenshots on the Mac, scrolling to a target, waiting on several conditions, typing into a chosen field, and tall windows.
- An agent cannot act on a locked phone's mirror or on a secure screen.

### Reliability

- A change of network no longer freezes the session.
- Contigua serves again by itself when Shizuku starts or restarts.
- An app installed or removed on the phone shows up on the Mac at once.

### Known limits

- The Mac app is still not notarized, so macOS asks for **Open Anyway** on the first launch.
- Phone files in Finder still needs a copy signed with an Apple Team ID.
- The Mac and the phone need a shared network. The hotspot has to be turned on while they have one, or from the phone.

The wire protocol is still at version 4.

## 0.2.0 (2026-12-01)

### Downloads

- Both halves ship as files on the [Releases](https://github.com/marcoslor/contigua/releases) page: the signed Android `.apk` and a drag-and-drop `Contigua-<VERSION>.dmg` for the Mac, with `SHA256SUMS.txt`. The Mac app is ad-hoc signed, so the first launch needs **Open Anyway** and keeps its Local Network permission only after the five-second local re-sign; both are in [docs/TRY-IT.md](docs/TRY-IT.md#download-and-local-signing).

### Agents (MCP)

- An MCP server in the Mac app lets an AI agent see and drive phone app windows: open apps, read the screen's UI tree, tap, type, swipe and take screenshots. It is off until you switch it on in Settings › Automation.
- A window's screen as an accessibility tree, with stable refs an agent can tap by, a text-only view, find, and a count of what it doesn't show.
- Every action answers in one shape: it settles, observes, and says what changed. A `wait` tool waits on a clock, on text appearing, or for the screen to settle, so an agent needs no hand-rolled sleeps.
- Screenshots are taken after the call and say how fresh they are.
- Typing goes through the phone's input, never its clipboard, so a copied image survives and non-ASCII text types correctly.
- Windows say who opened them and why they closed; `phone_status` says what "locked" means and what is in front.

### Privacy and diagnostics

- **Export Diagnostics…** in the Mac's Help menu and in the phone app's ⋮ menu saves a redacted text report: versions, health, recent state changes and redacted logs. It never carries text, names, paths or keys, and nothing is sent anywhere; you choose where it goes.

### Settings

- Settings › General shows what this copy of Contigua can do. Features its signature or build can't offer (Control Center controls, Phone as a Mac camera, phone files in Finder) stay visible, dimmed, with the reason and a link to how to sign or build it.
- **Phone files in Finder is not available in the download.** On macOS 15 and later it needs a copy signed by an Apple developer team (one with a Team ID); the ad-hoc download and its local re-sign have none, so the switch is dimmed with the reason, and a Finder location an earlier copy left behind is removed. It is planned for downloaded copies in a later version (#349). A failed add or removal no longer suggests restarting Contigua.

### Windows

- The traffic lights stay put while a window opens, and the opening cover no longer shows controls.
- The title is centred in the space between the traffic lights and the controls.

### Reliability

- Phones whose Shizuku runs as root now work: the phone service hands its work to a child at the shell user (uid 2000).
- The Mac no longer hangs or crashes when the audio output device changes during playback.
- A pairing in progress is no longer interrupted by a scheduled reconnect, and a session waiting for a path goes live on the first one that answers.

### Under the hood

- The protocol, pairing and session logic now live in pure modules, `android/core` and the Mac's `ContiguaCore`, whose tests build and run without the apps.
- Golden protocol vectors shared by the Kotlin, Swift and Python ends pin the wire format.

The wire protocol is still at version 4.

## 0.1.0 (2026-11-14)

The first public alpha. The signed Android APK is on the
[Releases](https://github.com/marcoslor/contigua/releases) page; the Mac app
still builds and signs locally with [docs/TRY-IT.md](docs/TRY-IT.md). Items
marked "unproven" are built but have not been checked on a real Mac and phone.

### Windows and input

- One resizable Mac window per Android app, several at once, running on the phone while it stays locked.
- App windows run on displays made by an Android virtual device, in a display group of their own: the phone's own screen keeps its timeout while they stream. A phone that cannot give them their own group says so on the Mac instead of opening the window.
- On One UI, app windows keep 60 fps while the phone's own screen shows Always-On Display: Contigua holds a refresh-rate floor while a window is open, which the system drops when Contigua stops (unproven in AOD).
- A Phone window that mirrors the phone's own screen, with Back, Home and Recents.
- Typed keys, clicks, drags, scroll, hover, trackpad scroll with fling, and pinch and rotate.
- Framed and Immersive window styles, remembered per app.
- Hand a task from the phone to a Mac window.
- Live Text on a frozen frame: select and copy text, Visual Look Up, translate (unproven).
- Dock and Launchpad entries for phone apps, and Spotlight search for them (the Shortcuts actions are unproven).

### Audio

- Phone media and game audio plays on the Mac, with volume and mute in the menu bar and the phone's speaker kept silent.
- Capture follows the focused app where Android allows it. Measured on the API 36 emulator only; real phones are unproven.

### Sharing (clipboard, links, share, drops, APK install)

- Clipboard text and images, both ways.
- Open a link on the phone from the Mac (Share, Services or a drop on the Deck).
- Android Share to the Mac: links, text and images.
- Drop files from Finder onto a phone window: resumable, up to 200 MiB each.
- Install .apk, .apks and .xapk files dropped on the Deck.
- Mac Focus turns the phone's Do Not Disturb on and off (unproven).

### Phone files in Finder

- The phone's shared storage appears as a Finder location: browse, Quick Look, copy in and out, edit, rename, move, make folders, delete.
- A delete is immediate and a copy onto an existing name is refused. Cached files stay readable while the phone is away.
- Proven in a VM only; a real Mac and phone pass is still to do.

### Notifications and Now Playing

- Phone notifications in Notification Center with buttons, inline reply, two-way dismissal, pictures, muted apps and a Copy code action. Opt-in on both sides (unproven).
- Android 16 Live Updates in the menu bar (unproven).
- Now Playing on the Mac with artwork, transport buttons, a seek bar, phone media volume and a choice among players (unproven).
- Control Center controls are in progress and do not appear yet.

### AI agents (MCP)

- A local MCP server on the Mac: list apps, open one, screenshot a window, tap, type and swipe (unproven).

### Security

- LAN only. Mutual TLS 1.3 with keys pinned at pairing.
- Pairing by a six-digit code compared on both screens, or by QR code.
- Anything that reads personal data is off until a person turns it on.

### Known limits

- Needs Android 14 or later. Tested on an Android 16 emulator, one Samsung phone and macOS 26. Everything else is untested; Shizuku must be running.
- One Mac at a time per phone.
- App windows create one companion device association on the phone; Forget all Macs removes it.
- A dozing phone can stop answering discovery after about 20 minutes; wake its screen once.
- Windows over 2560 px of virtual display are scaled down.
- The mouse's Forward button does nothing yet.
- Phone as a Mac camera is not in this release; it needs a Developer ID.

The wire protocol is at version 4. There is no backward compatibility during the alpha.
