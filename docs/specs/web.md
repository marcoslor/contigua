# Web client

Prefix: `WEB`. Owner docs: [web-client.md](../design/web-client.md) (why this shape, the measurements, later releases), [the mockup](../design/web-client/mockup.html), [one-look.md](../design/one-look.md), [PROTOCOL.md](../PROTOCOL.md) "Browsers", [MEET.md](../MEET.md), [THREAT-MODEL.md](../THREAT-MODEL.md). Last reviewed: 2026-12-29, against `main`.

The page and the server are built. The phone's half is not (#563), so no released phone app answers a browser yet; its rows, WEB-2 to WEB-10, WEB-13 to WEB-15, WEB-19 and WEB-36, wait in [web-client-spec.md](../design/web-client-spec.md). Every e2e proof here is against a stand-in for the phone that runs in a browser (`web/e2e/phone.ts`), in Chrome, Firefox and WebKit.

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
| WEB-1 | WHILE the page knows no phone THE page SHALL show "Scan with your phone", a QR and "Forget when I close this" (off). The QR SHALL hold `https://<page host>/p#i=<invitation>&k=<key>`: an invitation the server gave for 2 minutes and a 128-bit key made in the page, both after the `#`, which a browser sends to no server. While the page is visible the QR SHALL be replaced before it expires; a hidden page SHALL ask for none. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts` (the QR) |
| WEB-11 | WHEN the page opens and knows a phone THE page SHALL connect with no QR, code or prompt, also while the phone is locked, showing "Reaching…"; IF it cannot THEN it SHALL show "Out of reach" with Try Again and SHALL keep trying after 1, 2, 4, 8 and then every 15 s while a window of it is visible. | e2e `web/e2e/page.test.ts`; `web/test/connection.test.ts`; `meet/server_test.go` |
| WEB-12 | WHEN the phone refuses THE page SHALL say it in the Mac's words (PAIR-13) with at most one button, and never a code: connections off, the phone full, another pairing running, or a version that does not match. | e2e `web/e2e/page.test.ts`; `web/test/transfers.test.ts` |
| WEB-16 | WHERE the browser asks before a page may reach the local network THE page SHALL read that permission before it connects and, while the answer is still open, SHALL first show one line, "Your browser will ask to reach your phone", with Continue. IF it was refused THEN the page SHALL say where to change it. A browser that asks nothing SHALL show none of this. | e2e `web/e2e/page.test.ts` |

### One session, many windows

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-17 | ALL windows of one browser SHALL share one session with the phone. One window, the carrier, SHALL hold the connection; WHEN it closes or fails another SHALL join the same session as a new path within its 30 s grace (PATH-3, PATH-6), and no reliable message SHALL be lost or repeated. WHEN the last window closes THE session SHALL end as when the Mac app quits. | e2e `web/e2e/page.test.ts`; `web/test/carrier.test.ts`, `connection.test.ts`, `apps.test.ts` |
| WEB-18 | THE session SHALL be protocol v4 on three channels: `ctl` (ordered, reliable) with everything but media; `video` (ordered, reliable) with `VIDEO_CONFIG` and `VIDEO_CHUNK`; `audio` (unordered, 60 ms lifetime) with `AUDIO_FRAME`. The `hello` SHALL carry `client:"web"`, the codecs the browser says it decodes in hardware and `videoChunks:true`. | `web/test/connection.test.ts` |
| WEB-20 | WHILE nothing of an app's picture is visible, its pane covered or its window hidden, THE page SHALL pause that stream (`window.pause`), and resume it with a new picture when it shows again. Sound SHALL go on. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts` |

