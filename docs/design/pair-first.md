# Pair first, then Shizuku

> **Status: built** (2026-12-27, PAIR-39 to PAIR-41); the setup screens of one-look.md are not. Part of #493, for the setup order in
> [one-look.md](one-look.md). The living contracts stay [docs/PROTOCOL.md](../PROTOCOL.md) and
> [docs/specs/pairing.md](../specs/pairing.md); the commit that builds this rewrites their rows.

## The problem

Only the shell service listens for a Mac, and Shizuku has to start it. So a new phone must finish
the hardest step, Shizuku, before it can do the easiest one, pairing. The Mac has nothing to show
meanwhile: it cannot tell "the phone has no Shizuku" from "there is no phone".

## The idea

While the shell service is not serving, the app itself listens. It can do two things only: pair a
new Mac, and tell a paired Mac what is still missing. When the shell service starts, the app stops
listening and the shell service takes over, as today.

Everything the pairing needs already lives in the app process or is public API there: the phone's
identity, the pins, the prompt, `SSLSockets.exportKeyingMaterial` (API 31) and the advertisement.

## What the app's listener does

It is the same `Server` (TLS 1.3 only, the handshake pool, the connection gate) with a small
`SetupSession` in place of `Session`.

- `hello` is judged by the same rules, in the same code: the two gates, the pin check, the version.
- An unpaired Mac that asked to pair runs the same exchange, with the same code on both screens,
  the same Allow, the same 120 s and the same 30 s wait after a Deny. The pairing room moves out of
  `Session` into one class that both sessions use, so there is one implementation to review.
- A paired Mac, or one that has just been paired, gets `setup` where it would get `welcome`.
- It answers nothing else. It has no display, input, files, clipboard, notifications or media, and
  any other message ends the session with `error protocol`.

The Mac never gets more than it can get today: before the shell service runs, a paired Mac learns
one closed token, and an unpaired one learns nothing.

## On the wire

One new message, phone → Mac, in place of `welcome` and again on every change:

`{"t":"setup","device":{"id":..,"name":..,"model":..},"needs":"<token>"}`

| `needs` | Meaning |
|---|---|
| `shizuku_missing` | Shizuku is not installed |
| `shizuku_stopped` | installed, not running |
| `shizuku_permission` | running, Contigua not allowed |
| `starting` | allowed; the shell service is on its way |
| `shell_failed` | allowed, but it did not start; the phone's screen says why |

The phone closes the session when the shell service listens, and advertises the new port. The Mac
dials it at once, with its pin, and gets `welcome`. `setup` is not a session: the Mac asks for no
apps and opens no window on it.

## Who listens

One state machine in the app process owns the listening port and the advertisement.

| State | Event | Next | Actions |
|---|---|---|---|
| Off | the deck runs, connections on, the shell not serving | App | start the app's listener, advertise it |
| Off | the shell serves | Shell | advertise the shell's port |
| App | the shell serves | Shell | end setup sessions, stop the listener, advertise the shell's port |
| App | a pairing prompt is open and the shell is ready to serve | App, shell waiting | nothing: the shell's start waits for the answer, its 120 s at most |
| App, shell waiting | the prompt is answered, cancelled or expires | Shell | start the shell's server, then as above |
| App | connections turned off, or the deck stops | Off | end setup sessions, stop the listener and the advertisement |
| Shell | the shell service is lost | App | start the app's listener, advertise it |
| Shell | connections turned off | Off | stop the advertisement; the shell refuses as today |
| Off, App or Shell | the same event again | unchanged | nothing |

Never both: a phone advertises one port at a time.

The build added one state, Holding: a shell service that should be back in a moment gets 5 s before
the app listens, or every app update would show a paired Mac a setup screen for a second.
`ListenerMachineTest` holds the full table.

## On the Mac

| Link state | Event | Next |
|---|---|---|
| connecting, pairing | `setup` | `settingUp(needs)`: the phone is remembered and pinned; no app list is asked for |
| `settingUp` | `setup` with another token | `settingUp(needs)` |
| `settingUp` | the session closes | connect to the newest advertisement, on the normal backoff |
| `settingUp` | `welcome` | online |
| `settingUp` | Cancel, another phone, forget | as from connecting |

`settingUp` is not an error: the Mac shows the same checklist as the phone, from what the phone
reports. Once a phone has been online, the Mac shows the same state as "Shizuku stopped" instead of
"Out of reach", which it says today without knowing why.

## What must be proved

- K1: every row of both tables; `SetupSession` answers only what is listed; the shared pairing room
  passes the existing pairing tests unchanged, in both sessions; no two listeners at once.
- K2: `LinkMachine`'s new rows.
- The fake phone speaks `setup`, and an e2e pairs a phone that has no shell service and then goes
  online when one appears.
- On a real phone: pairing with Shizuku stopped, with the phone locked afterwards, then starting
  Shizuku.

## Not part of this

- The phone's fingerprint or PIN after Allow (#494) goes into the shared pairing room later, once.
- The QR on the first setup screen of the mockup only opens the download page. It carries no secret
  and pairs nothing (#384 removed the pairing QR).
