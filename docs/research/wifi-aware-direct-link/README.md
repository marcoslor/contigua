# Mac ↔ Android direct link: research

First written Oct 28, 2026 (Wi-Fi Aware lab work); refreshed Dec 28, 2026. Lab research, not shipped code. Kept here for anyone with the time and the hardware to push it further. Probe sources are in [`probes/`](probes/) (sources only, no binaries or run logs).

## Refresh, 2026-12-28

Each claim is marked **tested** (run on this Mac today, or by the project on the date given), **read** (a source says so) or **guess**.

### Short answer

**Wi-Fi Aware on a normal Mac is still blocked, by Apple.** The public API says "not supported" on macOS, and the SDK and Apple's documentation still leave macOS out. No setting an ordinary person can reach changes that.

**A direct link as such is not blocked.** The phone can be the access point and the Mac can join it as an ordinary network, with SIP and code-signing checks on and no boot arguments. Contigua already does this (CTRL-18 to CTRL-34). What is missing is a way to *ask* for it with no shared network, and Bluetooth LE can carry that request.

### The one-line summary, corrected

"Letting a third-party app use direct Wi-Fi needs SIP off and a flag in NVRAM" is right in spirit, but it leaves out most of the cost, and it is true of Wi-Fi Aware only. The [October proof](proof-2026-10-30.md) needed all of these:

1. SIP off.
2. **Two** boot arguments: `wifiaware_allowlist=0`, and `amfi_get_out_of_my_way=1`, which turns off code-signing checks for the whole Mac and broke Java and Gradle on it.
3. A helper running as root. With 1 and 2 in place, macOS's network policy still refused ordinary sockets on `nan0`. Traffic only passed through a packet tap (BPF) with its own IPv6 stack.

It was proven at about 1 Mbit/s each way. Its top speed was never measured.

### What changed since October

