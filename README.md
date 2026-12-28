# Contigua

Mac-style continuity for Android phones. Contigua uses
[Shizuku](https://shizuku.rikka.app/) and modern Android APIs to put your
phone's apps on your Mac, each in its own window, while the phone stays locked
in your pocket.

> **Alpha: expect rough edges.**
>
> - **Android:** the signed APK is on the [Releases](https://github.com/marcoslor/contigua/releases) page.
> - **Mac:** the same page carries a drag-and-drop `Contigua-<VERSION>.dmg`. It
>   is ad-hoc signed, not notarized — that needs an Apple Developer certificate
>   (US$99 a year) — so macOS asks for **Open Anyway** on the first launch, and
>   five seconds of local re-signing keeps the Local Network permission across
>   updates. Neither needs Xcode, and building from source works too.
>   [Download and local signing](docs/TRY-IT.md#download-and-local-signing).
>
> Want Apple notarization sooner?
> [Buy me a coffee](https://buymeacoffee.com/marcoslor): it goes toward the certificate.

![The Mac window and the phone app](docs/images/home.jpg)

| Drop a file on an app or a chat | The phone's controls in the menu bar | The phone app |
|---|---|---|
| ![Sharing a file with a chat from the Mac](docs/images/share.jpg) | ![The menu bar card](docs/images/card.jpg) | ![Setup and paired Macs on the phone](docs/images/phone.jpg) |

![The phone's screen and a phone app, each in a Mac window](docs/images/windows.jpg)

<sub>Pictures of the real apps, with made-up people, messages and photos; the last one uses an Android emulator.</sub>

## What you can do

| | |
|---|---|
| ✅ | 🪟 Open any phone app in its own Mac window, and resize it to any shape |
| ✅ | 📱 See and use your phone's whole screen on the Mac |
| ✅ | ⌨️ Type, click and scroll in phone apps with your Mac's keyboard and trackpad |
| ✅ | 🔊 Hear the phone's sound on the Mac |
| ✅ | 📋 Copy on one, paste on the other: text and pictures |
| ✅ | 👋 See what waits on the phone: messages, codes, missed calls, new photos |
| ✅ | 🔗 Send links and shares between the Mac and the phone |
| ✅ | 💬 Drop a file on a phone app or a chat to share it there |
| ✅ | 🌐 Pick up a web page or an app where you left it, in both directions |
| ✅ | 📶 Turn on the phone's hotspot from the Mac and join it |
| ✅ | 📂 Drag files onto the phone, or install Android apps from the Mac |
| ✅ | 🗂️ Browse the phone's files in Finder |
| ✅ | 🚀 Start phone apps from the Dock, Launchpad or Spotlight |
| ✅ | 🌙 Mac Focus mode silences the phone too |
| ✅ | 🔍 Select and copy text inside any phone app window |
| ✅ | 🤖 Let an AI agent on your Mac use the phone (off unless you turn it on) |
| 🧪 | 🔔 Phone notifications on the Mac, with reply |
| 🧪 | 🎵 Phone music in the Mac's Now Playing |
| 🚧 | 🎛️ Phone controls in Control Center |
| 🚧 | 📷 Use the phone as the Mac's camera |

✅ works · 🧪 built, still being tested on real devices · 🚧 in progress

🔒 Always: the phone stays locked, nothing leaves your home network (encrypted
end to end, keys made at pairing), no accounts, no tracking. Details and known
limits: [docs/FEATURES.md](docs/FEATURES.md).

## Requirements

- Android 14 or later, with [Shizuku](https://shizuku.rikka.app/) running. No
  root. App windows need a phone that gives them a display group of their own
  (docs/FEATURES.md).
- macOS 26 or later. The `.dmg` on Releases needs no Xcode, and neither does
  re-signing it locally; building from source needs Xcode with Swift 6.4 and the
  macOS 27 SDK ([docs/CONTRIBUTING.md](docs/CONTRIBUTING.md)).
- The Mac and the phone on the same network, or the Mac on the phone's hotspot.

Tested on Android 16 (an emulator and a Samsung phone) and macOS 26 and later.

## Get started

[docs/TRY-IT.md](docs/TRY-IT.md) walks through installing the phone app and
downloading or building the Mac app, signing it, and pairing.

## Docs

| | |
|---|---|
| [docs/TRY-IT.md](docs/TRY-IT.md) | build, sign, pair, troubleshoot |
| [docs/FEATURES.md](docs/FEATURES.md) | every feature and known limit |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | how the phone and the Mac work |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | the wire protocol |
| [docs/ROADMAP.md](docs/ROADMAP.md) | status and what is next |
| [docs/design/mcp.md](docs/design/mcp.md) | connecting an AI agent |
| [SECURITY.md](SECURITY.md) · [docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) | reporting a vulnerability, threat model |
| [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md) | contributing; the code is written with AI agents under human review ([AGENTS.md](AGENTS.md)) |

## Support

Contigua is built by one person. If it is useful to you, you can
[buy me a coffee](https://buymeacoffee.com/marcoslor).

## License

Source-available under the [Functional Source License 1.1, Apache 2.0 future
license](LICENSE) (FSL-1.1-ALv2): use, change and share it for anything except
a competing product or service. Each release becomes Apache 2.0 two years
after it is published. Dependencies keep their own licenses.
