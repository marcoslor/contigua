# Contigua — UX spec (v0)

Principle: **only what's necessary.** One primary action per screen, short copy, no
settings the user doesn't need. Status is shown, not explained. macOS uses Liquid
Glass materials throughout; Android uses Material 3 Expressive (dynamic color,
light/dark, spring motion).
Visual system: [DESIGN.md](DESIGN.md).
The accepted next look and flows, not built yet: [design/one-look.md](design/one-look.md).

## Pairing model (both sides)

One way to pair: the Mac finds the phone over Bonjour and both screens show the
same 6-digit code. It ends in one stored pairing (Mac pin ⇄ phone paired-clients
list). Pairings are remembered; reconnection is automatic and silent. There is no
QR and no typed address (#384); `--connect host:port` is a test and developer
launch option, not a person-facing flow.

| Method | Mac | Phone |
|---|---|---|
| **Automatic** | Phone appears in "Nearby" via Bonjour → click **Pair** → the sheet shows a 6-digit code | Notification/sheet: "Pair with *Studio Mac*?" shows the same code · **Allow** / Deny |

Automatic flow detail (numeric comparison, nothing is typed): the Mac sheet reads **"Pair with *phone name*"**, the code's
six digits three and three, each in a shape that is the same on the phone, and the line **"Same code? Tap Allow on your phone."** with **Cancel**.
The person compares the two screens and taps **Allow** on the phone, which then asks for its own fingerprint or PIN (PAIR-42); a phone without a screen lock skips that. The sheet then shows "Pairing…" and
a checkmark. States: *Contacting *phone name*…* (before the code arrives) · *Pairing…* · "Pairing was denied on the phone." ·
"Nobody tapped Allow in time. Try again." (the phone gives up after 120 s) · "Couldn't reach *phone name*. Try again." (after
Pair again dialled a remembered phone's last address, with **Add Phone…** beside Try again: a reinstalled phone has a new
identity and appears there as a new phone) · after 20 s with the code up (never while still contacting), "Check your phone:
Contigua's notifications may be turned off." ·
in the phone's 30 s cooldown, "Wait a moment, then try again." with a small secondary "23 s" counting down (Try again is
disabled until 0, and nothing retries by itself). The Mac waits
the whole 120 s; Cancel hangs up and the phone dismisses its prompt. The code is derived from both devices' TLS
certificate fingerprints, so it is only ever displayed, never typed.

**Pairing manager:** Mac → Settings → Phones (paired phones: name, nickname, model, last seen,
**Rename…**, **Use**, **Forget**). Phone → home ▸ Your Computers (name, last connected, Forget). Forgetting
on either side removes the key; the other side gets `auth_failed` next time and shows
"Pair again".

## macOS app

Menu-bar presence + Dock icon. One home window, the **Deck**, plus the app windows.
Detail, states, copy and the connection state machine: [design/mac-redesign.md](design/mac-redesign.md).
The app's own menu items carry SF Symbols, as Apple's apps draw theirs, and the menus have no section titles. **View** holds
Find Apps · Framed / Compact / Immersive (⌥⌘F cycles) · Hide Controls › (enabled only while the window is Immersive; disabled, never hidden, otherwise) · Show Touches · Live Text · Density › (Default, the other percentages, Larger ⌘+, Smaller ⌘−, Actual Size ⌘0) · the
system's Enter Full Screen (fn‑F). **Phone** holds Phone Mirror ⌘P · Open <App> on Mac ⇧⌘C · Continue on Phone ⇧⌘↩ (the key app window back to the phone's screen; see below) · **Open Page on Mac** ⌥⌘O
(enabled only while a live browser window is key and the phone is online; disabled with its reason otherwise) · **Recent Pages ›** (the phone's pages this run — those the Mac opened (Open Page on Mac, the card's page row, Send to Mac links) and those viewed in a browser on the phone, which the phone sends while its Browser switch is on and it is unlocked, or from a streamed browser window, and which are only listed, never opened by themselves — newest first, at most 8, then Clear Menu; "No Recent Pages" when there are none; memory only, gone when the phone disconnects) · Paste from Phone ⌥⌘V (one read of the phone's clipboard onto this Mac's, disabled while the phone is away; clipboard sharing stays as it is) · Turn Off Phone
Screen · Do Not Disturb · Personal Hotspot · Ring Phone / Stop Ringing · Install APK…. **Navigate** holds Back · Home · Recents, **Window** the
standard items, the system's window group, Next Window ⌘` and Keep on Top ⌥⌘T, and **Help** holds only **Export Diagnostics…** (there is no help book). **File** is
Add Phone… ⇧⌘N · **New <App> Window** ⌘N · Close ⌘W · Close All ⌥⌘W. The Dock icon's own menu (a right-click on it)
offers **Find Apps** and **Phone Mirror**, with Phone Mirror disabled while the phone is away. The items that act on a stream
window — Framed/Compact/Immersive, Hide Controls, Show Touches, Live Text, Density, Keep on Top, Continue on Phone and Navigate's three — are off and disabled whenever
a window that is not a stream window (the Deck, Settings, a sheet) has the keyboard, and unchecked where they carry a mark.
A control that cannot
work is disabled, never hidden.

