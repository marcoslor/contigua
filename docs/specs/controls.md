# Phone controls

Prefix: `CTRL`. Owner docs: `docs/design/focus.md`, `docs/design/controls.md`,
`docs/design/phone-mirror.md`, `docs/PROTOCOL.md` ("Focus and Do Not Disturb",
"Phone screen", "Ringer", "Personal Hotspot", "Volume"). Last reviewed: 2026-11-13, against
main `8a313043` (the dark panel removed, #142).

## Purpose

Every value the Mac sets on the phone (Do Not Disturb, the ringer, the volume,
the hotspot,
the phone screen's panel, keep-awake, clipboard and notification gates, audio
routing) has a person on both ends. This spec pins the one rule that keeps them
from fighting: **a Mac intent is applied on its edge, not re-asserted.** A
change the person makes on the phone stands until the Mac-side intent changes
again, and a reconnect sends a value only when it changed while the two were
apart.

The phone's own screen is not one of these controls for app windows: they run
in a display group of their own (app-windows.md WIN-74) and never wake, hold or
sleep display 0 (phone-app.md PHONE-22). Turn Off Phone Screen is the one panel
control, and it follows CTRL-5 and CTRL-6.

## User stories

| ID | Priority | Story |
|---|---|---|
| CTRL-S1 | P1 | As a person, I want a control I changed on the phone to stay changed, so that Contigua does not undo my choice behind my back. |
| CTRL-S2 | P1 | As a person, I want a Focus or a menu pick to reach the phone when I make it, so that the Mac's controls still do what they say. |
| CTRL-S3 | P1 | As a person, I want the phone's screen to come back to me the moment I unlock or use it, so that closing a Mac window never blacks it out in my hand. (Met by phone-app.md PHONE-22 since #142: app windows never touch the phone's own screen.) |
| CTRL-S4 | P2 | As a person away from my usual Wi-Fi, I want to turn on my phone's hotspot from the Mac and be connected to it, so that I never pick up the phone or type its password. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| CTRL-1 | WHEN the Mac-side intent for a control changes (a Focus starts or ends, a menu pick, a Shortcut, an MCP call, a panel control, the window's button), THE Mac SHALL send that control's new value to the phone once, on that edge. | K2 `ControlIntentTests`; e2e `focus`, `controls` |
| CTRL-2 | WHEN a Mac Focus starts or ends, THE Mac SHALL apply its DND as that edge (`priority`/`alarms`/`none` for a start, `off` for an end). | e2e `dnd-edge` `[CTRL-2]`, K2 `ControlIntentTests` |
| CTRL-3 | WHEN a phone connects (the first `state` of a session) and the Mac's memory already holds the wanted value for that phone and control, THE Mac SHALL send nothing for that control. | e2e `dnd-edge` `[CTRL-3]`, K2 `ControlIntentTests.testReconnect*` |
| CTRL-4 | WHEN the person changes a control on the phone, THE phone's value SHALL stand until the Mac-side intent changes again; a restore SHALL clear only a value Contigua set. | e2e `dnd-edge` `[CTRL-4]`, K1 `DndSessionTest` |
| CTRL-5 | WHEN the person wakes the phone's own screen after "Turn Off Phone Screen", THE hold SHALL end, and NO later reconnect or reopened phone window SHALL re-assert it; only a new Mac-side action applies it. | e2e `panel-edge` `[CTRL-5]` |
| CTRL-6 | WHEN a phone window opens with "Turn Off Phone Screen" remembered, THE Mac SHALL apply it only when this phone has not received that value since the person ended it. | e2e `panel-edge` `[CTRL-6]`, K2 `ControlIntentTests.testPanel*` |
| CTRL-7 | ~~WHEN the last Mac window closes and the phone is still as Contigua left it (no unlock, no user activity on display 0, no person's wake since Contigua's own wake), THE phone SHALL put itself back to sleep; IF the person unlocked, used or woke it since, THE phone SHALL leave the screen alone and log the closed reason `person_unlocked` or `person_active`.~~ **Removed 2026-11-13 (#142):** app windows now run in a display group of their own (app-windows.md WIN-74): Contigua never wakes the panel for them, so it has no sleep of its own to undo, and the phone's screen is always the person's (phone-app.md PHONE-22). | — |
| CTRL-8 | WHEN no Mac-side intent changes, THE Mac SHALL NOT re-send a control's value on a timer, on every `state`, or on a connect beyond CTRL-3. | audit table in `docs/design/controls.md`; e2e `dnd-edge`, `panel-edge` |
| CTRL-9 | WHEN the phone reports a control's value that differs from the last one the Mac sent, THE Mac SHALL treat it as the person's own change and SHALL NOT correct it. | K2 `ControlIntentTests.testReportOfAnotherValueIsThePersonsChange` |
| CTRL-10 | WHEN the person's phone cannot do a control (no `dnd`, no `ringer`, no volume maximum, no panel control), THE Mac SHALL disable it with a reason and send nothing. | K2 `FocusCoreTests`; e2e `focus`, `controls`, `panel-edge` |
| CTRL-11 | ~~WHILE Contigua holds the phone's panel dark, WHEN the person unlocks it, touches display 0, presses a panel key or presses the power key, THE phone SHALL give the panel back at once (power mode NORMAL, display 0 lit, the keyguard untouched) and SHALL log `panel_yield reason=unlock\|touch\|key\|power`; after that it SHALL NOT darken the panel again while the person uses the phone, and only the phone going idle by itself (its own screen timeout or a lock) or the streams stopping SHALL end the dark episode.~~ **Removed 2026-11-13 (#142):** app windows now run in a display group of their own (app-windows.md WIN-74), so Contigua never holds the panel dark for them; the only panel hold left is the Phone Mirror's Turn Off Phone Screen (phone-app.md PHONE-12). | — |
| CTRL-12 | ~~WHILE Contigua holds the phone's panel dark, WHEN the person presses the power key, THE phone SHALL treat it as one hand back and nothing else: no relight of the streaming group and no panel-off after it, so one press gives the screen back.~~ **Removed 2026-11-13 (#142):** app windows now run in a display group of their own (app-windows.md WIN-74), so Contigua never holds the panel dark for them; the only panel hold left is the Phone Mirror's Turn Off Phone Screen (phone-app.md PHONE-12). | — |
| CTRL-13 | ~~THE phone SHALL open the panel's input devices (`/dev/input`) only WHILE it holds the panel dark and SHALL close them when the hold ends; it SHALL reduce each event to one of TOUCH, KEY or POWER and SHALL NOT store, log or send an event's code, position, count or timing beyond the one `panel_yield reason=…` line.~~ **Removed 2026-11-13 (#142):** the panel's input devices were read only to hand a dark panel back; with no dark panel (WIN-74) the phone never opens them. | — |
| CTRL-14 | WHILE at least one app stream of any connected Mac is open and live THE phone SHALL keep every open stream's display in the episode with its display wake held, covered windows included; opening or closing one stream SHALL NOT change another stream's display wake; the episode (its partial wake lock, its display locks and its keep-alive) SHALL end WHEN the last app stream of all the Macs closes or every open one is covered, and start again WHEN one is live again, waking only the window displays' own group before a launch (WIN-23). | K1 `StreamEpisodeTest` (every transition, including a closed sibling and a covered one), `PanelPowerSessionTest` (a covered window's display stays in the set); emulator `vd-group` (`ok [CTRL-14]`: a window on a locked phone draws while display 0 stays off and no panel line is logged) |
| CTRL-15 | ~~WHILE the plan owes `panelOff` on a shared panel group no keep-alive step SHALL wake the group, and the `power: panel` line SHALL name the override (`held off`) rather than the platform's display state, which still reads on after the wake.~~ **Removed 2026-11-13 (#142):** app windows now run in a display group of their own (app-windows.md WIN-74), so Contigua never holds the panel dark for them; the only panel hold left is the Phone Mirror's Turn Off Phone Screen (phone-app.md PHONE-12). | — |
| CTRL-16 | ~~WHEN an episode takes over a sleeping shared panel group THE phone SHALL arm the panel off before its wake and re-apply it at 100, 250, 500 and 1 500 ms, so the physical panel's ON window is as short as the platform allows; the window SHALL NOT exceed 350 ms on the emulator rig.~~ **Removed 2026-11-13 (#142):** app windows now run in a display group of their own (app-windows.md WIN-74), so Contigua never holds the panel dark for them; the only panel hold left is the Phone Mirror's Turn Off Phone Screen (phone-app.md PHONE-12). | — |
| CTRL-17 | WHILE none of the Control Center snapshot's values (`connected`, `phone`, `dnd`, `ringer`, `ringing`) changes THE Mac SHALL NOT rewrite `controls.json` nor ask Control Center to reload its controls; WHEN one changes THE Mac SHALL write the snapshot once, stamped with that change's time (`updated`), and reload once; at launch it SHALL write the snapshot even when it is unchanged (the file may be missing after a crash). The one-second comparison SHALL ignore the stamp. | K2 `ControlsHostTests.testTheSnapshotIsWrittenOnlyWhenAValueChanges`, `testAForcedRefreshWritesAnIdenticalSnapshot`; the reload itself (an XPC call) is **untested** on the host: no extension is registered there (design/controls.md) |
| CTRL-18 | WHEN the phone can run a Wi-Fi hotspot THE phone SHALL report it as `state.hotspot`, with what it can share; IF it cannot THEN THE phone SHALL omit the field and answer `phone.hotspot` with `unsupported`, and THE Mac SHALL send nothing. | K1 `HotspotSessionTest`; K2 `HotspotControllerTests.testOffWithoutTheSwitchAndOnAPhoneThatCannot` |
| CTRL-19 | WHEN the Mac asks for the hotspot THE phone SHALL first answer with its saved network (`hotspot.join`), then start the hotspot as the person saved it, SHALL give up on a start the platform has not answered in 90 s, and SHALL NOT write its configuration; IF the hotspot is on already THEN THE phone SHALL start nothing (CTRL-26 may still change what it shares); IF the saved network cannot be read or the start is refused THEN THE phone SHALL answer `hotspot_failed` and show nothing on its screen. | K1 `HotspotMachineTest`, `HotspotSessionTest`; emulator run of `AndroidHotspot` (docs/design/controls.md "Hotspot") |
| CTRL-20 | WHILE a hotspot Contigua started is on THE phone SHALL turn it off when no Mac session has been up for 90 s, or for 10 minutes once a session has stayed up for 90 s, and when the shell service stops; THE phone SHALL NOT turn off a hotspot the person started on its own account; IF its Wi-Fi was switched off for the Mac THEN it SHALL be switched back on after the same 10 minutes, or when the shell service stops. | K1 `HotspotMachineTest`, `HotspotSessionTest` |
| CTRL-21 | WHEN the hotspot goes on or off, whoever changed it, THE phone SHALL send `state` with what it shares — the Wi-Fi the phone is on, else its mobile data — the same whoever turned it on; THE Mac SHALL show it as on only from that report, and SHALL NOT tell the two apart. | K1 `HotspotSessionTest`; K2 `HotspotControllerTests` |
| CTRL-22 | THE hotspot's name and password SHALL NOT be logged, stored or printed by Contigua on either side; THE Mac SHALL hold them in memory only until the join ends. macOS itself remembers the joined network, as it does any other. | K1 `HotspotMachineTest`, `HotspotSessionTest`; K2 `HotspotMachineTests.testTheNetworkNeverPrintsItself` |
| CTRL-23 | WHEN `hotspot.join` answers the person's own request THE Mac SHALL look for that network, from 3 s after the answer (the phone starts it only then, and macOS allows one real scan in about 10 s), and join it with the access CTRL-31 asks for; IF the phone had it on already and the Mac is on it THEN THE Mac SHALL join nothing and keep its connection; THE Mac SHALL NOT join a network it did not ask for, and a test profile SHALL NOT touch the Mac's Wi-Fi. | K2 `HotspotMachineTests`, `HotspotControllerTests`; the join run on a real Mac and phone (docs/design/controls.md "Hotspot") |
| CTRL-24 | WHILE the hotspot is being turned on or off THE Mac SHALL show the step it is at ("Turning on…", "Joining…", "Finding phone…", "Turning off…"), SHALL treat the connection dropping as part of it, and SHALL look for the phone again as soon as it has joined; Turn Off meanwhile SHALL take the request back. | K2 `HotspotMachineTests`, `HotspotControllerTests` |
| CTRL-25 | IF any step fails or takes too long THEN THE Mac SHALL stop, forget the network, take back a request the phone never answered (unless the person had the hotspot on already) and show one line that names what failed, in the Mac window and, for a minute or until the next pick, on the card. | K2 `HotspotMachineTests.testEveryTimeoutEndsTheTripAndAStaleOneIsIgnored`, `testAnUnansweredRequestIsTakenBack`, `HotspotControllerTests.testARefusalAndAFailedJoinSayWhy` |
| CTRL-26 | WHEN the person picks what to share THE phone SHALL keep its Wi-Fi for `wifi`, or switch it off for `mobile` and remember that it did; THE phone SHALL switch it back on when the hotspot ends for any reason, when the share changes to `wifi`, and, after a crash, when the service next starts; it SHALL NOT switch on a Wi-Fi it found off; all of this SHALL hold for a hotspot the person started too, which stays on; WHILE the phone is on no Wi-Fi (Contigua's own switching off aside) it SHALL NOT offer `wifi`; IF the phone cannot share that THEN it SHALL refuse and change nothing. WHILE the Mac is on the hotspot a change of share SHALL NOT join again (CTRL-34 aside). | K1 `HotspotMachineTest`, `HotspotSessionTest`; K2 `HotspotMachineTests`, `HotspotControllerTests`; emulator run of `AndroidHotspot` (docs/design/controls.md "Hotspot") |
| CTRL-27 | WHEN the Mac asks for the hotspot WHILE it is stopping THE phone SHALL start it once the radio is down. | K1 `HotspotMachineTest`, `HotspotSessionTest`; the same emulator run |
| CTRL-28 | WHERE other networks in range have the hotspot's name THE Mac SHALL pass over any that is open when the hotspot has a password (or the reverse), SHALL try the rest in turn, least refused first and then strongest, and SHALL NOT take a refusal as final in the first 30 s, since the phone's own network can still be coming up. A network with the same name and the same password is not told apart: the Mac may join it, and CTRL-25 ends the trip if the phone does not answer there. | K2 `HotspotJoinerTests`; the real join: untested (needs a phone and a Mac) |
| CTRL-29 | THE phone SHALL report why its mobile data cannot be shared (no SIM ready, mobile data off, or no signal) from settings and signal alone, waking no radio, and SHALL look again every 15 s while a Mac session is up; THE Mac SHALL disable Share Mobile Data with that reason; IF the phone cannot read it THEN it SHALL offer mobile data and leave the answer to CTRL-30. | K1 `HotspotSessionTest`; K2 `HotspotMachineTests.testTheMenuIsTheSameWhoeverTurnedItOn` |
| CTRL-30 | WHEN the person picks mobile data THE phone SHALL first ask Android, for up to 10 s and with its Wi-Fi left as it is, whether mobile data reaches the internet; IF it does not THEN THE phone SHALL send no password, change nothing and answer `hotspot_no_internet`, and THE Mac SHALL say "Your phone's mobile data has no internet."; a newer request SHALL cancel the check. A hotspot the person started is joined with no check. | K1 `HotspotMachineTest`, `HotspotSessionTest`; K2 `HotspotMachineTests`, `HotspotControllerTests.testARefusalAndAFailedJoinSayWhy` |
| CTRL-31 | WHEN the person turns on SET-DEV-32 THE Mac SHALL ask macOS for Location access, which it needs to join a network by name, and SHALL turn the switch on only once that is allowed; IF it is refused THEN the switch SHALL stay off, with one line that says why and a button to System Settings. WHEN a hotspot is picked THE Mac SHALL have that access before it asks the phone for anything, else say so and send nothing; THE Mac SHALL NOT try to join a network whose name macOS hides, since the try drops its Wi-Fi. Contigua SHALL NOT request or read a location, and a test profile SHALL NOT prompt. | K2 `HotspotControllerTests` `[CTRL-31]`, `HotspotJoinerTests.testANetworkWithNoNameIsNeverTried`; the prompt and the join on a real Mac (docs/design/controls.md "Hotspot") |
| CTRL-32 | WHEN the Mac has joined the hotspot THE Mac SHALL drop the connection made on the old network at once, whatever it says, and rejoin the session over the hotspot; WHEN the Mac then leaves the hotspot THE Mac SHALL likewise drop every connection made from an address it no longer has, and SHALL keep doing so at each later change of its network, since macOS can try two before it settles. The session, its windows and its transfers continue as after any lost path. | K2 `HotspotMachineTests.testTheJoinsResult`, `HotspotControllerTests` `[CTRL-32]` |
| CTRL-33 | WHILE the phone's hotspot is on and the session has no connection, THE Mac SHALL also dial the router of the network its Wi-Fi is on, at the port the phone last answered on, beside every ordinary rejoin: on its own hotspot the phone is that router, and macOS can go on answering a lookup with the phone's old address for over a minute. The pinned key decides whether it is the phone; any other router is refused and changes nothing. | K2 `PathRejoinSessionTests` `[CTRL-33]` |
| CTRL-34 | WHEN what the hotspot shares changes while the Mac is on it THE Mac SHALL join it again if it falls off within 30 s, also when macOS has moved it to another network: back on its Wi-Fi, the phone moves the hotspot to that Wi-Fi's channel, and the Mac is dropped. After 30 s the Mac SHALL forget the network, and leaving it is the person's own choice. | K2 `HotspotMachineTests.testAMacThatFallsOffAfterAChangeOfShareJoinsAgain`, `HotspotControllerTests` `[CTRL-34]` |
| CTRL-35 | WHILE several Macs are connected THE phone SHALL reckon the episode (CTRL-14) from all their windows together: a Mac that opens, covers or closes a window, or leaves, SHALL change its own displays' wake and nothing of another's, and only the last session's end SHALL restore what the phone touched. A change one Mac makes to a control SHALL reach the others as the phone's report, which they follow and never correct (CTRL-9), so two Macs cannot answer each other; with a Focus on two Macs each start and end is still one edge (CTRL-2), and the last one stands. | K1 `PowerSeatsTest` (the union over two sessions, one leaving, both leaving, a late call from an ended one); **untested**: a control changed by another Mac, on a real phone |
| CTRL-36 | WHEN a Mac asks to share the phone's mobile data (CTRL-26) WHILE other Macs are connected over the Wi-Fi THE phone SHALL do as asked; the others SHALL lose it as they would any network, say so as ever (WIN-16) and come back by themselves with that Wi-Fi. | **untested**: a real phone with two Macs |
| CTRL-37 | WHILE this Mac and a phone share Do Not Disturb (SET-DEV-33, on by default) a Mac Focus SHALL reach that phone as CTRL-2 says; WHILE they do not, THE Mac SHALL send it nothing for a Focus, and the menu bar and a Shortcut SHALL still work. WHEN the person turns sharing off WHILE a Focus is silencing the phone THE Mac SHALL send `off` once, so the phone's own rule (CTRL-4) gives it back, and WHEN they turn it on THE Mac SHALL apply the Focus once; a phone that is away gets either WHEN it connects. The ringer SHALL NOT follow a Focus. | K2 `FocusCoreTests.testAFocusReachesASharedPhoneOnly`, `testDndIsSharedUntilThePersonSaysOtherwise` |

## States and events

### The control intent machine (`macos/Sources/ContiguaCore/ControlIntent.swift`)

One machine per control per phone, stored in the profile's defaults keyed by the
phone's device id. States:

- `Applied(v)`: the phone's last report was `v`; the phone is in it.
- `Overridden(v)`: `v` is the last value the Mac sent and the phone reported
  something else since — the person changed it, so their value stands.
- no memory: this phone never received the control.

| From \ Event | intent changed / Mac action | phone reported `v` | connected |
|---|---|---|---|
| no memory | `Applied(v)`, send `v` | unchanged | `Applied(w)`, send `w` |
| `Applied(a)` | `Applied(v)`, send `v` (an edge even when `v == a`) | `v == a`: `Applied(a)`, nothing; else `Overridden(a)`, nothing | `w == a`: nothing; else `Applied(w)`, send `w` |
| `Overridden(a)` | `Applied(v)`, send `v` | `v == a`: `Applied(a)`, nothing; else `Overridden(a)`, nothing | `w == a`: nothing (the person's value stands); else `Applied(w)`, send `w` |

Every transition is unit-tested, including the ignored events, and logged as
`controlintent <control>: <from> --<event>--> <to> send|none` with closed tokens.

### The app-window episode (`server/StreamEpisode.kt`)

The episode holds the set of open app displays. Two states: `Idle` (no live app
window: no partial wake, no display lock, no keep-alive) and `Live` (at least
one open window is live). A window the Mac covers stays in the set and keeps its
display wake while a sibling is live, so a sibling's open or close never changes
it; when every open window is covered, or the last one closes, the episode ends
and releases everything. Each step and each input pokes only the window
displays, which sit in their own group (WIN-74), so the panel's group is never
held.

| From \ Event | streams, one or more live | streams, every one covered | no streams |
|---|---|---|---|
| `Idle` | `Live`; partial wake, wake the window displays' group, display locks, keep-alive | stays `Idle`, nothing | stays `Idle`, nothing |
| `Live` | stays `Live`; a new display gets its lock, a gone one loses it | `Idle`; release every lock, end | `Idle`; release every lock, end |

Transitions are logged as `episode: <from> --<event>--> <to> displays=<n>`.

### The hotspot on the phone (`server/Hotspot.kt`)

One per shell service, since the hotspot outlives the session that asked for it.
A tick is 15 s and says whether a Mac session is up. `Off` means Contigua holds
nothing: the hotspot is off, or on by the person's own hand.

| From \ Event | Mac on | Mac off | started / refused | stopped | went off | tick |
|---|---|---|---|---|---|---|
| `Off` | on and sharing that already: send the network; on, `mobile` instead of `wifi`: check it → `Checking(own)`; off, `mobile`: check it → `Checking`; `wifi`: send the network, set the Wi-Fi, start → `Starting` | stop → `Stopping` | nothing | nothing | nothing | nothing |
| `Checking` | as `Off` | stop → `Stopping` | nothing | nothing | nothing | nothing |
| `Starting(share)` | same share: send the network; `wifi`: send it, set the Wi-Fi; `mobile`: check it, stay | stop → `Stopping` | → `Unproven` / `hotspot_failed`, Wi-Fi back → `Off` | nothing | nothing | 6 without an answer: stop → `Stopping` |
| `Unproven(share)` | as `Starting` | stop → `Stopping` | nothing | nothing | Wi-Fi back → `Off` | 6 in a row with a Mac → `Proven`; 6 without: stop → `Stopping` |
| `Proven(share)` | as `Starting` | stop → `Stopping` | nothing | nothing | Wi-Fi back → `Off` | 40 in a row without a Mac: stop → `Stopping` |
| `Borrowed` (the person's own, on mobile data for the Mac) | `mobile`: send the network; `wifi`: send it, Wi-Fi back → `Off` | stop → `Stopping` | nothing | nothing | Wi-Fi back → `Off` | 40 in a row without a Mac: Wi-Fi back → `Off`, the hotspot stays |
| `Stopping(next?)` | keep it as `next`; `wifi`: send the network | forget `next` | nothing | `next` `wifi`: start → `Starting`; `next` `mobile`: check it → `Checking`; none: Wi-Fi back → `Off` | nothing | nothing |

The answer to a check: from `Checking`, internet → send the network, set the Wi-Fi, start → `Starting` (from `Checking(own)`: send the network, Wi-Fi off → `Borrowed`, or start it if it went off meanwhile); none → Wi-Fi back, `hotspot_no_internet` → `Off`. While `Starting`, `Unproven` or `Proven` on `wifi`, internet → send the network, set the Wi-Fi, now `mobile`; none → `hotspot_no_internet`, unchanged. Anywhere else it is ignored, and a newer request cancels it.

"Set the Wi-Fi" is off for `mobile`, back on for `wifi` if Contigua switched it off.

### The hotspot trip on the Mac (`macos/Sources/ContiguaCore/Hotspot.swift`)

| State | Leaves on | Times out after |
|---|---|---|
| `idle` | turn on: ask → `asking`; turn off: ask → `stopping` | never |
| `asking` | `hotspot.join`: join → `joining`; refused: say so → `idle` | 30 s: take the request back, "didn't answer" → `idle` |
| `joining` | joined: drop the old connection, redial → `returning`; on it already → `idle`; join failed or refused: say so → `idle` | 60 s: "couldn't find" → `idle` |
| `returning` | link back → `idle` | 60 s: "isn't answering" → `idle` |
| `stopping` | phone reports off, or link back → `idle`; turn on → `asking` | 30 s → `idle` |

A pick of the other share while the Mac is on the hotspot only asks the phone and stays in `idle`. Turn off from any busy state goes to `stopping`. Another phone in use, or
quitting, cancels to `idle`. A timer carries a token, so a stale one is ignored.

## Phone count and connection

- A control's memory is per phone (CONV-PD-01): the same Focus on two phones
  applies once per phone, and a value one phone already had is not sent again
  because another phone was added.
- Connecting: nothing is sent for a control whose value this phone already has
  (CTRL-3). Offline: a Mac-side edge is stored as the wanted value and applied
  on the next connect (CTRL-3). A phone that cannot do the control: disabled
  with a reason, nothing sent (CTRL-10).

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01 | n/a: no search field in a control's path. |
| CONV-MAC-02 | n/a: no new shortcut. |
| CONV-MAC-03 | n/a: no new popover or sheet; the menu items already follow Return/Esc. |
| CONV-MAC-04 | n/a: no new text field. |
| CONV-MAC-05 | n/a: no zoomable content. |
| CONV-MAC-06 | n/a: no new shortcut; every touched item is already in a menu. |
| CONV-MAC-07 | n/a: no shortcut reuse. |
| CONV-MAC-10 | n/a: the menu-bar panel is not changed. |
| CONV-MAC-11 | applies: "Turn Off Phone Screen" stays one window per phone; the panel memory is per phone. |
| CONV-MAC-12 | n/a: no window geometry change. |
| CONV-MAC-13 | n/a: no menu structure change. |
| CONV-MAC-14 | n/a: no layout change. |
| CONV-MAC-15 | n/a: closing windows does not quit; unchanged. |
| CONV-MAC-16 | n/a: no drag or paste path. |
| CONV-MAC-20 | n/a: no new visual. |
| CONV-MAC-21 | applies: the DND and panel controls keep their existing labels; no label changes here. |
| CONV-MAC-22 | n/a: no new animation. |
| CONV-MAC-23 | n/a: no new text. |
| CONV-MAC-24 | applies: CTRL-2; a Focus is still respected, and Contigua asks for nothing new (the hotspot join asks for Location access, CTRL-31, and only when its switch is turned on). |
| CONV-MAC-25 | n/a: no new clickable control. |
| CONV-MAC-26 | n/a: no layout change. |
| CONV-AND-01 | n/a: no navigation change. |
| CONV-AND-02 | n/a: no phone-side UI. |
| CONV-AND-03 | n/a: no new permission. |
| CONV-AND-04 | applies: CTRL-4 (a restore clears only what Contigua set) and CTRL-14 (app windows hold only their own displays, so the person's screen is never woken, held or slept by Contigua; phone-app.md PHONE-22); CTRL-19, CTRL-20 and CTRL-26 for the hotspot (its settings are never written, one Contigua started goes off after the Mac leaves, and the Wi-Fi switched off for mobile data comes back; the maintainer approved that switch for this control on 2026-12-25). |
| CONV-PD-01 | applies: CTRL-3 and the per-phone memory above. |
| CONV-PD-02 | applies: CTRL-10 and the connection paragraph above; the Control Center extension (`Controls.appex`) is unshipped (docs/design/controls.md), so Settings ▸ General does not advertise it until it ships. |
| CONV-PD-03 | applies: CTRL-3 and CTRL-9: the Mac never claims a value the phone has not reported. |
| CONV-PD-04 | applies: the volume slider keeps its drag/settle machine; its sends are Mac-side edges (CTRL-1). |
| CONV-PD-05 | applies: transitions log closed tokens (states, events, reasons), never a value a person typed. |
| CONV-PD-06 | n/a: no interactive surface's frame budget changes. |
| CONV-PD-07 | applies: the touched labels keep their names (Phone Do Not Disturb, Turn Off Phone Screen, Phone Mirror). |
| CONV-PD-08 | applies: the state machines above (`Applied`/`Overridden`; the episode's `Idle`/`Live`; the hotspot's two). |
| CONV-PD-09 | applies: CTRL-24 and CTRL-25 (the steps and the failure lines). |

## Non-goals

- No hotspot without a shared network: the Mac asks over the session, so the phone
  must be reachable when it is turned on. Reaching it over Bluetooth is not built.
- No editing of the hotspot's name, password or band, and no MCP tool or Shortcut for it.
- No switching the Mac back by hand: once the hotspot is gone, macOS picks a known network.
- No phone-side "person overrode" memory: the phone keeps only `owned` for its
  restore (cleared when the person changes the value and on a shell-service
  restart), while the Mac holds the edge memory, which must outlive restarts.
- No re-application of a Mac intent to "correct" the phone.
- No change to the volume slider's drag/settle behaviour.
- No waking, holding or sleeping the phone's own screen for an app window (PHONE-22).

## Open questions

None.
