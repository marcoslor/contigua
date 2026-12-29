# Web client

> **Status: accepted; release 1 is built, the page is not hosted yet** (2026-12-29, #41): [specs/web.md](../specs/web.md). The spike (§11) kept it; what a real Windows or Linux computer must
> still show is listed there. Several computers at once (§5) is built (#558). Written against `origin/main` at `be67cadfd`. The living contracts stay [docs/specs/](../specs/README.md) and
> [PROTOCOL.md](../PROTOCOL.md); the commits that build this rewrite their rows.

Use the phone's apps from a browser on Windows or Linux, with nothing to install and the phone still
locked. The Mac app stays the first-class client. Clickable mockup:
[web-client/mockup.html](web-client/mockup.html).

## 1. The plan in short

- **A page we host over `https`**, talking **straight to the phone** over WebRTC data channels. A small
  server of ours introduces the two; it cannot read or alter the session.
- **The same phone session.** The browser is one more paired computer speaking protocol v4. Windows,
  input, audio, files and rate control on the phone stay as they are.
- **The same trust.** Six digits on both screens, Allow, then the phone's fingerprint or PIN. A QR only
  introduces the two.
- **Several computers at once.** Today a connected Mac keeps every other computer out, even from pairing. That
  is our design, not Android's (§5), and it goes before release 1.
- **First release:** pair, open apps in one tab, full input, sound, paste, file drop, links. Same Wi-Fi only.
- **Installable**, where the browser allows it, as Contigua or **as one phone app** with its own icon and window (§4).

## 2. Why this shape

| Option | Verdict |
|---|---|
| The phone serves the page at `http://….local` (the idea behind `tools/mdns-poc`) | **No.** Browsers switch off what we need on such a page (measured below), and anyone on the Wi-Fi could alter its code |
| The phone serves `https` with a certificate from a public authority | No. Every phone needs a public DNS name and renewals through a service of ours, its name lands in public certificate logs, and it only works on the LAN |
| WebTransport to the phone, pinned by certificate hash | No. It needs a QUIC server on the phone, new certificates at least every 14 days, and has no way through a NAT |
| TLS inside the page, through our relay | No. It would reuse the phone's server unchanged, but every byte would cross the relay, even on one Wi-Fi |
| **WebRTC data channels** | **Yes.** One stack for the direct path now and a relayed one later |

Measured in Chrome 159 on macOS, 2026-12-29, with the same page on two origins:

| | `http://contigua-demo.local` | secure origin |
|---|---|---|
| WebCodecs video and audio decoding | absent | present, H.264 and HEVC |
| WebCrypto, clipboard, service worker, Keyboard Lock | absent | present |
| P-256 public key, raw | – | 65 bytes from `0x04`: exactly the form our pins hash |
| Private key kept in IndexedDB | – | stored, not extractable |
| Data channel handed to a worker; pop-out window's canvas drawn from it | works | works |
| 16 KiB messages, unordered, 150 ms lifetime | 90 Mbit/s | 106 Mbit/s, 7 of 2000 out of order |

The channel figures are loopback in one browser: they prove the mechanism, not Wi-Fi speed.

Browser versions, from MDN's compatibility data: WebCodecs video in Chrome 94, Firefox 130, Safari 16.4;
audio decoding in Safari 26; a data channel moved to a worker in Chrome 130, Firefox 144, Safari 15;
Keyboard Lock in Chromium only.

## 3. Features

"Wire" says whether the phone already answers it.

| Feature | In a browser | Release | Wire |
|---|---|---|---|
| Pair, forget, reconnect, beside a connected Mac | whole | 1 | new, §5 and §7 |
| Home: state, battery, apps opened last, search | whole | 1 | exists |
| Install one phone app as its own app | where the browser installs apps | 1 | exists (`apps.icon`) |
| App windows: open, resize, close, several | panes in one tab, or popped out | 1 | exists |
| Phone Mirror with Back, Home, Recents | whole | 1 | exists |
| Mouse, wheel, touch, pinch, keyboard, input methods | whole; the browser keeps some shortcuts, such as Ctrl+W | 1 | exists |
| Sound | whole | 1 | exists |
| Paste into an app; Copy from Phone | on the person's key or click | 1 | exists (`text`, `clip.image.*`, `clip.pull`) |
| Clipboard pane, and copies from the phone arriving by themselves | below | 1 | exists (`clip.set`, `clip.image.*`) |
| Drop a file on an app | whole, 200 MiB as today | 1 | exists |
| Send a link; open the phone's page in a tab | whole | 1 | exists |
| Send from the phone's share sheet | a download | 2 | exists |
| Waiting for you, replies, codes, notifications | while the page is open | 2 | exists |
| Just taken; browse, download and upload phone files | in the page | 2 | exists (`fs.*`) |
| Do Not Disturb, ringer, volume, Ring Phone, Now Playing | in the page | 2 | exists |
| Install an APK; share to a chat | in the page | 3 | exists |
| Notifications with the page closed (Web Push) | off until decided, §8 | 3 | new |
| Away from home, through a relay | capped near 2 Mbit/s | 3 | new, §8 |
| Calls | when the Mac has them (#495) | later | – |

**Not in the browser:** Dock apps, Spotlight, Shortcuts, Focus sync, the Finder location, Live Text,
joining the hotspot, clipboard sync while the page is in the background, and AI agents (MCP). A page has no such power, or the
feature belongs to the Mac.

Whatever reads personal data starts off in each browser, with one switch on that browser's Settings page and
none on the phone, as on the Mac.

**Clipboard (decided 2026-12-29).** One switch, off at first, turns on two things:

- **A Clipboard pane** in the rail: the last 20 texts and images copied on the phone, or sent from this computer,
  newest first. A click copies one again. It lives in the page's memory, is gone when the tab closes or the switch goes off,
  and is never stored. This is what works in every browser.
- **Copies from the phone arrive by themselves** while the page is in front, where the browser lets a page write without
  a click (Chromium). A copy made while the page was behind is written when it comes back to the front. Elsewhere the
  new item appears in the pane with **Copy**.

**From the computer it takes one act**: pasting into an app, or **Send Clipboard** in the pane. A page cannot see the
mark password managers put on a secret, which is how the Mac app keeps one from travelling (SHARE-3), so a page that sent
every copy would send passwords too. The phone already holds back what its own apps mark as sensitive (SHARE-14). To
the phone a page with the switch on is one more computer: a copy from a Mac reaches it, and the other way round (SHARE-38).
The spike checks which browsers write without a click, and what each asks the person first.

**Windows (decided 2026-12-29).** One tab with a rail, two apps side by side, and **Pop out** for a real
window. No window is special: closing any of them leaves the rest working (§6).

## 4. A web app, not only a page

Each of these is added where the browser has it and missing without a word where it does not. Nothing in release 1
depends on them. Versions are from MDN's compatibility data.

| Use | API | Where | Release |
|---|---|---|---|
| Its own window and icon, no address bar | web app manifest | Chromium, Safari 17; not Firefox | 1 |
| Our header in the title bar | Window Controls Overlay | Chromium | 1 |
| Opening it again focuses the open window | `launch_handler` | Chromium | 1 |
| Keep the pairing when the browser clears space | persistent storage | all | 1 |
| **Keep on Top** for one app | Document Picture-in-Picture | Chromium 116, Firefox 151 | 1 |
| Shortcuts the browser keeps, such as Ctrl+W, reach the phone's app | Keyboard Lock, full screen only | Chromium | 1 |
| The screen stays on while a video plays | Screen Wake Lock | all | 1 |
| Phone Mirror and Search from the icon's menu | manifest shortcuts | Chromium, Safari 17.4 | 1 |
| Click a phone number or address, it opens on the phone | `registerProtocolHandler` (`tel:`, `geo:`) | Chromium, Firefox | 2 |
| Send to the phone from the system's share sheet | `share_target` | Chromium, where the system has one | 2 |
| Open an `.apk` with Contigua | `file_handlers` | Chromium | 3 |
| Media keys and the system's player card | Media Session | all | 2 |
| Count of what is waiting, on the icon | Badging | Chromium on Windows and macOS, Safari; not Linux | 2 |
| Notifications with Reply | service worker notifications | all; the buttons vary | 2 |

Alt+Tab under Keyboard Lock differs by system, so nothing is promised about it. The spike checks two things no
table answers: whether a pop-out of the installed app also loses its address
bar, and which shortcuts reach the page in an installed window without full screen.

### One phone app, installed

**Install** in an app's menu gives Chat its own icon in the Start menu, taskbar or launcher, and its own window with no
address bar. It is the browser's version of **Add to Dock** ([dock.md](dock.md)).

- Every app has its own address, `/a/<random id>/`, and its own manifest with that `id` and `scope`. Contigua itself lives at
  `/home/`, so no app's scope sits inside another's.
- **The server never learns which apps.** The page writes each manifest and icon on the computer, from what the phone
  sent, and the service worker answers for them. The random id is the only thing in the address, and only this browser
  knows what it stands for.
- Opening the icon opens that app alone: no home and no rail. If the phone is away, it shows Out of reach.
- Badges, media keys and notifications belong to that app's icon when it is installed.
- The person confirms each install in the browser's own dialog; a page cannot install anything itself.
- Forgetting the phone cannot uninstall the icons. Opening one then says so and offers to pair.

Tried in Chrome 159: three such apps on one origin, each reported installable under its own id with no errors, and the
server's log held only `/home/`, `/a/k7/`, `/a/q2/` and the service worker. Installing for real on Windows and Linux
is a spike item.

## 5. Several computers at once

The phone answers `busy` to a second computer. `PAIR-21` states the rule and the
[multi-phone audit](multi-phone.md) (D1, D3) gives the reason: some of the phone's parts have one owner. Android
does not ask for it. Virtual displays, encoders and input are per window, and Do Not Disturb, the ringer and volume
already belong to the service, not the session. This replaces that page's "one-slot rule stays".

**Admission.** One slot per paired computer, each running today's `SessionSlot` machine unchanged, so a computer
still replaces only its own stale session. At most **3** computers (proposed; the spike measures). `busy` then
means "full". Pairing no longer needs a free phone.

**Who owns what**

| Part | Today | Becomes |
|---|---|---|
| Displays | keyed by the window number the computer chose; two computers both start low and would collide | keyed by session and number |
| Codec choice (`setMacCodecs`) | one for the phone | per session |
| Window cap, 4 | counted per session | counted across computers, since the phone pays for every encoder; a full phone says so |
| An app open on both | Android moves an ordinary app's one task to the newest window | kept. The computer that loses it shows **On Studio Mac** and **Bring it here**. Apps that allow several windows run on both |
| Sound | one capture | each computer hears its own windows, if Android allows a mix for each (spike). Otherwise the computer used last has the sound |
| Clipboard | one listener | one listener that tells every computer with sync on |
| Notifications, Now Playing, state | one receiver | every computer that turned them on; clearing one clears it everywhere, as the phone already reports it |
| Screen held off for the Phone Mirror | one hold | one hold, released when its owner leaves |
| Active windows and power | each session overwrites the list | the union; the last session out restores the phone |
| Send to Mac on the phone | the one connected | the phone asks which, when there is more than one |

This also lets two Macs share a phone, so it is its own issue, ahead of the browser.

## 6. Architecture

```
 Browser (web/)                 Server (web/server/)             Phone
┌─────────────────────────┐    ┌──────────────────────┐    ┌──────────────────────────────┐
│ page: home, panes       │https sends the page and  │https app process                  │
│ RTCPeerConnection ──┐   │───►│ keeps one sealed card│◄───┼─ leaves its card             │
│ shared worker: v4, paths│    │ that says where the  │    │  WebGate: WebRTC, pairing,   │
│                     │   │    │ phone is             │    │  checks the browser's key    │
│ workers: decode → canvas│    └──────────────────────┘    │      │ socket pair (AIDL fd) │
└───────────┬─────────────┘                                │ shell service (UID 2000)     │
            └─── WebRTC: the page calls the phone ────────►│  SessionSlot → Session → …   │
                                                           └──────────────────────────────┘
```

**On the phone, WebRTC runs in the app process, not the shell service.** The library is C++ that parses
bytes from the network. In the app's sandbox a flaw reaches what an ordinary app reaches; at UID 2000 it
would reach the phone's screen, input and shell. The app already vouches for peers and keys to the shell
(PAIR-19), so it hands over a socket pair plus the browser's checked fingerprint. Pairing needs no second copy in the app: the
shell's own runs over the hand-over.

- The browser's connection reaches the session as one more `java.net.Socket`: `PathSocket`, over a small `PathIo` (read with a
  timeout, write, close). The session, its paths and its teardown are untouched, and `Server.handOver` gives it the gate, places and
  first message of a TCP socket after TLS (PATH-56).
- **Backpressure stays the shell's.** When WebRTC's send buffer passes a small limit, `WebGate` stops reading the
  pair, the pair fills, and `SendQueue` and `RateControl` react as they do to a slow TCP link. The library's default
  send buffer hides the backlog: in the spike it reported 0 bytes waiting while frames were a second late. It
  must be set small, as `TCP_NOTSENT_LOWAT` is for TCP: 64 KiB there and a 32 KiB limit in `WebGate` (§7, round 2).
- With no browser paired there is no `WebGate`, no open port and no loaded library.
- With one paired, the app listens on one UDP port of its Wi-Fi address and holds no connection. This is a **third exception**
  to "no session, no work" in ARCHITECTURE; its battery cost is still to be measured.

**In the browser:** TypeScript, plain DOM, no framework.

- `web/core` is pure: frame codec, path layer, state machines. It runs the shared
  `protocol/vectors/`, so it is the fourth implementation held to that corpus.
- **One session for every window of the browser.** A shared worker holds the session: codec, numbering, replay. Browsers
  allow WebRTC only in a window, so one window, the **carrier**, holds the connection and passes its bytes on. Each window
  decodes and draws its own app in its own worker.
- **When the carrier closes, another window takes over.** It connects and joins the same session as a new path, which v4
  already allows for 30 s, and the shared worker replays what was not acknowledged. Tried in Chrome 159 with a stand-in
  peer at 9 Mbit/s: 31 ms and no missing message. Real Wi-Fi adds the time WebRTC needs to connect.
- **The identity key stays in the windows.** Safari's shared workers can neither store a `CryptoKey` nor be handed one. A window
  makes the key, keeps it once paired, and the window that lends the connection signs for it. Only a key that is to be forgotten
  lives in the shared worker.
- When the last window closes, the session ends as if the Mac app had quit.
- The look is [one-look.md](one-look.md): the same colours, words, shapes and home.

**The server** (`web/server/`, [MEET.md](../MEET.md)) sends the page and keeps, for each browser, one sealed card with the phone's
address, which the phone writes when that changes. A page that finds the phone where it last was does not ask it. It is a Cloudflare
Worker with one small object for each card, and runs on any computer with Cloudflare's own tool. It is not the relay of [REMOTE.md](../REMOTE.md), which would carry a session's bytes.

### States

Two pure machines, with their tables in the specs: [the carrier](../specs/web.md#states-and-events) in the browser and
[the gate](web-client-spec.md#states-and-events) on the phone.

## 7. Protocol

### Three channels, one session

| Channel | Setting | Carries |
|---|---|---|
| `ctl` | ordered, reliable | a byte stream of today's frames: JSON, input, files, `RELIABLE`, `ACK` |
| `video` | ordered, reliable | `VIDEO_CONFIG`, `VIDEO_CHUNK` |
| `audio` | unordered, lifetime about 60 ms (not yet tried) | `AUDIO_FRAME`; `AUDIO_CONFIG` goes on `ctl` |

Separate channels so that a late picture never holds back a key press. A lost connection is a lost path: the browser
joins the same session again inside the 30 s grace.

**Why video is ordered and reliable.** #41 leaned towards no resends and the first draft of this page towards a 150 ms
limit. The spike's first round, 2026-12-29, tried all three from a locked, sleeping phone to Chrome 159 on a Mac over
Wi-Fi: made-up frames, 8 Mbit/s, 60 a second, loss added by a relay, two runs of 7 to 8 s each (without
loss, one of 4 s).

| Loss | Channel | Frames shown a second | Broken pictures | Delay, median / 95th |
|---|---|---|---|---|
| none | 150 ms limit | 60 | 0 | 11 / 22 ms |
| 0.5 % | no resends | 21, 24 | 15, 9 | 26–36 / 191–388 ms |
| 0.5 % | 150 ms limit | 57, 60 | 1, 0 | 18–20 / 125–127 ms |
| 0.5 % | **ordered, reliable** | 60, 60 | 0, 0 | 17 / 117–121 ms |
| 2 % | 150 ms limit | 28, 24 | 4, 7 | 45–76 / 214–251 ms |
| 2 % | **ordered, reliable** | 51, 51 | 0, 0 | 517–609 / 1116–1245 ms |

The delay is from sending to a complete frame, without encoding or drawing. At 2 % the reliable channel carried 6.8 of
the 8 Mbit/s and fell behind, because this sender never lowers its bitrate.

**Round 2: the phone's own queue and rate control, and real video** (2026-12-29). The same phone and Mac, the phone awake. The
real `SendQueue`, `QueueDelayMeter`, `RateControl` and `QualityAdaptation` feed a local socket; a stand-in for `WebGate` reads
it into the channel and stops reading while 32 KiB wait. The library's send buffer is set to 64 KiB.

| Loss | Frames | Runs | Shown a second | Delay, median | Delay, 95th |
|---|---|---|---|---|---|
| 0.5 % | made up, 8 Mbit/s | 2 of 40 s | 60 | 18–19 ms | 155–216 ms |
| 2 % | made up, from 8 Mbit/s | 11 of 25–40 s | 58–61 | 14–77 ms | 164–568 ms |
| none | real | 40 and 50 s | 60 | 39 ms, to drawn | 92–136 ms |
| 0.5 % | real | 60 s | 60 | 45 ms, to drawn | 361 ms |
| 2 % | real | 3 of 40–60 s | 55–57 | 52, 62 and **774 ms**, to drawn | 408–2007 ms |

"Real" is a scrolling 1080 × 1920 picture through the phone's hardware H.264 encoder at up to 8 Mbit/s, decoded with WebCodecs in Chrome 159
and drawn, timed from the phone drawing it to the browser drawing it. No picture broke in any run.

- **Ordered and reliable stays.** After a bad spell the rate control settles at 3 to 5 Mbit/s and the delay at about 14 ms.
- **The library's default buffers are a risk.** With them and no rate control, one of two runs at 2 % fell 2 s behind and
  stayed there. No run with the small buffer and the rate control on made-up frames did.
- **2 % is uneven.** A resend that is itself lost stops the picture for up to 3 s, and one real run of three missed the gate. A 50 ms resend timer
  instead of 200 ms made no clear difference; H-TCP congestion control was worse in its one run.
- **Not explained:** one real run without loss stopped after 40 of its 60 s. The next was whole.
- Decoding took 3 ms a frame. Firefox 162 and WebKit 27, on the Mac, drew the same video at 60 a second, 38 and 41 ms after the phone, in one
  8 s run each.

### Wire changes

| Change | Why |
|---|---|
| `hello` gains `client: "mac" \| "web"` | the phone's list of computers |
| `window.closed` gains `reason: "moved_to_computer"` with `name` | "On Studio Mac" |
| `error busy` means the phone is full, never "someone else is here" | §5 |
| `too_many_windows` also when other computers hold the windows | §5 |
| new `web.auth`, both ways, before `hello` | proves each identity key on this connection; the phone's also carries the key for later cards and calls when it is about to pair |
| new `error pair_not_local` | §8 |

Everything lands in PROTOCOL.md, `schema.json`, the vectors and the fake phone in the same change.

### Meeting and proving

1. The page makes a P-256 key pair once, and for each invitation a 128-bit key, good for 2 minutes.
2. The QR is `https://<site>/p#k=<that key>`. The phone's **own camera** opens it in Contigua
   as an app link: no camera permission and no scanner library, which is what #384 removed. What follows
   `#` never reaches a server when a browser opens it.
3. The phone leaves a card for the page: its address on the Wi-Fi, a port and its DTLS certificate's hash, sealed with a key that
   comes from `k`. **The page then calls the phone**: it writes the phone's WebRTC answer itself from the card, and never sends its
   own offer anywhere. The call's name proves that the caller knows `k`. The phone takes the DTLS client role: Chrome's first message as a client is split over several packets, and Mbed TLS 3.6.4
   as the server refuses that.
4. DTLS comes up, the page's certificate made for this connection only. Each side sends `web.auth`: its identity public key and a
   signature that covers both DTLS fingerprints, its role and who it is for (WEB-6).
5. The app hands the proved connection to the shell service (PATH-56), and a new browser runs **today's code flow unchanged** there,
   with one input swapped: browsers do not expose the TLS exporter, so a hash of the two DTLS fingerprints takes its place (WEB-8).
6. The phone pins the browser. Later cards and calls use a key it sent in its own `web.auth`, never the QR's (WEB-9). The
   page keeps the card, so it calls again with no QR, no prompt and no server.

The exact values, and the review of what each one protects against, are in [web-client-spec.md](web-client-spec.md#security-review-of-the-exchange).

## 8. Security

Each layer has one job, so a failure in one does not open another:

| Layer | Job |
|---|---|
| Sealed cards (AES-256-GCM) and a call's name | hide addresses from our server, and keep strangers' bytes away from the WebRTC library |
| `web.auth` against the pin | decide who the peer is |
| Six digits, Allow, fingerprint or PIN | decide who may become a peer |
| DTLS | encrypt the session, end to end, relayed or not |

| Threat | Answer |
|---|---|
| Our server, or someone who takes it over | sees internet addresses, and when a card is written or waited for; never hears of a call, and cannot read or join a session |
| **Whoever controls the page's code** | **not solved, only reduced.** Bad code from our site can do what the person can while a tab is connected. No third-party code, a strict content policy, builds that can be reproduced from the public source, publishing only from a tagged release the maintainer approves, and self-hosting |
| A stranger tricks someone into scanning the stranger's QR | **pairing works only on a direct path to a local address, judged by the phone.** Then the digits, Allow and the fingerprint. The cost: networks that keep devices apart cannot pair |
| A shared or borrowed computer | **Forget when I close this** keeps the key in memory only, and the phone forgets the browser when that session ends |
| A stolen laptop | Forget on the phone, as for a Mac; it takes effect at once |
| Malware in the browser or on that computer | as on a Mac: it can act as that computer. "Not extractable" stops page code from copying the key, not malware from reading the profile |
| Flooding the phone's port | from the Wi-Fi alone; what names no call is dropped before WebRTC, unanswered, and 3 calls at most are tried at once |

The phone stays locked, and nothing here wakes or unlocks it. Logs keep to ids, counts, sizes, states,
durations and codes; an invitation, a key, an address or a browser's name is never logged.

**Rules this changes,** accepted by the maintainer (2026-12-29):

- AGENTS "Mutual TLS with pinned keys" and PROTOCOL "TLS 1.3 only": the browser's path is **DTLS at the version the
  browser negotiates**, with pinned keys proved inside it. The Mac's path does not change.
- ARCHITECTURE "LAN only": pairing, and finding a phone whose address changed, need the internet even with both on one Wi-Fi.
- ARCHITECTURE "No session, no work": one listening UDP port while a browser is paired.

**Where the page lives.** `web.contigua.app` for the page and its server, apart from any future
site on `contigua.app`, so a flaw there cannot reach a phone. Cloudflare Workers hosts both, since the domain's DNS is
already there. Cloudflare joins the parties trusted with the page's code. The
host must send our response headers: only a header can stop other sites from framing the page, and GitHub Pages sends
none of ours, which rules out that idea from #41.

**Web Push (release 3)** could deliver notifications with the page closed. The phone would send them, encrypted for that
browser, through the browser maker's push service, which sees when and how much but not what. It is the
one feature here that sends personal data over the internet, so it needs its own yes.

**Away from home (release 3)** adds a TURN relay carrying the same encrypted packets. At today's 8 Mbit/s
cap an hour is 3.6 GB; at the roadmap's 2 Mbit/s it is 0.9 GB. That is a running cost, so it is off until
there is a decision on who pays.

## 9. New dependencies

| What | Where | Note |
|---|---|---|
| libdatachannel, with libjuice, usrsctp and Mbed TLS | phone | C++, MPL 2.0; the repo's first native code, so the NDK joins the toolchain |
| TypeScript, esbuild | `web/` | build only; the page ships no third-party code |
| Playwright | tests | Chromium, Firefox and WebKit in CI |
| wrangler | `web/` | Cloudflare's own tool: runs the server in the tests, and publishes it |

## 10. How it is proved

| Tier | What |
|---|---|
| 0–1 | `web/core` against `protocol/vectors/`; every row of the state tables; K1 for `WebGate` and the slot |
| 2 | the page in three browser engines against the fake phone, through a small bridge built from the phone's own native code; faults from `tools/pdpathfault` and `tools/netem` |
| 4 | the emulator: a locked phone, app windows, a fake Mac and a browser connected together |
| 5 | a real phone with a real Windows and a real Linux machine |

## 11. Order of work

Each row is one issue and at least one pull request. The requirements, [web-client-spec.md](web-client-spec.md) (`WEB`), go through
the spec review before any product code.

| # | Piece | Size | Done when |
|---|---|---|---|
| 0 | **Spike**, thrown away after | M | the gates below have numbers |
| 1 | Spec, threat model, rule changes | S | reviewed and accepted |
| 2 | `PathSocket` and `Server.handOver` (#561) | S | every existing check passes unedited, and a session runs over something that is not TCP |
| 3 | Several computers at once (§5), phone and Mac | L | two computers use different apps together, and one leaving disturbs nothing on the other |
| 4 | The server | M | it holds up against malformed and flooding clients |
| 5 | `WebGate`, pairing, the browser in the phone's list | L | a browser pairs, reconnects and is forgotten |
| 6 | `web/core` and the bridge | L | vectors and fault arms pass |
| 7 | The page: home, panes, pop-out, installed apps, input, sound, paste, drop | L | release 1 on a real Windows and Linux machine |
| 8 | Release 2 features, one switch each | L | one pull request per row of §3 |
| 9 | Relay | M | after the cost decision |

Piece 3 is useful alone: two Macs have the same problem today. It is also the riskiest change to code people
already use, so it lands before any browser code depends on it.

**Spike gates (proposed limits).** On a real phone, on Wi-Fi, from Windows and Linux, in Chrome and Firefox:

- 60 s of scrolling at 8 Mbit/s: at least 55 frames a second shown. **Met on macOS**, headless.
- Capture to shown, median: at most 30 ms above the Mac app on the same network.
- At 0.5 % loss: no more than one broken picture in 30 s. **Met:** none.
- First picture within `first_frame_ms` (1500 ms).
- With the phone locked and idle for an hour: still reachable, and the battery cost of the open connection measured.
- The phone app grows by at most 5 MB for arm64. **Met:** libdatachannel 0.25.0 with Mbed TLS 3.6.4 is 3.95 MB stripped,
  1.4 MB compressed.
- At 2 % loss with the phone's own rate control: the median delay stays under 100 ms. **Met with made-up frames in every
  run; with real video in two of three** (§7).
- Two computers with two moving windows each: frame rate, heat, and whether each can have its own sound.
- One phone app installed on Windows and on Linux, opened with no other Contigua window; then the carrier closed under load.
- What each browser asks before it lets a page reach the local network. **Chrome 159: nothing.** A page on a public site
  connected to a local address with no prompt. A feature flag, off by default, puts WebRTC behind Chrome's `local-network`
  permission, and Firefox has [the same change open](https://bugzilla.mozilla.org/show_bug.cgi?id=1969916) with no version. So the
  page asks the Permissions API and explains the prompt before it appears, where there is one.

Both rounds (§7) ran on macOS, with the phone and the Mac on one Wi-Fi. They settle the channel, the library, the buffers, the
three browser engines and the video. **Not settled**, because no Windows or Linux computer is at hand or because it needs the real
`WebGate`: hardware decoding and shortcuts on those systems, a side by side with the Mac app, an installed app in a real Start menu, the locked
phone's battery over an hour, and two computers' heat and sound. Each is a "done when" of the piece that builds it. If the
picture fails there, try the RTP track before giving up on WebRTC.

## 12. Open questions

Decided by the maintainer, 2026-12-29: one tab with Pop out; several computers at once, ahead of the browser; single phone
apps installable; the native WebRTC library in the phone app; TypeScript, esbuild and Playwright for the page;
`contigua.app`, on Cloudflare; the page calls the phone, with a card kept by a Worker in place of a server that introduces the two (#602).

- `[NEEDS CLARIFICATION]` **Web Push**, for release 3.
- `[NEEDS CLARIFICATION]` **Self-hosted pages:** app links work only for our domain. Another host needs a second way in,
  such as typing a code on the phone.
