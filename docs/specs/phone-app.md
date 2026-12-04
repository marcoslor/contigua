# Phone app

Prefix: `PHONE`. Owner docs: [UX.md](../UX.md) § "Android app", [DESIGN.md](../DESIGN.md) §2–3, [PROTOCOL.md](../PROTOCOL.md) § "Transport", § "Phone screen" and § "Ring", [design/phone-mirror.md](../design/phone-mirror.md) (the panel hold), [design/notify.md](../design/notify.md) (the listener grant). Last reviewed: 2026-11-13, against main `8a313043` (PHONE-22 rewritten and PHONE-24 added for #142).

## Purpose

The Android app as a person sees it on the phone: one home screen that says whether this phone is reachable and why not, four switches, the Macs it trusts, the pairing prompt (a notification and, in the foreground, a floating card), the permissions it needs, the foreground service that keeps it reachable with its ongoing notification, and what "Turn Off Phone Screen" looks like from the phone's side — a dark screen that stays locked. The onboarding pager's copy and the pairing flows are UX.md's and pairing.md's (`PAIR-6`, `PAIR-16`); the Mac's side of every conversation is deck.md, settings.md, panel.md or phone-mirror.md. This spec owns the phone's own surfaces and answers the Android conventions here in full.

## User stories

| ID | Priority | Story |
|---|---|---|
| PHONE-S1 | P1 | As a person, I want one screen that says whether my phone is reachable and what to fix, so that "it doesn't work" is never a mystery. |
| PHONE-S2 | P1 | As a person, I want to decide whether Contigua keeps running and who may connect, so that my phone is not reachable when I do not want it. |
| PHONE-S3 | P1 | As a person, I want the pairing prompt where I am — over the app or as a notification — so that I can allow the Mac without hunting for the app. |
| PHONE-S4 | P1 | As a person, I want to see the Macs I paired and forget one safely, so that an old Mac cannot connect. |
| PHONE-S5 | P1 | As a person, I want each permission asked only when it is needed and to see why one is missing, so that a denial disables one thing, not the app. |
| PHONE-S6 | P2 | As a person, I want Contigua to stay reachable after a reboot or a swipe when I asked for that, and to stop when I did not, so that the switch means what it says. |
| PHONE-S7 | P2 | As a person, I want the screen dark while the Mac holds it off but my phone still locked, so that a mirrored phone does not light up my desk. |

## Settings inventory

| Setting | Scope | Store | Default | What it does | Where |
|---|---|---|---|---|---|
| Keep running in the background | per install | SharedPreferences `contigua` `enabled` | **off** | On: the service survives the app's task being swiped away, starts after a reboot or an app update (waiting up to 5 s for Shizuku's binder), and the row asks for the battery exemption while it is missing. Off: it lives only while the task lives, and no reboot or update starts it. | Home switch; the same action in onboarding, with the same words |
| Allow connections | per install | `allow_connections` | **on** | Off refuses every Mac (paired or not), drops a live session, stops advertising and shows "Connections are off"; unreadable values fail closed; every writer goes through one state machine (PHONE-29) | Home switch; the Quick Settings tile (PHONE-27); Disconnect (PHONE-28) |
| Connections paused until | per install | `allow_connections_off_until` (epoch ms) | 0 (no pause) | While Allow connections is off, the moment the phone turns it on by itself; the resume alarm is armed for it (PHONE-29) | The home's top-bar overflow while connections are on: Pause connections for 1 hour / until tomorrow |
| Quick Settings tile (system) | per install | the person adds it to their Quick Settings | not added | One tap turns Allow connections off, or on when the phone is unlocked (PHONE-27) | The system's Quick Settings editor |
| Allow new pairings | per install | `allow_pairings` | **on** | Off refuses an unpaired Mac before any code; paired Macs still connect. Disabled with "Turn on Allow connections first." while the master switch is off | Home switch |
| Share open webpage | per install | `allow_page_read` | **off** | On lets a connected Mac read the page open in a browser on the phone's own screen while the phone is unlocked and lit (SHARE-24). Mirrored with the Mac's Settings ▸ <Phone> ▸ Browser: the phone's value wins at every connect (`page.state`), a flip on the Mac (`page.enable`) is stored here. Disabled, keeping its value, while Allow connections is off (PHONE-31) | Home switch |
| Onboarding done | per install | `onboarding_done` | false | Home after the first run, the pager before it | Internal |
| Battery request made | per install | `battery_requested` | false | True once a battery-settings screen actually opened. It records that the offer was made; it never gates the onboarding step (PHONE-19) | Internal |
| Paired Macs | per install | `paired` (client id, name, fingerprint, last connected) | empty | The home list, the pins, and what the shell service trusts | Home list |
| Forget All Macs… | per install | rotates `identity_v2.json`, empties `paired`, sets `forget_association` until a push delivers it | n/a | Every Mac must pair again; the live session drops, the shell forgets what it cached and removes Contigua's companion association | Paired Macs ▸ the action beside the title, with a confirmation (PHONE-18) |
| Companion association (system) | per phone, owned by the shell user | `cmd companiondevice` association `02:c0:4e:00:00:01` | none until the first app window | Lets app windows run on a virtual device's displays, in a display group of their own (WIN-74, PHONE-24) | Made by the first app window; removed by Forget All Macs, which says so |
| Notifications (system) | per install | Android `POST_NOTIFICATIONS` | **off** until asked | The pairing prompt as a notification, the ongoing service notification and the ring | Onboarding step 3, in context |
| Shizuku permission (system) | per install | Shizuku grant | **off** until asked | The shell service that serves the session, the screen and the files | Onboarding step 2 and the home's Allow |
| Notification-listener access (system) | per install | `enabled_notification_listeners` for `PdNotificationListener` | **off** | The Mac's sharing switch needs it; the phone asks once at shell UID when sharing turns on | Requested by the Mac's switch; the home's attention item opens the system screen |
| Battery optimisation (system) | per install | Android exemption | not exempt | Keeps the service alive while the screen is off | Onboarding step 3, once |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| PHONE-1 | THE home's status card SHALL be one of Ready, Connected to <Mac>, Needs attention (with its kind) or Couldn't start, chosen in this order: Allow connections off; Shizuku not running; Shizuku permission missing; the shell binding keeps timing out while Shizuku answers; root Shizuku could not hand the session to the shell user (a root-drop failure, PHONE-20); the Mac asked for notifications and the listener grant is missing; a pairing prompt is pending and the notification permission is denied; a Mac connected; another Mac's refused version; the mDNS advertisement gave up (PHONE-26, Needs attention "Not visible to Macs"); the background switch off (Ready, "Stops when you close Contigua from recent apps."); a listening port (Ready); otherwise Couldn't start with Retry. | K1 `UiStateTest` (`running server with nothing connected is ready`, `a connected Mac wins over ready`, `connections off needs attention with the turn-on action`, `background off is ready and informational, not a warning`, `connections off outranks the background switch`, `shizuku not running needs attention`, `shizuku permission missing needs attention`, `enabled with everything healthy but no port is an error with retry`, `a broken shizuku outranks a notification grant`, `a shell helper that stops answering needs attention with retry`, `a dead shell helper outranks a notification grant`, `a root shizuku that cannot reach the shell user needs attention with open shizuku`, `a root shizuku failure outranks a notification grant and a pairing prompt`, `a broken shizuku and connections off outrank a root shizuku failure`, `[PHONE-1]` `an advertisement that gave up needs attention with try again`, `a connected Mac wins over not visible`, `not visible outranks background off and ranks below a pairing prompt`); `DeckViewModelTest` `[PHONE-1]` (GaveUp reaches the card, Retrying does not); `NsdMachineTest` `[PHONE-1]`; Compose screenshots `home_ready_*`, `home_connected_*`, `home_shizuku_not_running_*`, `home_notify_access_*` (light and dark) |
| PHONE-2 | THE card's copy SHALL be: Ready · "Visible to Macs on <Wi-Fi name>" (the word Wi-Fi when the name is unknown); Connected to <Mac name> · "1 window open" or "<n> windows open"; Shizuku not running · "Start it in the Shizuku app." (a phone without Shizuku · "Shizuku isn't installed" · "Install Shizuku to use Contigua."); Shizuku permission needed · "Allow Contigua to use Shizuku."; Shizuku isn't answering · "Contigua can't reach Shizuku. Try again restarts Contigua's connection." with Try again; Shizuku is running as root · "Contigua couldn't switch to the shell user. Start Shizuku with Wireless debugging instead." with Open Shizuku; Connections are off · "Turn on Allow connections." (while paused · "Back on at <time>." with Turn on now, PHONE-29); Connected to <Mac name> carries Disconnect (PHONE-28); Notification access is off · "Allow Contigua to read notifications on this phone."; Notifications are off (a pairing prompt is waiting) · "Allow notifications so your Mac can ask to pair."; Not visible to Macs · "Contigua couldn't announce this phone on <Wi-Fi name>. Try again, or check that your Mac is on the same network." with Try again (it SHALL NOT say "Visible to Macs" for an advertisement that gave up); Couldn't start · "Something stopped Contigua's connection."; it SHALL carry no port number, and the background-off card SHALL have no action button. | K1 `HomeScreenTest` (`background off says the service stops with the task`, `background off has no turn-on button`, `a phone without Shizuku offers to get it`, `a root shizuku that cannot reach the shell user says so and opens shizuku`, `[PHONE-2]` `an advertisement that gave up says not visible and offers try again`); `NsdMachineTest` `[PHONE-2]` (only GaveUp is not visible); Compose screenshots `home_ready_*`, `home_connected_*`, `home_shizuku_not_running_*`, `home_shizuku_not_installed_*`, `home_notify_access_*`; review of `strings.xml` |
| PHONE-3 | WHEN the card's action is used THE phone SHALL run exactly that fix: Turn on (and Turn on now) sets Allow connections, ending a pause (PHONE-29); Disconnect turns it off with Undo (PHONE-28); Open Shizuku opens Shizuku (or says it is not installed), on the Shizuku-not-running card and on the root card alike, and the root card's never restarts the service; Allow asks for Shizuku; the notification-access action opens the system's notification-listener screen; the pairing-prompt notification item asks for the notification permission; Retry starts the service again; Try again (the shell card) restarts Contigua's connection — the app's own process when Shizuku answers but every bind times out; a card with no action SHALL do nothing. | K1 `StatusActionTest.turn on fixes only allow connections`, `StatusActionTest.the root shizuku card opens shizuku`, `UiStateTest` (the kind → action table); review of `DeckViewModel.runStatusAction` |
| PHONE-4 | WHEN the Mac asks for notification sharing THE app SHALL pass the phone's listener grant into the status card and, IF it is missing, the card SHALL show "Notification access is off" with Allow. | K1 `DeckViewModelTest` `a missing listener grant while the Mac asked reaches the card` (the service's flag reaches `mapStatus`), `UiStateTest` `a missing notification grant while the Mac asked needs attention`, `HomeScreenTest` `a missing listener grant while the Mac asked shows the attention item`, Compose screenshots `home_notify_access_*` |
| PHONE-5 | THE home SHALL offer exactly four switches — Keep running in the background (default off), Allow connections (default on), Allow new pairings (default on, disabled with "Turn on Allow connections first." while the master is off) and Share open webpage (default off, PHONE-31) — and SHALL NOT offer a notification-sharing switch; toggling a gate SHALL push it to the shell service at once (Allow connections through PHONE-29's machine) and fix the advertisement (off stops advertising; on advertises when listening), and toggling the background switch SHALL NOT stop the running service (off lets it stop with the task; on starts it). | K1 `StatusActionTest.turning the background switch off keeps the service running`, `turning the background switch on starts the service`, `ConnectionGateTest` (the server gates, fail closed); K1 `HomeScreenTest` `the phone's home has no notification sharing switch`, `BackgroundSwitchNameTest` (onboarding and the home render one name); review of `Prefs` defaults and `DeckForegroundService.gatesChanged` |
| PHONE-6 | WHILE the app runs THE phone SHALL run one foreground service of type connectedDevice with an ongoing notification on the "Connection status" channel (low importance) whose text is chosen in this order: a connected Mac ("Connected to <Mac name> · 1 window" or "· <n> windows"); "Connections are off" while Allow connections is off, carrying one action **Turn on** that performs the same write as the card's Turn on (the pref, the pushed gates, the advertisement and the notification); "Shizuku is running as root" after a root-drop failure (PHONE-20); "Shizuku isn't answering" after a bind, route or service failure (PHONE-20, PHONE-23); "Shizuku isn't installed" on a phone without it; "Shizuku not running"; "Shizuku permission needed"; "Ready for your Mac" while listening; and "Starting…" otherwise; it SHALL update whenever a session, window, gate or Shizuku/binding state changes, tapping it SHALL open the app, and it SHALL carry no port number. No other state SHALL carry an action. | K1 `OngoingNotificationTest` (every input → text pair, the precedence, the single Turn on action), `OngoingNotificationServiceTest` (`connections off says so instead of ready`, `connections off carries the one action that turns them on`, `the turn-on action sets allow connections and updates the notification`, `a gate change pushed through the service action refreshes the notification`, `the home's gate toggle posts the gate action to the running service`, `a root drop says shizuku is running as root`, `a bind failure says shizuku is not answering`, `a connected Mac is named with its window count and no port`, `a session change refreshes the notification`, `a session ending returns the notification to ready`), `DeckForegroundServiceTest` (`the service stops when the task is removed and the switch is off`, `the service survives task removal when the switch is on`); review of `DeckForegroundService.updateOngoing` and `strings.xml`; preview of the phone's own notification is **untested** (the e2e has no phone UI) |
| PHONE-7 | WHEN the app's task is swiped away WHILE the background switch is off THE service SHALL stop serving — close the listening socket, stop advertising and stop itself — and WHILE the switch is on it SHALL keep serving; after a reboot or an app update THE app SHALL start the deck only when the switch is on, waiting up to 5 s for Shizuku's binder through one `goAsync` result and the sticky listener, SHALL start it exactly once when a binder that arrives later reaches the process, and SHALL NOT start it when the switch is off; WHEN the shell binding reaches Ready while no deck service runs and the switch is on THE app SHALL start the deck so the pairings and gates are pushed; with no tap and no launch the shell service SHALL be linked (`app link: … --> linked`) and listening within 15 s of the binder. | K1 `DeckStartupTest` (every state/event pair, the 5 s bound, the late binder, keep-running off, the ready guard), `DeckForegroundServiceTest` (the two task cases); emulator `update-race` (3 rounds: the APK installed over itself with the binder 1 s late, linked and listening within 15 s, the update's own pid, no tap or launch), `shizuku-restart` (3 rounds, PHONE-20); review of `BootReceiver`/`StartupRun` |
| PHONE-8 | WHEN a Mac asks to pair THE phone SHALL show, as a high-importance notification on the "Pairing requests" channel, "Pair with <Mac name>?" with "Code 123 456" and Allow/Deny, only alert once, time out and cancel after 120 s, and tap through to the app; WHILE Contigua is in the foreground it SHALL also show the floating card — 16 dp side margins, 16 dp above the navigation bar, all corners rounded, the code in large monospaced digits, the line "Check it matches your Mac.", under it "Expires in m:ss" in monospaced digits counting down once a second to the 120 s deadline (words and digits, not colour alone, PHONE-15), and Deny/Allow — and the card SHALL NOT be dismissed by Back or a tap outside; both SHALL disappear when the Mac cancels or the request expires, and only one request SHALL be pending at a time. | K1 `PairingDialogTest` `the card floats 16dp above the navigation bar inset`, `[PHONE-8]` `the card counts down the time left`, `an expired prompt reads zero`, `a prompt with no deadline shows no countdown`; `PairingCountdownTest` `[PHONE-8]` (m:ss, rounding, never negative); `DeckViewModelTest` `[PHONE-8]` (the deadline is 120 s after the prompt arrived), `PairCooldownTest` (the 30 s window), `SessionTest` (pairing.md PAIR-6); e2e `pair` `[PAIR-4]` (the same code on both screens); screenshots `pairing_dialog_light`/`_dark` |
| PHONE-9 | THE home's "Paired Macs" list SHALL show one row per paired Mac with its name and "Connected now" or "Last connected <relative time>", the live Mac first and then the most recently connected, "No Macs paired yet." when empty, and the relative times SHALL refresh on the next whole minute without polling; the home SHALL offer no "Pair new Mac" action, since a pairing starts on the Mac and reaches the phone as its prompt (PHONE-8, pairing.md PAIR-16, #384). | K1 `DeckPairedRowsTest.the live Mac is the first paired row`, `never connected Macs come last, newest connection first`, `UiStateTest` `the relative-time ticker wakes on the next whole minute`; `HomeScreenTest` `the home offers no pair new Mac button`; screenshots `home_ready_*`, `home_connected_*`; review of `HomeScreen` (`rememberMinuteTick`) |
| PHONE-10 | WHEN the person forgets a Mac by swiping its row or its overflow menu THE row SHALL disappear and a snackbar SHALL say "Forgot <Mac>." with Undo for four seconds; Undo SHALL keep the pairing; letting it expire SHALL remove the pin and tell the shell service; the overflow button SHALL read "More options for <Mac>". | K1 `HomeScreenTest.the paired row overflow is named for its Mac`; review of `DeckViewModel.forget`/`undoForget` and `HomeScreen`'s snackbar; the four-second undo is **untested** end to end |
| PHONE-11 | THE phone SHALL ask for a permission only in context, with a sentence saying why: notifications in the onboarding step "Allow notifications" ("Needed for pairing prompts."), Shizuku from the onboarding step or the card's Allow, the battery exemption from onboarding's "Let Contigua run in the background" once, and the notification-listener grant only when the Mac's sharing switch asks; a denied permission SHALL disable only its own feature (the prompt notification, the session, the sharing) and SHALL NOT disable the in-app pairing card or the rest of the app; and the onboarding Steps 2 (Shizuku) and 3 (Notifications) SHALL each carry one secondary "Skip for now" under the primary control that finishes onboarding and lands on Home, where the status card names what is still missing (PHONE-1, PHONE-2), so no step is a dead end. | K1 `UiStateTest` `shizuku row follows installed, running, granted order`, `notifications step completes on the grant and not on the background offer`; K1 `OnboardingScreenTest` (`skip for now on the shizuku step reaches home`, `skip for now on the notifications step reaches home`, `skip for now stores onboarding done through the finish action`); review of `DeckApp`'s launcher and `DeckViewModel`; screenshots `onboarding_shizuku_*`, `onboarding_notifications_*`; the pairing-prompt notification item (K1 `UiStateTest`, `HomeScreenTest`) |
| PHONE-12 | WHILE the Mac holds this phone's panel off THE phone's screen SHALL be dark while the mirror still renders and SHALL stay locked; the phone SHALL report `state.panel off` only while it actually holds it; a power press SHALL end the hold and restore the panel unless the Mac's keep-off setting is on, in which case the screen lights only until the next keep-alive step and the hold stands; a paused mirror SHALL hand the panel back and re-apply the hold on resume; every end — the Mac's request, the window closing, the session ending, a disconnect and crash recovery — SHALL restore the panel. | K1 `PanelHoldTest` (every state/event pair, every exit restores the panel), `PanelPowerSessionTest`, `PhoneWakeSessionTest`, `KeepAliveTest` (the hold pokes display 0 every 2 s); e2e `mirror` `[MIRROR-12]` (the power press); phone-mirror.md MIRROR-9/12 own the Mac's side |
| PHONE-13 | Contigua SHALL NOT unlock the phone, dismiss the keyguard, or change the lock screen, a screen timeout or another app's state: waking the screen is allowed, a power press still locks the phone, and "Turn Off Phone Screen" only holds the panel's power mode until it is handed back. | K1 `PanelHoldTest` (no action unlocks), `PanelPowerSessionTest`; review of `AndroidPower`; e2e `mirror` (the hold's ends); AGENTS.md's product promise |
| PHONE-22 | WHILE app windows are open THE phone SHALL keep only the window displays' own display group awake — a display-scoped wake lock and a keep-alive poke per window display, never display 0 — so the phone's own screen sleeps on its own timeout, a power press locks or wakes it with one press, and Always-On Display stays as the person set it; THE windows SHALL keep streaming and taking input while the phone is locked, asleep or in Always-On Display, through a lock and a wake, with no fade; for an app window THE phone SHALL NOT power the panel off, read the panel's input devices, wake display 0 or put the phone to sleep; and no display lock SHALL outlive its stream. (Until #142 a build that put the window display in the panel's group 0 got a dark-panel hold instead; that path is gone, and such a phone is refused, WIN-74.) | K1 `KeepAliveTest` (a step names the window displays and never display 0, the cadence with and without display locks), `StreamEpisodeTest` (every transition), `PanelPowerSessionTest` (the session's displays reach the policy); emulator `vd-group` (`ok [CTRL-14]`: a window on a locked phone stays ON and draws while display 0 stays off, and the panel's power mode is never written); real phone (a window opens, clicks and typing work in Always-On Display, the phone's own screen times out with a window open; the power-press checks for #3 and #24 are **untested**) |
| PHONE-14 | WHEN the Mac asks the phone to ring THE phone SHALL play the default alarm at the alarm volume for 1–30 s and show a Compose Material 3 high-contrast black "Ringing" activity (32 dp spacing, `<Mac> asked` when known else `Asked for by your Mac`, and a `>= 64 dp` Stop button) over the lock screen when the system allows it, plus a dismissable "Ringing" notification whose Stop action stops the ring; it SHALL stop on Stop, on the timeout and on audio-focus loss, and it SHALL NOT unlock the phone or change the alarm volume. | K1 `RingSessionTest`, `RingerControlTest`, `RingActivityTest`, `RingScreenTest` (`[PHONE-14]`); review of `RingController`, `RingActivity` and `RingScreen` |
| PHONE-15 | THE app SHALL follow the system theme — Material 3 dynamic colour and light/dark, edge-to-edge with the system bars' insets — and SHALL NOT convey a state by colour alone (the status card carries an icon, a title and a sentence; a connected row says "Connected now"); the Ring face (`RingScreen`) SHALL use Material 3 typography and dp spacing over a high-contrast black lock-screen surface; the home SHALL scroll and its card, switches and "Paired Macs" title SHALL share one left edge. | Compose screenshots (`home_ready_*`, `home_connected_*`, `home_shizuku_not_running_*`, `home_notify_access_*`, `pairing_dialog_*`, the onboarding pages — light and dark); K1 `HomeScreenTest` `the card, the first switch label and the paired title share a left edge`, `RingActivityTest`, `RingScreenTest` (`[PHONE-15]`); review of the Compose semantics |
| PHONE-16 | EVERY switch SHALL be a switch to its accessibility service with its own label and checked state; an icon-only control SHALL have a spoken label ("More options for <Mac>"); the card's reading order SHALL be icon, title, sentence, action; every text SHALL follow the system's font scale. | K1 `HomeScreenTest` `the paired row overflow is named for its Mac`; Compose semantics review (the `toggleable` role on each row); screenshots at the default scale |
| PHONE-18 | THE home's Paired Macs section SHALL offer Forget All Macs… while at least one Mac is paired; choosing it SHALL ask "Forget all Macs?" with the consequence ("Contigua will create a new identity for this phone and remove the companion device it uses for app windows. Every Mac must pair again.") and Cancel, and confirming SHALL rotate the phone's identity, empty the list, drop the live session through the shell service's reconcile (PAIR-20), remove Contigua's companion association (PHONE-24) and show "No Macs paired yet."; the action SHALL be absent while the list is empty. | K1 `PrefsIdentityTest` (`forget all Macs rotates the identity and drops every pairing`, `keeps the device id`, `forget all Macs asks the shell to remove the association until a push carried it`), `HomeScreenTest` (the action's presence/absence); screenshots `home_forget_all_light`/`_dark`; emulator `phone-reset` (the confirmation, then the live session ending and the refused reconnect) |
| PHONE-19 | THE onboarding step and the home switch SHALL share one keep-running action: ON SHALL store the pref, start the service and ask for the battery exemption only WHILE it is missing (the exemption dialog, then the app's battery page, then the system's exemption list; each failure logged and reported with "Couldn't open battery settings…"), OFF SHALL store the pref and leave the service running with the task; and the row SHALL say what the pref plus the exemption mean — "Keeps running after you swipe it away and starts when the phone restarts." with the exemption, "Battery restriction still on — Android may stop it." with a button that opens the settings without it, and "Runs only while Contigua is open." when off; onboarding SHALL show "On — Contigua keeps running in the background" with a check, or "Battery restriction still on" with the same button. The background offer SHALL NOT gate the onboarding step: the step completes on the notification grant alone (PHONE-11), so declining the switch (OFF) or leaving it ON while the exemption is missing never traps the person on the step. | K1 `KeepRunningActionTest` (pref, service, exemption only when missing, the reported failure), `BatteryExemptionTest` (the fallback chain), `keepRunningState` in `UiStateTest`, `StatusActionTest` (`the onboarding keep-running button does what the home switch does`), `HomeScreenTest` (both lines), `UiStateTest` (`notifications step completes on the grant and not on the background offer`); screenshots `onboarding_keep_running_on_*`, `onboarding_keep_running_restricted_*`, `home_keep_running_restricted_*`; emulator `background-switch` (the tap before/after, the swipe with on and with off) |
| PHONE-17 | THE app SHALL write no notification text, notification title, media title/artist/album, file name, pasteboard content, Mac pairing secret or key material to logcat or a crash report: ids, counts, states, sizes and hash prefixes only, and the pairing code is displayed, never logged. | review of every `Log` call in the app and the shell service; K1 `NotifyEventsTest`/`MediaArtTest` (their records carry no text); pairing.md PAIR-18, notifications.md NOTIFY-3 |
| PHONE-20 | WHEN Shizuku's binder arrives, or arrives again after its server died, THE app SHALL bind the shell user service by itself — binder received, permission check, bind, service ready — with no tap and no relaunch; it SHALL treat a Shizuku permission it cannot read (no binder, or not attached yet) as the last known answer and never as a denial, so a grant that survived the server restart asks for nothing; and the binding SHALL follow one state machine — NoBinder, NeedsPermission, Binding, Routing, WaitingRetry, Ready, Failed(reason) — where a bind failure or timeout retries at most 3 times with a 1 s then 2 s backoff, then ends the round in Failed and hands it to the slow ladder (PHONE-23) with no tap needed; a connect that lands after its timeout fired SHALL be routed, not dropped; and where a binder death returns to NoBinder so the next binder recovers without a tap. A bound service SHALL be Routing before it is Ready (issue #287): the app makes a fresh 128-bit nonce and calls `routeShell(nonce)` with a 20 s bound (the nonce lives 25 s); a service running as shell (UID 2000) answers SELF and serves; a service running as root (UID 0, Shizuku started with `su`) SHALL serve nothing itself — it refuses `startServer`, ignores the paired Macs, the identity, the gates and the callback, answers only `routeShell`, `status` and `destroy` through its binder (every other call is a `SecurityException`), and passes on only a 32-hex-digit nonce — and SHALL start one UID-2000 child (`app_process` from the same APK through `su`, trying four ways to ask `su` in order: a root manager's with the shell groups, a root manager's plain, AOSP's with the shell groups, AOSP's plain; on each `su` binary found, one per file, before the next), pass it the nonce over its stdin pipe only, and use it only when its `READY` names UID 2000, GID 2000 and no group 0, and the child SHALL hand its own service's binder to the app's `ShellAdoptProvider`, which SHALL accept it only from UID 2000 with the live, unexpired nonce (every attempt naming the nonce consumes it), after which the child serves and answers the app's UID only; the child SHALL restart at most 3 times (500 ms, 1 s, 2 s; a run of 60 s refills the budget), SHALL exit when the root service goes, and the app SHALL route again (reusing the live root service, no new bind) when the child's binder dies. A root service that cannot reach the shell user SHALL fail the round at once with `shell_no_su`, `shell_su_refused` or `shell_wrong_uid` and stay on the slow ladder; `shell_not_adopted` and `shell_route_timeout` are tries of the round, and a child that ran as shell but could not build its service (`start_failed`) answers `shell_not_adopted`. A route answer SHALL be used only while its route is current and the binding is Routing, and an adopted binder that died on its way SHALL be a service death, never Ready. Every transition SHALL be logged as `shell binding: <from> --<event>--> <to>` (the child's as `shell child: <from> --<event>--> <to>`), and a failure SHALL carry one of `bind_timeout`, `binder_dead`, `permission_denied`, `service_died`, `bind_failed`, `shell_no_su`, `shell_su_refused`, `shell_wrong_uid`, `shell_not_adopted`, `shell_route_timeout` plus, for a thrown call, only its exception class name; the nonce SHALL never be logged, put on a command line or in the environment. | K1 `ShellBindingTest` (every state/event pair, the bound, the backoff, the late connect, the recovery paths, the log tokens, Routing's permanent and transient failures), `ShellChildMachineTest` (every state/event pair, the form order across `su` binaries, `no_su`/`su_refused`/`wrong_uid`/`start_failed`, the READY check, the restart budget, the backoff, the healthy window), `ShellChildRuntimeTest` (in-memory children: the adoption, a death mid-adoption, a READY that is not the shell group, `start_failed`, a broken first `su`, a corrupt frame, the stop), `ShellChildFramesTest` (the pipe frames, corrupt and oversized frames), `ShellAdoptionTest` (UID 2000 with the live nonce only; root, app UIDs, a wrong, expired or replayed nonce, a null binder refused), `DeckServiceRootShimTest` (the root shim serves nothing, answers only its three calls and a 32-hex nonce, and routes through one child, UID 2000 answers SELF, another UID refuses, the child answers its app's UID only), `ShellBindingTest` (a late or dead route answer); emulator root-Shizuku check (Shizuku started as root on API 36: form 3 ready with `uid=2000 gid=2000 groups=10 groups_missing=0`, `shell adopt: accepted uid=2000`, `vd-group.sh` 0 failures across WIN-74/WIN-75/CTRL-14 locked open, files/apps working, child `kill -9` + shim `kill -9` EOF + app restart re-adoption + switch back to non-root UID-2000 `shell route: self` all passed 2026-11-29); emulator `shizuku-restart` (3 rounds on one boot: the server and the shell service die, the server starts again, the shell service serves again within 10 s with no tap and no permission prompt), `bootbind` (a second server survives ours: the app recovers without a tap, PHONE-23; written, not yet run); review of `ShizukuClient`, `DeckForegroundService` and `DeckViewModel` |
| PHONE-23 | WHEN the app's binder dies, or a bind round fails, THE app SHALL keep asking for the binder with no tap and no relaunch — a binder probe (a ping and a sticky binder-listener re-add; a pushed binder is then received) and, IF the binder answers, a fresh round — on one slow ladder of 10 s, 30 s, 60 s, then every 60 s; at the 60 s step with no binder it SHALL restart Contigua's own process exactly once per lost-binder episode, so a living Shizuku server pushes a binder to a new pid, and SHALL remember that across the restart (cleared on Ready) so the new process never starts a restart loop; it SHALL log `shell restart: <reason> --restart--> process` (and `--restart declined(<no_context|keep_off|already_restarted>)--> waiting` when it may not) and SHALL NOT kill, signal or restart Shizuku or any of its processes; IF the restarted process also fails to bind THE app SHALL stay on the slow ladder and show the card; WHEN the person uses Try again while the binder answers but every bind times out THE app SHALL restart its own process at once — a tap is consent, so it is not bounded by the episode flag, but it SHALL NOT loop by itself. | K1 `ShellBindingTest` (the table, the late connect, the ladder, the once-per-episode restart, the tap restart, the broadened binder-arrival paths); `UiStateTest` (`a shell helper that stops answering needs attention with retry`); emulator `bootbind` (one round: two servers, the app's server killed, the surviving one must serve again with no tap, our process restarted once; **written, not yet run** — the rig's starter kills every old server, so the second one is forked with `app_process`, and the last boot showed the APK must come from `pm path`, not `dumpsys` codePath; the person's phone install is the final proof); review of `ShizukuClient.restartSelf`/`probeBinder` (no Shizuku process is signalled) |
| PHONE-24 | THE phone SHALL make its virtual device (WIN-75) from one companion association of its own: owned by `com.android.shell` (the shell user the service runs as — under root Shizuku, the root service's UID-2000 child, PHONE-20; an association owned by the app is refused), profile `android.app.role.COMPANION_DEVICE_APP_STREAMING`, self-managed, and found by its fixed locally administered address `02:c0:4e:00:00:01`; WHEN a window needs the device and the shell owns no association with that address THE phone SHALL create it (`cmd companiondevice associate 0 com.android.shell <address> <profile> true`) and SHALL reuse it for every later window and after a restart; THE phone SHALL NOT change or remove any other association; WHEN the person confirms Forget All Macs THE phone SHALL remove it (`cmd companiondevice disassociate`), at once when the shell service is bound and else on the next push to it; THE log SHALL carry the association's id, the step and the command's exit code only. | K1 `CompanionAssociationTest` (the find on the platform's list formats, never another package's or address's association, the create and remove argv, an exit code that is not 0), `PrefsIdentityTest` (the removal flag rides every push until one is delivered), `HomeScreenTest` (`the forget all dialog names the companion device`); emulator `vd-group` (made with the first window, reused by the second, removed by Forget All) |
| PHONE-21 | WHILE a stream is live THE phone SHALL keep its picture's silence under one second: IF the encoder has produced no output buffer for 1000 ms THEN the stream SHALL send JSON `{"t":"window.still","stream":N}` from its own drain loop, and SHALL send it again once a second while the silence lasts; it SHALL send nothing while the stream is paused or covered (the Mac's `window.pause`) and stop when it closes; a stalled drain loop, a stuck session or a backlogged socket SHALL send neither frames nor `still`, leaving the Mac's WIN-17 to say "Not responding"; an encoder that hangs while the drain loop keeps polling reads as still (the known gap, not built for); the stream SHALL log its `still` count as a fact and every transition as `heartbeat: <from> --<event>--> <to>`. | K1 `IdleFrameWatchdogTest` (a fake vendor encoder that produces nothing: a `still` within 1.0–1.2 s and every second for 30 s, none while paused/covered/closed, no poll and no `still` from a stuck drain, every transition); emulator `static-stall` (with `debug.contigua.ignore_repeat_frame=1`: no `stall` for 30 s on a still Settings screen, `still` 25 on the phone and 25 on the Mac, 2026-11-01; the `debug.contigua.freeze_drain=1` phase is not run yet: a stuck drain is K1's case and the Mac's 1.5 s rule is e2e `nfr`'s); the S25+ field check remains for the vendor encoder itself |
| PHONE-25 | THE home's top bar SHALL offer an overflow ("More options") whose items are the two pause items while connections are on (PHONE-29) and **Export diagnostics**, leaving the home's four switches as they are (PHONE-5); WHEN the person chooses it THE phone SHALL write one UTF-8 text report to its own `cache/shared/contigua-phone-diagnostics-<UTC stamp>.txt` (replacing an older report there, and nothing else) and SHALL open the system share sheet (`ACTION_SEND`, `text/plain`, the file as `EXTRA_STREAM` with a read grant and the text as `EXTRA_TEXT`); nothing SHALL be sent until the person picks a target. The report SHALL carry only versions (app, version code, Android release and SDK, ABI, wire protocol), health states (Shizuku `not_installed`/`not_running`/`no_permission`/`granted`, the shell binding's state and last failure token, root drop ok/failed, service running, listening, the listening port as `listening_port=<n>` while bound or `listening_port=none` while not, the `allow_connections`, `allow_pairings` and `keep_running` gates, the battery exemption, the notification permission and listener grant), counts (paired Macs, open windows), whether a session is live, and the last 200 transitions of the shell binding, Shizuku, the foreground service and the session as closed tokens (oldest dropped first); every value SHALL pass the token filter, and the redactor (the Mac's rules: 64-hex and longer key material, IP and hardware addresses, `/storage`, `/data` and other paths, links, emails, pairing codes, Wi-Fi names, quoted text) SHALL be the net under it; it SHALL NEVER carry a Mac name, a Mac fingerprint or client id, the Wi-Fi name, a pairing code, notification or clipboard text, a file name or path, or key material. | K1 `DiagnosticsReportTest` (the ring's capacity and FIFO, deterministic lines, the redactor's kinds, the listening port line and that it carries neither an address nor the Wi-Fi name, a home state full of Mac names, a Wi-Fi name, a pairing code and key material rendering none of them, the report's fields), `HomeScreenTest` `the overflow offers export diagnostics and keeps four switches`; review of `DiagnosticsExport.share` (the share sheet, untested on a device) |
| PHONE-26 | WHILE connections are allowed and the server listens THE phone SHALL advertise `_contigua._tcp` and SHALL treat the advertisement as one state machine (Idle, Registering(n), Advertised, Retrying(n), GaveUp); IF a registration fails THEN it SHALL retry after 2 s, 4 s and 8 s (4 attempts in all) and then give up; WHEN the default network changes, the app comes to the foreground or the person taps Try again THE phone SHALL register again with a fresh budget (a confirmed advertisement is left alone on resume); stale callbacks from an earlier registration SHALL change nothing; only GaveUp SHALL make the card say "Not visible to Macs" (PHONE-1, PHONE-2); its log lines SHALL carry state tokens, attempt counts and error codes only, never the phone's name. | K1 `NsdMachineTest` `[PHONE-26]` (every state × event), `UiStateTest` `[PHONE-26]`, `HomeScreenTest` `[PHONE-26]`, `DeckViewModelTest` `[PHONE-26]`, `StatusActionTest` `[PHONE-26]` (Try again re-advertises through the running service only); review of `NsdAdvertiser` (the network callback, the main-thread machine) |
| PHONE-27 | THE app SHALL offer one Quick Settings tile labelled **Contigua** (`ConnectionsTileService`, bound only by the system through `BIND_QUICK_SETTINGS_TILE`, a toggleable tile) bound to Allow connections alone: active with "Connections on" while connections are on, inactive with "Connections off" while they are off, and inactive with "Back on at <time>" while they are paused (PHONE-29); a tap while on SHALL turn connections off and a tap while off or paused SHALL turn them on, through the same state machine as the home switch (the pref, the pushed gates, the advertisement, the notification and the home all follow); on a secured phone's lock screen a tap that would turn connections on SHALL do nothing, and the tile SHALL NOT unlock the phone or ask for its unlock; every change of the gate, whatever made it, SHALL ask the system to refresh the tile (`TileService.requestListeningState`), and the tile SHALL re-read the gate (and resume a pause that has ended) whenever it starts listening. | K1 `ConnectionsMachineTest` `[PHONE-27]` (the state → tile mapping, the tap → event mapping, the locked phone); `ConnectionsControlTest` `[PHONE-27]` (the tile service and the resume receiver as the manifest declares them); review of `ConnectionsTileService` and `ConnectionsControl.publish` |
| PHONE-28 | WHILE a paired Mac is connected THE home SHALL offer **Disconnect**, above **Forget** in that Mac's row overflow and as the Connected card's action; choosing it SHALL turn Allow connections off at once (so the live session drops, the advertisement stops and the Mac's reconnect is refused with `connections_off`, which the Mac reports as PAIR-35 says, instead of reconnecting on its backoff), SHALL keep every pairing and pin as it was, and SHALL show a snackbar "Disconnected. Allow connections is off." with **Undo** for four seconds (PHONE-10's idiom); Undo SHALL turn Allow connections on again; no row SHALL offer Disconnect while no Mac is connected. | K1 `ConnectionsMachineTest` `[PHONE-28]` (Disconnect is the off event, Undo the on event); `HomeScreenTest` `[PHONE-28]` (the card's Disconnect, the snackbar and its Undo, the row overflow's order, no Disconnect without a live Mac); `StatusActionTest` `[PHONE-28]` (Disconnect turns the gate off and keeps the pairing; Undo turns it on); Compose screenshots `home_connected_*`, `home_connected_row_light` |
| PHONE-29 | THE master gate SHALL be one state machine — On, Off, PausedUntil(time) — stored as `allow_connections` and `allow_connections_off_until` (epoch ms, 0 for none), and every writer (the home switch, the card's Turn on, the notification's Turn on, the tile, Disconnect and its Undo, the pause items, the resume alarm) SHALL go through it; WHILE connections are on THE top bar's overflow SHALL offer **Pause connections for 1 hour** (one hour from now) and **Pause connections until tomorrow** (08:00 local time on the next calendar day); a pause SHALL be "off" to everything that reads the gate (the shell refuses every Mac with `connections_off`, the advertisement stops, the ongoing notification says "Connections are off") and the card SHALL read "Connections are off" · "Back on at <time>." (the time alone on the same day, the weekday and time otherwise) with **Turn on now**; THE phone SHALL turn connections on by itself at the pause's end through one inexact alarm allowed while idle (`AlarmManager.setAndAllowWhileIdle`, no exact-alarm permission) delivered to a receiver no other app can reach, and SHALL check the pause again when the app comes to the front, the service or the tile starts and the phone boots, re-arming an alarm a reboot cleared; Turn on now or turning the switch on SHALL end the pause and cancel the alarm, turning the switch off SHALL make it off for good, and a pause SHALL NOT be offered or applied while connections are off; its log lines SHALL carry the state and event tokens only, never a time. | K1 `ConnectionsMachineTest` `[PHONE-29]` (every state × event, the pause lengths, daylight saving), `ConnectionsControlTest` `[PHONE-29]` (the stored values, the alarm armed, cancelled and re-armed, the due check turning connections on), `UiStateTest` `[PHONE-29]` (a pause maps to Connections are off with its end), `HomeScreenTest` `[PHONE-29]` (the paused card and Turn on now, the overflow's pause items only while on); Compose screenshots `home_paused_*` |
| PHONE-30 | THE phone app SHALL offer two ways to send what is in front to the Mac without opening Contigua, both through the shell service's existing session (SHARE-23): a **Send to Mac** Direct Share target in the system share sheet — one long-lived dynamic sharing shortcut declared in `res/xml/shortcuts.xml` (`<share-target>` for `ShareActivity`, `text/plain`, category `app.contigua.share.TEXT_TARGET`) and pushed only WHILE a Mac is paired — and a **Send Page to Mac** Quick Settings tile (`SendPageTileService`, `BIND_QUICK_SETTINGS_TILE`); WHILE the phone is locked THE tile SHALL show unavailable and a tap SHALL send nothing — it SHALL never call `unlockAndRun()`, dismiss the keyguard or wake the screen —; WHEN tapped unlocked THE tile SHALL bind the shell service off the main thread as "Send to Mac" does, call `shareFrontPage()` once and show one toast: "Sent to your Mac", "No webpage to send", "No Mac connected", "Couldn't send to your Mac", or "Start Shizuku to send to your Mac." WHEN no shell service is bound or the root shim refuses the call (SHARE-15); the shell's `shareFrontPage()` SHALL log only its status code and its time. | K1 `ShareShortcutsTest` `[PHONE-30]` (the shortcut's id, label, category, long-lived flag, and none with no Mac paired), `SendPageTileTest` `[PHONE-30]` (locked: unavailable and nothing sent; each status's toast; no shell), `DeckServiceRootShimTest` `[PHONE-30]` (the root shim refuses `shareFrontPage`; a service with no server answers no session); review of `SendPageTileService`, `shortcuts.xml` and the manifest entries |
| PHONE-31 | THE home SHALL offer a **Share open webpage** switch, placed after Allow new pairings in the same switch group and on the same left edge, with the supporting line "Lets your Mac offer the page open on this phone while it is unlocked.", **off** until the person turns it on and stored as `allow_page_read`; WHILE Allow connections is off it SHALL be disabled and keep its stored value, as Allow new pairings does; WHEN the person flips it THE app SHALL store the value, push it to the shell service (`setPageReading`) at once, and the shell SHALL send `page.state` to a connected Mac (SHARE-24); THE app SHALL push the stored value at every shell bind, with the gates; WHEN the connected Mac flips its Settings ▸ <Phone> ▸ Browser switch (`page.enable`) THE shell SHALL tell the app (`onPageReadingChanged`), and the app SHALL store the value and move the home switch at once, without a relaunch; the switch SHALL never unlock, wake or change anything on the phone by itself. | K1 `UiStateTest` `[PHONE-31]` (the default is off, the value reaches the home state), `HomeScreenTest` `[PHONE-31]` (the row, its supporting line, off by default, a tap reports the new value, disabled while Allow connections is off), `DeckViewModelTest` `[PHONE-31]` (a flip stores the pref and pushes to the shell; the shell's `onPageReadingChanged` moves the switch), `DeckServiceRootShimTest` `[SHARE-24]` (the root shim refuses `setPageReading`); Compose screenshots `home_*` (light and dark) |

Priority note: PHONE-1, 2, 3, 5, 6, 7, 8, 9, 11, 12, 13, 17, 21, 22 and 23 are P1; the list's detail, the undo, the ring face, the visual rules, the quick controls (PHONE-27, 28 and 29) and the webpage rows (PHONE-30 and 31) are P2.

## States and events

The home is one status machine (`mapStatus`, `android/app/src/main/java/app/contigua/ui/DeckUiState.kt`). Every input is read from the service's and Shizuku's current state; nothing is stored as a second flag.

| State | Event | Result |
|---|---|---|
| any | a state change (service, Shizuku, session, gates, listener) | the card is recomputed in the precedence of PHONE-1; the first matching state wins |
| Ready / Connected | Allow connections turned off | Needs attention (Connections are off), Turn on; the session drops and advertising stops |
| Needs attention (Connections are off) | Turn on | Ready (or Connected when a Mac returns) |
| Connected | Disconnect (the card or the row overflow) | Needs attention (Connections are off), Turn on; the snackbar offers Undo for 4 s, which returns to Ready (PHONE-28) |
| Ready / Connected | Pause connections for 1 hour / until tomorrow | Needs attention (Connections are off · Back on at <time>.), Turn on now (PHONE-29) |
| Needs attention (paused) | the pause's end (the alarm, or the next resume, start or boot check) | Ready (or Connected when a Mac returns) |
| Needs attention (paused) | Turn on now | Ready; the alarm is cancelled |
| Needs attention (Shizuku not running) | Shizuku started | Shizuku permission needed, or Ready when granted |
| Needs attention (Shizuku permission) | Allow granted | the service starts; Ready |
| Needs attention (notification access) | a later grant | the item goes away; forwarding starts without another Mac toggle (NOTIFY-2) |
| Ready (background off) | the task is swiped away | the service stops; the card is not visible |
| Ready (background on) | reboot or app update with Shizuku late | the deck waits up to 5 s for the binder, starts, pushes the pairings and serves; Ready |
| any | no port while enabled and healthy | Couldn't start, Retry |
| Ready (Shizuku answers) | each bind round times out | Needs attention (Shizuku isn't answering), Try again: Contigua's own process restarts (PHONE-23) |
| Ready (root Shizuku) | the shell-user handoff fails (a root-drop token, PHONE-20) | Needs attention (Shizuku is running as root), Open Shizuku; the slow ladder keeps routing |
| Needs attention (any) | Retry | the service starts again; the card follows the new state |

### The shell service binding (PHONE-20)

`android/core/src/main/java/app/contigua/app/ShellBinding.kt` is the one state
machine for the app's binding to the shell user service; `ShizukuClient` performs
its actions and keeps no binding flags of its own. A round is at most 3 binds
(5 s timeout each, 1 s then 2 s backoff); a round that fails, or a lost binder,
goes onto one slow ladder — 10 s, 30 s, 60 s, then every 60 s — that probes for
the binder and starts a fresh round when one answers, so nothing needs a tap.
The ladder step is part of the state, so a fresh round resumes it instead of
starting over. A bound service is routed before it is Ready (issue #287):
`routeShell` answers SELF at UID 2000, or, at UID 0, hands over the root
service's UID-2000 child; the round's three tries are shared by binds and
routes, and a bind while the root service's binder is alive reuses it instead
of binding again. A process restart is logged as `shell restart: <reason>
--restart--> process` (or `--restart declined(<no_context|keep_off|already_restarted>)--> waiting`);
Shizuku and its processes are never signalled.

| State | Event | Result |
|---|---|---|
| NoBinder | Started (a fresh process or a re-attach) | NoBinder: probe for the binder |
| NoBinder | binder received | NeedsPermission, check the permission |
| NoBinder | a probe found no binder | NoBinder: wait 10 s, then 30 s, then 60 s, then every 60 s |
| NoBinder | the 60 s step with no binder | NoBinder: restart our own process once (`RestartSelf`, bounded), wait 60 s |
| NoBinder | Retry (no binder to bind with) | Failed (binder_dead) with the first 10 s wait |
| NeedsPermission | permission granted | Binding (1): bind, arm the 5 s timeout |
| NeedsPermission | permission denied | NeedsPermission: the card keeps Allow |
| NeedsPermission | Retry | check the permission again |
| Binding (n) | bound | Routing (n): `routeShell`, arm the 20 s timeout |
| Binding (n) | bind failed / timed out / service died | n < 3: WaitingRetry (n) with backoff, then Binding (n+1); else Failed (reason) with the next slow wait (10 s, 30 s, 60 s, then 60 s) |
| Routing (n) | routed (SELF, or the child adopted) | Ready: the foreground service starts the server |
| Routing (n) | `shell_no_su` / `shell_su_refused` / `shell_wrong_uid` | Failed (reason) at once with the next slow wait: the root card shows, the ladder keeps probing |
| Routing (n) | `shell_not_adopted` / route timed out (`shell_route_timeout`) / service died | n < 3: WaitingRetry (n) with backoff, then Binding (n+1); else Failed (reason) with the next slow wait |
| Routing | Retry | Routing (1): route again with the full budget |
| Routing | permission denied | NeedsPermission |
| Binding / Routing / WaitingRetry / NoBinder / Failed | binder dead | NoBinder: cancel the timers, probe now |
| WaitingRetry / Failed | bound (a late connect) | Routing: the connect is the service, even after its timeout |
| WaitingRetry | Retry | Binding (1): a new round with the full budget |
| Failed (any) | slow tick | Failed: probe for the binder |
| Failed (any) | a probe found no binder | Failed: wait the next ladder step |
| Failed (any) | a probe found a binder | NeedsPermission: a fresh round at the same ladder step |
| Failed (any) | binder received | NeedsPermission: recovery with no tap |
| Failed (any) | Retry | Binding (1) |
| Failed (any) | Try again while the binder answers | Failed: restart our own process now (tap), wait 60 s |
| Ready | service died (or the shell child's binder died) | WaitingRetry (0, service_died), then a new round |
| Ready | binder dead | NoBinder: cancel the timers, probe now |

### The root service's shell child (PHONE-20, issue #287)

`android/app/src/main/java/app/contigua/server/ShellChild.kt` is the one state
machine for the UID-2000 child a root (UID 0) user service starts; `ShellChild`
performs its actions. The child is `app_process` from the same APK through
`su` (`ShellServiceMain`); it refuses to run as anyone but UID 2000 (exit 2),
exits 3 when it cannot build its service, reports `READY` with its pid, uid,
gid and groups, and exits when its stdin reaches EOF, which it reads from its
first moment, so a child still starting dies with its root service. Its frame
pipe is a copy of stdout, and fd 1 itself is stderr. A `READY` that is not UID
2000 and GID 2000, or that carries group 0, is refused (`wrong_uid`); the log
counts the missing `inet` and `sdcard_rw` groups (`groups_missing=<n>`). A
child that has not reported ready in 8 s (4.1 s cold and 0.37 s warm on the API
36 emulator) is killed and counts as a death, and so is a live child whose
frames break (`bad_frame`). Forms 1–4 are the four ways on the first `su`
binary found (`su` on the PATH, then the root managers' paths, one per file),
5–8 the same on the second, and so on; the binary that answered `READY` is the
one restarts use. Transitions are logged as `shell child: <from> --<event>--> <to>`; the
child's stderr is reduced to counts.

| State | Event | Result |
|---|---|---|
| Off / Failed | a route needs the child | Spawning (1, form 1): start it |
| Spawning (a, f) | ready as UID 2000 | Ready (a, f) |
| Spawning (a, f) | died before ready | f < 4 × binaries: Spawning (a, f+1); else Failed (`wrong_uid` when `su` kept the wrong user, else `su_refused`) |
| Spawning (a, f) | this `su` binary cannot be started | the next binary's first form; after the last, Failed (`no_su`) |
| Spawning | no APK | Failed (`no_apk`) at once |
| Spawning | the child ran as shell and could not build its service (exit 3) | Failed (`start_failed`) at once: no other form; the route answers NOT_ADOPTED, so the app tries again |
| Ready (a, f) | died after ≥ 60 s ready | Restarting (2, f) after 500 ms |
| Ready / Restarting (a, f) | died | a < 4: Restarting (a+1, f) after 500 ms, 1 s, 2 s; else Failed (`crashed`) |
| Restarting (a, f) | ready | Ready (a, f) |
| any | a stale attempt or form | nothing |
| any with a child | stop (the root service goes) | Off: close its stdin, wait 1 s for its exit, then kill it and wait 1 s more |

A route answers ADOPTED when the child's `ADOPT_OK` arrives, NOT_ADOPTED on
`ADOPT_FAIL` or a child that died meanwhile, TIMEOUT when the child was not
ready or did not answer in 16 s, and the failed state's reason otherwise
(`crashed` and `start_failed` read as NOT_ADOPTED, so the app tries again).

### The master gate (PHONE-29)

`android/core/src/main/java/app/contigua/app/ConnectionsMachine.kt` is the one
state machine for Allow connections; `ConnectionsControl` performs its actions
(the stored values, the one resume alarm, and the publish: the gates pushed to
the shell, the advertisement, the ongoing notification, the home and the Quick
Settings tile). Transitions are logged as `connections: <from> --<event>--> <to>`
with closed tokens, never a time.

| State | Event | Result |
|---|---|---|
| On | Turn on / Due | nothing |
| On | Turn off (the switch, the tile, Disconnect) | Off: store off, publish |
| On | Pause (an end after now) | PausedUntil(end): store off with the end, arm the alarm, publish |
| On | Pause (an end not after now) | nothing |
| Off | Turn on (the switch, a card or notification Turn on, the tile, Undo) | On: store on, publish |
| Off | Turn off / Pause / Due | nothing: a pause never shortens the person's off |
| PausedUntil | Turn on (Turn on now, the switch, the tile) | On: cancel the alarm, store on, publish |
| PausedUntil | Turn off (the switch) | Off: cancel the alarm, store off, publish |
| PausedUntil | Pause (an end after now) | PausedUntil(new end): store it, move the alarm, publish |
| PausedUntil | Pause (an end not after now) | nothing |
| PausedUntil | Due at or after the end | On: cancel the alarm, store on, publish |
| PausedUntil | Due before the end | PausedUntil: arm the alarm again (a reboot cleared it) |

Ignored events, stated so nobody builds them: a second Retry while the service is starting, a listener grant while the Mac's sharing switch is off, a pairing answer with no pending prompt, and a notification-access item while the master switch is off (Connections are off wins).

### The boot/update start decision (PHONE-7)

`android/core/src/main/java/app/contigua/app/DeckStartup.kt` is the one state
machine for the receiver's decision; `BootReceiver`'s `StartupRun` performs its
actions and keeps no flags of its own. The wait is 5 s: the person's binder was
0.4 s late, and a `goAsync` result has about 10 s, so the start keeps the other
half. A binder that arrives after the bound still starts the deck once while the
process lives (the sticky listener stays registered until it starts).

| State | Event | Result |
|---|---|---|
| Idle | boot/update received, switch on, binder here | Starting: start the deck, finish the broadcast |
| Idle | boot/update received, switch on, no binder | Waiting (0 s): register the sticky listener, arm the 5 s timeout |
| Idle | boot/update received, switch off | Off: nothing, whatever the binder does |
| Waiting | the binder arrives | Starting: finish the broadcast, start the deck |
| Waiting | the timeout before 5 s | Waiting: the new elapsed time |
| Waiting | the timeout at 5 s | OutOfTime: finish the broadcast; the listener stays |
| Waiting | a second broadcast | Waiting: one broadcast decides, no second start |
| Starting | any event | Starting: the deck starts exactly once |
| OutOfTime | the binder arrives | Starting: the deck starts once, now without the broadcast |
| OutOfTime / Off | any other event | no change |

The second path: when the shell binding reaches Ready while no deck service runs
and the switch is on (`startsDeckWhenReady`), the app starts the deck, so the
pairings and gates are pushed. The deck service's own listener remains the one
caller of `onServiceReady`.

### The stream heartbeat (PHONE-21)

`android/core/src/main/java/app/contigua/server/IdleFrameWatchdog.kt` is the one
state machine for a live stream's silence; `WindowStream`'s drain thread feeds it
its clock and performs its actions, and keeps no idle flag of its own. A still
screen sends one `window.still` a second; a paused or covered stream sends
nothing; a closed one never sends again.

| State | Event | Result |
|---|---|---|
| Idle | an encoder is attached, or the stream resumes | Armed: due in 1000 ms |
| Idle | a tick, a frame, a pause | nothing |
| Armed | a frame | Armed: due moves to frame + 1000 ms (the clock restarts) |
| Armed | a tick with no output buffer at its deadline | Still: one `window.still`, due + 1000 ms |
| Armed | a second live | nothing (the encoder's clock is already running) |
| Still | a frame | Armed: due + 1000 ms |
| Still | a tick with no output buffer at its deadline | Still: send again, due + 1000 ms (a stuck encoder stays silent) |
| Armed / Still | a pause or a cover (`window.pause`) | Idle: nothing until the next resume |
| Armed / Still | close | Closed, with the stream's `still` count logged |
| Closed | any event | nothing: the stream is gone |

The service is a small lifecycle of its own (`DeckForegroundService`):

| State | Event | Result |
|---|---|---|
| Idle | the app's task starts | Starting: bind Shizuku, create the channels, show "Starting…" |
| Starting | Shizuku ready and gates pushed | Listening: start the server, advertise, "Ready for your Mac" |
| Listening | a Mac connects | Serving: "Connected to <Mac name> · <n> windows"; the gates still apply |
| Serving | the session ends | Listening; the last-connected time is stamped |
| any | Allow connections turned off | "Connections are off" with **Turn on**, which is the card's own write; no Mac is served |
| any | Shizuku cannot serve (root drop, a bind/route failure, not installed, not running, no grant) | that state by name (PHONE-2's words), never "Starting…" |
| Listening / Serving | the task is swiped away WHILE background is off | Stopping: `stopServer`, stop advertising, `stopSelf` |
| Listening / Serving | the task is swiped away WHILE background is on | no change (the service keeps serving) |
| Ready (onboarding step) | Keep running in the background tapped, exemption missing | On: the pref is stored, the service starts, the exemption screen opens; the background offer is not a gate, so the step still completes on the notification grant (PHONE-19) |
| On, restricted | the exemption granted later (back from the settings screen) | On — keeps running; the row says so on the next visit (the pager has already moved on) |
| the onboarding step | "Skip for now" tapped (Steps 2 and 3) | onboarding done; Home, whose card names whatever is still missing (PHONE-1, PHONE-11) |
| any | Shizuku is lost | Listening is lost: the port goes, the advertisement stops, "Starting…" (or the attention card) |
| any | Allow connections is turned off | the session drops, advertising stops, the server refuses everything; the service still runs |

The pairing prompt is `None → Pending → Answered` (pairing.md PAIR-6 owns the session machine and the 30 s cooldown):

| State | Event | Result |
|---|---|---|
| None | `pair.request` with Allow new pairings on | Pending: the notification and, in the foreground, the card |
| None | `pair.request` with Allow new pairings off | refused before any code (`pairing_off`); no prompt |
| Pending | Allow / Deny | Answered: the answer goes to the shell service; both surfaces disappear |
| Pending | 120 s / the Mac cancels | None; a deny-timeout answer goes to the Mac |
| Pending | a second `pair.request` in the same session | ignored |
| Pending | Back or a tap outside the card | ignored (the card stays until answered) |
| Pending | notifications denied | the card still shows while the app is in front; the notification is absent, and the home shows the "Notifications are off" attention item until it is granted (PAIR-6) |

## Phone count and connection

This surface runs on one phone. Its own list counts **Macs**; the Mac-side surfaces count phones (CONV-PD-01 there).

| Situation | The phone shows |
|---|---|
| 0 Macs | Ready (or an attention state); "No Macs paired yet."; a pairing prompt can still be answered. |
| 1 Mac | Its row with Connected now or the last-connected time; Connected to <Mac> while it serves. |
| 2+ Macs | One row each, live first then most recent; only one Mac can be connected at a time (a second is refused as busy); the Mac may hold a session to each of several phones at once, which does not change this limit; forget one and the others keep their pins. |
| The Mac is connecting | The phone's card still says Ready; the session's own state is the Mac's side (pairing.md PAIR-6, deck.md). |
| Connected | "Connected to <Mac name>" · "<n> windows open"; the ongoing notification says the same with no port. |
| The Mac is offline / reconnecting | Ready (the Mac's name is dropped when the session ends); the last-connected time updates. |
| The Mac's sharing switch on, listener missing | The notification-access attention item and "Allow" (when PHONE-4 is wired); the Mac says the same under its switch (SET-DEV-09). |
| Shizuku missing | "Shizuku not running" with Open Shizuku; a phone without Shizuku installed says "Shizuku isn't installed" with Get Shizuku, which opens its store or install page. |
| A phone that can't do a feature | The attention card names the missing thing and the one fix; features that need it (the session, notifications, media, files) stay off; the app itself and the pairing card keep working. |
| Phone locked / screen off | Everything above still holds; the lock screen stays; the only screen that may light is the ring's Stop face (PHONE-14). |
| Panel held off | The screen is dark and still locked; the mirror keeps rendering; a power press ends the hold or briefly relights it with "keep it off" on (PHONE-12). |

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01 | n/a: no Mac window or search field on this surface |
| CONV-MAC-02 | n/a: the Mac's window keys are not this app's |
| CONV-MAC-03 | n/a: no Mac popover, sheet or menu; the pairing card deliberately ignores Back (PHONE-8) |
| CONV-MAC-04 | n/a: no Mac text field |
| CONV-MAC-05 | n/a: nothing zoomable |
| CONV-MAC-06 | n/a: this app defines no Mac shortcut |
| CONV-MAC-07 | n/a: no Mac shortcut is reused |
| CONV-MAC-10 | n/a: the Mac's status-item panel is panel.md's |
| CONV-MAC-11 | n/a: no Mac window |
| CONV-MAC-12 | n/a: no Mac window |
| CONV-MAC-13 | n/a: no Mac menu or full-screen command |
| CONV-MAC-14 | n/a: no Mac layout |
| CONV-MAC-15 | n/a: closing the Mac app does not quit it; nothing here changes that |
| CONV-MAC-16 | n/a: no Mac drag/drop, paste or Services on this surface (a drop is files.md's) |
| CONV-MAC-20 | n/a: the Mac's appearance rules are the Mac windows'; the phone follows the system theme (CONV-AND-02) |
| CONV-MAC-21 | n/a: Mac accessibility; the phone's own is PHONE-16 |
| CONV-MAC-22 | n/a: Mac Reduce Motion; the phone's animations follow the system's animator scale (PHONE-15) |
| CONV-MAC-23 | n/a: Mac text size; the phone follows the system font scale (PHONE-16) |
| CONV-MAC-24 | n/a: macOS notifications and Focus; the phone's own permission rule is CONV-AND-03 |
| CONV-MAC-25 | n/a: no Mac custom control |
| CONV-MAC-26 | n/a: no Mac layout |
| CONV-AND-01 | n/a: mapping the Mac's Back/Home/Recents to the phone is phone-mirror.md's (MIRROR); this app is an ordinary Android task and leaves system navigation alone |
| CONV-AND-02 | deviates (platform, approval requested): the pairing and ring notifications are dismissable and name what they do, but the foreground-service notification is ongoing by Android's requirement and cannot be dismissed (open question 4); every screen follows the system theme, dynamic colour and light/dark (PHONE-15) |
| CONV-AND-03 | applies: PHONE-11 (each permission in context, with its reason) and PHONE-2/3 (a missing one says why and offers its fix, and the Shizuku item offers the install page when the app is absent). One gap: a denied notification permission hides the pairing prompt (misses.md M8) |
| CONV-AND-04 | applies: PHONE-12, PHONE-13, PHONE-22 and PHONE-24 (the panel hold is the only change to the phone's screen and every end restores it; app windows never hold or poke display 0, so the person's own screen timeout runs; the one lasting change is Contigua's own companion association, which Forget All Macs removes; nothing unlocks or changes a setting; the lock screen stays), plus a paired-client list the person edits and files they asked to send |
| CONV-PD-01 | applies: the table above — this surface runs on one phone; it counts 0/1/2+ **Macs**, and the Mac-side 0/1/2+ phones are deck.md/settings.md |
| CONV-PD-02 | applies: the table above (connecting, connected, offline, Shizuku missing, a phone that can't do a feature) |
| CONV-PD-03 | applies: PHONE-8 (the prompt is the pending state; the Mac shows "Pairing…" from the wire, never from a guess) and PHONE-3 (an action does only its fix) |
| CONV-PD-04 | applies: Share open webpage (PHONE-28) is the one switch that follows another side: the Mac's flip arrives as `page.enable` and moves it at once; the phone's stored value wins at every connect (`page.state`). The other three switches are local values |
| CONV-PD-05 | applies: PHONE-17; PHONE-25 (the diagnostics report carries tokens, counts and flags only) |
| CONV-PD-06 | applies: no measured frame budget belongs to this surface; the only motion is the card's 200 ms cross-fade and the pager, which follow the system's animator scale, and the home is a static list with one minute ticker |
| CONV-PD-07 | applies: "Ready", "Connected to <Mac>", "Allow connections", "Allow new pairings", "Share open webpage", "Paired Macs", "Keep running in the background" (home and onboarding alike) are one name each |
| CONV-PD-08 | applies: the status, service and prompt tables above; the panel hold is MIRROR's `PanelHold` table (PHONE-12) |
| CONV-PD-09 | applies: every attention item names its fix (Turn on, Turn on now for a pause, Open Shizuku or Get Shizuku, Allow, Retry) and "No Macs paired yet." names the empty state |

## Assumptions

- Android 14+ (API 34, the app's `minSdk`): the virtual device that gives app windows their own display group needs it (WIN-74); the app targets API 36 and uses Shizuku at shell UID.
- Shizuku is installed and started by the person; Contigua cannot start it or grant itself the permission.
- The shell user service is the only server; there is one app process and one foreground service.
- The Material 3 dynamic colour is supplied by the system; on a device without dynamic colour the theme falls back to the app's own palette.
- A phone has one screen (display 0); a foldable's inner/outer change is Android's own configuration change.
- The person's lock screen and screen timeout are theirs; Contigua never changes them.

## Non-goals

- The onboarding pager's copy and the pairing flow itself (UX.md, pairing.md); this spec covers the permissions it asks and the prompt's surfaces.
- Notifications, media, Now Playing and files forwarding as content (notifications.md, media.md, files.md); this spec covers the phone's own home, service and notifications for them.
- Starting, installing or granting Shizuku for the person beyond the one button each.
- A phone-side notification-sharing switch: the Mac's per-phone switch is the only one (settings.md SET-DEV-09).
- A settings screen of its own: the four switches and the list are the whole home (the top bar's overflow holds the pause items, PHONE-29, and Export diagnostics, PHONE-25).
- Running without Shizuku, or a second server/session.
- Any change to the lock screen, screen timeout or another app's state.

## Open questions

None. (Settled: the `connectedDevice` foreground-service notification's non-dismissable Android requirement is recorded in `CONVENTIONS.md` `CONV-AND-02`; the denied-notification pairing prompt attention item and 20 s Mac sheet hint shipped in `PHONE-1`/`PHONE-2`/`PHONE-3`/`PHONE-11` and `PairingSheets.swift`.)