1. **Deck** (the only main window; closing it hides it, and the Dock icon and ⌘K bring it back:
   Contigua's own Dock icon always raises the Deck — created when it was closed, unminimised and key —
   even while an app window, the Phone Mirror or Settings is open, where an app's own Dock icon raises that
   app's window; the window comes front first and the app is activated after it, so raising one window never
   lifts the app's other windows; ⌘F focuses the search field and selects its text). What it shows is chosen by what this Mac remembers:
   - **Welcome** (first run only, pink): a QR code that opens the phone app's download page, "Scan with your phone",
     **Find my phone**.
   - **Nearby** (nothing paired yet, light blue; also the "Add a phone" sheet): the mark looking, "Open Contigua on your
     phone" (after a long search also "Is it on the same Wi-Fi?"), then "Found it" or "Which one?" over the phones in
     range, each with **Pair**. Pairing runs in one sheet: the 6-digit code to compare (inline errors, Cancel).
   - **Setup** (paired, but the phone cannot serve yet and there are no apps to show): the one step it waits for, such as
     "Start Shizuku on *phone name*."
   - **Phone** (a phone is paired, including while it is away): toolbar with one group packed at the left — the traffic
     lights, the connection chip (green dot · lock while locked · battery / Connecting… / Reconnecting… / Offline /
     Pair again) and the phone's name (its nickname when one is set; with 2+ phones that name is a menu of the
     remembered phones, the one in use checked, and **Phone Settings…** opens that phone's Settings page) — and one at the right: **Phone** button, the Settings gear (⌘,), then the
     search field (macOS keeps a toolbar search at the trailing end); nothing floats in the middle between them.
     While an AI agent owns a window (it opened it, and its end would close it), an **Agents** section heads the page:
     one row per such window, in the order they opened — the app's icon and name ("Link" until a link window knows its
     app), where it is ("On screen", or "Hidden" for a window the agent opened off screen for background work), and
     **Show** (brings it to the front without taking the keyboard; a hidden window appears for the first time),
     **Keep** (the window becomes yours and stays open when the agent is done, as the window's agent marker does; a
     hidden one is shown first) and **Close** (as ⌘W). A window an agent handed to you (`ask_person`) is listed as
     "Waiting for you", even after the agent left, with **Show** (brings it front with the keyboard), **Done** (as the
     window's Your turn strip) and **Close**; it has no Keep, since it is already yours. The section goes when no agent
     owns a window and none waits for you; it stays while searching and is not dimmed while the phone is
     away.
     The window opens on its **catch-up page**: the mark and the state in words (**In touch**, with the battery), which
     open the phone's controls; **Waiting for you**, at most four rows of what a person would pick the phone up for (codes,
     live activities, missed calls, messages, reminders), each with one button (Copy, Reply, Open link or the phone's own),
     and **N more** for everything else, one row per app and one, **Other**, for silent posts and the phone's own tools (a row's menu has **Remind Me**, and mutes its app or one kind of its posts on this Mac, with **Undo**); beside it, with **New photos** on, **Just taken**, the four newest
     photos and screenshots (a click opens the original, a drag gives it to another Mac app or shares it with an app of the phone, a secondary click has the Finder's verbs; Tab reaches them after the whole list beside them, Space is Quick Look and Return opens); and one line of icons, the pinned apps (up to
     eight, from an app's context menu **Pin** / **Unpin**) then the last ones opened from this Mac, with **Pick up <App>**
     at its end and, before it, a globe for the phone's browser: the page open there now and the ones before it, each a
     click away from this Mac's browser, or dragged out as a link. A dot marks an app with a Mac window, here and in the list, and a click raises it; an app dragged
     to the Dock or the desktop stays there as its own Mac app; a file dropped on one is shared with it, or with one of its chats while **Chats when sharing** is on, and then a person's row under **Waiting for you** takes one too. With nothing to list, the mark stands large
     in the middle.
     A click in the search field, ⌘K or typing lists **every app by name**; Back, esc, a click on the empty bar or opening one returns. **Single
     click opens, arrows move, ↩ opens, esc clears; typing filters and the first app is selected; ⌘1–⌘9 open the page's
     first nine apps; ⌘F puts the keyboard in the search field.**
     The window is as large as what it holds: from 700×572 to 900×660, with no full screen.
     The apps are there at launch from the last session and dimmed while the phone is away. A problem is one banner
     line with at most one button (Try now / Pair again); while the phone is away the banner and the chip's help tag say
     when it was last seen. A phone that no longer trusts this Mac, or whose connections
     switch is off, keeps its banner until it is fixed: it has no close control, it survives a relaunch, and the
     connections-off banner adds one line naming the switch on the phone.
2. **App windows**: three styles, View ▸ **Framed** / **Compact** / **Immersive** (plain radio items, no section header; ⌥⌘F cycles
   Framed → Compact → Immersive), remembered per app: **Framed** (default) is the stream inside a real frame on all four sides — 38 pt
   above and 5 pt on the other three sides, a 21 pt window corner radius and a 12 pt picture radius, the system's dark or light material, a
   hairline and a lighter rim, the app's name and phone in the system label colour centred between the traffic lights and our controls (in Compact's band too), the traffic lights and our controls in the taller bar
   (the measured numbers and the reference are in DESIGN.md); **Compact** is the stream under a slim band as tall as the system's title bar: the stream's own top edge mirrored and
   blurred, never see-through, with the system's traffic lights, the title "<App> (<phone>)" in white or black ink by the band behind it (the
   phone's name alone in the Phone Mirror, and for a link or a handoff only once the phone reports an app), and our controls at its right
   end; **Immersive** is the old borderless style — the window is exactly the stream, no
   bar and no borders, and the traffic lights and our controls live on a clear-glass pill at the stream's top-left that a 350 ms rest in a
   72×32 pt hot zone brings in and a 600 ms absence takes away (Always Visible keeps it up). Switching grows or shrinks the window by the
   difference between the styles' chrome, the stream keeps its place. Native full
   screen is macOS's own View item (**Enter Full Screen** / **Exit Full Screen**, fn‑F, ⌃⌘F or the green light); the stream fills the
   screen and looks the same in every style: the window's own title bar, the system's, comes down with the menu bar when the pointer
   reaches the top edge, with the traffic lights and the window's title and nothing of ours. **Hide Controls** and its items are
   disabled outside Immersive. Our controls at the bar's right end are **Back** (one Android Back for that window, as ⌘[),
   **Live Text** and, on an app window, after it **New <App> Window** (`plus.rectangle.on.rectangle`, help "New <App> Window (⌘N)";
   dimmed with the New item's own sentence when the app opens one window, is at the phone's limit or still has a window opening):
   Back · Live Text · +. On a browser's window (the phone lists the app with `browser: true`, or a link or handoff window
   adopted one, or the phone says a browser's Custom Tab is on top of the app — then only while it stays) **Open Page on Mac** (`globe`, help "Open Page on Mac (⌥⌘O)") sits after Back: Back · Page · Live Text · +.
   It asks the phone for the page the window shows and opens it in the Mac's default browser; a tab with no page answers with
   a 3 s glass pill, **This tab has no page to open.**, and any other failure with **Couldn't read this page.** (Esc takes the
   pill away). A frozen picture or a phone that is away dims Back, the page capsule and +, and they hide with the bar in full
   screen and under a cover.
   While an AI agent owns the window (it opened it, and its end would close it) or is using it (its agent hold, MCP-22) an
   agent marker (`sparkles`, help "An AI agent is using this window") leads the bar, before Back, and goes when neither holds:
   a click opens its menu, "An AI agent is using this window." and, on a window the agent owns, "It closes when the agent is
   done." and **Keep**, which takes the window out of the agent's task so it stays open; any other window says "This window is
   yours. It stays open when the agent is done." and offers no Keep. A frozen picture or a phone that is away never dims the marker, and it never blocks
   anything: the person's clicks and keys still reach the phone (WIN-90). A window an agent opens or raises comes to the
   front without taking the keyboard (MCP-125). When an agent hands a window to the person for a step only they should
   do (a login, a card number, a code: `ask_person`, MCP-126), the window comes to the front with the keyboard and its
   band shows the **Your turn** strip over the top of the picture: **Your turn**, the agent's reason as its own words
   (`AI agent: “Log in with your account, then press Done.”`, always quoted and attributed, never Contigua's sentence)
   and **Done**. The marker becomes a raised hand (help "An AI agent is waiting for you"; its menu's first line "An AI
   agent is waiting for you to finish here and press Done."), and the menu bar's agent dot becomes a ring while any
   hand-over waits. Until Done, no agent can read, type into or close the window; only Done or closing the window ends
   it, and it never ends on its own. If the agent disconnects meanwhile, the window stays open and is the person's. A
   window an agent opened hidden comes on screen when it is handed over. A window an agent opens hidden (MCP-127) never appears on its own: it is
   listed in the Deck's Agents section as "Hidden" until someone asks for that window: Show there, the person's own
   raise of it (its app's Deck tile, its Dock icon, its row in the app's window menu), which brings it front as any
   window of theirs, or the agent's raise without `hidden`. A task the app starts in it, ⌘` and a closing window's
   hand-off of the keyboard pass it by. A click on the picture of a window that is not key (another window or app had the keyboard)
   only brings the window forward and gives it the keyboard; it is never a tap on the phone, and the next click is.
   ⌘+ / ⌘− / ⌘0 and View ▸ Density
   answer on the window with a glass pill, **Density 125 %**, for 1.5 s — also at 75 % and 150 %, where the key cannot go further — and
   never on the Phone Mirror. The stream's own edges resize the window. The trackpad works like a touch screen: a two-finger scroll is a finger dragging
   (Android's own scrolling, overscroll and fling), a pinch or rotate is two fingers around the pointer, the mouse wheel stays a wheel, the mouse's side
   **Back** button (button 3) sends Android Back to that window once per press — never repeated while held, nothing on release, and never a touch —
   while **Forward** (button 4) does nothing for now, and three or more
   fingers stay the system's; Back also arrives as a right click, ⌘[, or a swipe-back event from mouse utilities (Logi Options+), once per gesture.
   **View → Show Touches** (on by default on a Mac with a trackpad) draws a dot where the phone is being touched by a trackpad
   gesture — touches only, never the pointer's hover — on the picture only, never over the window's bar.
   The pointer over the stream is a mouse over Android: hover highlights, tooltips and hover menus react as they do with a real
   mouse, and the pointer leaving the video (or the window), a click, a drag or the window losing focus ends the hover before the
   touch. Settings → Input → **Hover over Android apps** turns it off.
   New windows cascade (never on top of the Deck) and remember their frame. While the connection is down the window shows
   its disconnection screen — the last frame blurred with the Co mark and "Reaching…",
   then "Out of reach" on plum after 15 s — and stays open.
   While an app window is open, its app appears in the Dock and ⌘-Tab as "App (Nickname)" (a link window as the app that
   displays the link; the phone mirror as nothing). Its Dock icon and ⌘-Tab entry raise that app's window;
   Contigua's own Dock icon keeps opening the Deck. The shortcut first gives Contigua the activation and only then
   asks it to raise the window, so the window comes forward without the app's other windows coming with it. It arrives on its own, ends when the window closes, and **Options → Keep in Dock**
   makes it permanent ("Add to Dock" in the app's context menu does the same by hand; Settings → General switches it off).
   The same menu's **Add to Applications** puts that one app in Applications as a real Mac app — Launchpad, Spotlight
   and other launchers list it — and **Remove from Applications** takes only that shortcut away; the phone's page can do it for
   every app at once (**Save all apps as shortcuts**).
3. **Menu bar panel**: a click on the status item opens the phone's card, on glass in the state's colour — the mark,
   the state in words (In touch, Reaching…, Out of reach, or what is wrong), then the phone's name (with two or more
   phones a checkmark pop-up; the card keeps its width), its battery and a lock while it is locked; away from the
   phone, the last-seen line; with no phone paired, "Open the Deck to pair a phone." (pairing stays in the Deck, phone
   settings in Settings). Below: the volume on one line (its symbol is a Mac while a phone window plays the sound
   here), four controls in one row, **Do Not Disturb**, the ringer's mode (**Sound**, **Vibrate** or **Silent**), **Ring Phone** / **Stop** and **Hotspot**, each a circle at rest and
   its own shape when on, the chosen app when several apps play, one **Live** row per notification (app · state · age, a
   wavy progress line, an ended row muted for a minute) each
   with its own **Dismiss** (it hides that row on the Mac only), **Open <App> on Mac** ⇧⌘C only while the phone
   reports an app in front ("Open Current App on Mac" with a generic icon when the app list does not know it) — when that
   app is a browser, the phone is unlocked and the person switched on the page read (Settings ▸ the phone ▸ **Browser**),
   the same row grows 8 pt and offers the page first: a globe, **Open <host> on Mac** with the page's title under it
   (never its path), then, after a hairline, the browser's own icon button for **Open <App> on Mac**; a private tab, a
   new tab, a locked phone or the switch off leaves the plain row — and one
   **WINDOWS** row (**Mirror** ⌘P · **Apps** ⌘K · **Pages** while the phone's browser has any). **Install APK…** is not on the card: it stays in the Phone
   menu, the Deck's drop and Finder's Open With. A **gear** at the card's top-right opens the icon's own menu.
   When the phone no longer trusts this Mac (or its connections switch is off) one banner row sits under the header
   with the same sentence the Deck shows and its **Pair again** action; it cannot be closed. The ringer opens
   Sound / Vibrate / Silent with the current mode checked; **Hotspot** opens **Share Wi-Fi** / **Share Mobile Data** /
   **Turn Off**, the same whether it was turned on here or on the phone, or **Turn On in Settings…** until its switch is on, and its word is the step while it
   works (Turning on… / Joining… / Finding phone… / Turning off…); the volume follows the pointer while it is dragged. A
   control that cannot work is dimmed and writes nothing on the card; its help tag and VoiceOver hint say why ("Open
   Phone Mirror first.", or "Connect your phone to use these." for all of them while the phone is away). The card opens with the keyboard on **Do Not Disturb**, with or without an AI agent
   connected; the ring shows once the keyboard is used, and never on the gear, the phone pop-up or **Disconnect**. The Deck's status pill opens the same card
   in a popover, without the gear.

   The status item's **secondary click** (a right-click, or ⌃-click) opens the app's command menu under the icon:
   **Settings…** ⌘, · **About Contigua** · **Quit Contigua** ⌘Q, with a separator before Quit. The card closes
   first if it is open. The card's **gear** opens that same menu under the gear, over the card, which closes with the command
   that is picked; its help tag is
   "Settings, About and Quit" and VoiceOver calls it "Settings and more". The panel has no Settings…/Quit rows of
   its own.
4. **Settings** (⌘,; also the settings gear at the Deck header's right): a System Settings–style window,
   720 × 560, with a sidebar and a detail column. The sidebar opens with **Phones** — a row per phone (icon,
   name, a dot plus **Connected** / **Connecting…** / **Reconnecting…** / **Offline** / **Pair again** and,
   while it is not connected, when it was last seen; **In Use** on the one the rest of the app shows) and an
   **Add Phone…** row — then **This Mac**: **General** (**Open at login**, **Show in menu bar** and
   **Show phone apps in the Dock**; **Share clipboard with your phone**, off until it is turned on, with one line
   saying what it sends; **Show phone files in Finder**, only when this build and signature can serve Finder, with
   one line about deleting; **Windows** with **Density**, **Show controls after** and any **Density by app**;
   and last **Not available in this build** listing every shipped feature this
   copy or launch cannot offer — **Show phone files in Finder** when missing its extension, unsigned, translocated, or
   lacking an Apple Team ID, and **Spotlight for phone apps**
   when CoreSpotlight refuses this launch — as uniform status rows with their reasons, followed by one footer naming
   the signature and whether macOS keeps its Local Network access after updates, ending with **How to sign or build
   Contigua…** while anything is restricted), **Input** (**Secondary click**, **Hover over Android apps**) and **AI agents**. A phone opens its page in the detail:
   a header with its icon, name, state and **In Use** or **Use This Phone** (**Pair Again…** when it no longer
   trusts this Mac, also beside **In Use**), then the plain sections **Phone** (**Model**, **Rename…**, **Warn when the battery is low**, on by default, **New photos** and **Chats when sharing**, both off by default), **Notifications** (**Share notifications
   and Now Playing**, **When I click a notification** with **Open on this Mac** / **Open on the phone** / **Do
   nothing**, and **Muted apps** with its count, a search field and a **Muted** checkbox column, the kinds of an app under it), **Browser**
   (**Read the page open in the phone's browser**, off by default: the phone's own switch, mirrored — the phone's Home
   shows the same one — so it changes only while that phone is connected and otherwise says "Connect this phone to
   change this setting."), **Applications**
   (**Save all apps as shortcuts**),
   **Screen** (**Keep the phone screen off**) and **Forget** (**Forget This
   Phone…** alone at the end). The window title is the open page's name, and that is the only other place a phone is named: no
   section heading carries it. ⌘, reopens the last page (the in-use phone, or **General** with no phones); the
   sidebar has the keyboard, ↑/↓ move between rows and Tab moves into the page; **Add Phone…** opens the
   pairing sheet without moving the page. Any phone is one click away and its settings are editable whether or
   not it is in use (they apply on its next connection); forgetting the open phone opens the phone in
   use, else **General**. Muted apps lists the apps this Mac already has for that phone, muted first, with a
   mark on apps that sent a notification this session, "System UI" for `com.android.systemui` and the package
   name for an app with no name. When the phone has not been granted notification access, the page says
   **Allow notification access on the phone.** under the switch. When this Mac's own notifications are off for
   Contigua, it says **Notifications are turned off for Contigua in System Settings.** with **Open System
   Settings** and **Check Again**. Every other explanation is a help tag. The Dock shims rebuild on a rename. Nothing else.

    A **nickname** ("Rename…" dialog) is 1–40 characters, trimmed; empty keeps using the phone's own name. It is the one
    name everywhere: the Deck title, the menu bar, the chip's voiceover copy, failure banners, notifications from the phone
    ("Copied from *Nickname*"), Spotlight entries ("App (Nickname)"), phone and app window titles ("WhatsApp (Nickname)"),
    and the Dock shim names — open windows retitle at once and the phone's shims rebuild with the new name.

Status/feedback: a single connection chip in the Deck toolbar and the menu-bar panel. Reconnecting is silent: a remembered phone
connects by itself at launch and after any drop, with back-off, and the UI shows "Offline" (never an error code) only after 15 s
without a connection. Errors are one line, inline, never modal.

## Android app

Material 3 Expressive, edge-to-edge, dynamic color, light/dark.

1. **The first run** (PHONE-35):
   1. The opening, about two seconds: a blue drop floods the pink screen, the O
      pops out of it and drops into the C with a click, and stickers burst out,
      one for each thing Contigua carries. Then *Contigua*, *Continuity for Mac
      and Android* — **Get started**. The stickers can be thrown about, the O
      pulls out of the C and snaps back, and all of it is felt. A tap skips ahead.
   2. *Add a computer* — the blue screen shrinks into Contigua's icon in a Mac's
      Dock, and a pointer opens it and finds the phone; under it a phone reads the
      code in a browser, and the two take turns until a computer is paired. **Open
      camera** is for the browser's code; **Later** moves on without one. Your
      Computers has the same page (PHONE-37).
   3. *Three to go* — what this phone still needs, ticked as the phone reports it:
      Get Shizuku, Start Shizuku, Allow Contigua in Shizuku, Keep running in the
      background, Allow notifications. One button does the next thing. **Later**
      goes to Home, which names whatever is still missing.
2. **Home** (the look: design/one-look.md): one flat colour, the mark, one
   headline and one button at the bottom.
   - **Ready** (light blue) and **In touch** (blue): **Pause**. **On a break** ·
     "Back at *time*" (the weekday too when it is not today): **Turn on now**.
     **Turned off**: **Turn on** (both pink).
   - Yellow when something is wrong, the headline naming it and the button
     fixing it: **Shizuku stopped** (**Open Shizuku**), **Shizuku isn't
     installed** (**Get Shizuku**), **Allow Shizuku** (**Allow**), **Shizuku isn't
     answering** (**Try again**), **Shizuku runs as root** · "Start it with
     Wireless debugging." (**Open Shizuku**), **Can't read notifications** and
     **Can't show pairing requests** (**Allow**), **Versions don't match** · which
     side to update, **Macs can't see this phone** (**Try again**), **Couldn't
     start** (**Retry**). Only these three states print a second line.
   - Three switches, a shape when on and a plain circle when off: **Keep
     running**, **New computers** and **Web page**. A screen reader hears their full
     names (Keep running in the background, Allow new pairings, Share open
     webpage), On or Off, and what that means. The last two are greyed out while
     connections are off. Without the battery exemption **Fix battery limits**
     sits under them.
   - Keep running on: the service survives the app being swiped away from
     Recents and starts at boot. Off (the default): it runs only while Contigua's
     task is open, then stops and closes its listening socket.
   - New computers off refuses unknown Macs before any code; paired Macs still
     connect. Default on.
   - Web page is the same switch as the Mac's Settings ▸ the phone ▸ **Browser**,
     mirrored both ways (`page.enable` / `page.state`). Default off; private tabs
     are never read, and the phone answers only while it is unlocked with the
     screen on.
   - No notification-sharing switch: the switch lives on the Mac, per phone
     (Settings ▸ Phones). When a Mac turns it on, the phone asks for
     notification-listener access by itself; if that fails the home says so, and
     a later grant starts forwarding on its own.
   - **Pause** (PHONE-28, PHONE-29) asks **An hour**, **Until tomorrow** (08:00
     the next day) or **Until I turn it on**. All three end the session at once
     and keep every pairing; the first two come back by themselves, the last
     says "Turned off" with **Undo** for 4 s. While the button is a fix, Pause
     waits in the overflow.
     Pulling the logo's O off the C asks the same; putting it back ends a pause
     (PHONE-34).
   - The chip at the top, the connected Mac's name or **Your Computers**, opens the
     list: each Mac, **In touch** or when it last was, **Forget** by swipe or
     overflow, **Add a computer** (a moving picture for a Mac and one for a browser, with
     **Open camera**; PHONE-37), and **Forget all**.
   - **Quick Settings tile** (PHONE-27): **Contigua**, on with "Connections on",
     off with "Connections off" or "Back on at *time*" while paused. A tap
     turns connections off, or on; on a locked phone it only turns them off.
   - No pairing button: a pairing starts on the Mac and arrives as the
     prompt. A finished pairing says "Paired with *Mac name*." once.
   - The overflow (**More options**) holds **Export diagnostics**: a
     redacted text report (versions, health, counts and recent state
     transitions; never names, Wi-Fi names, codes, paths or keys) handed to
     the share sheet (PHONE-25).
   - Ongoing notification (channel **Connection status**): "Ready for your computer"
     while listening, "Connected to *Mac name* · *N* windows" when a Mac is
     connected (singular for one window), "Connections are off" with a **Turn on**
     action while the master switch is off, and the Shizuku state by name when it
     cannot serve ("Shizuku is running as root", "Shizuku isn't answering",
     "Shizuku isn't installed", "Shizuku not running", "Shizuku permission
     needed"); "Starting…" only while it has not answered yet. No port numbers.
3. **Pairing prompt**: high-priority notification with the code and Allow/Deny, and,
   if the app is in the foreground, a floating card with the code, each digit in its shape
   ("Same code? Tap Allow.") — 16 dp from the sides and 16 dp above the
   navigation bar, rounded on all corners, not a bottom sheet under the gesture
   handle. Under the hint an "Expires in *m:ss*" line in monospaced digits counts
   down once a second; TalkBack reads the code digit by digit ("Pairing code 4 8
   2 9 1 3") and announces it politely. With this phone's notifications off the
   card adds "Notifications are off, so this request shows only while Contigua
   is open."
   It disappears by itself when the Mac cancels or the request expires.
4. **Send to Mac** (the share target, docs/specs/share-clipboard.md SHARE-4/5/15/22): no
   screen of its own. It takes a link, text, or one to ten files of any type. Toasts:
   "Opening on your Mac" (a link), "Copied to your Mac" (text), "Sent to your Mac" (one
   file), "Sent *N* images to your Mac" / "Sent *N* files to your Mac", and "Sending to
   your Mac…" at once for files of 1 MB or more. While a Mac is paired and Allow
   connections is on, **Direct Share** keeps one shortcut at the top of the system share
   sheet: "Send to *Mac name*" while that Mac is connected, "Send to Mac" otherwise; it
   goes away when no Mac is paired or connections are off. On the Mac a link opens, text
   is copied ("Copied from *phone*"), an image is saved to Downloads/Contigua and copied
   ("Image from *phone*"), and any other file is only saved there ("File from *phone*",
   the file's name, **Show in Finder**): the Mac never opens or runs a shared file and
   leaves the clipboard alone for it.

## Mac windows

### Opening a window

The loading state (L1 "Splash"): the app's icon on one shape that keeps
changing (never a made-up percentage), on light blue, and the app's name.
VoiceOver hears **<App> — opening on <phone>**.

The cover is the whole picture area in every style: one sheet from the top of
the content (in Compact, under the system's title bar), with only the traffic
lights on the top row, where the style puts them (Framed's 12 pt, Immersive's
7 pt, AppKit's own in Compact), so the first frame never moves them. Our bar
controls — the window's actions and Live Text — are hidden until the first
frame. Framed's frame — its material and rim — and Immersive's pill arrive
with the first frame; the stored style does not change.

- 0–5 s: the icon on its shape and the name.
- 5–20 s: the same, plus **Taking longer than usual** and **Cancel**. Cancel
  closes the window and cancels the open on the phone.
- The phone's refusal, or 20 s without a frame: yellow, the icon faded;
  **Can't open <App>** and, when the phone's error code has one, a
  reason line (**The app is disabled on the phone.**, **The app isn't installed
  any more.**); **Close** only. No **Try Again**: asking again cannot work.
- The Phone Mirror wears the same cover: the phone's name and
  **Can't show your phone**. A phone that cannot capture its
  screen (`mirror_unavailable`) puts its sentence on the reason line:
  **This phone can't share its screen with Contigua.**
- The cover is a frozen mode: no input reaches the phone, and the bar's
  phone-side controls are dimmed. The stall watchdog runs only after
  the first frame.

### A second window of one app

Some apps can run more than once on the phone (the phone says which). **New <App>
Window** (⌘N, File) opens one more window of the app in front; every other way in
— the Deck cell, the Dock, Spotlight, a notification, a shortcut without the
new-window argument — raises the window the app already has. A window of an app
with two or more open is named **<App> — <task label>**; a lone window keeps
**<App>** and is named <App> (<phone>).

- **Next Window ⌘`** brings the next window of the app in front, wrapping; it
  sends nothing to the phone, and with one window it does nothing.
- The Dock app's and the Deck cell's menus list **New <App> Window** and, below
  it, one item per open window, the front one checked; picking one raises it.
- When the app cannot open another, the New item says why in its help tag:
  **<App> opens one window at a time.**, **Close a <App> window to open another.**
  (the phone's limit, four by default) or **Opening on your phone…**; while the
  link is down it reads **Reconnecting…**, then **Phone offline**. A disabled item
  sends nothing.
- A phone that refuses one anyway closes the window that asked and the Deck says
  **Close a <App> window to open another.**

### Closing a window

Each streamed app behaves like its own Mac app when its window closes (WIN-88).
Closing the window you are working in (⌘W, the close light, or the phone ending
it) moves you to that app's next window, front to back, even when another app's
window sat above it. Closing an app's last window — or the Phone Mirror, a link
or a handoff window — leaves the desktop calm, as ⌘W on any Mac app's last
window does: no other streamed app, the Deck or Settings comes forward or takes
the keyboard, no other Mac app is switched to, and every window stays where it
was. Click the window you want next. Closing a window
in the background, or every window at once (switching phones, quitting), moves
nothing.

### Keep on Top

**Window ▸ Keep on Top** (⌥⌘T) keeps the key stream window — an app, a link or
handoff window, or the Phone Mirror — above the Mac's other windows, so a chat
or a monitor stays in sight while you work in another app. Its checkmark is that
window's own; the Deck, Settings and sheets never float, and with one of them key
the item is disabled.

- The choice is remembered per app (and once for the Phone Mirror) and comes
  back the next time that app's window opens; another open window of the same
  app keeps its own.
- Full screen still wins: entering the system's full screen lays the window
  flat, and leaving it puts it back on top. A full-screen Space of another app
  still covers it.
- The help tag says what it does not do: **Keeps this window above your other
  windows. A full-screen Space still covers it. While it stays visible it keeps
  streaming; hidden or minimised, it pauses.**

### Two Macs, one phone

Up to three Macs can be connected to one phone together, each with its own windows. Nothing asks which
Mac is "active": what you do on a Mac happens there.

- **An app comes to the Mac you open it on.** On the Mac that had it, its window stays in place under
  the blurred last picture: **Moved to Studio Mac**, with **Bring It Here**. An app that can run twice
  simply opens on both.
- **Nothing moves by itself.** A Mac that reconnects, or an AI agent, never takes an app you are using
  on another Mac.
- **Four app windows for the phone, not for each Mac.** At the limit the New items say where the others are:
  "Pixel 9 runs 4 app windows at once. Close one here or on Studio Mac." Opening one more anyway is
  refused in its own window, not in a banner somewhere else: **No room for Chat yet**, that sentence,
  and **Try Again**. Nothing is closed for you.
- **The phone asks which Mac** when you send something and more than one is connected: a sheet, "Send to",
  the Mac you used last on top. With one Mac nothing asks.
- **A fourth Mac** says "Pixel 9 is already connected to 3 Macs." and connects when one leaves.

### Continue on Phone

**Phone ▸ Continue on Phone** (⇧⌘↩) is the way back from **Open <App> on Mac**:
the key app, link or handoff window's app moves to the phone's own screen, where
it left off, and the Mac window closes on its own once the phone has it.

- It works only on a live app window while the phone is online. With the Deck,
  Settings, a sheet or the Phone Mirror key, a window still opening, Live Text
  on, a stalled picture or the phone away, the item is disabled, never hidden.
- The phone stays locked. The help tag says so: **The app moves to your phone's
  screen. It stays behind the lock screen until you unlock.** Contigua never
  wakes or unlocks the phone for it.
- When the phone cannot take the app back (or does not answer within five
  seconds) the window stays open and says **Couldn't move <App> to your phone.
  It's still open here.** for five seconds; Esc dismisses it and is not the
  phone's Back.

### Typing with an input method

A stream window takes the Mac's input methods (WIN-82): a dead key (⌥E then E
is **é**), holding a letter for the accent menu, Japanese, Chinese or Korean
candidates, the emoji picker (⌃⌘Space or 🌐E) and dictation. The phone only
ever receives the finished text, as if it were typed; its own keyboard stays
hidden.

- While a word is being composed it shows on a small glass strip at the bottom
  of the picture, never over the bar, and the system's candidate list opens
  beside it. Nothing reaches the phone until the input method commits.
- **Esc** while composing throws the word away and is not Back; with nothing
  being composed, Esc is Back as always.
- Leaving the window, resizing it, a frozen picture (Live Text, Not responding,
  a cover), the phone going offline, or a click on the picture also throw the
  word away, unsent.
- Shortcuts, the arrows, Return, Delete, Tab and the function keys reach the
  phone exactly as before, so games and editors behave the same. Holding a
  letter now opens the accent menu instead of repeating it, as in any Mac text
  field.

### Installing an app

- Phone ▸ **Install APK…** (or Open With / the "Install on Phone" Service) shows
  the install in the Deck's pill: **Sending x.apk… 40 %**, then
  **Installing x.apk…**, then the phone's own result.
- A phone that is paired but away: **Waiting for your phone…** with **Cancel**,
  and the sentence **Connect your phone to install apps on it.** (only with no
  phone paired at all: **Pair a phone to install apps on it.**) The install runs
  by itself when the link returns; Cancel drops the file.

### Sending files from Finder

- Select files in Finder, then right-click ▸ Services ▸ **Send to Phone**. The files go exactly
  as if they were dropped on the Deck: the same progress and result, the same 200 MiB cap and
  "one transfer at a time" refusal, and with no phone connected the Deck says
  **Connect a phone to send files to it.** A lone `.apk`/`.apks`/`.xapk` installs instead.
- Folders are not offered; a selection with no file says **Only files can be sent to the phone.**
  No dialog and no setting of its own.

### Low battery

One Mac notification per discharge, "*Phone* is at 15 %", with **Ring**: a click opens the Mac window. It
goes by itself when the phone starts charging (NOTIFY-26).

### Links in phone notifications

- A forwarded notification whose text carries exactly one web link (`http`/`https`) gets an
  **Open link** button after the phone's own buttons and **Copy code**, while the banner has
  fewer than three of them. It opens the link in the Mac's default browser; nothing is sent to
  the phone and nothing is copied. Two links, or any other kind of link, get no button.

### The Phone Mirror's bar from the keyboard

The window's keys are the phone's: Tab types on Android, Esc is Back, ⌘F is
Find in the app. The bar's four buttons get their own way in, so a person who
cannot use a pointer can reach them:

- **⌃Tab** moves the keyboard into the bar: the first button (Back) takes a
  focus ring. Press it again, or **Esc**, to give the keyboard back to the
  picture; nothing is sent to the phone either way.
- **←** / **→** (or Tab / ⇧Tab) move between the bar's enabled buttons, wrapping
  at both ends.
- **Return** or **Space** presses the focused button — the same action a click
  runs.
- A frozen picture (a cover, or Live Text) has no enabled bar button, so ⌃Tab
  has nowhere to go and the keyboard stays on the phone.

### Secondary click

Settings ▸ Input ▸ **Secondary click**:

- **Long press** (default): the touch goes down at the pointer, holds for
  Android's long-press timeout, then comes up, so the app's context menu opens
  as a right-click does. A drag while held moves the touch.
- **Back**: one Back, like the mouse's side Back button.
- **Nothing**: the gesture does nothing.

## Copy rules

Sentence case. No jargon on primary surfaces ("virtual display", "VD", "stream",
"HMAC", "port" only appear in diagnostics). Max one line of
helper text per element. Forwarded Mac notification banners stay silent
(`sound = nil`) so one message never chimes twice across phone and Mac.

## Keyboard shortcuts

Every keyboard shortcut the app defines (CONV-MAC-06). The first cell of each row is the shortcut, with
⌃ ⌥ ⇧ ⌘ for modifiers; `scripts/check-rules.sh` (R-KEY-1) reads this table, so a new shortcut outside
`MenuBar.swift` needs its row here. A bare key with no modifier is not a shortcut and is not listed.

| Shortcut | Action | Where |
| --- | --- | --- |
| ⇧⌘N | Add Phone… | File |
| ⌘K | Find Apps | View |
| ⌥⌘F | Cycle the window style (Framed → Compact → Immersive) | View |
| ⌃Tab | Move the keyboard into a stream window's bar (the Phone Mirror's, an app window's Back and New Window); ←/→, Tab, Return and Esc act there | Stream windows |
| ⇧⌘T | Live Text | View |
| ⌘+ | Larger: the Deck's icon size, or the window's density | View, Deck |
| ⌘− | Smaller: the Deck's icon size, or the window's density | View, Deck |
| ⌘0 | Actual Size: the Deck's icon size (back to its default, 125 %), or the window's density | View, Deck |
| ⌘P | Phone Mirror | Phone |
| ⇧⌘C | Open <App> on Mac | Phone |
| ⇧⌘↩ | Continue on Phone: the key app window's app goes back to the phone's screen (it stays behind the lock screen) | Phone |
| ⌥⌘O | Open Page on Mac | Phone |
| ⌥⌘V | Paste from Phone: the phone's clipboard, once, onto this Mac's (clipboard sharing stays as it is) | Phone |
| ⌘[ | Back | Navigate |
| ⇧⌘H | Home (phone mode) | Navigate |
| ⌘↑ | Recents (phone mode) | Navigate |
| ⌃⌘F | Enter / Exit Full Screen (one hidden View item; fn‑F is the shown system shortcut) | View |
| ⌘N | New <App> Window: one more window of the key window's app | File |
| ⌘` | Next Window: the next window of the key window's app, wrapping | Window |
| ⌥⌘T | Keep on Top: the key stream window stays above other windows (not over a full-screen Space) | Window |
| ⌘F | Find in the Deck: focus and select the search field (the field's help tag names the key) | Deck |
| ⌘1–⌘9 | Open the first nine visible tiles in reading order (the sections included) | Deck |
| ⌘, | Settings | Icon menu, Deck |
| ⌘Q | Quit Contigua | Icon menu, app menu |
| ↩ | Default button: Find my phone, Try again | Deck, pairing sheets |
| ⎋ | Cancel button: Cancel, Done | Pairing sheets |

In a stream window every other ⌘ or ⌃ chord goes to the menu bar first; one that no item takes reaches the phone's app as a Ctrl chord
(⌘T and ⌃T are both Ctrl+T, ⇧ is kept), so the app's own shortcuts work (WIN-15, MENU-15). The table's chords keep their meaning
there (⌘[ is Back; ⌘A, ⌘C, ⌘F, ⌘X, ⌘Z and ⌘V stay the phone's edit keys), and every ⌥ chord, every ⌃⌘ chord and ⌃Tab stay on the Mac.
