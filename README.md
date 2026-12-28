<div align="center">

# Contigua

**Leave your Android phone in your pocket. Use it from your Mac.**

[Download](https://github.com/marcoslor/contigua/releases/latest) · [Get started](#get-started) · [Everything it does](docs/FEATURES.md) · [What's new](CHANGELOG.md)

![The Mac window and the phone app](docs/images/home.jpg)

</div>

Open Contigua on your Mac and see what your phone wants from you: messages,
codes, missed calls, the photo you just took. Answer from there. The phone stays
locked the whole time.

## Your apps right on your desktop

![The phone's screen and a phone app in windows on a Mac desktop](docs/images/windows.jpg)

Any phone app opens in its own window, and you can make it any size. Type, click
and scroll as usual. You can also put the whole phone screen on your Mac.

## Drop files directly to your apps

![Sharing a file with a chat from the Mac](docs/images/share.jpg)

Drag a file onto an app and it opens with the file ready to send. Turn on **Chats
when sharing** to pick the person right there. It works from the Dock, the menu bar
and Finder's Share menu too.

## Copy here, paste there

![A code copied on the phone and pasted on the Mac](docs/images/clipboard.jpg)

Copy a code on your phone and press ⌘V on your Mac. It works both ways, for text
and pictures, once you turn on **Share clipboard with your phone**.

## Control your phone directly from your Mac

![The menu bar card](docs/images/card.jpg)

Volume, Do Not Disturb, and a button that rings a lost phone. Turn on the phone's
hotspot and your Mac joins it by itself.

## And the small things

- 🌐 Read a page on the phone, finish it on the Mac.
- 🔊 Hear the phone's sound on the Mac.
- 🚀 Keep phone apps in the Dock and find them in Spotlight.
- 📦 Drop an Android app on the window to install it.
- 🌙 Mac Focus quiets the phone as well.
- 🤖 Let an AI agent use a phone app, if you turn that on.

## Private by design

- **It stays at home.** Your phone and Mac talk directly over your own network, encrypted. No account, no cloud, no tracking.
- **Pairing is yours to approve.** Both screens show the same code, and the phone asks for your fingerprint or PIN.
- **Personal things start off.** Notifications, photos and clipboard are shared only after you switch them on.

## Get started

You need a Mac with **macOS 26** or later and a phone with **Android 14** or later,
on the same Wi-Fi. No root.

1. **Download** the `.apk` and the `.dmg` from [Releases](https://github.com/marcoslor/contigua/releases/latest).
2. **On the phone**, install the `.apk` and open it.
3. **On the Mac**, drag Contigua to Applications and open it. The first time, allow it in System Settings › Privacy & Security › **Open Anyway**.
4. **Pair** them: compare the code and tap Allow.
5. **Start [Shizuku](https://shizuku.rikka.app/)** when the phone asks. This free app is what lets Contigua run your apps while the phone is locked.

Stuck, or building it yourself? [The full guide](docs/TRY-IT.md) has every step.

## Good to know

Contigua is an **alpha**, made by one person. Expect rough edges.

- Tested on Android 16, with a Samsung phone and an emulator. Other phones may work; some can't open app windows, and the Mac says so.
- After the phone restarts, Shizuku has to be started again.
- The Mac app isn't notarized by Apple yet, which is why it needs **Open Anyway**. A [quick local signing step](docs/TRY-IT.md#download-and-local-signing) keeps its network permission after updates.
- Replying from Mac notification banners and Now Playing are built but still being tested. Browsing the phone's files in Finder needs a copy signed with an Apple Team ID.

## More

[Features and limits](docs/FEATURES.md) ·
[Roadmap](docs/ROADMAP.md) ·
[How it works](docs/ARCHITECTURE.md) ·
[Protocol](docs/PROTOCOL.md) ·
[AI agents](docs/design/mcp.md) ·
[Security](SECURITY.md) and [threat model](docs/THREAT-MODEL.md) ·
[Contributing](docs/CONTRIBUTING.md), with AI agents under human review ([AGENTS.md](AGENTS.md))

Like it? [Buy me a coffee](https://buymeacoffee.com/marcoslor). It goes toward the
US$99 a year Apple asks to notarize the app.

Source-available under the [Functional Source License 1.1](LICENSE): use, change and
share it for anything except a competing product or service. Each release becomes
Apache 2.0 two years after it is published.

<sub>The pictures show the real apps with made-up people and messages; the phone apps
run in an Android emulator, and the desktop and the sign-in window are drawn. Photos from Unsplash by
[Nail Gilfanov](https://unsplash.com/photos/nqWi9UtUN5I),
[Luckas Spalinger](https://unsplash.com/photos/g0fC4moCpb4),
[danilo.alvesd](https://unsplash.com/photos/bmaWArQQY-M),
[Dan Gold](https://unsplash.com/photos/t0RjOJ-rhoc) and
[Saksham Kapoor](https://unsplash.com/photos/vBKuAMpKZA4).</sub>