| Topic | Now | How we know |
| --- | --- | --- |
| macOS releases | 27.3 shipped on Dec 14, 27.3.1 on Dec 21; 27.4 beta 1 is out (second build Dec 22) | Read: [Apple's release feed](https://developer.apple.com/news/releases/) |
| Release notes | 27.3 and 27.4 beta do not mention Wi-Fi at all | Read: [27.3](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes), [27.4](https://developer.apple.com/documentation/macos-release-notes/macos-27_4-release-notes) |
| Public Wi-Fi Aware API | Documented for iOS, iPadOS and Mac Catalyst, not macOS; the supported devices listed are iPhones and iPads | Read: [framework](https://developer.apple.com/documentation/wifiaware), [capabilities](https://developer.apple.com/documentation/wifiaware/wacapabilities) |
| Capability probe | Still `supportedFeatures count 0`, on 27.3 beta 2 with SIP on. Not run on the final 27.3 or on 27.4 | Tested |
| Entitlement | Documented for iOS and iPadOS only. A developer reports that Apple's portal lists Developer ID for it, but with iOS as the only platform, and that their two Developer ID profiles for the Mac did not contain it. The post has 2 replies we could not read | Read: [entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.wifi-aware), [thread 853064](https://developer.apple.com/forums/thread/853064), read on its [tag page](https://developer.apple.com/forums/tags/entitlements?page=3) |
| Contigua's hotspot | Turned on from the Mac; works on a real phone and Mac. From the pick to the phone being back: 11 s sharing Wi-Fi, 9 s sharing mobile data | Tested by the project, 12-28: [controls.md, Hotspot](../../design/controls.md) |
| Bluetooth-triggered hotspot | At least two open-source projects do it from a Mac, with no root and nothing turned off on the Mac | Read: [project A](https://github.com/ImOstrovskiy/untether), [project B](https://github.com/xav-ie/Tetherbug) |
| Apple's own peer-to-peer Wi-Fi (AWDL) from Android | Now runs on some Qualcomm phones beside their normal Wi-Fi, but needs root and a replaced Wi-Fi driver | Read: the [author's](https://github.com/Th0rgal) rooted-Qualcomm project, Nov 28 |

We found no public project that runs Wi-Fi Aware between a Mac and an Android phone, with or without SIP.

**What the EU rules say** (read). The Commission's [March 2025 decision](https://ec.europa.eu/competition/digital_markets_act/cases/202523/DMA_100203_1655.pdf) (annex, points 16 to 21) makes Apple open Wi-Fi Aware on **iOS devices**: version 4.0 by iOS 19 (released as iOS 26), and 5.0 in the next iOS release, at the latest nine months after that specification appears. It does not require access to AWDL. The Mac appears as one of Apple's own devices that connect to an iPhone, not as a system Apple must open, so **no deadline covers macOS**. Apple is contesting the decision (case T-354/25); we found no ruling on it.

**What changed on Android** (read).

- The [local network permission](https://developer.android.com/privacy-and-security/local-network-permission) is enforced for apps that target Android 17 (SDK 37). Apps that target 36 or lower get it implicitly, and Contigua targets 36. It belongs to the Nearby devices group. We did not confirm whether hotspot and Wi-Fi Direct addresses count as "local network".
- Android 17's behaviour changes ([all apps](https://developer.android.com/about/versions/17/behavior-changes-all), [targeting 17](https://developer.android.com/about/versions/17/behavior-changes-17)) list nothing for Wi-Fi Aware or Wi-Fi Direct.
- Android 16 lets an app start a [local-only hotspot with its own name and password](https://developer.android.com/reference/android/net/wifi/WifiManager#startLocalOnlyHotspotWithConfiguration(android.net.wifi.SoftApConfiguration,%20java.util.concurrent.Executor,%20android.net.wifi.WifiManager.LocalOnlyHotspotCallback)). It carries no internet.
- The platform vendor's file-sharing feature now [sends to and receives from Macs](https://support.google.com/android/answer/9286773) on many phones. The person on the Mac opens visibility to everyone for 10 minutes and accepts each transfer. We found no API that lets another app use that link. Press reports say it runs over Wi-Fi Aware; a [June 2026 study](https://arxiv.org/abs/2606.26967) found Apple's side on macOS 26.3 still running over AWDL, so do not read it as proof that a Mac speaks Wi-Fi Aware.

### Routes that need nothing turned off

| Route | Needs | Ships to others? | Internet on each side | Set-up time | Speed | Main risks |
| --- | --- | --- | --- | --- | --- | --- |
| **Bluetooth LE request, then the phone's hotspot** (recommended) | Phone: Shizuku, Nearby devices permission, the foreground service it already runs. Mac: Bluetooth and Location access | Yes. No entitlement or paid account: project A's Mac app is self-signed | The Mac leaves its Wi-Fi and gets the internet the phone shares. The phone keeps its Wi-Fi if it shares that and its radio can do both | Project A: 4–5 s from click to internet, after it writes a fixed channel and address into the phone's hotspot settings, which CTRL-19 forbids us; 9–30 s before that (read). Ours: 9–11 s without Bluetooth (tested) | Not measured | Phone asleep for hours may not answer; mobile data cost; see "gaps" below |
| Wi-Fi Direct group owned by the phone | Phone: public [`createGroup`](https://developer.android.com/reference/android/net/wifi/p2p/WifiP2pManager), which accepts ordinary Wi-Fi clients; Nearby devices permission. No Shizuku; the shell user also [holds that permission](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/packages/Shell/AndroidManifest.xml). Still needs a way to ask | Yes | The Mac has none while joined (read, from a project that built it). Whether the phone keeps its Wi-Fi depends on its radio (guess; nobody we found measured it) | Not measured | Not measured; that project's 10 MB/s is a target | Same Mac-side cost as the hotspot, without the internet |
| The Mac creates a network | Nothing usable: CoreWLAN's [computer-to-computer mode](https://developer.apple.com/documentation/corewlan/cwinterface/startibssmode(withssid:security:channel:password:)) is deprecated since macOS 11, and Apple's engineer says there is [no supported way](https://developer.apple.com/forums/thread/759297) to host one | No | — | — | — | Internet Sharing is a person's own switch in System Settings, not an app's |
| USB networking | A cable. macOS has a driver for NCM but not for RNDIS, which [Samsung's USB tethering uses](https://github.com/connermo/usb-android-tethering); some phones [can be switched to NCM](https://github.com/akv2011/android-usb-tether-mac) | Partly: a Samsung needs an extra driver program installed with administrator rights | Both keep their Wi-Fi | Not measured | Not measured by us | Differs by phone maker; the phone can fall back to RNDIS by itself |
| Network.framework peer-to-peer ([`includePeerToPeer`](https://developer.apple.com/documentation/network/nwparameters/includepeertopeer)) | Mac: public API, nothing turned off. Phone: must speak AWDL, which needs root | No | Both keep theirs | — | — | Closed on the phone side, not on the Mac |

**What each app may do in the background** (read). An Android app can advertise and answer over Bluetooth LE from a [`connectedDevice` foreground service](https://developer.android.com/develop/connectivity/bluetooth/ble/background); Contigua already runs one. A Mac app is not suspended the way an iPhone app is, so it can look for the phone whenever it runs; macOS asks the person for Bluetooth access once.

**Hotspot or Wi-Fi Direct group?** To the Mac they are the same thing: another Wi-Fi network, joined in place of its own. The hotspot brings internet and is built and tested. The group's one advantage is that it does not need Shizuku, which Contigua needs anyway.

### What to build next

**Ask for the hotspot over Bluetooth LE.** The phone's half (turning the hotspot on) and the Mac's half (joining and finding the phone) exist. Only the first message is new: "turn it on", and the network's name and password back.

- **Main unknown:** whether a locked Samsung phone that has been still for hours answers a Bluetooth request, how often, and how fast. Project A says it survives Android's deep sleep on a Pixel 9; nobody we found reports it for a Samsung.
- **Cheapest test:** a debug build whose existing service advertises one Bluetooth characteristic that only echoes, and a small Mac program that asks every 15 minutes overnight while the phone lies locked and unplugged. Count the answers and time them. It touches no hotspot, Wi-Fi or setting. If nearly every request is answered within a few seconds, build it.
- **Gaps it would leave:**
  - With no Wi-Fi and no mobile internet, CTRL-30 refuses to start the hotspot, so there would still be no link. A local-only hotspot could cover that case. It would need its own spec row.
  - DIRECT-2 keeps the Nearby devices Wi-Fi permission out of the public build. The Bluetooth permissions would be new to it too, so both need the owner's decision.
  - The request and the password must be encrypted and authenticated with the keys the two devices already pinned, and replays refused. That is new wire, so it needs `PROTOCOL.md` and `THREAT-MODEL.md`.

### This Mac on 2026-12-28 (tested, read only)

| Check | Result |
| --- | --- |
| `sw_vers` | macOS 27.3, build 26C5047e. That is **beta 2**, not the final 26C62 |
| `csrutil status` | Enabled (authenticated root enabled too) |
| `nvram boot-args` | Empty |
| `ifconfig nan0` | Present, not up: flags `8822<BROADCAST,SMART,SIMPLEX,MULTICAST>`, media `autoselect (none)` |
| SDK | The newest installed, 27.2, marks all 31 WiFiAware declarations unavailable on macOS and on Catalyst, the same as 27.0. No 27.3 or 27.4 SDK is installed |
| `probes/feat.swift`, ordinary ad-hoc program, no entitlement | `supportedFeatures count 0`, exit 0 |
| Feature-flag override files from October | Unknown: `/Library/Preferences/FeatureFlags/Domain/` cannot be read without administrator rights |

**Could not check:** Apple's forum threads sit behind a browser check, so 827887, 834091, 813156 and 853064 were read only through tag pages and search extracts, and a newer Apple reply may exist.

---

The rest of this page is the October research, with outdated rows corrected on 2026-12-28.

## Summary (October)

Wi-Fi Aware is the only direct radio link that would leave the Mac on its own Wi-Fi, and the Mac half is already built and working down to the chip. (Corrected 12-28: October called it the only realistic direct link; the phone's hotspot is one too, and it ships.) Apple's "supported" answer is missing. On 10-28 the Mac's Wi-Fi Aware service answered a query with real numbers: 2.4 and 5 GHz, pairing encryption, 8 publishers, 8 subscribers, 16 data links.

- **Phone side:** the Galaxy S25+ supports Wi-Fi Aware with pairing (Aware 4.0), through Android's public API. No Shizuku needed.
- **Mac side:** Apple's public API answers "not supported". Its private toolkit underneath (`WiFiPeerToPeer`) has publish, subscribe, pairing and data-session classes.
- **Status:** lab-only. It needs SIP off, code-signing checks off (AMFI), the allowlist boot argument and a root helper, so it can't ship to other people until Apple turns it on.

**Update, 10-28 22:13: discovery works.** The Mac advertised `_pdtest._tcp` through the private toolkit, and a test app on the S25+ found it through Android's public API. Two more blockers were found and passed:

- The service only lets Apple's own apps advertise. The boot setting `wifiaware_allowlist=0` turns that check off.
- Pairing fails because the service can't reach its keychain on macOS ("No keychain is available"), so the test advertises without pairing.

Side effect: while code signing is off (AMFI), every Java program on the Mac crashes at start, Gradle included. The phone app was built in a Linux container instead.

**Update, 10-28 22:58: an encrypted direct link comes up; macOS blocks app traffic on it.**

| Step | Result |
| --- | --- |
| Router baseline, phone → Mac | 5.5 ms median lag, 209 Mbit/s upload |
| Phone asks Mac for a link | Refused: Apple wants its own field in the request, which Android can't set |
| Mac asks phone for a link, open | Refused: Apple requires encryption |
| Mac asks phone, passphrase (SK-128) | Link established in about 3.5 s; both sides get addresses |
| TCP over the link | Blocked on the Mac by its network policy (NECP): replies dropped, outgoing connections unreachable |

The policy only lets traffic onto the Wi-Fi Aware interface through Apple's own Wi-Fi Aware network agent, and that agent refuses our flows. **Superseded on 10-30:** a packet tap on `nan0` run as root, with its own IPv6 stack, carries traffic both ways ([proof](proof-2026-10-30.md)). Ordinary sockets are still refused.

## Ideation

Only Wi-Fi Aware keeps the Mac on the home network and needs no cable; it is also the one that can't ship today. The refresh above compares the others in more detail.

| Route | How it works | What it needs | Ships to others? | Next test |
| --- | --- | --- | --- | --- |
| Wi-Fi Aware, private Mac toolkit | Mac publishes through WiFiPeerToPeer (`WiFiAwarePublisher`, `WiFiAwareDataSession`); phone subscribes via Android's `WifiAwareManager` | Mac: SIP off, AMFI off, `wifiaware_allowlist=0`, ad-hoc entitled helper, root packet tap. Phone: public API, nearby-devices permission | No, lab only | Link and two-way traffic proven 10-30 at about 1 Mbit/s; top speed never measured. Code on `feature/direct-link` |
| Wi-Fi Aware, public Apple API | The same link through `WAPublisher` / `WASubscriber`, once Apple enables macOS | Apple ships it; probably a paid developer account for the entitlement | Not today; yes if Apple ships it | Watch each macOS release; rerun the capability probe |
| Phone hotspot | Mac joins the S25+'s access point; the phone stays on home Wi-Fi (STA+AP concurrency is supported) | Shizuku to start tethering (`TetheringManager`); Location access on the Mac | Yes | **Built** (CTRL-18 to CTRL-34) and run on a real phone and Mac, 12-28. It still needs a shared network to ask for it |
| Wi-Fi Direct group | Phone owns a P2P group; Mac joins it as an ordinary Wi-Fi client | Android `WifiP2pManager` (public), Nearby devices permission | Yes | Not run. Same cost to the Mac as the hotspot, and no internet through it |
| USB networking | Phone tethers over USB. macOS has a driver for NCM, not for RNDIS, which Samsung uses (corrected 12-28) | A cable; USB tethering switched on; on a Samsung, NCM mode or an extra driver program | Partly | Quick speed/lag run; good as the fast "plugged in" mode |

The router stays the default and the fallback for every route.

**Notes from the [WiFiles Wi-Fi Direct research (issue #3, Aug 2026)](https://github.com/felixlix45/WiFiles/issues/3).** It's an automated research pass on Android OEMs, not a hands-on test, and it says nothing about Apple or Wi-Fi Aware. What applies to us:

- **Wi-Fi Direct works only as an opportunistic fast path, never as the main link.** Samsung still supports it, but a Feb 2025 patch reportedly broke the vendor file-sharing feature's transport on the S24 until a later fix.
- **Location services must be on for discovery** on every Android version, which is a common cause of silent failures. Android 13+ also needs the nearby-devices permission at runtime.
- **The group owner always makes a 5 GHz group;** asking for 2.4 GHz is ignored (AOSP 271303579, Won't Fix).
- **TLS cost:** a file-sharing app's P2P link measured 50 MB/s over plain HTTP vs 7 MB/s over HTTPS. Our session is TLS, so measure with it on.
- **Android's local network permission** was opt-in on Android 16 and is enforced for apps that target Android 17 (updated 12-28). Contigua targets 36, so it is not affected until it moves up; the router, hotspot and Direct routes may all need it then.
- Claimed speeds: 10–30 MB/s is a ceiling, not a guarantee. P2P is about 2–3× a 2.4 GHz hotspot and 1.2–1.5× a 5 GHz hotspot.

## Dead ends

Six routes are ruled out. Each one below was tested or read on this Mac or the S25+ on 10-28, unless noted.

| Route | Why it's dead | Evidence |
| --- | --- | --- |
| AWDL (the link Apple's file-sharing and phone-mirroring features use) from Android | Apple-only protocol. The open re-implementation needs Wi-Fi monitor mode and frame injection, which a stock S25+ can't do, even with Shizuku (shell user, no root). Projects since October do it on rooted Qualcomm phones with a replaced driver | Research, not a test on the phone |
| Wi-Fi Aware through Mac Catalyst | Apple's docs list Mac Catalyst 26.0+, but the framework there does nothing | Xcode 27 SDK marks all 31 symbols unavailable on macOS and Catalyst; a Catalyst build fails with "no such module 'WiFiAware'"; [Apple's engineer](https://developer.apple.com/forums/thread/827887): it ships only so iPhone apps can launch on a Mac |
| Apple's public Wi-Fi Aware API on macOS 27.2 and 27.3 beta 2 | Says "not supported" even with the permission | `WACapabilities.supportedFeatures` is empty. From the disassembly, it looks for feature 1 in the service's answer; the service reports only feature 0. Same empty answer on 27.3 beta 2, 12-28 |
| The hidden `WiFiAwareOnMacOS` switch | Turning it on doesn't change the service's answer | Override is read: `os_feature_enabled` returns 1 in both domains (a known switch reads 1, a made-up one 0). The service's answer stays the same after a reboot |
| Self-signed permission with code signing on | macOS kills the program at launch | Exit 137; AMFI: "adhoc signed but contains restricted entitlements" |
| Borrowing an Apple program that has the permission | Only background services hold it, none can be driven by hand | Holders found: sharingd, rapportd, airportd, mDNSResponder, Apple's display-sharing and camera-handoff services, avconferenced and a few more |

## What could change (Apple's side)

Apple has built nearly all of Wi-Fi Aware for the Mac and left it switched off. One release that flips it on would make the direct link shippable.

**Signs Apple is building it**

- A `nan0` Wi-Fi Aware adapter showed up in the macOS 27 beta ([forum, June 2026](https://developer.apple.com/forums/thread/834091)). It exists on this Mac's 27.2 and 27.3 beta 2, idle.
- The Mac's Wi-Fi Aware service has a switch named `WiFiAwareOnMacOS`, off by default.
- The service, its private toolkit and the Wi-Fi driver all work on the Mac today: a query powers up `nan0` and returns the chip's real limits.
- Apple's engineer, May 2026: "the Wi-Fi Aware team fully understands the desire" for Mac support ([forum](https://developer.apple.com/forums/thread/827887)).

**What to watch for in each macOS release**

- The SDK drops `@available(macOS, unavailable)` from the WiFiAware framework (27.2 still has it; the 27.3 SDK is unchecked).
- `WACapabilities.supportedFeatures` returns `wifiAware` on a normal Mac (SIP and AMFI on).
- Apple's docs or release notes list macOS, not only Mac Catalyst.

**What we'd do then**

- Rerun the capability probe ([`probes/feat.swift`](probes/feat.swift)) on each macOS update; it takes seconds.
- Get a paid developer account for the Wi-Fi Aware permission (the camera work also waits on one).
- Add Wi-Fi Aware as a second transport under the existing encrypted session, with the router as fallback. The phone side uses Android's public API, so it can be built and tested before then.

## Evidence and current state

In October, with the lab settings on, a request from our program got through every layer except the public "supported" check. Going around that check through the private toolkit worked (see the proof).

Mac Wi-Fi Aware stack, 5 layers, 1 gate closed (green = works, red = blocked, amber = reachable but not yet tested): the public API gate is the closed one; the service, the private `WiFiPeerToPeer` toolkit, the driver and the `nan0` adapter all answered.

**Phone (Galaxy S25+), read over wireless adb**

- Wi-Fi Aware: on, pairing supported, 8 data sessions, 1 data interface.
- Wi-Fi Direct and Wi-Fi RTT present; STA+AP and STA+STA concurrency supported.
- USB mode today: charging + adb.

**The Mac's state in October (changed for the lab).** On 12-28 SIP is on again and the boot arguments are gone; the override files could not be checked.

| Change | Undo |
| --- | --- |
| SIP off (was already off) | `csrutil enable` from Recovery |
| AMFI off: `amfi_get_out_of_my_way=1` (plus `wifiaware_allowlist=0`) | `sudo nvram -d boot-args`, then reboot |
| `WiFiAwareOnMacOS` override in `/Library/Preferences/FeatureFlags/Domain/` (WiFiP2P and WiFiAware) | `sudo rm` both plists, then `sudo killall wifip2pd` |

## Probe sources

All in [`probes/`](probes/). Built by hand with `swiftc`/`clang`; Mac programs are signed ad hoc with the entitlements in the `.plist` files (for example `codesign -f -s - -i app.contigua.awaretest --entitlements ent-pub.plist pub`). Pass a passphrase as an argument, never in the source.

| File | What it does |
| --- | --- |
| `feat.swift`, `probe.swift`, `caps*.swift`, `feat2.swift` | Query the public API's capability getters |
| `ff.c` | `os_feature_enabled` check for the feature-flag override |
| `classes.c`, `classes.txt`, `intro.m`, `proto.m` | List and reflect on the private `WiFiPeerToPeer` classes |
| `tr.py`, `walk.py`, `trace.lldb` | lldb scripts that trace the service's gate checks |
| `pub.m` | Mac publisher through the private toolkit |
| `sub.m`, `server.py` | Mac-side subscriber and data-link test, and a TCP echo server |
| `android/` | S25+ test app using the public `WifiAwareManager` (build outside macOS while AMFI is off) |

## Sources

- [Apple: Wi-Fi Aware documentation](https://developer.apple.com/documentation/wifiaware)
- [Apple forums: Do Mac computers support Wi-Fi Aware?](https://developer.apple.com/forums/thread/827887)
- [Apple forums: A Wi-Fi Aware network adapter has appeared in macOS 27 beta](https://developer.apple.com/forums/thread/834091)
- [Apple forums: Wi-Fi Aware support on MacCatalyst](https://developer.apple.com/forums/thread/813156)
- [Apple forums: Wi-Fi Aware on macOS, Developer ID provisioning (Oct 2026)](https://developer.apple.com/forums/thread/853064)
- [European Commission: decision DMA.100203, March 2025](https://ec.europa.eu/competition/digital_markets_act/cases/202523/DMA_100203_1655.pdf)
- [Android: local network permission](https://developer.android.com/privacy-and-security/local-network-permission)
- One project is described without a name or link (the Wi-Fi Direct row), and one is linked by its author's page, because this repo names no competitor or closed-source product.
- [WiFiles issue #3: Wi-Fi Direct health on major OEMs (2026)](https://github.com/felixlix45/WiFiles/issues/3)