### The page

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-21 | THE home SHALL show the state in its colour and word (one-look.md), the phone's battery, the apps opened last and a search over all apps; typing SHALL start the search, the arrows SHALL move through the results, Enter SHALL open the marked one and Esc SHALL clear. | e2e `web/e2e/page.test.ts` |
| WEB-22 | WHEN the person opens an app THE page SHALL show it as a pane that fills the tab, add its icon to the rail and make it the pane keys go to; opening one that is open SHALL show it. The rail SHALL hold Home and every open app, with the shown ones marked. **Side by side** SHALL show two; the phone SHALL lay each app out for its pane's size. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`, `pane.test.ts` |
| WEB-23 | WHEN the person chooses **Pop out** THE app SHALL move to a window of its own with **Put back**, without starting again; closing that window SHALL close the app; closing any other window SHALL leave it running. IF the browser blocks the window THEN the pane SHALL stay and say so. WHERE the browser has it, **Keep on Top** SHALL put one app above other windows. | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`; Keep on Top untested |
| WEB-24 | WHILE an app opens THE pane SHALL show the Mac's opening cover (WIN-65); IF the phone has no room, or another computer took the app, THEN the pane SHALL stay under the cover with the same sentence and button as on a Mac (WIN-32, WIN-93), and SHALL never take an app back by itself (WIN-94). | e2e `web/e2e/page.test.ts`; `web/test/apps.test.ts`, `transfers.test.ts` |
| WEB-25 | THE Phone Mirror SHALL open from Home and the rail as a pane with Back, Home and Recents and its own aspect; WHILE the phone's screen is off it SHALL show the same cover as the Mac's (MIRROR-6). A page SHALL never wake or unlock the phone. | e2e `web/e2e/page.test.ts`; `web/test/pane.test.ts` |
| WEB-26 | WHERE the browser installs web apps THE page SHALL offer **Install** for Contigua and for each app. An app SHALL have its own name, icon and address (`/a/<random id>/`), and its window SHALL hold that app alone, with no home or rail. The server SHALL never receive an app's name, icon or package. IF the phone was forgotten THEN an installed app SHALL say so and offer to pair. | e2e `web/e2e/page.test.ts`; `meet/server_test.go`; the browser's own install untested |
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
| WEB-35 | THE server SHALL do three things: hold a phone's registration, give invitations, and pass sealed notes. It SHALL store nothing on disk, keep an invitation 2 minutes, and never see a note's content, an app, a name or a session's bytes. Its log SHALL hold counts, durations and error codes only. | `meet/server_test.go` |
| WEB-37 | THE page SHALL load no code, font or image from another site, SHALL be sent with a content policy that allows its own files and the server alone and with a refusal to be framed, and SHALL be published only from a tagged release the maintainer approves, whose files anyone can build again and compare. | e2e `web/e2e/page.test.ts`; `meet/server_test.go`; publishing untested (#565) |
| WEB-39 | WHERE the browser has them THE page SHALL ask it to keep the pairing when space runs low, once a phone is paired; SHALL keep the computer's screen on while the phone plays sound in a visible pane; and, installed, SHALL draw its header in the title bar, focus the open window when opened again and offer Phone Mirror and Search in its icon's menu. | e2e `web/e2e/page.test.ts`; the title bar and the lit screen untested |
| WEB-38 | THE page SHALL report nothing about its use. Its own log SHALL stay in the page, follow the rules for logs (AGENTS.md) and leave only when the person exports it. | e2e `web/e2e/page.test.ts` |

## States and events

The phone's own machine for each connection is in [web-client-spec.md](../design/web-client-spec.md).

### The carrier, one for each browser, in its shared worker

| State | Event | Next, and what it does |
|---|---|---|
| None | a window opens, a phone known | Dialling, with that window |
| None | a window opens or closes, no phone known | None; the window is counted |
| None | a phone becomes known: paired, or a scan has begun a pairing | Dialling, with the first open window; None if there is none |
| Dialling | connected, the session still in its grace | Carried; joins it and replays |
| Dialling | connected, no session | Carried; a new session, the open apps opened again with `take:false` |
| Dialling | failed, or that window closes | Dialling with another window, after the backoff; None if there is none |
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
- Both ends reach the internet to be introduced; the session itself stays on the Wi-Fi.
- Browsers hide their local address behind an mDNS name. The browser therefore calls the phone, which learns the browser's address from the packets.
- The app link opens in Contigua only on the domain the app was built for.

## Non-goals

- Release 2 and 3 of the plan: notifications, files, phone controls, sharing out of the phone, APKs, Web Push and any path outside the Wi-Fi.
- AI agents (MCP), a browser extension, a helper program, and phones or tablets as the computer.
- Pairing without the phone's own check, or by a code typed into the page.
- A copy on the computer leaving by itself (WEB-32): a page cannot see the mark a password manager puts on a secret.

## Open questions

None.
