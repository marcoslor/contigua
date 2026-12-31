# One look for both apps

> **Status: accepted direction, partly built** (2026-12-26): the colours, logo, icons, window covers, setup, the phone home, the Mac window, the menu bar panel, Settings and new photos are; calls are not. The living contracts stay
> [docs/specs/](../specs/README.md), [UX.md](../UX.md) and [DESIGN.md](../DESIGN.md): they describe
> the app as it is. Each piece below rewrites its rows there in the commit that builds it.

The mockups are pages to open in a browser: [setup](one-look/setup.html),
[Mac window](one-look/mac-window.html), [app windows](one-look/app-windows.html),
[calls](one-look/calls.html), [menu bar and Settings](one-look/menu-bar-settings.html),
[phone](one-look/phone.html), [glass](one-look/glass.html). Where a mockup and this page disagree,
this page wins.

## What it is for

Contigua saves the person from picking up the phone while they are at the Mac. The menu bar is
where things arrive, the Mac window is where they catch up, and the phone is where they
pair, pause and forget Macs.

## Colour

One flat colour and one ink per state, the same on both apps, in light and in dark. No gradients.

| State | Word | Colour | Ink | Contrast |
|---|---|---|---|---|
| Connected | In touch | `#2A2BEB` | `#FFC4E9` | 5.4 |
| Looking, or waiting for the other side | Reaching… | `#BFE4FF` | `#A3190B` | 5.8 |
| Needs the person | what is wrong | `#FFD83D` | `#7B0F3A` | 7.7 |
| Offline | Out of reach | `#3A1238` | `#FFB48F` | 9.2 |
| Paused or turned off | On a break | `#FFB5E1` | `#2420C4` | 6.2 |

- The state is always written too, never told by colour alone (CONV-MAC-23).
- Settings, menus and the picture of an app keep the system's own colours.
- **Grain:** fine light and dark specks over the flat colour, about 8 frames a second:
  each frame jumps to another spot and holds, and never slides there. The tile is
  1009 pixels wide, the same on both apps and the browser page: a small one shows its pattern. It stands
  still when offline, under Reduce Motion, and while its window is not visible.

## Logo and icon

One line draws a C and an O: "Co". The C is the Mac and the O is the phone. The O sits in the C when
connected, drifts beside it while looking, stands apart when something is needed, and is gone when
offline. The status item draws the same mark as a template image. The app icon is the mark in
`#FFC4E9` on `#2A2BEB`: an `.icon` package on the Mac, an adaptive icon with a monochrome layer on
Android.

## Shapes

An expressive shape means alive, new or on. A plain circle means at rest.

| Use | At rest | Alive |
|---|---|---|
| Switch on the phone's home | circle | its own shape |
| Person or app in Waiting for you | circle | shape while unread |
| New photo | square while dragged out | shape while new |
| Waiting | | one shape that keeps changing |
| Call | circle when missed | burst |
| Progress | | wavy line |
| Pairing digits | | one shape per digit, each with its own small move, in turn; the digits stay upright and are still the check |

No shapes in Settings content, text lists or the frame of an app window.

## Glass and blur

Glass only where something floats over content that moves or changes.

| Where | Treatment |
|---|---|
| Menu bar panel, call card, the Your turn strip, short pills, the Immersive pill | System glass, tinted with the state's colour at about 88 % |
| An app's floating name in the Mac window | System glass, clear |
| Short connection drop, a file dragged over a window | The last picture blurred and darkened |
| Phone home behind a sheet, Your Computers or the pairing card | Smaller and blurred, following the back gesture; what is in front is solid |
| Everything else, Out of reach included | Flat |

- On tinted glass, text is white (or the ink on yellow) and the ink colour is for shapes: over a white
  window the blue keeps 6.4 with white text but only 4.4 with the pink ink.
- Reduce Transparency uses the system's own fallback.
- A phone that turns blur off shows the solid sheet over the plain home.
- Glass over a live picture is measured with `macos/scripts/nfr.sh` before it ships.

## Type and words

- Android bundles Roboto Flex (SIL Open Font License) for the wide headlines; the Mac uses the system font's
  expanded width.
