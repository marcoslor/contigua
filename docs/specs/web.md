# Web client

Prefix: `WEB`. Owner docs: [web-client.md](../design/web-client.md) (why this shape, the measurements, later releases), [the mockup](../design/web-client/mockup.html), [one-look.md](../design/one-look.md), [PROTOCOL.md](../PROTOCOL.md) "Browsers", [MEET.md](../MEET.md), [THREAT-MODEL.md](../THREAT-MODEL.md). Last reviewed: 2026-12-29, against `main`.

The page's e2e runs against a stand-in for the phone in a browser (`web/e2e/phone.ts`), in Chrome, Firefox and WebKit; it cannot listen, so the test hands it the call; the phone's real app is played against Chrome on an emulator (`tools/emulator/web.sh`). A real phone was tried with a Mac before the direct call (#603) and not since; no Windows or Linux computer has been, and the page is not hosted yet. Why the exchange is safe: [web-client-spec.md](../design/web-client-spec.md).

## Purpose

A person at a Windows or Linux computer opens a page, points their phone at it once, and uses the phone's apps in the browser while the phone stays locked. Nothing is installed. The page is one more paired computer: it speaks protocol v4 to the same server on the phone, and everything the phone promises a Mac it promises a browser. This spec is release 1, on one Wi-Fi: pairing, home, apps in one tab, Phone Mirror, input, sound, clipboard, file drops, links and installing. "Computer" here means a paired Mac or a paired browser.

## User stories

| ID | Priority | Story |
|---|---|---|
| WEB-S1 | P1 | As a person at a computer that is not a Mac, I want to open a page, point my phone at it and compare a code, so that I use my phone's apps with nothing to install. |
| WEB-S2 | P1 | As a person, I want the page to connect by itself the next time, with my phone locked in my pocket, so that pairing is once. |
| WEB-S3 | P1 | As a person, I want several apps open in one tab, side by side or popped out, so that my browser stays tidy. |
| WEB-S4 | P1 | As a person, I want to type in my language, click, scroll, hear and paste as in any page, so that nothing has to be learnt. |
| WEB-S5 | P1 | As a person, I want nobody but me to be able to use my phone from a browser, our own server included, so that I can trust the page. |
| WEB-S6 | P2 | As a person at a borrowed computer, I want everything forgotten when I close the page, so that I leave nothing behind. |
| WEB-S7 | P2 | As a person, I want one phone app installed with its own icon and window, so that I open it like any other app. |
| WEB-S8 | P2 | As a person who also has a Mac, I want both connected together, so that I never disconnect one to use the other. |

## Requirements

### Finding the phone

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-1 | WHILE the page knows no phone THE page SHALL show "Scan with your phone", a QR and "Forget when I close this" (off). The QR SHALL hold `https://<page host>/p#k=<key>`: a 128-bit key made in the page, after the `#`, which a browser sends to no server. A key SHALL be good for 2 minutes. While the page is visible the QR SHALL be replaced before it expires; a hidden page SHALL make none. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts` (the QR) |
| WEB-2 | WHEN the person points the phone's own camera at the QR and opens the link THE phone's app SHALL take it as a verified app link, with no camera permission and no scanner of its own. IF Allow connections or Allow new pairings is off THEN it SHALL say so with the switch, and send nothing. IF the app is not installed THEN the same address SHALL be a page that says where to get it and does nothing else. | `WebInvitesTest` (`WEB-2`…), `MeetClientTest`; screenshots `web_*`; emulator `tools/emulator/web.sh` (the link given to the app); the page without the app: `web/app/phone.html`. The verified link itself needs the page at its address (`/.well-known/assetlinks.json`): untested until it is hosted |
| WEB-3 | THE phone SHALL tell a browser where it is with one sealed card (PROTOCOL "The card"): AES-256-GCM with a key derived by HKDF-SHA-256 from the key the two share, a random 96-bit nonce, and the box's id as associated data. A card that does not open, breaks a rule, or names another certificate than the one a paired browser keeps SHALL be dropped. No other word of either end SHALL pass through the server. | `WebVectorsTest`, `WebGatesTest`; `web/test/web.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-4 | A card SHALL carry one address, one UDP port and one SHA-256 DTLS fingerprint, each checked against a strict form and length; neither end SHALL ever send an SDP text, and each SHALL build what its own library needs itself. | `WebVectorsTest`; `web/test/web.test.ts` |
| WEB-5 | THE browser SHALL call the phone, with a new DTLS certificate and a new name for every call. The phone SHALL show browsers one certificate, made with its identity and replaced with it, and SHALL answer a call's name once. A connection SHALL be negotiated once, so the two fingerprints a proof covers are the connection's for its whole life, and no two calls share them. | `WebGateMachineTest`, `WebGatesTest`; review of `rtc.cpp` (one connection for each name) and `web/app/rtc.ts` |
| WEB-6 | WHEN the channels are open THE two ends SHALL each send `web.auth` first, and accept nothing else before the other's: the end's P-256 identity key (65 bytes) and an ECDSA SHA-256 signature over `"contigua-web-auth-v1"`, the sender's role, the browser's DTLS fingerprint, the phone's DTLS fingerprint and the 32-byte SHA-256 of the receiver's identity key, or, on a call made by an invitation, 32 bytes derived from the QR's key. An end SHALL take the fingerprints from its own connection, never from the message. IF the signature fails, the role is the reader's own, or the key is not the pinned one THEN the end SHALL close and say nothing. | `WebVectorsTest`, `WebGatesTest`; `web/test/web.test.ts`, `connection.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-7 | THE phone SHALL accept a browser it does not pin only on the first call made with the key of an invitation that is open, and only when the browser's address is on the link of a Wi-Fi or Ethernet network of the phone's, judged by the phone. Otherwise it SHALL answer `pair_not_local` where the key was right, and close. IF that, or no call has come within 20 s of the scan, THEN both ends SHALL show "Join the same Wi-Fi". | `WebGateMachineTest`, `WebGatesTest`, `WebVectorsTest` (what is on the link); e2e `web/e2e/page.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-8 | WHEN an unpinned browser has passed WEB-6 and WEB-7 THE pairing SHALL be the Mac's, unchanged (PAIR-3 to PAIR-6, PAIR-42, PAIR-45): the same commitment, nonces, six digits, Allow, fingerprint or PIN, timeout and cooldown. The one input that differs SHALL be the exporter, which browsers do not offer: its 32 bytes SHALL be `SHA-256("contigua-web-bind-v1" ‖ browser DTLS fingerprint ‖ phone DTLS fingerprint)`. The phone SHALL name the browser and the system, such as "Firefox on Linux". | `WebVectorsTest`, `WebGatesTest`, `PathSocketTest`; `web/test/web.test.ts`, `connection.test.ts`, `web/e2e/page.test.ts`; emulator `tools/emulator/web.sh` (the same digits on both) |
| WEB-9 | THE phone's `web.auth` to a browser it is about to pair SHALL carry a fresh random 256-bit key. The browser SHALL keep it with the phone's card and, as its pin, the phone's identity, only after `pair.ok`; the phone SHALL keep it with the pin. Every later card and call SHALL use it, never the QR's key, so a photograph of the QR opens nothing later. | `WebGatesTest`, `WebInvitesTest`; `connection.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-10 | WHILE no browser is paired and no invitation is open THE phone SHALL listen for none, SHALL load no WebRTC library and SHALL do no work for this surface. WHILE one is paired and connections are on THE app SHALL listen on one UDP port, on the address of its Wi-Fi or Ethernet alone, SHALL say nothing to a packet that is not a call from a browser it knows, and SHALL hold no connection to any server. It SHALL write its card for each paired browser only when its address or port is no longer the card's, or the card is 30 days old; a browser that is to be forgotten gets none. | `WebDoorMachineTest` (the door and the card), `WebGatesTest`, `WebInvitesTest`, `DeckViewModelTest` (Forget all closes the door); emulator `tools/emulator/web.sh` (no library and no port before the first browser, none after the last) |
| WEB-11 | WHEN the page opens and knows a phone THE page SHALL call it at the address of its last card, with no QR, code, prompt or server, also while the phone is locked, showing "Reaching…" once 0.7 s have gone by without it. IF no answer has come within 1.5 s THEN it SHALL also ask the server for a newer card and call the address in it. IF it cannot connect THEN it SHALL show "Out of reach" with Try Again and SHALL keep trying after 1, 2, 4, 8 and then every 15 s while a window of it is visible, and at once when a newer card comes. | e2e `web/e2e/page.test.ts` (with the server gone; with an address that changed); `web/test/connection.test.ts`, `carrier.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-12 | WHEN the phone refuses THE page SHALL say it in the Mac's words (PAIR-13) with at most one button, and never a code: connections off, the phone full, another pairing running, or a version that does not match. | e2e `web/e2e/page.test.ts`; `web/test/transfers.test.ts` |
| WEB-13 | WHEN the person forgets the browser on the phone THE phone SHALL end its session within 5 s (PAIR-20, PAIR-30), delete its pin and key, take its card from the server, and answer its calls no more; the page SHALL go back to WEB-1 and delete what it kept. Forgetting the phone in the page SHALL delete the same there and tell the phone, which SHALL forget the browser. | `PathSocketTest`, `WebGatesTest`; `web/e2e/page.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-14 | THE page SHALL keep on the computer only, for each phone, an identity key of its own (not extractable), the phone's pin, id and name, its last card and the key they share, its settings, and the name and icon of each app the person installed, and, in the tab alone, that it was in touch. WHERE "Forget when I close this" was on it SHALL keep them in memory alone, and the phone SHALL forget the browser when that session ends, its 30 s grace included; reloading the last window then means pairing again. | `PathSocketTest`, `WebInvitesTest`; `web/e2e/page.test.ts`; emulator `tools/emulator/web.sh` |
| WEB-15 | THE phone SHALL list paired browsers with the Macs, by the same rules (PHONE-9, PHONE-18), and count them against the same 3 places (PAIR-43). The page and every sentence that covers both SHALL say "computers": Your Computers, Forget all, "Connected to 2 computers". | `WebInvitesTest`, `DeckPairedRowsTest`, `HomeScreenTest`, `OngoingNotificationServiceTest`; screenshot `home_macs_light` |
| WEB-16 | WHERE the browser asks before a page may reach the local network THE page SHALL read that permission before it connects and, while the answer is still open, SHALL first show one line, "Your browser will ask to reach your phone", with Continue. IF it was refused THEN the page SHALL say where to change it. A browser that asks nothing SHALL show none of this. | e2e `web/e2e/page.test.ts` |

### One session, many windows

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-17 | ALL windows of one browser SHALL share one session with the phone. One window, the carrier, SHALL hold the connection; WHEN it closes or fails another SHALL join the same session as a new path within its 30 s grace (PATH-3, PATH-6), and no reliable message SHALL be lost or repeated. WHEN the last window closes THE session SHALL end as when the Mac app quits. | e2e `web/e2e/page.test.ts`; `web/test/carrier.test.ts`, `connection.test.ts`, `apps.test.ts` |
| WEB-18 | THE session SHALL be protocol v4 on three channels: `ctl` (ordered, reliable) with everything but media; `video` (ordered, reliable) with `VIDEO_CONFIG` and `VIDEO_CHUNK`; `audio` (unordered, 60 ms lifetime) with `AUDIO_FRAME`. The `hello` SHALL carry `client:"web"`, the codecs the browser says it decodes in hardware and `videoChunks:true`. | `web/test/connection.test.ts` |
| WEB-19 | THE phone SHALL let at most 64 KiB wait in the library and SHALL stop reading the session while 32 KiB wait for the channel, so the phone's queue and rate control see the link (PATH-43, PATH-47). At 2 % loss the median delay of a moving picture SHALL stay under 100 ms. | `WebGatesTest` (a full library stops the reading); emulator `tools/emulator/web.sh` (a minute of a moving app); at 2 % loss: the spike, 2026-12-29 (web-client.md §7) |
| WEB-20 | WHILE nothing of an app's picture is visible, its pane covered or its window hidden, THE page SHALL pause that stream (`window.pause`), and resume it with a new picture when it shows again. Sound SHALL go on. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts` |

### The page

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-21 | THE home SHALL show the state in its colour and word (one-look.md), the phone's battery, the apps opened last and a search over all apps; it SHALL come in once and whole, waiting at most 0.5 s for the phone's battery and apps, and what changes on it later SHALL NOT make it come in again; a tab reloaded in touch SHALL keep its colour from the first picture; typing SHALL start the search, the arrows SHALL move through the results, Enter SHALL open the marked one and Esc SHALL clear. | e2e `web/e2e/page.test.ts` |
| WEB-22 | WHEN the person opens an app THE page SHALL show it as a pane that fills the tab, add its icon to the rail and make it the pane keys go to; opening one that is open SHALL show it. The rail SHALL hold Home and every open app, with the shown ones marked. **Side by side** SHALL show two; the phone SHALL lay each app out for its pane's size. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`, `pane.test.ts` |
| WEB-23 | WHEN the person chooses **Pop out** THE app SHALL move to a window of its own with **Put back**, without starting again; closing that window SHALL close the app; closing any other window SHALL leave it running. IF the browser blocks the window THEN the pane SHALL stay and say so. WHERE the browser has it, **Keep on Top** SHALL put one app above other windows. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`; Keep on Top untested |
| WEB-24 | WHILE an app opens THE pane SHALL show the Mac's opening cover (WIN-65); IF the phone has no room, or another computer took the app, THEN the pane SHALL stay under the cover with the same sentence and button as on a Mac (WIN-32, WIN-93), and SHALL never take an app back by itself (WIN-94). | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`, `transfers.test.ts` |
| WEB-25 | THE Phone Mirror SHALL open from Home and the rail as a pane with Back, Home and Recents and its own aspect; WHILE the phone's screen is off it SHALL show the same cover as the Mac's (MIRROR-6). A page SHALL never wake or unlock the phone. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts` |
| WEB-26 | WHERE the browser installs web apps THE page SHALL offer **Install** for Contigua and for each app. An app SHALL have its own name, icon and address (`/a/<random id>/`), and its window SHALL hold that app alone, with no home or rail. The server SHALL never receive an app's name, icon or package. IF the phone was forgotten THEN an installed app SHALL say so and offer to pair. | e2e `web/e2e/page.test.ts`; the browser's own install untested |
| WEB-27 | WHERE a browser lacks something in this section THE control SHALL be absent, with no gap and no message; WHERE it lacks WebRTC data channels, WebCodecs video, H.264 or shared workers the page SHALL say "This browser can't show your phone" before any QR and name ones that can. WHERE only sound decoding is missing the page SHALL say so once in Settings. | e2e `web/e2e/page.test.ts` |

### Input, sound and moving things

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-28 | WHILE a pane has the keyboard its keys and pointer SHALL belong to the phone's app: a click a touch at the same point, the wheel a `SCROLL`, touch and pinch the same gesture, Esc one Back, Ctrl+A, C, X, Z and F the app's own, Tab, Enter and the arrows keys. **Ctrl+Alt+Home** SHALL take the keyboard back to the page, and every pane's bar SHALL name it. Shortcuts the browser keeps, such as Ctrl+W, SHALL stay the browser's, except in full screen, WHERE Keyboard Lock exists, which the bar's **Full Screen** starts. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts` |
| WEB-29 | THE page SHALL accept text from input methods, dead keys and emoji pickers, showing it beside the pointer's field while it is composed and sending only the finished text (`text`, WIN-80, WIN-82). Lost focus, a dropped link or Esc SHALL drop unfinished text and send nothing. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts`; a real input method untested |
| WEB-30 | THE page SHALL play the phone's sound as the Mac does (MEDIA-21, MEDIA-22), with one Sound switch. WHERE the browser holds sound until a click the page SHALL start it with the click that opened the app, and SHALL show the switch as off until sound really plays. | e2e `web/e2e/page.test.ts` (Chrome); `web/test/transfers.test.ts` |
| WEB-31 | WHEN the person pastes in a pane THE page SHALL send that text or image to the app, with no permission asked; **Copy from Phone** SHALL bring what the app copied (`clip.pull`). Both are the person's act and SHALL need no switch. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts`, `transfers.test.ts` |
| WEB-32 | THE page's Clipboard switch SHALL be off at first. WHILE it is on THE page SHALL list the last 20 texts and images copied on the phone or sent from this computer, newest first, a click copying one again, in memory only, gone when it goes off or the last window closes; and WHILE a window is in front, and the browser allows it without a click, a copy on the phone SHALL reach the computer's clipboard by itself. A copy on the computer SHALL go to the phone only by a paste or **Send Clipboard**. | e2e `web/e2e/page.test.ts`; `web/test/transfers.test.ts` |
| WEB-33 | WHEN the person drops files on a pane THE page SHALL highlight it, send them as the Mac does (PROTOCOL "Drop Mac → phone"), show the progress and Cancel, and say why a refused one was refused. | e2e `web/e2e/page.test.ts`; `web/test/transfers.test.ts`, `connection.test.ts` |
| WEB-34 | THE page SHALL open a pasted or dropped web address on the phone, and SHALL open the phone's current page in a new tab, by the Mac's rules (PROTOCOL "Links", "Current webpage"). | e2e `web/e2e/page.test.ts`; `web/test/transfers.test.ts` |

### The server and the page's code

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-35 | THE server SHALL do one thing beside sending the page: keep one sealed card in a box, and hand it to who waits there. It SHALL keep an invitation's card 2 minutes and a paired browser's 90 days after it was last written, and nothing else; it SHALL never see a card's content, a call, an app, a name or a session's bytes. Our code SHALL log nothing. | `web/e2e/server.test.ts`; review of `web/server/worker.ts` |
| WEB-36 | THE server SHALL refuse a card over 1 KiB, a writer whose token is not the box's, a second card for an invitation, and more than 30 waits or 10 writes a minute from one address (the wire: [MEET.md](../MEET.md)). THE phone SHALL try at most 3 connections at once, end one that has not proved itself in 15 s, and let at most 16 packets wait to be judged. | `web/e2e/server.test.ts`; `WebGateMachineTest`, `WebGatesTest` |
| WEB-37 | THE page SHALL load no code, font or image from another site, SHALL be sent with a content policy that allows its own files and the server alone and with a refusal to be framed, and SHALL be published only from a tagged release the maintainer approves, whose files anyone can build again and compare. | e2e `web/e2e/page.test.ts`, `server.test.ts`; publishing untested (#565) |
| WEB-39 | WHERE the browser has them THE page SHALL ask it to keep the pairing when space runs low, once a phone is paired; SHALL keep the computer's screen on while the phone plays sound in a visible pane; and, installed, SHALL draw its header in the title bar, focus the open window when opened again and offer Phone Mirror and Search in its icon's menu. | e2e `web/e2e/page.test.ts`; the title bar and the lit screen untested |
| WEB-38 | THE page SHALL report nothing about its use. Its own log SHALL stay in the page, follow the rules for logs (AGENTS.md) and leave only when the person exports it. | e2e `web/e2e/page.test.ts` |

## States and events

### The gate, on the phone, one for each connection

A pure machine in the app's process. "Hand over" is `Server.handOver` (PATH-56); from there the session is the phone server's.

| State | Event | Next, and what it does |
|---|---|---|
| – | a call named with a paired browser's key, fewer than 3 trying | Connecting(paired) |
| – | the person scans a browser's QR | Awaiting; the card goes to the server |
| – | any other packet, a name that was called before, or 3 trying | dropped, with no answer |
| Awaiting | a call named with its key | Connecting(invited); the key is used up |
| Awaiting | 20 s | Closed; "Join the same Wi-Fi" |
| Awaiting | the card could not be left, or the person cancels | Closed |
| Connecting | all three channels open | Proving; sends `web.auth` |
| Proving | a valid proof by the pinned browser whose key named the call | HandedOver |
| Proving | a valid proof, invited, not pinned, on a direct path | HandedOver, with the pairing secret of WEB-8 |
| Proving | a valid proof, invited, not pinned, not on a direct path | Closed; `pair_not_local` |
| Proving | a valid proof, invited, by a browser already pinned | HandedOver; paired as it was |
| Proving | anything else as the first message, or a proof that fails | Closed, silent |
| Connecting, Proving | 15 s | Closed |
| HandedOver | the channel fails, or the phone server closes | Closed |
| any but Closed | connections off, this browser forgotten, or the app's identity gone | Closed |
| Connecting, Proving, HandedOver, Closed | another packet with this name | the connection's own, or ignored |

### The door, one on the phone

Wanted WHILE connections are on and a browser is paired or an invitation is open. "The address" is the phone's on Wi-Fi or
Ethernet, IPv4 if there is one.

| State | Event | Next, and what it does |
|---|---|---|
| Closed | wanted, with an address | Open; loads the library and listens there, on the port it had last |
| Closed | wanted, no address | Closed |
| Open | the port is taken | Closed for 1 s, then Open on it once more; if it still is, 5 s, 30 s, then 5 min, each time on another port |
| Open | another address, or another network | Open there; the connections there were end |
| Open | no address, or no longer wanted | Closed; the connections there were end |

### The card, one on the phone for all paired browsers

| State | Event | Next, and what it does |
|---|---|---|
| Still | the door opened, or a browser was paired | Settling, 2 s |
| Settling | another change | Settling, 2 s from now |
| Settling | 2 s | Writing; writes each card that is out of date, and says nothing if none is |
| Writing | written | Still; Settling if something changed meanwhile |
| Writing | failed | Waiting, 5 s, 30 s, 2 min, 10 min, then every hour |
| Waiting | its time | Writing |
| Waiting | another change | Settling, 2 s |
| any | the door closed | Still |

### The carrier, one for each browser, in its shared worker

| State | Event | Next, and what it does |
|---|---|---|
| None | a window opens, a phone known | Dialling, with that window |
| None | a window opens or closes, no phone known | None; the window is counted |
| None | a phone becomes known: paired, or a scan has begun a pairing | Dialling, with the first open window; None if there is none |
| Dialling | connected, the session still in its grace | Carried; joins it and replays |
| Dialling | connected, no session | Carried; a new session, the open apps opened again with `take:false` |
| Dialling | failed, or that window closes | Dialling with another window, after the backoff; None if there is none |
| Dialling, waiting to try again | a newer card came | Dialling, at once |
| Dialling | 30 s since the last connection | Dialling, for a new session; a try under way is replaced |
| Dialling, Carried | another window opens | unchanged; it joins the worker |
| Dialling | a window that is not dialling closes | unchanged; its apps close |
| Carried | the carrier closes or its connection fails | Dialling with another window at once; None if there is none |
| Carried | another window closes | Carried; that window's apps close |
| any | the phone forgets this browser, or it forgets the phone | None; deletes what WEB-14 keeps; every window shows WEB-1 |
| any | anything else | ignored |

## Phone count and connection

- **0 phones:** WEB-1. **1:** Home. **2 and more:** the page remembers each, uses one at a time as the Mac app does, and changes phone from the name on Home; Forget is there too.
- **Connecting:** "Reaching…" over the last picture, as on a Mac. **Offline:** WEB-11. **Refused:** WEB-12.
- **A phone that cannot:** what the phone refuses a Mac it refuses a browser, with the same reason, disabled and never hidden (CONV-PD-02). What the *browser* cannot is absent (WEB-27).

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01 | applies: WEB-21 (typing searches Home; Ctrl+F there too); in a pane Ctrl+F is the app's (WEB-28) |
| CONV-MAC-02 | n/a: these keys are the browser's and the system's |
| CONV-MAC-03 | applies to the page's own controls; deviates in a pane as the Mac's windows do (WIN-15): WEB-28, with Ctrl+Alt+Home as the way out |
| CONV-MAC-04 | applies: the page's fields are the browser's own |
| CONV-MAC-05 | n/a: zoom is the browser's |
| CONV-MAC-06 | applies: WEB-28 (the way out is named in the bar), help tags on every icon |
| CONV-MAC-07 | n/a: no standard shortcut is taken |
| CONV-MAC-10 | n/a: no menu bar item |
| CONV-MAC-11 | applies: WEB-22 (an open app is shown, not opened twice); an installed app opened again focuses its window where the browser allows it |
| CONV-MAC-12 | applies: a popped-out window opens on the same screen at the pane's size; the browser remembers an installed one's |
| CONV-MAC-13 | n/a: no menus |
| CONV-MAC-14 | applies: a resized pane scales its last picture until the new size arrives, as a stream window does |
| CONV-MAC-15 | n/a: WEB-17 says what closing the last window does |
| CONV-MAC-16 | applies: WEB-31, WEB-33 |
| CONV-MAC-20 | applies: one-look.md in light and dark; forced colours keep every control and word visible |
| CONV-MAC-21 | applies: a name and role for every control, focus in reading order; the picture is named by its app |
| CONV-MAC-22 | applies: reduced motion stills the grain and every non-essential move |
| CONV-MAC-23 | applies: sizes follow the browser's text size; the state is written, never colour alone |
| CONV-MAC-24 | applies: WEB-16, WEB-31; the page asks for no permission before the act that needs it |
| CONV-MAC-25 | applies: hover, pressed and neutral disabled states |
| CONV-MAC-26 | applies: one inset, the 8/12/16 scale |
| CONV-AND-01 | applies: WEB-25 |
| CONV-AND-02 | applies: the phone's pairing prompt and list are the ones it has (WEB-8, WEB-15) |
| CONV-AND-03 | applies: no new phone permission (WEB-2) |
| CONV-AND-04 | applies: WEB-25; a page changes nothing on the phone a Mac may not |
| CONV-PD-01 | applies: "Phone count and connection" |
| CONV-PD-02 | applies: WEB-11, WEB-12, WEB-24 |
| CONV-PD-03 | applies: WEB-24, WEB-33 |
| CONV-PD-04 | n/a: volume and the other live controls are release 2 |
| CONV-PD-05 | applies: WEB-35, WEB-38 |
| CONV-PD-06 | applies: WEB-19, and `first_frame_ms` for a first picture; 55 frames a second of a moving 1080 × 1920 app |
| CONV-PD-07 | applies: Phone Mirror, Copy from Phone and Install; "computers" where Macs and browsers are both meant (WEB-15) |
| CONV-PD-08 | applies: the two machines above |
| CONV-PD-09 | applies: WEB-12; every icon in the rail and bars has its full name |

## Assumptions

- Browsers: Chrome and Edge 130, Firefox 144 and Safari 26 or later, on a computer. Firefox installs no web apps.
- Both ends reach the internet for the scan. Later neither has to, while the phone keeps its address; the session never leaves the Wi-Fi.
- Browsers hide their local address, so the browser calls the phone, which learns the browser's address from the packets.
- The app link opens in Contigua only on the domain the app was built for.

## Non-goals

- Release 2 and 3 of the plan: notifications, files, phone controls, sharing out of the phone, APKs, Web Push and any path outside the Wi-Fi.
- AI agents (MCP), a browser extension, a helper program, and phones or tablets as the computer.
- Pairing without the phone's own check, or by a code typed into the page.
- A copy on the computer leaving by itself (WEB-32): a page cannot see the mark a password manager puts on a secret.

## Open questions

None.