- Headlines are wide, and heavier the closer the two devices are: heaviest when connected, thin when
  offline.
- No helper sentence by default. One short line only where skipping it could cost data, money or
  security: pairing keeps "Same code? Tap Allow." and turning on the hotspot says it uses mobile data.
- A problem is a headline of a few words and at most one button.
- What a removed sentence explained about privacy moves to the docs. An accessibility label or hint
  is never removed with the visible text.

## What the system draws

macOS draws notification banners, and Android draws notifications and Quick Settings tiles. They keep
the system's look and carry our icon and shapes only.

## Setup order

Pair first, then Shizuku. The phone pairs before its shell service runs, and from then on both screens show
the same live checklist from what the phone reports, never a guess. The setup mockup still shows Shizuku
before the code; this order wins.

## Trust

- A new Mac is trusted in three steps: the same code on both screens, **Allow** on the phone, then the
  phone's own fingerprint or PIN.
- A paired Mac reconnects and opens apps without a prompt, also while the phone is locked. The Mac
  never adds its own check: pairing already means the person trusts who controls that computer.
- If using apps on a locked phone ever needs a challenge, the phone asks and enforces it, never the
  Mac.

## The pieces, in order

The redesign is one issue, #493. The features have their own: the phone's check when pairing (#494),
calls (#495) and new photos (#496). Each piece is one pull request and names the rows it rewrites;
"new" rows get their IDs in that piece.

| # | Piece | Rows it changes |
|---|---|---|
| 1 | Colours, grain, logo, icon, state words | PHONE-15, PANEL-1, PANEL-25, DECK-14, WIN-11, WIN-65; CONV-AND-02 gains a deviation (fixed colours) |
| 2 | The text cut | PHONE-2, PHONE-11, PAIR-4, FILES-37, and the Settings rows whose footers go |
| 3 | Setup and reconnecting | DECK-17, WIN-16 |
| 4 | The phone's check when pairing (#494) | PAIR-3, PHONE-8; new: PAIR-42 |
| 5 | Phone home | PHONE-1, PHONE-2, PHONE-5, PHONE-9, PHONE-28, PHONE-29 |
| 6 | Mac window as catch-up | DECK-13, DECK-15, DECK-26, DECK-27, DECK-31 |
| 7 | Menu bar panel and Settings | PANEL-4, PANEL-5, PANEL-22, and the Settings rows it regroups |
| 8 | Calls (#495) | notifications.md conventions rows 17 and 18; new: a calls surface |
| 9 | New photos (#496) | [photos.md](../specs/photos.md); new: SET-DEV-30 |

Rules that hold through all of them:

- Waiting for you lists what is on the phone now. It is not a history, which notifications.md excludes.
- The Mac window has no grid of apps (2026-12-27): Spotlight, the Dock and its own search open one faster. Its last line has the pins, then the apps opened last. It lists only what a person would pick the phone up for, stops growing at 900×660 and has no full screen, because past that it would be empty.
- Calls and new photos are off until the person turns them on, each with one switch on the Mac, on that
  phone's Settings page. They are conveniences, like notifications and files: the phone's home gets no new
  switch for them and keeps the three it has, not the six in the mockup.
- Controls the mockups leave out stay reachable: Keep running in the background, Allow new pairings,
  Export diagnostics, per-app window overrides and forgetting one Mac.

### The check after Allow

`[state] event -> state`, on the phone:

| State | Event | Next |
|---|---|---|
| Asking | Allow, the phone has a screen lock | Checking |
| Asking | Allow, no screen lock | Allowed |
| Asking | Deny | Denied |
| Checking | fingerprint or PIN accepted | Allowed |
| Checking | cancelled or failed | Asking |
| Checking | Deny | Denied |
| Asking or Checking | 120 s since the request, or the Mac hangs up | Ended |

Only Allowed stores the Mac's pin and answers `pair.ok`. Allow in the notification opens the same
check. No wire message changes. The machine is `app/PairingCheck.kt`.

## Open questions

- `[NEEDS CLARIFICATION]` **Call audio on the Mac.** It needs a spike on a real phone. Until then, Answer
  means the person talks on the phone.
